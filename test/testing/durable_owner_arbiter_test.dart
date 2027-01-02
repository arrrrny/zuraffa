import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

/// The single-owner arbiter's failure modes (arrrrny/zuraffa#2514): equal
/// timestamps resolve to exactly one claimant, a rival token that vanishes
/// between `list()` and `stat()` neither aborts the claim nor leaks it, an
/// abruptly closed probe never surfaces an unhandled socket error, and
/// `close()` drains in-flight writes instead of spinning.
///
/// The JSONL backend arbitrates on token files + a probe socket, so the
/// socket/token cases run for it. The SQLite backend arbitrates with a
/// `BEGIN EXCLUSIVE` fence on `<file>.lock.owner` (no sockets or tokens), so
/// the concurrent-open-refused and fence-released-on-close cases run for it
/// instead. The drain case runs for both — it exercises the journal, not the
/// fence.
void main() {
  final backends = <_Backend>[
    _Backend(
      name: 'JsonlDurableStorage',
      create: (dir) => File('${dir.path}/durable.jsonl'),
      open: (file) => JsonlDurableStorage.open(file),
      close: (storage) => (storage as JsonlDurableStorage).close(),
    ),
    _Backend(
      name: 'SqliteDurableStorage',
      create: (dir) => File('${dir.path}/durable.db'),
      open: (file) => SqliteDurableStorage.open(file),
      close: (storage) => (storage as SqliteDurableStorage).close(),
    ),
  ];

  for (final backend in backends) {
    group('${backend.name} single-owner arbiter', () {
      String lockPathOf(File file) =>
          File('${file.path}.lock').absolute.uri.normalizePath().toFilePath();

      List<File> tokensFor(String lockPath) {
        final prefix = '$lockPath.owner.';
        final parent = File(lockPath).parent;
        if (!parent.existsSync()) return <File>[];
        return parent
            .listSync()
            .whereType<File>()
            .where((entry) => entry.path.startsWith(prefix))
            .toList();
      }

      if (backend.name == 'JsonlDurableStorage') {
        test('a rival token deleted between list() and stat() neither aborts the '
            'claim nor leaks it', () async {
          final dir = await Directory.systemTemp.createTemp('owner_vanish_');
          addTearDown(() {
            if (dir.existsSync()) dir.deleteSync(recursive: true);
          });
          final backingFile = backend.create(dir);
          final lockPath = lockPathOf(backingFile);
          final tokenPrefix = '$lockPath.owner.';
          // The rival answers the probe with the lock path and removes its own
          // token synchronously, before the answer can be read: the claimant's
          // stat() is guaranteed to meet a vanished file, never a race.
          final rival = await ServerSocket.bind(
            InternetAddress.loopbackIPv4,
            0,
          );
          final rivalToken = File('$tokenPrefix${rival.port}');
          await rivalToken.create();
          addTearDown(() async {
            await rival.close();
            if (rivalToken.existsSync()) rivalToken.deleteSync();
          });
          rival.listen((client) {
            try {
              client.write(lockPath);
            } on Object {
              // The probe is already gone.
            }
            client.close().ignore();
            if (rivalToken.existsSync()) rivalToken.deleteSync();
          });

          final storage = await backend.open(backingFile);
          // The vanished rival is skipped, not an abort: exactly the
          // claimant's token is left, and the store is usable and closable.
          expect(tokensFor(lockPath), hasLength(1));
          await backend.close(storage);
        });

        test(
          'an abruptly closed probe never surfaces an unhandled socket error',
          () async {
            final dir = await Directory.systemTemp.createTemp('owner_probe_');
            addTearDown(() {
              if (dir.existsSync()) dir.deleteSync(recursive: true);
            });
            final backingFile = backend.create(dir);
            final storage = await backend.open(backingFile);
            addTearDown(() => backend.close(storage));
            final lockPath = lockPathOf(backingFile);
            final tokens = tokensFor(lockPath);
            expect(tokens, hasLength(1));
            final port = int.parse(
              tokens.single.path.substring('$lockPath.owner.'.length),
            );
            // Connect and destroy before reading the answer: the owner's write
            // or close then fails in the background. An unguarded failure is an
            // unhandled async error and fails this test.
            for (var i = 0; i < 25; i++) {
              final probe = await Socket.connect(
                InternetAddress.loopbackIPv4,
                port,
              );
              probe.destroy();
              await Future<void>.delayed(const Duration(milliseconds: 2));
            }
            await Future<void>.delayed(const Duration(milliseconds: 20));
          },
        );

        test('equal token timestamps back the claimant off instead of letting '
            'both claimants win', () async {
          // The claimant's port is OS-assigned; the rival is bound explicitly on
          // the low side (32767 sits below the macOS 49152..65535 and Linux
          // 32768..60999 default ephemeral ranges) and on the high side (the
          // highest free port), so both port directions are exercised on every
          // platform. Counting on OS-assigned ports to land on both sides is
          // macOS-hostile: macOS allocates ephemeral ports monotonically, so the
          // rival (bound first) always stays the lower port. The tie is retried
          // with a fresh token whose timestamp is later than the surviving
          // rival's, so the rival keeps the lock and the claimant backs off
          // either way.
          Future<ServerSocket> bindRival({required bool low}) async {
            final start = low ? 32767 : 65535;
            for (var port = start; port > start - 128; port--) {
              try {
                return await ServerSocket.bind(
                  InternetAddress.loopbackIPv4,
                  port,
                );
              } on SocketException {
                continue;
              }
            }
            throw StateError('no free port for the rival near $start');
          }

          final directions = <bool>{};
          for (var round = 0; round < 64; round++) {
            final dir = await Directory.systemTemp.createTemp('owner_tie_');
            addTearDown(() {
              if (dir.existsSync()) dir.deleteSync(recursive: true);
            });
            final backingFile = backend.create(dir);
            final lockPath = lockPathOf(backingFile);
            final tokenPrefix = '$lockPath.owner.';
            final rival = await bindRival(low: round.isEven);
            final rivalToken = File('$tokenPrefix${rival.port}');
            await rivalToken.create();
            addTearDown(() async {
              await rival.close();
              if (rivalToken.existsSync()) rivalToken.deleteSync();
            });
            int? claimantPort;
            rival.listen((client) {
              try {
                final others = Directory(File(lockPath).parent.path)
                    .listSync()
                    .whereType<File>()
                    .where(
                      (entry) =>
                          entry.path.startsWith(tokenPrefix) &&
                          entry.path != rivalToken.path,
                    )
                    .toList();
                if (others.length == 1) {
                  claimantPort = int.tryParse(
                    others.single.path.substring(tokenPrefix.length),
                  );
                  // Equal timestamps: only the port can break the tie now.
                  rivalToken.setLastModifiedSync(
                    others.single.lastModifiedSync(),
                  );
                }
                client.write(lockPath);
              } on Object {
                // The probe is already gone.
              }
              client.close().ignore();
            });
            Object? opened;
            Object? refused;
            try {
              opened = await backend.open(backingFile);
            } on StorageFailure catch (failure) {
              refused = failure;
            }
            expect(
              claimantPort,
              isNotNull,
              reason: 'the rival answered a probe',
            );
            directions.add(claimantPort! < rival.port);
            expect(
              opened,
              isNull,
              reason: 'an equal-timestamp tie never lets both claimants win',
            );
            expect(
              refused,
              isA<StorageFailure>().having(
                (failure) => failure.code,
                'code',
                'storage.lock_held',
              ),
              reason: 'the claimant backs off from the surviving rival',
            );
            if (directions.length == 2) break;
          }
          expect(directions.length, 2, reason: 'both tie directions ran');
          expect(directions, contains(true));
          expect(directions, contains(false));
        });
      }

      if (backend.name == 'SqliteDurableStorage') {
        test(
          'a concurrent open is refused with storage.lock_held while held',
          () async {
            final dir = await Directory.systemTemp.createTemp(
              'owner_sqlite_held_',
            );
            addTearDown(() {
              if (dir.existsSync()) dir.deleteSync(recursive: true);
            });
            final backingFile = backend.create(dir);
            final holder = await backend.open(backingFile);
            addTearDown(() => backend.close(holder));
            Object? refused;
            try {
              await backend.open(backingFile);
            } on Object catch (error) {
              refused = error;
            }
            expect(
              refused,
              isA<AppFailure>().having(
                (failure) => failure.code,
                'code',
                'storage.lock_held',
              ),
              reason: 'the second open refuses while the fence is held',
            );
          },
        );

        test('the fence is released on close, so a reopen succeeds', () async {
          final dir = await Directory.systemTemp.createTemp(
            'owner_sqlite_release_',
          );
          addTearDown(() {
            if (dir.existsSync()) dir.deleteSync(recursive: true);
          });
          final backingFile = backend.create(dir);
          final holder = await backend.open(backingFile);
          await backend.close(holder);
          final reopened = await backend.open(backingFile);
          addTearDown(() => backend.close(reopened));
          expect(reopened, isNotNull);
        });
      }

      test('close() drains an in-flight write before it releases the '
          'lock', () async {
        final dir = await Directory.systemTemp.createTemp('owner_drain_');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final backingFile = backend.create(dir);
        final storage = await backend.open(backingFile);
        final journal = storage as ZfaJournalStorage;
        final queued = journal.append(
          ZfaWalRecord.fromTrusted(
            sequence: 1,
            intentName: 'Drain',
            intentDigest: 'drain-1',
            wirePayload: const <String, Object?>{},
            status: ZfaWalStatus.committed,
          ),
        );
        final closing = backend.close(storage);
        await Future.wait(<Future<void>>[queued, closing]);

        // The write landed and the lock is free: a reopen sees the record.
        final reopened = await backend.open(backingFile);
        expect(await (reopened as ZfaJournalStorage).readAll(), hasLength(1));
        await backend.close(reopened);
      });
    });
  }
}

final class _Backend {
  const _Backend({
    required this.name,
    required this.create,
    required this.open,
    required this.close,
  });

  final String name;
  final File Function(Directory dir) create;
  final Future<Object> Function(File file) open;
  final Future<void> Function(Object storage) close;
}

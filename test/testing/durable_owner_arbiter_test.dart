import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

/// The single-owner arbiter's failure modes (arrrrny/zuraffa#2514): equal
/// timestamps resolve to exactly one claimant, a rival token that vanishes
/// between `list()` and `stat()` neither aborts the claim nor leaks it, an
/// abruptly closed probe never surfaces an unhandled socket error, and
/// `close()` drains in-flight writes instead of spinning.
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
        final rival = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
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

      test(
        'equal token timestamps break the tie by port, ascending, so exactly '
        'one claimant wins',
        () async {
          // The claimant's port is OS-assigned, so the rule is asserted in
          // whichever direction the tie lands: the lower port wins. Each round
          // is a coin flip, so rounds continue until BOTH directions have been
          // exercised: 64 losing flips in a row has probability 2^-64.
          final directions = <bool>{};
          for (var round = 0; round < 64; round++) {
            final dir = await Directory.systemTemp.createTemp('owner_tie_');
            addTearDown(() {
              if (dir.existsSync()) dir.deleteSync(recursive: true);
            });
            final backingFile = backend.create(dir);
            final lockPath = lockPathOf(backingFile);
            final tokenPrefix = '$lockPath.owner.';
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
            final claimantWins = claimantPort! < rival.port;
            directions.add(claimantWins);
            if (claimantWins) {
              expect(
                opened,
                isNotNull,
                reason: 'the lower port wins an equal-timestamp tie',
              );
              await backend.close(opened!);
            } else {
              expect(
                refused,
                isA<StorageFailure>().having(
                  (failure) => failure.code,
                  'code',
                  'storage.lock_held',
                ),
                reason: 'the higher port backs off',
              );
              expect(opened, isNull);
            }
            if (directions.length == 2) break;
          }
          expect(directions.length, 2, reason: 'both tie directions ran');
          expect(directions, contains(true));
          expect(directions, contains(false));
        },
      );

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

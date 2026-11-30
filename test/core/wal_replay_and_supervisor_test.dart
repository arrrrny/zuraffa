import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa_core/src/core/failure.dart';
import 'package:zuraffa_core/src/core/middleware/telemetry_cost_middleware.dart'
    show ZfaIntentMetadata;
import 'package:zuraffa_core/src/core/middleware/wal_replay_middleware.dart';
import 'package:zuraffa_core/src/core/middleware/zfa_middleware.dart';
import 'package:zuraffa_core/src/core/result.dart';
import 'package:zuraffa_core/src/core/supervisor/zfa_supervisor.dart';
import 'package:zuraffa_core/src/core/supervisor/zfa_wal_journal.dart';

/// An intent that exposes the full replay + wire metadata the WAL journal
/// records: a digest, a replay-safety flag and a `toWire()` form.
class WalIntent implements ZfaIntentMetadata {
  const WalIntent({
    required this.replaySafe,
    required String name,
    required this.fields,
  }) : intentName = name;

  @override
  final bool replaySafe;
  @override
  final String intentName;
  final Map<String, Object?> fields;

  @override
  String intentDigest() => 'digest-$intentName-${fields.hashCode}-$replaySafe';

  Map<String, Object?> toWire() => <String, Object?>{
    'intentName': intentName,
    ...fields,
  };
}

ZfaMiddlewareContext _ctx() => ZfaMiddlewareContext(
  useCaseName: 'WalUseCase',
  timestamp: DateTime.utc(2026, 1, 1),
);

/// A temp run root so each test's WAL lives and dies with the test.
Directory _tempRunRoot() => Directory.systemTemp.createTempSync('zfa-wal-');

void main() {
  group('ZfaWalJournal', () {
    test('appends intent then committed records and reads them back', () async {
      final root = _tempRunRoot();
      addTearDown(() => root.deleteSync(recursive: true));
      final journal = ZfaWalJournal(runId: 'run-1', baseDir: root);

      await journal.appendIntent(
        intentDigest: 'd1',
        replaySafe: true,
        wire: <String, Object?>{'a': 1},
      );
      await journal.appendCommitted(intentDigest: 'd1');

      final records = await journal.readRecords();
      expect(records, hasLength(2));
      expect(records.first.type, ZfaWalRecordType.intent);
      expect(records.first.intentDigest, 'd1');
      expect(records.first.replaySafe, isTrue);
      expect(records.first.wire, <String, Object?>{'a': 1});
      expect(records.last.type, ZfaWalRecordType.committed);
      expect(records.last.intentDigest, 'd1');
    });

    test('the WAL file is the run-scoped wal.jsonl and is flushed', () async {
      final root = _tempRunRoot();
      addTearDown(() => root.deleteSync(recursive: true));
      final journal = ZfaWalJournal(runId: 'run-42', baseDir: root);

      expect(journal.walFile.path, endsWith('run-42/wal.jsonl'));

      await journal.appendIntent(intentDigest: 'd1', replaySafe: false);
      // The record is on disk before the call returns (flushed, not buffered).
      expect(journal.walFile.existsSync(), isTrue);
      final lines = journal.walFile.readAsLinesSync();
      expect(lines, hasLength(1));
    });

    test(
      'uncommittedIntents returns intents with no matching commit',
      () async {
        final root = _tempRunRoot();
        addTearDown(() => root.deleteSync(recursive: true));
        final journal = ZfaWalJournal(runId: 'run-2', baseDir: root);

        await journal.appendIntent(intentDigest: 'committed', replaySafe: true);
        await journal.appendCommitted(intentDigest: 'committed');
        await journal.appendIntent(intentDigest: 'open', replaySafe: true);

        final uncommitted = await journal.uncommittedIntents();
        expect(uncommitted, hasLength(1));
        expect(uncommitted.single.intentDigest, 'open');
      },
    );

    test(
      'isCommitted is false for a re-journalled digest still open',
      () async {
        final root = _tempRunRoot();
        addTearDown(() => root.deleteSync(recursive: true));
        final journal = ZfaWalJournal(runId: 'run-rejournal', baseDir: root);

        // intent A, committed A, intent A again — the latest A is still open.
        await journal.appendIntent(intentDigest: 'A', replaySafe: true);
        await journal.appendCommitted(intentDigest: 'A');
        await journal.appendIntent(intentDigest: 'A', replaySafe: true);

        // isCommitted must agree with uncommittedIntents: the last A is open.
        expect(await journal.isCommitted('A'), isFalse);
        expect(
          (await journal.uncommittedIntents()).map((r) => r.intentDigest),
          <String>['A'],
        );

        // Committing the open A closes it.
        await journal.appendCommitted(intentDigest: 'A');
        expect(await journal.isCommitted('A'), isTrue);
      },
    );

    test('sequence numbers are monotonic and unique across appends', () async {
      final root = _tempRunRoot();
      addTearDown(() => root.deleteSync(recursive: true));
      final journal = ZfaWalJournal(runId: 'run-seq', baseDir: root);

      await journal.appendIntent(intentDigest: 'a', replaySafe: true);
      await journal.appendCommitted(intentDigest: 'a');
      await journal.appendIntent(intentDigest: 'b', replaySafe: true);

      final sequences = (await journal.readRecords())
          .map((r) => r.sequence)
          .toList();
      expect(sequences, <int>[0, 1, 2]);
    });

    test('concurrent appends get unique sequence numbers', () async {
      final root = _tempRunRoot();
      addTearDown(() => root.deleteSync(recursive: true));
      final journal = ZfaWalJournal(runId: 'run-conc', baseDir: root);

      // No serialization at the call site — the journal's write lock must keep
      // sequence numbers unique.
      await Future.wait(
        List.generate(
          8,
          (i) => journal.appendIntent(intentDigest: 'd$i', replaySafe: true),
        ),
      );

      final sequences = (await journal.readRecords())
          .map((r) => r.sequence)
          .toList();
      expect(sequences.toSet(), hasLength(8));
      expect(sequences.reduce((a, b) => a > b ? a : b), 7);
    });

    test('readRecords skips a line with an unknown record type', () async {
      final root = _tempRunRoot();
      addTearDown(() => root.deleteSync(recursive: true));
      final journal = ZfaWalJournal(runId: 'run-unknown', baseDir: root);

      await journal.appendIntent(intentDigest: 'known', replaySafe: true);
      // A future/unknown discriminator must not be coerced into an open intent.
      journal.walFile.writeAsStringSync(
        '${jsonEncode(<String, Object?>{'type': 'future-type', 'sequence': 99, 'intentDigest': 'mystery', 'at': DateTime.utc(2026, 1, 1).toIso8601String()})}\n',
        mode: FileMode.append,
      );

      final records = await journal.readRecords();
      expect(records, hasLength(1));
      expect(records.single.intentDigest, 'known');
      // The unknown record is not surfaced as an uncommitted intent to replay.
      expect(
        (await journal.uncommittedIntents()).map((r) => r.intentDigest),
        <String>['known'],
      );
    });
  });

  group('WalReplayMiddleware', () {
    test(
      'writes an intent record before next and a committed record after',
      () async {
        final root = _tempRunRoot();
        addTearDown(() => root.deleteSync(recursive: true));
        final journal = ZfaWalJournal(runId: 'run-3', baseDir: root);
        final middleware = WalReplayMiddleware<Object, String>(
          journal: journal,
        );

        final order = <String>[];
        Future<Result<String, AppFailure>> handler(
          Object intent,
          ZfaMiddlewareContext ctx,
        ) async {
          // The intent record must already be on disk when next() runs.
          order.add('next');
          final records = await journal.readRecords();
          expect(records.single.type, ZfaWalRecordType.intent);
          return Result.success('ok');
        }

        final result = await middleware.intercept(
          const WalIntent(replaySafe: true, name: 'Do', fields: {'x': 1}),
          _ctx(),
          handler,
        );

        expect(result.isSuccess, isTrue);
        expect(order, <String>['next']);
        final records = await journal.readRecords();
        expect(records.map((r) => r.type), [
          ZfaWalRecordType.intent,
          ZfaWalRecordType.committed,
        ]);
      },
    );

    test('does NOT write a committed record when next fails', () async {
      final root = _tempRunRoot();
      addTearDown(() => root.deleteSync(recursive: true));
      final journal = ZfaWalJournal(runId: 'run-4', baseDir: root);
      final middleware = WalReplayMiddleware<Object, String>(journal: journal);

      Future<Result<String, AppFailure>> handler(
        Object intent,
        ZfaMiddlewareContext ctx,
      ) async => Result.failure(AppFailure.timeout(message: 'boom'));

      final result = await middleware.intercept(
        const WalIntent(replaySafe: true, name: 'Do', fields: {}),
        _ctx(),
        handler,
      );

      expect(result.isFailure, isTrue);
      final records = await journal.readRecords();
      expect(records, hasLength(1));
      expect(records.single.type, ZfaWalRecordType.intent);
    });
  });

  group('ZfaSupervisor', () {
    test(
      'auto-replays an uncommitted replaySafe:true intent on restart',
      () async {
        final root = _tempRunRoot();
        addTearDown(() => root.deleteSync(recursive: true));
        final journal = ZfaWalJournal(runId: 'run-5', baseDir: root);
        // A prior process journalled this intent and crashed before committing.
        await journal.appendIntent(
          intentDigest: 'safe',
          replaySafe: true,
          wire: <String, Object?>{'k': 'v'},
        );

        final replayed = <String>[];
        final supervisor = ZfaSupervisor<String>(
          journal: journal,
          replay: (record) async {
            replayed.add(record.intentDigest);
            return Result.success('replayed');
          },
        );

        final result = await supervisor.supervise(
          () async => Result.success('ok'),
        );

        expect(result.isSuccess, isTrue);
        expect(replayed, <String>['safe']);
        // The replay committed the intent, so the WAL is clean afterwards.
        expect(await journal.uncommittedIntents(), isEmpty);
      },
    );

    test('surfaces AppFailure.interrupted on an uncommitted replaySafe:false '
        'intent', () async {
      final root = _tempRunRoot();
      addTearDown(() => root.deleteSync(recursive: true));
      final journal = ZfaWalJournal(runId: 'run-6', baseDir: root);
      await journal.appendIntent(
        intentDigest: 'unsafe',
        replaySafe: false,
        wire: <String, Object?>{'k': 'v'},
      );

      var bodyRan = false;
      final supervisor = ZfaSupervisor<String>(
        journal: journal,
        replay: (record) async => Result.success('should-not-run'),
      );

      final result = await supervisor.supervise(() async {
        bodyRan = true;
        return Result.success('ok');
      });

      expect(result.isFailure, isTrue);
      final failure = result.getFailureOrNull();
      expect(failure, isA<InterruptedFailure>());
      expect((failure! as InterruptedFailure).intentDigest, 'unsafe');
      // The body never runs while an uncommitted non-replay-safe intent stands.
      expect(bodyRan, isFalse);
    });

    test('crash recovery with MockScenarioPolicy.crashAfter(successfulCalls: 1) '
        'commits the batch and resets crashCount', () async {
      final root = _tempRunRoot();
      addTearDown(() => root.deleteSync(recursive: true));
      final journal = ZfaWalJournal(runId: 'run-7', baseDir: root);
      final middleware = WalReplayMiddleware<Object, String>(journal: journal);

      const intents = <WalIntent>[
        WalIntent(replaySafe: true, name: 'A', fields: {'n': 1}),
        WalIntent(replaySafe: true, name: 'B', fields: {'n': 2}),
      ];

      // The handler succeeds once, then the policy crashes the process.
      final policy = MockScenarioPolicy.crashAfter(
        successfulCalls: 1,
        body: (intent, ctx) async => Result.success('done'),
      );

      // The body replays the batch, skipping intents the WAL already committed.
      Future<Result<String, AppFailure>> body() async {
        for (final intent in intents) {
          if (await journal.isCommitted(intent.intentDigest())) continue;
          final r = await middleware.intercept(intent, _ctx(), policy.call);
          if (r.isFailure) return r;
        }
        return Result.success('batch-complete');
      }

      // Recovery of an uncommitted replay-safe intent is the supervisor's
      // `replay` handler; the body itself only drives the initial batch.
      final supervisor = ZfaSupervisor<String>(
        journal: journal,
        replay: (record) async => Result.success('replayed'),
      );
      final result = await supervisor.supervise(body);

      expect(result.isSuccess, isTrue);
      expect(result.getOrNull(), 'batch-complete');
      // B crashed once (successfulCalls reached), was replayed by the
      // supervisor on the restart, and the batch then committed — so
      // crashCount reset to 0.
      expect(supervisor.crashCount, 0);
      // Both intents are committed in the WAL.
      expect(await journal.uncommittedIntents(), isEmpty);
      expect(await journal.isCommitted(intents.first.intentDigest()), isTrue);
      expect(await journal.isCommitted(intents.last.intentDigest()), isTrue);
    });

    test(
      'a body that always crashes stops at restartLimit (no infinite loop)',
      () async {
        final root = _tempRunRoot();
        addTearDown(() => root.deleteSync(recursive: true));
        final journal = ZfaWalJournal(runId: 'run-8', baseDir: root);

        final supervisor = ZfaSupervisor<String>(
          journal: journal,
          restartLimit: 3,
        );

        var attempts = 0;
        final result = await supervisor.supervise(() async {
          attempts++;
          throw StateError('always crashes');
        });

        expect(result.isFailure, isTrue);
        // 1 initial attempt + restartLimit restarts.
        expect(attempts, 4);
        expect(supervisor.crashCount, 4);
      },
    );

    test(
      'a torn WAL line yields AppFailure.interrupted, never a throw',
      () async {
        final root = _tempRunRoot();
        addTearDown(() => root.deleteSync(recursive: true));
        final journal = ZfaWalJournal(runId: 'run-torn', baseDir: root);
        // A crash mid-write leaves a partial, non-decodable last line.
        journal.walFile
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('{"type":"intent","intentDigest":"x"');

        final supervisor = ZfaSupervisor<String>(journal: journal);

        var bodyRan = false;
        final result = await supervisor.supervise(() async {
          bodyRan = true;
          return Result.success('ok');
        });

        expect(result.isFailure, isTrue);
        final failure = result.getFailureOrNull();
        expect(failure, isA<InterruptedFailure>());
        expect(failure!.code, 'wal_replay_failed');
        // Recovery failed before the body ran — and it returned, did not throw.
        expect(bodyRan, isFalse);
      },
    );
  });
}

/// A test scenario policy that simulates a process crash.
///
/// [MockScenarioPolicy.crashAfter] delegates to [body] until it has observed
/// [successfulCalls] successful results; the next call throws a simulated
/// crash (a [StateError]) instead of delegating. This models a worker that
/// completes some work and then dies, so the supervisor's restart + WAL replay
/// path can be exercised deterministically.
class MockScenarioPolicy {
  MockScenarioPolicy.crashAfter({
    required this.successfulCalls,
    required this.body,
  }) : _successfulCalls = 0;

  /// The number of successful calls to allow before the simulated crash.
  final int successfulCalls;

  /// The wrapped operation.
  final Future<Result<String, AppFailure>> Function(
    Object intent,
    ZfaMiddlewareContext ctx,
  )
  body;

  int _successfulCalls;

  /// The number of successful calls observed so far.
  int get successfulCallsObserved => _successfulCalls;

  /// Invoked as the `next` handler of [WalReplayMiddleware].
  Future<Result<String, AppFailure>> call(
    Object intent,
    ZfaMiddlewareContext ctx,
  ) async {
    if (_successfulCalls >= successfulCalls) {
      throw StateError(
        'MockScenarioPolicy simulated crash after $successfulCalls '
        'successful call(s)',
      );
    }
    final result = await body(intent, ctx);
    if (result.isSuccess) _successfulCalls++;
    return result;
  }
}

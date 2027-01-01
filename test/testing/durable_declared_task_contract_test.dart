import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

import 'durable_storage_support.dart';

import 'package:zorphy_annotation/zorphy_annotation.dart'
    show ZorphyBoundedWireEncodable, ZorphyIntentDigestible;

/// The declared durable task contract (arrrrny/zuraffa#2377) proven against
/// the committed kernel surface the generated use case binds to:
///
///  * canonical identity: the task id is the canonical encoding of exactly
///    the declared identity fields, so no clock/random/context read can leak
///    into it (the `ZFA009`/`ZFA018` class);
///  * the lease-aware registry: a persisted task hydrates through
///    `ZfaTaskRegistry.register` and a completed run replays;
///  * kill/resume: a memoized phase is skipped on resume, `publish` runs
///    exactly once across two attempts through its idempotency key;
///  * compensation: a forced abort unwinds committed phases in reverse and
///    the task reaches `aborted`;
///  * fan-out: children run at deterministic `parentId/childKey` lineage ids
///    and a committed child is replayed, never re-run.
void main() {
  test('identity is the canonical encoding of exactly the declared fields', () {
    final world = _World();
    final task = world.task(world.input);

    expect(task.extractIdentity(world.input).keys.toList(), <String>[
      'sellerId',
      'configVersion',
    ]);
    expect(
      task.taskId,
      'RefreshListings@v1#${zfaCanonicalJson(<String, Object?>{'sellerId': 'acme', 'configVersion': 2})}',
      reason: 'the id and the WAL digest share one canonical encoder',
    );

    // Non-identity fields do not move the id: identity is exactly what the
    // declaration names, never the whole input.
    final sameIdentity = world.task(
      const _RefreshInput(
        sellerId: 'acme',
        configVersion: 2,
        targets: <String>['z'],
        concurrency: 7,
      ),
    );
    expect(sameIdentity.taskId, task.taskId);

    final changedIdentity = world.task(
      const _RefreshInput(
        sellerId: 'acme',
        configVersion: 3,
        targets: <String>['a', 'b', 'c'],
        concurrency: 2,
      ),
    );
    expect(changedIdentity.taskId, isNot(task.taskId));
  });

  test(
    'the registry hydrates the declared task and a completed run replays',
    () async {
      final world = _World();
      final runner = world.runner('owner-a');
      final useCase = _RefreshListingsUseCase(runner, world);

      final first = await useCase.call(world.input, world.context());
      expect(first.valueOrNull?.published, 3);
      expect(world.phaseRuns, <String>['fanOut', 'diffAndPatch', 'publish']);
      expect(world.childRuns, <String>['a', 'b', 'c']);
      expect(world.publishes, hasLength(1));

      // The persisted record hydrates back through the registry and replays its
      // committed answer: no phase runs a second time. A fresh runner over the
      // same storage proves the registry-hydration half, not just the memo.
      final replay = _RefreshListingsUseCase(world.runner('owner-b'), world);
      final second = await replay.call(world.input, world.context());
      expect(second.valueOrNull?.published, 3);
      expect(world.phaseRuns, <String>['fanOut', 'diffAndPatch', 'publish']);
      expect(world.publishes, hasLength(1));
    },
  );

  test('a memoized phase is skipped on resume after a kill', () async {
    final world = _World(targets: <String>['a']);
    final killed = KillBeforeStorage(
      world.storage,
      kill: (checkpoint) =>
          checkpoint.phaseName == 'diffAndPatch' &&
          checkpoint.status == ZfaCheckpointStatus.committed,
    );

    final run = await world
        .runner('owner-a', storageOverride: killed)
        .runOrResume(world.task(world.input), world.context());
    expect(
      run.isErr,
      isTrue,
      reason: 'dev.75 runOrResume surfaces the simulated kill as a typed Err, not a throw',
    );
    expect(run.errorOrNull, isA<AppFailure>());
    expect(world.memoComputes, 1);
    expect(world.phaseRuns, <String>['fanOut', 'diffAndPatch']);

    // Process two: the dead owner's lease lapses and the record is recovered.
    world.clock.advance(_World.lease * 2);
    final outcomes = await world.runner('owner-b').resumeAll(world.context());
    expect(outcomes.single.status, ZfaTaskStatus.completed);

    expect(
      world.phaseRuns.where((phase) => phase == 'diffAndPatch'),
      hasLength(2),
      reason: 'the phase body re-entered after the kill',
    );
    expect(
      world.memoComputes,
      1,
      reason: 'the memoized compute is answered from the persisted memo',
    );
    final memo = (await world.storage.loadCheckpoints(
      world.task(world.input).taskId,
    )).where((checkpoint) => checkpoint.phaseName.startsWith(ZfaMemo.prefix));
    expect(memo.single.phaseName, '__memo:v1:diffAndPatch:scrape-list');
  });

  test('publish runs exactly once across two attempts', () async {
    final world = _World(targets: <String>['a']);
    final killed = KillBeforeStorage(
      world.storage,
      kill: (checkpoint) =>
          checkpoint.phaseName == 'publish' &&
          checkpoint.status == ZfaCheckpointStatus.committed,
    );

    final run = await world
        .runner('owner-a', storageOverride: killed)
        .runOrResume(world.task(world.input), world.context());
    expect(
      run.isErr,
      isTrue,
      reason: 'dev.75 runOrResume surfaces the simulated kill as a typed Err, not a throw',
    );
    expect(run.errorOrNull, isA<AppFailure>());
    expect(world.publishes, hasLength(1));

    world.clock.advance(_World.lease * 2);
    await world.runner('owner-b').resumeAll(world.context());

    expect(
      world.phaseRuns.where((phase) => phase == 'publish'),
      hasLength(2),
      reason: 'the killed phase re-entered, its side effect did not',
    );
    expect(
      world.publishes,
      hasLength(1),
      reason: 'the idempotency record absorbs the replayed publish',
    );
    expect(
      world.publishes.single,
      '${world.task(world.input).taskId}:publish:publish',
      reason: 'the key is <taskId>:<phase>:<declared suffix>',
    );
  });

  test('a forced abort compensates in reverse and reaches aborted', () async {
    final world = _World(targets: <String>['a'])..cancelAfterDiff = true;

    final result = await world
        .runner('owner-a')
        .runOrResume(world.task(world.input), world.context());

    expect(result.isErr, isTrue);
    expect(world.publishes, isEmpty);
    expect(world.compensations, <String>[
      'diffAndPatch',
      'fanOut',
    ], reason: 'committed phases unwind from the last committed one backwards');
    final record = await world.storage.loadTask(world.task(world.input).taskId);
    expect(record?.status, ZfaTaskStatus.aborted);
  });

  test(
    'fan-out children run at deterministic lineage ids and are replayed',
    () async {
      final world = _World(targets: <String>['a', 'b', 'c']);
      final killed = KillBeforeStorage(
        world.storage,
        kill: (checkpoint) =>
            checkpoint.phaseName == 'fanOut' &&
            checkpoint.status == ZfaCheckpointStatus.committed,
      );

      final run = await world
          .runner('owner-a', storageOverride: killed)
          .runOrResume(world.task(world.input), world.context());
      expect(
        run.isErr,
        isTrue,
        reason: 'dev.75 runOrResume surfaces the simulated kill as a typed Err, not a throw',
      );
      expect(run.errorOrNull, isA<AppFailure>());
      expect(world.childRuns, <String>['a', 'b', 'c']);

      final parentId = world.task(world.input).taskId;
      for (final target in <String>['a', 'b', 'c']) {
        final child = await world.storage.loadTask('$parentId/target-$target');
        expect(child?.taskName, 'ScrapeAndParseTask');
        expect(child?.status, ZfaTaskStatus.completed);
      }

      // The fan-out phase re-enters after the kill; every child is committed at
      // its lineage id, so none runs its work again.
      world.clock.advance(_World.lease * 2);
      await world.runner('owner-b').resumeAll(world.context());
      expect(
        world.phaseRuns.where((phase) => phase == 'fanOut'),
        hasLength(2),
        reason: 'the fan-out phase re-entered after the kill',
      );
      expect(world.childRuns, <String>['a', 'b', 'c']);
    },
  );
}

/// One in-memory durable world shared by every "process" of a test.
final class _World {
  /// The runner lease these crash-recovery tests advance past. Named so a
  /// change to the kernel default fails with intent, not an opaque index
  /// error at `outcomes.single`.
  static const Duration lease = Duration(seconds: 30);

  _World({
    List<String> targets = const <String>['a', 'b', 'c'],
    int concurrency = 2,
  }) : input = _RefreshInput(
         sellerId: 'acme',
         configVersion: 2,
         targets: targets,
         concurrency: concurrency,
       );

  final _RefreshInput input;
  final InMemoryTaskStorage storage = InMemoryTaskStorage();
  final InMemoryIdempotencyStorage idempotency = InMemoryIdempotencyStorage();
  final ZfaVirtualClock clock = ZfaVirtualClock(0);
  final CancellationToken cancellation = CancellationToken();

  final List<String> phaseRuns = <String>[];
  final List<String> compensations = <String>[];
  final List<String> childRuns = <String>[];
  final List<String> publishes = <String>[];
  int memoComputes = 0;

  /// Cancels the context from inside the memoized phase, after it commits.
  bool cancelAfterDiff = false;

  ZfaContext context() =>
      ZfaContext.root(clock: clock, cancellation: cancellation);

  ZfaTaskRunner runner(String ownerId, {ZfaTaskStorage? storageOverride}) {
    late final _RefreshListingsUseCase useCase;
    final registry = ZfaTaskRegistry()
      ..register<_RefreshInput, _PublishSummary>(
        taskName: 'RefreshListings',
        decodeInitialInput: _RefreshInput.fromWire,
        buildTask: (input) => useCase.buildTask(input),
      );
    final runner = ZfaTaskRunner(
      storage: storageOverride ?? storage,
      registry: registry,
      ownerId: ownerId,
      leaseDuration: lease,
    );
    useCase = _RefreshListingsUseCase(runner, this);
    return runner;
  }

  ZfaTask<_RefreshInput, _PublishSummary> task(_RefreshInput input) => ZfaTask(
    name: 'RefreshListings',
    version: 1,
    input: input,
    extractIdentity: (value) => <String, Object?>{
      'sellerId': value.sellerId,
      'configVersion': value.configVersion,
    },
    encodeInitialInput: (value) => value.toWire(),
    decodeFinalOutput: _PublishSummary.fromWire,
    phases: <ZfaTaskPhase<Object?, Object?>>[
      ZfaTaskPhase<_RefreshInput, _ScrapeTargetList>(
        name: 'fanOut',
        decodeInput: _RefreshInput.fromWire,
        encodeInput: (value) => value.toWire(),
        decodeOutput: _ScrapeTargetList.fromWire,
        encodeOutput: (value) => value.toWire(),
        execute: _fanOut,
        compensate: (committed, runtime) async {
          compensations.add('fanOut');
          return const Result<void, AppFailure>.ok(null);
        },
      ),
      ZfaTaskPhase.typed<_ScrapeTargetList>(
        name: 'diffAndPatch',
        decodeInput: _ScrapeTargetList.fromWire,
        encodeOutput: (value) => value.toWire(),
        execute: _diffAndPatch,
        compensate: (committed, runtime) async {
          compensations.add('diffAndPatch');
          return const Result<void, AppFailure>.ok(null);
        },
      ),
      ZfaTaskPhase<_ScrapeTargetList, _PublishSummary>(
        name: 'publish',
        decodeInput: _ScrapeTargetList.fromWire,
        encodeInput: (value) => value.toWire(),
        decodeOutput: _PublishSummary.fromWire,
        encodeOutput: (value) => value.toWire(),
        execute: _publish,
        compensate: (committed, runtime) async {
          compensations.add('publish');
          return const Result<void, AppFailure>.ok(null);
        },
      ),
    ],
  );

  Future<Result<_ScrapeTargetList, AppFailure>> _fanOut(
    _RefreshInput input,
    ZfaPhaseRuntime runtime,
  ) async {
    final fetched = <String>[];
    for (final target in input.targets) {
      final outcome = await runtime.childTask<_TargetInput, _TargetInput>(
        childKey: 'target-$target',
        build: (parentId, childKey) => _scrapeTask(
          _TargetInput(target),
          parentId: parentId,
          childKey: childKey,
        ),
      );
      final failure = outcome.errorOrNull;
      if (failure != null) {
        return Result<_ScrapeTargetList, AppFailure>.err(failure);
      }
      fetched.add(outcome.valueOrNull!.target);
    }
    phaseRuns.add('fanOut');
    return Result<_ScrapeTargetList, AppFailure>.ok(_ScrapeTargetList(fetched));
  }

  ZfaTask<_TargetInput, _TargetInput> _scrapeTask(
    _TargetInput input, {
    required String parentId,
    required String childKey,
  }) => ZfaTask(
    name: 'ScrapeAndParseTask',
    version: 1,
    input: input,
    extractIdentity: (value) => <String, Object?>{'target': value.target},
    encodeInitialInput: (value) => value.toWire(),
    decodeFinalOutput: _TargetInput.fromWire,
    phases: <ZfaTaskPhase<Object?, Object?>>[
      ZfaTaskPhase.typed<_TargetInput>(
        name: 'scrape',
        decodeInput: _TargetInput.fromWire,
        encodeOutput: (value) => value.toWire(),
        execute: (value, runtime) async {
          childRuns.add(value.target);
          return Result<_TargetInput, AppFailure>.ok(value);
        },
      ),
    ],
    parentId: parentId,
    childKey: childKey,
  );

  Future<Result<_ScrapeTargetList, AppFailure>> _diffAndPatch(
    _ScrapeTargetList input,
    ZfaPhaseRuntime runtime,
  ) async {
    final value = await runtime.memoize<_ScrapeTargetList>(
      key: 'scrape-list',
      toWire: (cached) => cached.toWire(),
      fromWire: _ScrapeTargetList.fromWire,
      compute: () async {
        memoComputes++;
        return input;
      },
    );
    phaseRuns.add('diffAndPatch');
    if (cancelAfterDiff) cancellation.cancel('forced abort by the test');
    return Result<_ScrapeTargetList, AppFailure>.ok(value);
  }

  Future<Result<_PublishSummary, AppFailure>> _publish(
    _ScrapeTargetList input,
    ZfaPhaseRuntime runtime,
  ) async {
    final key = runtime.idempotencyKey('publish');
    final existing = await idempotency.load(key);
    if (existing?.status != ZfaIdempotencyStatus.committed) {
      final record = ZfaIdempotencyRecord.fromTrusted(
        requestId: key,
        ownerId: 'publisher',
        leaseExpiresAtMillis: clock.nowMillis + 60000,
        status: ZfaIdempotencyStatus.inFlight,
        replayPolicy: ZfaReplayPolicy.safe,
      );
      if (await idempotency.tryAcquire(record, nowMillis: clock.nowMillis)) {
        publishes.add(key);
        await idempotency.commit(
          record.copyWith(
            status: ZfaIdempotencyStatus.committed,
            completedAtMillis: clock.nowMillis,
          ),
        );
      }
    }
    phaseRuns.add('publish');
    return Result<_PublishSummary, AppFailure>.ok(
      _PublishSummary(input.fetched.length),
    );
  }
}

/// The generated use-case shape: one durable use case over the kernel runner.
final class _RefreshListingsUseCase
    extends ZfaDurableUseCase<_RefreshInput, _PublishSummary> {
  _RefreshListingsUseCase(super.runner, this._world);

  final _World _world;

  @override
  ZfaTask<_RefreshInput, _PublishSummary> buildTask(_RefreshInput input) =>
      _world.task(input);
}

/// The declared intent: only `sellerId` and `configVersion` are identity.
final class _RefreshInput
    implements
        ZorphyIntentBase,
        ZorphyIntentDigestible,
        ZorphyBoundedWireEncodable {
  const _RefreshInput({
    required this.sellerId,
    required this.configVersion,
    required this.targets,
    required this.concurrency,
  });

  final String sellerId;
  final int configVersion;
  final List<String> targets;
  final int concurrency;

  @override
  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) =>
      <String, Object?>{
        'sellerId': sellerId,
        'configVersion': configVersion,
        'targets': targets,
        'concurrency': concurrency,
      };

  /// The identity digest over the two declared identity fields, and nothing
  /// else. Since zorphy 3.9.0 the digest is the opt-in ZorphyIntentDigestible
  /// capability rather than a member of the ZorphyIntentBase marker (#1041).
  @override
  String intentDigest() => Object.hash(sellerId, configVersion).toString();

  static _RefreshInput fromWire(Map<String, Object?> wire) => _RefreshInput(
    sellerId: wire['sellerId']! as String,
    configVersion: wire['configVersion']! as int,
    targets: (wire['targets']! as List<Object?>).cast<String>(),
    concurrency: wire['concurrency']! as int,
  );
}

final class _ScrapeTargetList {
  const _ScrapeTargetList(this.fetched);

  final List<String> fetched;

  Map<String, Object?> toWire() => <String, Object?>{'fetched': fetched};

  static _ScrapeTargetList fromWire(Map<String, Object?> wire) =>
      _ScrapeTargetList((wire['fetched']! as List<Object?>).cast<String>());
}

final class _PublishSummary {
  const _PublishSummary(this.published);

  final int published;

  Map<String, Object?> toWire() => <String, Object?>{'published': published};

  static _PublishSummary fromWire(Map<String, Object?> wire) =>
      _PublishSummary(wire['published']! as int);
}

final class _TargetInput {
  const _TargetInput(this.target);

  final String target;

  Map<String, Object?> toWire() => <String, Object?>{'target': target};

  static _TargetInput fromWire(Map<String, Object?> wire) =>
      _TargetInput(wire['target']! as String);
}

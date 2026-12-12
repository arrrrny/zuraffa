import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

/// The emitted bootstrap's process identity and recovery clock (#2408).
///
/// Two of the #2408 acceptance criteria live in generated output and are
/// pinned here against the emitted artifact:
///
/// - the lease owner is a process identity (`<host>-<pid>-<bootId>`), never a
///   bare pid that two containers (or two hosts with pid 1) would collide on;
/// - recovery time is read from `ZfaContext.clock`, so a `ZfaVirtualClock`
///   drives it deterministically and no wall-clock `Stopwatch`/`Timer` exists.
///
/// The remaining #2408 criteria (one store identity, the manifest-driven task
/// registry, a typed `Err` for a corrupt sync patch) are not assertable
/// against this facade yet: the store-identity contract needs a kernel
/// accessor the adapter interface does not expose, and the task registry is
/// emitted from an app manifest this library does not have.
void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('zuraffa-bootstrap-identity-');
  });

  tearDown(() async {
    if (dir.existsSync()) await dir.delete(recursive: true);
  });

  Future<Result<ZuraffaBootstrap, AppFailure>> boot() {
    return ZuraffaBootstrap.run(
      descriptors: const [],
      persistence: FileWalPersistenceDescriptor(directoryPath: dir.path),
    );
  }

  test('the lease owner is <host>-<pid>-<bootId>, not a bare pid', () async {
    final result = await boot();

    expect(result.isOk, isTrue, reason: result.errorOrNull?.message);
    final bootstrap = result.valueOrNull!;
    addTearDown(bootstrap.dispose);
    final ownerId = bootstrap.taskRunner.ownerId;
    expect(ownerId, isNot('$pid'));
    expect(
      ownerId,
      matches(RegExp(r'^.+-' + '$pid' + r'-.+$')),
      reason: 'the owner must carry the host, the pid and a boot id',
    );
  });

  test('recovery reads ZfaContext.clock, with no wall-clock timer', () {
    final source = File('lib/src/di/zuraffa_bootstrap.dart').readAsStringSync();

    expect(source, contains('effectiveContext.clock.now'));
    expect(source, isNot(contains('Stopwatch()')));
    expect(source, isNot(contains('Timer(')));
  });
}

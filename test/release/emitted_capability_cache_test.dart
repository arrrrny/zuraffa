// Issue #2528: the cached boot-id lookup in
// `ProcessIdempotencyOwnerProvider` has no runtime seam to observe it from.
// `_bootId()` is private and `_cachedBootId` is a static field, so a test
// cannot count kernel reads; the emitted SOURCE is the observable. This suite
// pins its shape: the boot id is resolved exactly once per isolate, from one
// lazy static final, and the constructor reads the cache.
//
// It is the local mirror of the `zuraffa_codegen` members/golden pin that
// ships with the emitter (arrrrny/zuraffa_codegen#1199). It fails if the
// facade is ever re-emitted from a codegen that regresses to a blocking read
// per instantiation -- the pre-fix shape was
// `ownerId = ownerId ?? '${Platform.localHostname}-$pid-${_bootId()}'`.
import 'dart:io';

import 'package:test/test.dart';

void main() {
  final root = Directory.current.path;
  final provider = File(
    '$root/lib/src/data/providers/process_idempotency_owner_provider.dart',
  ).readAsStringSync();

  test(
    'the boot id is resolved once per isolate, from a lazy static final',
    () {
      expect(
        provider,
        contains('static final String _cachedBootId = _bootId();'),
        reason: 'the boot id must be cached in one static final',
      );

      final callSites = provider
          .split('\n')
          .map((line) => line.trim())
          .where((line) => !line.startsWith('//'))
          .where((line) => line.contains('_bootId('))
          .where((line) => !line.contains('static String _bootId('))
          .toList();
      expect(callSites, <String>[
        'static final String _cachedBootId = _bootId();',
      ], reason: '_bootId() may run only in the cache initializer');
    },
  );

  test('the constructor reads the cache, never the resolver', () {
    expect(
      provider,
      contains(r"ownerId ?? '${Platform.localHostname}-$pid-$_cachedBootId'"),
    );
  });

  test('the fallback boot id is one static final per isolate', () {
    // Two resolutions in one isolate must agree, or a lease taken under the
    // first is never recognized under the second.
    expect(provider, contains('static final String _fallbackBootId ='));
    expect(provider, contains('return _fallbackBootId;'));
    expect(
      RegExp(r'DateTime\.now\(\)').allMatches(provider).length,
      1,
      reason: 'wall-clock derivation only in the _fallbackBootId initializer',
    );
  });
}

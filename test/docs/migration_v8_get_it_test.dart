// Issue #2414: v8 no longer re-exports `GetIt` from
// `package:zuraffa/zuraffa.dart`, and `get_it` is no longer a dependency.
// The facade's `lib/` is emitter output (pinned byte-for-byte by
// `zfa self-host verify --strict`), so the breaking change is resolved by
// documenting the replacement. This test guards that the note cannot be
// silently dropped again.
import 'dart:io';

import 'package:test/test.dart';

void main() {
  final migration = File('docs/migration-v8.md').readAsStringSync();
  final changelog = File('CHANGELOG.md').readAsStringSync();

  test('the v8 migration guide documents the get_it removal', () {
    expect(migration, contains('get_it'));
    expect(migration, contains('GetIt'));
    expect(migration, contains('ZfaContainer'));
    expect(migration, contains('GetItContainerAdapter'));
  });

  test('the release notes record the get_it breaking change', () {
    expect(changelog, contains('get_it'));
    expect(changelog, contains('ZfaContainer'));
  });
}

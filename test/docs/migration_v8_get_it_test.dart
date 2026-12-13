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
    // Anchor on the removal section itself. Bare tokens like `get_it` and
    // `ZfaContainer` appear in unrelated parts of a long guide, so they can
    // stay green after this section is deleted.
    expect(migration, contains('## Removed in v8: `GetIt` from the barrel'));
    expect(migration, contains('ZfaContainer'));
    // The adapter was deleted in v8: the guide must not recommend it.
    expect(migration, isNot(contains('GetItContainerAdapter')));
    expect(migration, contains("Undefined class 'GetIt'"));
  });

  test('the release notes record the get_it breaking change', () {
    // The (#2414) entry is the one that must not be dropped; `ZfaContainer`
    // alone also appears in other changelog entries.
    expect(
      changelog,
      contains(
        '`GetIt` is no longer exported and `get_it` is no longer a dependency',
      ),
    );
    expect(changelog, contains('(#2414)'));
  });
}

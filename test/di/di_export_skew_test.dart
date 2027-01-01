import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa_core/zuraffa_core.dart' as core;

/// Issue #2650 — export skew.
///
/// The umbrella must not re-declare a `zuraffa_core` DI type under a second
/// identity: a consumer importing both `package:zuraffa/zuraffa.dart` and
/// `package:zuraffa_core/zuraffa_core.dart` would otherwise see two distinct
/// classes with the same name and be forced to `hide`/`show`.
///
/// `ZfaContainer` is re-exported from `zuraffa_core` (see the codegen emitter
/// fix), so this test asserts the shared identity green.
///
/// `ZuraffaBootstrap` is deliberately NOT re-exported yet: the umbrella's copy
/// carries the stable dart:io `<host>-<pid>-<bootId>` default lease owner,
/// while `zuraffa_core`'s `zuraffa_bootstrap` defaults to a random
/// per-instantiation id (core `lifecycle.dart:116`). Re-exporting core's would
/// regress the stable identity and fail `zuraffa_bootstrap_identity_test.dart`,
/// so the umbrella keeps its own copy (see that test for the stable default it
/// preserves). Follow-up: align core's default owner to the stable per-process
/// id, after which `ZuraffaBootstrap` can be re-exported too. `ZfaStartupReport`
/// is co-located with the retained `ZuraffaBootstrap` copy in the same generated
/// library.
void main() {
  group('zuraffa re-exports zuraffa_core DI types (#2650)', () {
    test('ZfaContainer is zuraffa_core\'s (not a copy)', () {
      expect(
        identical(ZfaContainer, core.ZfaContainer),
        isTrue,
        reason:
            'umbrella must re-export core\'s ZfaContainer, not '
            're-declare a copy',
      );
    });
  });

  // The umbrella keeps its own `ZuraffaBootstrap` (stable dart:io default owner)
  // and the co-located `ZfaStartupReport` copy; both are asserted by their
  // behavior in `zuraffa_bootstrap_identity_test.dart` (stable lease owner) and
  // are intentionally not re-exported until the core follow-up aligns the default
  // owner. See the file header for the divergence and the follow-up.
}

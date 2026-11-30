// Release-gate: the kernel's public barrel is an export allowlist.
//
// Issue #2259 (Layer 1) requires the public surface to be pinned by a test:
// adding an export must be a deliberate, reviewed act. This test pins the
// exact set of public library URIs re-exported by `package:zuraffa_core`.
//
// When you intentionally add a public library, add its URI to [allowedExports]
// in the same change — that edit is the review.

import 'dart:io';

import 'package:test/test.dart';

/// The complete, reviewed set of public libraries the kernel barrel exports.
const allowedExports = <String>{
  'src/result.dart',
  'src/failure.dart',
  'src/signals/zfa_signal.dart',
  'src/signals/zfa_computed.dart',
  'src/signals/zfa_state_signal.dart',
};

/// Extracts the quoted URI from each `export '<uri>';` directive.
List<String> _exportedUris(String barrel) {
  final re = RegExp(r"""export\s+['"]([^'"]+)['"]\s*;""");
  return re.allMatches(barrel).map((m) => m.group(1)!).toList(growable: false);
}

void main() {
  group('kernel export allowlist', () {
    late String barrel;

    setUpAll(() {
      barrel = File('lib/zuraffa_core.dart').readAsStringSync();
    });

    test('barrel exports exactly the allowlisted libraries', () {
      final actual = _exportedUris(barrel).toSet();
      expect(
        actual,
        equals(allowedExports),
        reason: 'public export set drifted from the reviewed allowlist',
      );
    });

    test('every allowlisted library file exists', () {
      for (final uri in allowedExports) {
        final file = File('lib/$uri');
        expect(
          file.existsSync(),
          isTrue,
          reason: 'allowlisted export lib/$uri is missing',
        );
      }
    });
  });
}

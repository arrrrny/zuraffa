@Tags(['slow'])
// #2343 (review finding on #2231) — compile-time rejection of an invalid
// `staleData` in `AsyncSliceFailed.copyWith`.
//
// The generated `AsyncSliceFailedCopyWith<T>` interface types `staleData` as
// `T?`, so `AsyncSliceFailed<int>.copyWith(staleData: 'wrong')` is a
// COMPILE-time error (zorphy#432). The carrier method widens the same
// parameter to `Object? = _sentinel` — a valid contravariant override — to
// keep the three-way distinction (omitted / explicit null / valid `T?`).
//
// This suite pins that contract with the real analyzer (in-process, via
// `SnippetCompileCheck`): the invalid call must FAIL to compile, while the
// omitted, explicit-null, and valid-`T?` forms must all compile.
library;

import 'package:test/test.dart';
import 'package:zuraffa/src/plugins/tdd/services/ci_referee/snippet_compile_check.dart';

void main() {
  // The snippet's reachable surface is the public barrel, exactly as a
  // consumer sees it.
  const imports = <String>['package:zuraffa/zuraffa.dart'];

  Future<SnippetValidationResult> check(String body) =>
      SnippetCompileCheck(imports: imports).compileCheck(body);

  group('AsyncSliceFailed.copyWith staleData compile-time contract (#2343)', () {
    test("copyWith(staleData: 'wrong') on AsyncSliceFailed<int> does NOT "
        'compile', () async {
      const snippet = '''
final slice = AsyncSliceFailed<int>.fromTrusted(
  failure: AppFailure.network(message: 'boom'),
  staleData: 1,
);
final invalid = slice.copyWith(staleData: 'wrong');
''';
      final result = await check(snippet);
      expect(
        result.passed,
        isFalse,
        reason:
            "a String is not an int? — the invalid staleData must be a "
            'compile-time error, not a runtime TypeError: '
            '${result.issues.map((i) => "[${i.code}] ${i.message}").join("\n")}',
      );
      expect(
        result.errors
            .where((e) => e.errorType == 'COMPILE_TIME_ERROR')
            .toList(),
        isNotEmpty,
        reason: 'the rejection must be a compile-time error',
      );
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('the omitted, explicit-null, and valid-T? forms all compile', () async {
      const snippet = '''
final slice = AsyncSliceFailed<int>.fromTrusted(
  failure: AppFailure.network(message: 'boom'),
  staleData: 1,
);
// omitted — keeps the existing staleData
final a = slice.copyWith();
// explicit null — clears the staleData
final b = slice.copyWith(staleData: null);
// valid T? replacement
final c = slice.copyWith(staleData: 2);
''';
      final result = await check(snippet);
      expect(
        result.passed,
        isTrue,
        reason:
            'omitted / explicit-null / valid-T? must all compile — '
            '${result.issues.map((i) => "[${i.code}] ${i.message}").join("\n")}',
      );
    }, timeout: const Timeout(Duration(minutes: 3)));
  });
}

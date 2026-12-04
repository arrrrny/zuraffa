@Tags(['spawn'])
library;

// Finding on PR #2231 (follow-up issue #2343):
// `AsyncSliceFailed<T>.copyWith` must reject an invalid `staleData` value at
// COMPILE time, while still distinguishing the three cases the generated
// entrypoint has to tell apart:
//
//   1. an omitted argument          -> keep the current value;
//   2. an explicit `null`           -> clear the value;
//   3. a valid `T?` replacement      -> take the new value.
//
// The generated `copyWith` getter returns the typed
// `AsyncSliceFailedCopyWith<T>` interface (`call({AppFailure? failure, T?
// staleData})`), produced by the Zorphy emitter fix for zorphy#432
// (zorphy PR #436/#437, shipped in zorphy 3.0.0). The private carrier keeps
// an `Object? staleData = _sentinel` parameter behind that interface, so the
// omitted-vs-explicit-null distinction survives without leaking `Object?` to
// the call site.
//
// A passing `dart test` cannot assert a compile ERROR inline, so this suite
// drives a real `dart analyze` subprocess (the `spawn` tag's relaxed ceiling)
// over a throwaway snippet placed under `.dart_tool/` — gitignored, outside
// the `lib test` analyze scope, but still under the package root so
// `package:zuraffa` resolves without a second `pub get`.

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/project_root.dart';

void main() {
  late Directory root;
  late Directory scratch;

  setUpAll(() async {
    root = Directory(await findProjectRoot());
  });

  setUp(() async {
    scratch = Directory(
      '${root.path}/.dart_tool/_neg_copywith_${DateTime.now().microsecondsSinceEpoch}_$pid',
    );
    await scratch.create(recursive: true);
  });

  tearDown(() async {
    if (scratch.existsSync()) {
      try {
        await scratch.delete(recursive: true);
      } on FileSystemException {
        // Already gone.
      }
    }
  });

  Future<ProcessResult> analyze(String name, String source) async {
    final file = File('${scratch.path}/$name.dart');
    await file.writeAsString(source);
    return Process.run(Platform.resolvedExecutable, ['analyze', file.path]);
  }

  test('copyWith(staleData: <wrong type>) is a compile-time error', () async {
    final result = await analyze('negative', '''
import 'package:zuraffa/zuraffa.dart';

void main() {
  final failed = AsyncSlice<int>.failed(
    AppFailure.network(message: 'boom'),
  );
  (failed as AsyncSliceFailed<int>).copyWith(staleData: 'wrong');
}
''');

    final output = '${result.stdout}\n${result.stderr}';
    expect(
      result.exitCode,
      isNonZero,
      reason: 'an invalid staleData must fail analysis:\n$output',
    );
    expect(
      output,
      contains('argument_type_not_assignable'),
      reason: 'the failure must be the staleData type mismatch:\n$output',
    );
    expect(
      output,
      contains("can't be assigned to the parameter type 'int?'"),
      reason:
          'the rejected parameter must be statically int? (T?), not '
          'Object?:\n$output',
    );
  });

  test('the three valid copyWith forms analyze clean', () async {
    final result = await analyze('positive', '''
import 'package:zuraffa/zuraffa.dart';

void main() {
  final failed = AsyncSlice<int>.failed(
    AppFailure.network(message: 'boom'),
    staleData: 7,
  );
  final typed = failed as AsyncSliceFailed<int>;

  // 1. omitted argument -> keep the current staleData.
  final kept = typed.copyWith();
  // 2. explicit null -> clear the staleData.
  final cleared = typed.copyWith(staleData: null);
  // 3. valid T? replacement -> take the new value.
  final replaced = typed.copyWith(staleData: 9);

  print(kept.staleData);
  print(cleared.staleData);
  print(replaced.staleData);
}
''');

    final output = '${result.stdout}\n${result.stderr}';
    expect(
      result.exitCode,
      isZero,
      reason: 'all three valid copyWith forms must analyze clean:\n$output',
    );
  });
}

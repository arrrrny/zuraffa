import 'dart:io';

/// Assertion helper for the self-verifying `zuraffa` example runner.
void check(bool condition, String message) {
  if (!condition) {
    throw ExampleAssertionError(message);
  }
}

void checkEquals<T>(T actual, T expected, String label) {
  if (actual != expected) {
    throw ExampleAssertionError('$label: expected <$expected>, got <$actual>');
  }
}

void checkListEquals<T>(List<T> actual, List<T> expected, String label) {
  if (actual.length != expected.length) {
    throw ExampleAssertionError(
      '$label: expected length ${expected.length} ($expected), '
      'got ${actual.length} ($actual)',
    );
  }
  for (var i = 0; i < actual.length; i++) {
    if (actual[i] != expected[i]) {
      throw ExampleAssertionError(
        '$label[$i]: expected <${expected[i]}>, got <${actual[i]}>',
      );
    }
  }
}

void checkThrows<E extends Object>(void Function() body, String label) {
  try {
    body();
  } on E {
    return;
  } on Object catch (error) {
    throw ExampleAssertionError(
      '$label: expected $E, got ${error.runtimeType}: $error',
    );
  }
  throw ExampleAssertionError('$label: expected $E, but nothing was thrown');
}

Future<E> checkThrowsAsync<E extends Object>(
  Future<Object?> Function() body,
  String label,
) async {
  try {
    await body();
  } on E catch (error) {
    return error;
  } on Object catch (error) {
    throw ExampleAssertionError(
      '$label: expected $E, got ${error.runtimeType}: $error',
    );
  }
  throw ExampleAssertionError('$label: expected $E, but nothing was thrown');
}

final class ExampleAssertionError implements Exception {
  const ExampleAssertionError(this.message);

  final String message;

  @override
  String toString() => 'ExampleAssertionError: $message';
}

/// Runs one requirement block, recording its outcome in a standardized format.
final class ExampleRunner {
  int passed = 0;
  int workarounds = 0;
  int blocked = 0;
  int failed = 0;

  Future<void> runReq(
    String id,
    String title,
    Future<void> Function() body, {
    String? workaroundIssue,
    String? blockedIssue,
  }) async {
    if (blockedIssue != null) {
      blocked++;
      stdout.writeln('[BLOCKED $blockedIssue] $id: $title');
      return;
    }
    try {
      await body();
      if (workaroundIssue != null) {
        workarounds++;
        stdout.writeln('[WORKAROUND $workaroundIssue] $id: $title');
      } else {
        passed++;
        stdout.writeln('[PASS] $id: $title');
      }
    } on Object catch (error, stackTrace) {
      failed++;
      stderr.writeln('[FAIL] $id: $title');
      stderr.writeln('  $error');
      stderr.writeln(
        '  ${stackTrace.toString().split('\n').take(6).join('\n  ')}',
      );
    }
  }
}

/// Creates a temp directory scoped to [action] and removes it in `finally`.
Future<T> withTempDir<T>(Future<T> Function(Directory dir) action) async {
  final dir = await Directory.systemTemp.createTemp('zuraffa_example_');
  try {
    return await action(dir);
  } finally {
    if (dir.existsSync()) {
      await dir.delete(recursive: true);
    }
  }
}

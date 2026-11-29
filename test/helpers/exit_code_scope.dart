// Issue #2221 — the test-side replacement for global `exitCode` control
// flow in suites that dispatch through a BARE `CommandRunner` (no
// CliRunner — therefore no exit-span hold of their own).
//
// `dart test` runs suites as concurrent isolates of ONE process and
// `dart:io exitCode` is process-wide: a suite that resets the global
// (`exitCode = 0;`) before or after a dispatch can clobber a concurrent
// suite's mid-span value (the #1632 skin-kit false exit-1), and a suite
// that reads the global after its dispatch can observe a SIBLING's
// dispatched code instead of its own.
//
// The hermetic shape replaces BOTH sides with one scoped call: the
// dispatch runs inside [withCapturedExitCode], the command's final
// `exitCode` write is read back as the captured value, and the global is
// restored — under the SAME cross-isolate exit-span lock the production
// runner holds across its dispatch body, so a bare-dispatch suite can
// never overlap a CliRunner dispatch's reset/snapshot/re-apply window.
//
// Suites that dispatch through CliRunner do NOT need this helper: the
// runner already snapshots the dispatched code per-isolate
// (`CliRunner.lastDispatchedExitCode`) and re-applies the global inside
// its own exit-span hold.
library;

import 'dart:async';
import 'dart:io';

import 'exit_span_mutex.dart';

/// Runs [body] with the process-global `exitCode` captured, and returns
/// the value the body's dispatched code left behind.
///
/// The whole span — capture → reset-to-0 → body → read-back → restore —
/// is held under the cross-isolate exit-span lock
/// ([ExitSpanMutex]), the same lock CliRunner's `runCapturing` holds
/// across its dispatch body. Inside the span a concurrent suite cannot
/// write the global, so the read-back observes exactly what this body's
/// dispatched code (or the `ExitProtocol` publish path) last wrote.
///
/// The global is RESTORED to its entry value after the read-back, so
/// the surrounding process (the test runner itself) never inherits the
/// dispatched code — a dispatch that "failed" must not fail the suite
/// process.
Future<int> withCapturedExitCode(FutureOr<void> Function() body) async {
  await ExitSpanMutex.acquire();
  final saved = exitCode;
  exitCode = 0;
  try {
    await body();
    return exitCode;
  } finally {
    exitCode = saved;
    ExitSpanMutex.release();
  }
}

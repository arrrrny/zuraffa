/// The hand-written kernel of Zuraffa v8 (Layer 1, arrrrny/zuraffa#2259).
///
/// This is the ONLY hand-written runtime in the v8 layer stack. It contains
/// the typed result/failure taxonomy and the fine-grained reactive signal
/// foundation that every generated Layer-3 package builds on.
///
/// The public surface is an export allowlist pinned by
/// `test/release/export_allowlist_test.dart`: adding an export is a
/// deliberate, reviewed act.
library;

export 'src/failure.dart';
export 'src/result.dart';
export 'src/signals/zfa_computed.dart';
export 'src/signals/zfa_signal.dart';
export 'src/signals/zfa_state_signal.dart';

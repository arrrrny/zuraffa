import 'package:zuraffa_core/zuraffa_core.dart';

/// Pure-Dart behavioral contract for system clipboard operations.
abstract interface class ClipboardService {
  /// Copies [text] to the clipboard.
  Future<Result<void, AppFailure>> copy(String text, ZfaContext ctx);

  /// Reads the current clipboard text, or `null` when empty.
  Future<Result<String?, AppFailure>> paste(ZfaContext ctx);

  /// Clears the clipboard.
  Future<Result<void, AppFailure>> clear(ZfaContext ctx);
}

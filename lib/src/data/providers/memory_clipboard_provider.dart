import 'package:zuraffa/src/data/providers/provider_context_guard.dart';
import 'package:zuraffa/src/domain/services/clipboard_service.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

/// Volatile in-memory [ClipboardService] provider (issue #2304).
final class MemoryClipboardProvider implements ClipboardService {
  String? _value;

  @override
  Future<Result<void, AppFailure>> copy(String text, ZfaContext ctx) async {
    try {
      await runGuardedAsync(ctx, () async {
        _value = text;
      });
      return const Result.success(null);
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }

  @override
  Future<Result<String?, AppFailure>> paste(ZfaContext ctx) async {
    try {
      return Result.success(await runGuardedAsync(ctx, () async => _value));
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }

  @override
  Future<Result<void, AppFailure>> clear(ZfaContext ctx) async {
    try {
      await runGuardedAsync(ctx, () async {
        _value = null;
      });
      return const Result.success(null);
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }
}

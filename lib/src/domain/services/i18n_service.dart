import 'package:zuraffa/src/i18n/i18n.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

/// Pure-Dart behavioral contract for localization and translation lookup.
abstract interface class I18nService {
  /// Returns the currently active locale.
  Result<AppLocale, AppFailure> locale(ZfaContext ctx);

  /// Switches the active locale.
  Future<Result<void, AppFailure>> setLocale(AppLocale locale, ZfaContext ctx);

  /// Translates [key] with optional [params] and [pluralCount].
  Result<String, AppFailure> translate(
    String key,
    ZfaContext ctx, {
    Map<String, Object?> params,
    int? pluralCount,
  });
}

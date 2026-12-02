import 'package:zuraffa/src/data/providers/provider_context_guard.dart';
import 'package:zuraffa/src/domain/services/i18n_service.dart';
import 'package:zuraffa/src/i18n/i18n.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

/// In-memory table-backed [I18nService] provider (issue #2304).
final class MapI18nProvider implements I18nService {
  /// Creates an in-memory i18n provider over [table] and [initialLocale].
  MapI18nProvider({
    Map<String, Map<String, String>> table = const {},
    AppLocale initialLocale = const AppLocale('en'),
  }) : _table = table,
       _locale = initialLocale;

  final Map<String, Map<String, String>> _table;
  AppLocale _locale;

  @override
  Result<AppLocale, AppFailure> locale(ZfaContext ctx) {
    try {
      return Result.success(runGuarded(ctx, () => _locale));
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }

  @override
  Future<Result<void, AppFailure>> setLocale(
    AppLocale locale,
    ZfaContext ctx,
  ) async {
    try {
      await runGuardedAsync(ctx, () async {
        _locale = locale;
      });
      return const Result.success(null);
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }

  @override
  Result<String, AppFailure> translate(
    String key,
    ZfaContext ctx, {
    Map<String, Object?> params = const {},
    int? pluralCount,
  }) {
    try {
      return Result.success(
        runGuarded(ctx, () {
          final enMessages = _table['en'];
          final languageMessages = _table[_locale.language];
          final tagMessages = _table[_locale.tag];
          final candidates =
              <({AppLocale locale, Map<String, String> messages})>[];
          if (tagMessages != null && tagMessages != languageMessages) {
            candidates.add((locale: _locale, messages: tagMessages));
          }
          if (languageMessages != null) {
            candidates.add((
              locale: AppLocale(_locale.language),
              messages: languageMessages,
            ));
          }
          if (enMessages != null && enMessages != languageMessages) {
            candidates.add((
              locale: const AppLocale('en'),
              messages: enMessages,
            ));
          }

          String? lookup(String lookupKey) {
            for (final candidate in candidates) {
              final value = candidate.messages[lookupKey];
              if (value != null) return value;
            }
            return null;
          }

          String? lookupPlural(String baseKey) {
            for (final candidate in candidates) {
              final category = pluralCategoryFor(
                pluralCount!,
                candidate.locale,
              );
              final value =
                  candidate.messages['$baseKey.${category.name}'] ??
                  candidate.messages['$baseKey.other'];
              if (value != null) return value;
            }
            return null;
          }

          final primary = pluralCount != null ? lookupPlural(key) : lookup(key);
          var resolved = primary ?? key;
          if (pluralCount != null) {
            resolved = resolved.replaceAll('{count}', '$pluralCount');
          }
          for (final entry in params.entries) {
            resolved = resolved.replaceAll('{${entry.key}}', '${entry.value}');
          }
          return resolved;
        }),
      );
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }
}

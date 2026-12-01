import 'dart:io';

import 'package:glob/glob.dart';
import 'package:meta/meta.dart';

/// A single construct the codemod cannot prove type-safe.
///
/// Every manual item names the file, the 1-based span start line, the reason
/// the construct cannot be migrated mechanically, and the exact v8 target API
/// the developer must move it to (issue #2168 acceptance criterion 3).
@immutable
class V8ManualItem {
  /// Project-relative path of the file holding the construct.
  final String filePath;

  /// 1-based line where the unprovable construct begins.
  final int spanStart;

  /// Why the codemod refused to migrate it automatically.
  final String reason;

  /// The exact v8 API the developer must migrate the construct to.
  final String targetApi;

  const V8ManualItem({
    required this.filePath,
    required this.spanStart,
    required this.reason,
    required this.targetApi,
  });

  @override
  String toString() => '$filePath:$spanStart — $reason (target: $targetApi)';
}

/// Aggregate result of a v7→v8 codemod run.
@immutable
class V8CodemodReport {
  /// Project-relative paths whose content changed (or would change in dry-run).
  final List<String> filesChanged;

  /// Constructs left for manual migration.
  final List<V8ManualItem> manualItems;

  const V8CodemodReport({
    required this.filesChanged,
    required this.manualItems,
  });

  bool get isClean => manualItems.isEmpty;
}

/// The v7→v8 migration codemod (issue #2168, ZFA-021).
///
/// This is a span-based codemod: it locates a construct by its declaration
/// span, then rewrites only that span, preserving comments and unrelated
/// serializers elsewhere in the file. Legacy Zorphy annotation/preset
/// conversion is delegated to the completed Zorphy v3 migration path — this
/// codemod never rewrites Zorphy archetypes, it only flags constructs that
/// need a manual v8 migration: a presenter shape needing the lean
/// [ZfaController] migration, a legacy v7 hook needing typed onion middleware,
/// a standalone mock registry needing [ZfaStore] wiring, and DI reaction
/// wiring needing the v8 reaction bus.
///
/// The codemod is:
/// - **idempotent** — a second run over an already-migrated tree changes
///   nothing;
/// - **dry-run safe** — `dryRun: true` reports the changes without writing;
/// - **conservative** — any construct it cannot prove type-safe is emitted as
///   a [V8ManualItem] rather than rewritten into uncompilable code.
class V8Codemod {
  /// Creates a codemod. [fileGlobs] restricts the scanned files; the default
  /// scans every Dart source under `lib/`.
  const V8Codemod({this.fileGlobs = const ['lib/**/*.dart']});

  /// Glob patterns (relative to the project dir) the codemod scans.
  final List<String> fileGlobs;

  /// Runs the codemod over [projectDir].
  ///
  /// Returns a [V8CodemodReport] listing the changed files and any manual
  /// items. When [dryRun] is `true` no file is written.
  Future<V8CodemodReport> run({
    required String projectDir,
    bool dryRun = false,
  }) async {
    final files = _collectFiles(projectDir);
    final changed = <String>[];
    final manual = <V8ManualItem>[];

    for (final file in files) {
      final rel = _relative(file.path, projectDir);
      final original = file.readAsStringSync();
      final outcome = _transform(rel, original);
      manual.addAll(outcome.manualItems);
      if (outcome.content == original) continue;
      changed.add(rel);
      if (!dryRun) {
        file.writeAsStringSync(outcome.content);
      }
    }

    return V8CodemodReport(filesChanged: changed, manualItems: manual);
  }

  List<File> _collectFiles(String projectDir) {
    final files = <File>[];
    for (final pattern in fileGlobs) {
      final glob = Glob(pattern);
      for (final entity in Directory(
        projectDir,
      ).listSync(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final rel = _relative(entity.path, projectDir);
        if (glob.matches(rel)) files.add(entity);
      }
    }
    return files;
  }

  _TransformOutcome _transform(String rel, String source) {
    var content = source;
    final manual = <V8ManualItem>[];

    // 1. UseCase family: BackgroundUseCase / StreamUseCase → v8 base classes,
    //    context-last execute signature.
    content = _migrateUseCaseFamily(content);

    // 2. Standalone mock map → ZfaStore.backend<T>() + MockScenarioPolicy.
    //    The codemod cannot prove the per-entry backend wiring type-safe, so it
    //    flags the registry for manual migration rather than emitting a raw map
    //    that only mentions ZfaStore in a comment (issue #2168 review).
    _flagMockMap(rel, content, manual);

    // 3. Presenter / controller shapes, v7 hooks and DI reaction wiring that
    //    need a manual v8 migration are flagged, never rewritten.
    _flagManualShapes(rel, content, manual);

    return _TransformOutcome(content: content, manualItems: manual);
  }

  String _migrateUseCaseFamily(String source) {
    final classPattern = RegExp(
      r'class\s+(\w+)\s+extends\s+'
      r'(BackgroundUseCase|StreamUseCase)\s*<([^>]*)>',
    );

    var content = source;
    final matches = classPattern.allMatches(source).toList();
    // Rewrite from the end so earlier spans stay valid.
    for (final match in matches.reversed) {
      final className = match.group(1)!;
      final legacyBase = match.group(2)!;
      final typeArgs = match.group(3)!;
      final newBase = legacyBase == 'StreamUseCase'
          ? 'WatchUseCase<$typeArgs>'
          : 'UseCase<$typeArgs>';

      // Replace the class header span only.
      content = content.replaceRange(
        match.start,
        match.end,
        'class $className extends $newBase',
      );

      // Rewrite the execute signature within this class body to context-last.
      content = _rewriteExecuteSignature(
        content,
        className,
        legacyBase == 'StreamUseCase',
      );
    }
    return content;
  }

  String _rewriteExecuteSignature(
    String content,
    String className,
    bool isWatch,
  ) {
    // Find the class body span.
    final classStart = content.indexOf('class $className ');
    if (classStart < 0) return content;
    final braceStart = content.indexOf('{', classStart);
    if (braceStart < 0) return content;
    final body = _extractBalanced(content, braceStart);
    if (body == null) return content;
    final bodyStart = braceStart;
    final bodyEnd = braceStart + body.length;

    var newBody = body;

    if (isWatch) {
      // StreamUseCase.execute → WatchUseCase.read + execute, both
      // `(I intent, ZfaContext ctx)`. The trailing comma after the cancel
      // token is optional so a multi-line v7 signature (where the last
      // parameter carries a trailing comma) is still matched and rewritten
      // (issue #2168 review); an unmatched signature would otherwise leave a
      // v7 `execute(..., CancelToken?)` under the new v8 base class.
      final execPattern = RegExp(
        r'@override\s+'
        r'(Future<[^>]*>|Stream<[^>]*>)\s+execute\s*\(\s*'
        r'(\w+)\s+(\w+)\s*,\s*'
        r'CancelToken\?\s+\w+\s*,?\s*\)',
      );
      newBody = newBody.replaceAllMapped(execPattern, (m) {
        final returnType = m.group(1)!;
        final intentType = m.group(2)!;
        final intentName = m.group(3)!;
        return '@override\n  $returnType read($intentType $intentName, '
            'ZfaContext ctx) => execute($intentName, ctx);\n\n'
            '  @override\n  Future<Result<Object?, AppFailure>> '
            'execute($intentType $intentName, ZfaContext ctx) async => '
            'Success(await _execute($intentName, ctx));\n\n'
            '  $returnType _execute($intentType $intentName, ZfaContext ctx)';
      });
    } else {
      // UseCase.execute → context-last `(Params params, ZfaContext ctx)`.
      // As with the watch branch, the cancel-token comma is optional so a
      // multi-line signature with a trailing comma is still rewritten. The
      // replacement ends at the parameter list's `)`, so the original
      // `async { ... }` body that follows is preserved verbatim.
      final execPattern = RegExp(
        r'@override\s+'
        r'(Future<[^>]*>)\s+execute\s*\(\s*'
        r'([\w<>,? ]+?)\s+(\w+)\s*,\s*'
        r'CancelToken\?\s+\w+\s*,?\s*\)',
      );
      newBody = newBody.replaceAllMapped(execPattern, (m) {
        final returnType = m.group(1)!;
        final paramType = m.group(2)!;
        final paramName = m.group(3)!;
        return '@override\n  $returnType execute($paramType $paramName, '
            'ZfaContext ctx)';
      });
    }

    return content.replaceRange(bodyStart, bodyEnd, newBody);
  }

  /// Flags a standalone v7 `mockMap` registry for manual migration.
  ///
  /// v8 dissolves standalone mock maps into `ZfaStore.backend<T>()` +
  /// `MockScenarioPolicy`. The codemod cannot prove the per-entry backend
  /// wiring type-safe (the concrete `ZfaStore.backend<T>()` registration is
  /// not mechanically derivable from the map literal), so it emits a manual
  /// item and leaves the source untouched rather than rewriting the head into
  /// a raw map that only mentions `ZfaStore` in a comment (issue #2168 review).
  void _flagMockMap(String rel, String source, List<V8ManualItem> manual) {
    final pattern = RegExp(
      r'final\s+Map<Type,\s*Object Function\(\)>\s+mockMap\s*=\s*\{',
    );
    final match = pattern.firstMatch(source);
    if (match == null) return;
    final line = '\n'.allMatches(source.substring(0, match.start)).length + 1;
    manual.add(
      V8ManualItem(
        filePath: rel,
        spanStart: line,
        reason:
            'Standalone mockMap registry cannot be proven type-safe by the '
            'codemod',
        targetApi: 'ZfaStore.backend<T>() + MockScenarioPolicy',
      ),
    );
  }

  /// Flags constructs that need a manual v8 migration: presenter/controller
  /// shapes, legacy v7 hooks, and DI reaction wiring. None of these is
  /// rewritten — each becomes a [V8ManualItem] naming the v8 target API.
  void _flagManualShapes(String rel, String source, List<V8ManualItem> manual) {
    // Presenter / controller shapes → lean ZfaController migration.
    final presenterPattern = RegExp(r'class\s+(\w*Presenter)\b');
    for (final match in presenterPattern.allMatches(source)) {
      final line = '\n'.allMatches(source.substring(0, match.start)).length + 1;
      manual.add(
        V8ManualItem(
          filePath: rel,
          spanStart: line,
          reason:
              'Presenter/controller shape ${match.group(1)} cannot be proven '
              'type-safe by the codemod',
          targetApi: 'ZfaController + typed dispatch(ZorphyIntent, ZfaContext)',
        ),
      );
    }

    // Legacy v7 hooks (UseCaseHook / EngagementHook) → typed onion middleware.
    final hookPattern = RegExp(
      r'class\s+(\w+)\s+extends\s+(UseCaseHook|EngagementHook)\b',
    );
    for (final match in hookPattern.allMatches(source)) {
      final line = '\n'.allMatches(source.substring(0, match.start)).length + 1;
      manual.add(
        V8ManualItem(
          filePath: rel,
          spanStart: line,
          reason:
              'v7 hook ${match.group(1)} (${match.group(2)}) cannot be proven '
              'type-safe by the codemod',
          targetApi: 'ZfaMiddleware / MiddlewarePipeline',
        ),
      );
    }

    // DI reaction wiring → ZfaReaction / ZfaReactionBus. Detected by a
    // reaction registration call (`<bus>.on(<X>Reaction, ...)`) or a
    // `*ReactionWiring` class, since the wiring shape is not mechanically
    // convertible.
    final reactionPattern = RegExp(r'\.\s*on\s*\(\s*(\w*Reaction)\b');
    final reactionWiringClass = RegExp(r'class\s+\w*ReactionWiring\b');
    final reactionMatch = reactionPattern.firstMatch(source);
    final wiringClassMatch = reactionWiringClass.firstMatch(source);
    final anchor = _earliest(reactionMatch, wiringClassMatch);
    if (anchor != null) {
      final line =
          '\n'.allMatches(source.substring(0, anchor.start)).length + 1;
      manual.add(
        V8ManualItem(
          filePath: rel,
          spanStart: line,
          reason:
              'DI reaction wiring cannot be proven type-safe by the codemod',
          targetApi: 'ZfaReaction / ZfaReactionBus',
        ),
      );
    }
  }

  /// Returns whichever of [a] / [b] starts first in the source, or null when
  /// both are null.
  Match? _earliest(Match? a, Match? b) {
    if (a == null) return b;
    if (b == null) return a;
    return a.start <= b.start ? a : b;
  }

  /// Returns the balanced `{...}` substring starting at [openIndex], or null.
  ///
  /// The scan is string- and comment-aware: braces inside string literals
  /// (`'...'`, `"..."`, triple-quoted, raw `r'...'`) and inside `//` line or
  /// `/* ... */` block comments are not counted, so a body containing `'}'`
  /// or `// {` does not mis-balance the span (issue #2168 review).
  String? _extractBalanced(String source, int openIndex) {
    if (openIndex >= source.length || source[openIndex] != '{') return null;
    var depth = 0;
    var i = openIndex;
    while (i < source.length) {
      final ch = source[i];

      // Line comment — skip to end of line.
      if (ch == '/' && i + 1 < source.length && source[i + 1] == '/') {
        i += 2;
        while (i < source.length && source[i] != '\n') {
          i++;
        }
        continue;
      }

      // Block comment — skip to the closing `*/`.
      if (ch == '/' && i + 1 < source.length && source[i + 1] == '*') {
        i += 2;
        while (i + 1 < source.length &&
            !(source[i] == '*' && source[i + 1] == '/')) {
          i++;
        }
        i += 2;
        continue;
      }

      // String literal — raw (`r'...'`) or quoted, single or triple.
      final raw = ch == 'r' && _startsString(source, i + 1);
      final quoteStart = raw ? i + 1 : i;
      if (ch == '\'' || ch == '"' || raw) {
        i = _skipString(source, quoteStart, raw);
        continue;
      }

      if (ch == '{') {
        depth++;
      } else if (ch == '}') {
        depth--;
        if (depth == 0) return source.substring(openIndex, i + 1);
      }
      i++;
    }
    return null;
  }

  /// Whether a string literal (quote or triple quote) begins at [index].
  bool _startsString(String source, int index) {
    if (index >= source.length) return false;
    final ch = source[index];
    return ch == '\'' || ch == '"';
  }

  /// Returns the index just past the string literal that opens at [quoteIndex].
  ///
  /// [quoteIndex] points at the opening quote. Handles triple-quoted strings
  /// and, when [raw] is true, treats backslash as a literal character (no
  /// escape processing).
  int _skipString(String source, int quoteIndex, bool raw) {
    final quote = source[quoteIndex];
    final triple =
        quoteIndex + 2 < source.length &&
        source[quoteIndex + 1] == quote &&
        source[quoteIndex + 2] == quote;
    final delimiter = triple ? '$quote$quote$quote' : quote;
    var i = quoteIndex + delimiter.length;
    while (i < source.length) {
      if (!raw && source[i] == '\\') {
        i += 2;
        continue;
      }
      if (source.startsWith(delimiter, i)) {
        return i + delimiter.length;
      }
      i++;
    }
    return source.length;
  }

  /// Path-segment-aware relative path from [base] to [path].
  ///
  /// Strips [base] only when it is a whole-segment prefix of [path] (so
  /// `/a/bc` is not treated as living under `/a/b`), then drops any leading
  /// separators (issue #2168 review).
  String _relative(String path, String base) {
    final abs = path.replaceAll('\\', '/');
    var b = base.replaceAll('\\', '/');
    while (b.length > 1 && b.endsWith('/')) {
      b = b.substring(0, b.length - 1);
    }
    if (abs == b) return '';
    final prefix = b.endsWith('/') ? b : '$b/';
    if (abs.startsWith(prefix)) {
      return abs.substring(prefix.length);
    }
    return path;
  }
}

@immutable
class _TransformOutcome {
  final String content;
  final List<V8ManualItem> manualItems;

  const _TransformOutcome({required this.content, required this.manualItems});
}

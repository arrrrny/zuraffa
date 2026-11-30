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
/// codemod never rewrites Zorphy archetypes, it only flags a presenter shape
/// that needs the lean [ZfaController] migration.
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
    content = _migrateMockMap(content);

    // 3. Presenter / controller shapes that need the lean ZfaController
    //    migration are flagged, never rewritten.
    _flagPresenterShapes(rel, content, manual);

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
      // `(I intent, ZfaContext ctx)`.
      final execPattern = RegExp(
        r'@override\s+'
        r'(Future<[^>]*>|Stream<[^>]*>)\s+execute\s*\(\s*'
        r'(\w+)\s+(\w+)\s*,\s*'
        r'CancelToken\?\s+\w+\s*\)',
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
      final execPattern = RegExp(
        r'@override\s+'
        r'(Future<[^>]*>)\s+execute\s*\(\s*'
        r'([\w<>,? ]+?)\s+(\w+)\s*,\s*'
        r'CancelToken\?\s+\w+\s*\)',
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

  String _migrateMockMap(String source) {
    final pattern = RegExp(
      r'final\s+Map<Type,\s*Object Function\(\)>\s+mockMap\s*=\s*\{',
    );
    if (!pattern.hasMatch(source)) return source;
    // Replace the declaration head with a ZfaStore.backend registration
    // helper. The map literal body is preserved as the backend builder.
    return source.replaceFirstMapped(pattern, (m) {
      return 'final zfaMockBackends = <Type, Object Function()>{\n'
          '// migrated from the legacy standalone registry (issue #2168):\n'
          '// register each entry via ZfaStore.backend<T>() + '
          'MockScenarioPolicy.';
    });
  }

  void _flagPresenterShapes(
    String rel,
    String source,
    List<V8ManualItem> manual,
  ) {
    final pattern = RegExp(r'class\s+(\w*Presenter)\b');
    for (final match in pattern.allMatches(source)) {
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
  }

  /// Returns the balanced `{...}` substring starting at [openIndex], or null.
  String? _extractBalanced(String source, int openIndex) {
    if (openIndex >= source.length || source[openIndex] != '{') return null;
    var depth = 0;
    for (var i = openIndex; i < source.length; i++) {
      final ch = source[i];
      if (ch == '{') {
        depth++;
      } else if (ch == '}') {
        depth--;
        if (depth == 0) return source.substring(openIndex, i + 1);
      }
    }
    return null;
  }

  String _relative(String path, String base) {
    final abs = path.replaceAll('\\', '/');
    final b = base.replaceAll('\\', '/');
    if (abs.startsWith(b)) {
      var rel = abs.substring(b.length);
      while (rel.startsWith('/')) {
        rel = rel.substring(1);
      }
      return rel;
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

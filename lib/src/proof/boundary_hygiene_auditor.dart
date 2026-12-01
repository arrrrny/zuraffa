library;

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';
import 'package:path/path.dart' as p;

/// Issue #2166 (ZFA-018) — AST-based boundary & trust hygiene auditor.
///
/// One static pass over a project tree that reports:
///
///   * **boundary placement** — a `.fromWire` decode constructor declared
///     under `lib/src/domain/` or `lib/src/presentation/` (the wire
///     codec belongs at the data/remote edge, never inside the domain or
///     the presentation layer);
///   * **trusted ingress** — a `.fromTrusted` decode invoked on a raw
///     remote/MCP map (an untyped map literal argument, an identifier
///     named like wire data — `raw`/`json`/`data`/`map`/`payload`/`body` —
///     or any call inside a `lib/src/data/remote/` / MCP tool file): raw
///     wire data must cross the `.fromWire` boundary first;
///   * **behavioral boolean flags** — a `bool` field whose name
///     reads as a domain behavior (`is*`/`has*`/`can*`/`should*`/`needs*`)
///     that lacks the `@ZorphyDomainBool()` marker.
///
/// The auditor is READ-ONLY: it never writes, never spawns, and degrades
/// to a `parseError` finding (never a crash) on a file the analyzer
/// cannot parse. Generated files (`.zorphy.dart`, `.g.dart`,
/// `.freezed.dart`, build_runner `_br_/` parts) are never audited.

/// Which hygiene gate produced a finding.
enum BoundaryHygieneCheck {
  /// `.fromWire` declared under `domain/` or `presentation/`.
  boundaryPlacement('boundary_placement'),

  /// `.fromTrusted` invoked on a raw remote/MCP map.
  trustedIngress('trusted_ingress'),

  /// Behavioral `bool` without `@ZorphyDomainBool()`.
  boolFlag('bool_flag'),

  /// The file could not be parsed — reported, never fatal.
  parseError('parse_error');

  const BoundaryHygieneCheck(this.category);

  /// The stable machine category string every finding carries.
  final String category;
}

/// One hygiene finding.
class BoundaryHygieneFinding {
  final BoundaryHygieneCheck check;

  /// Project-relative POSIX path of the offending file.
  final String file;

  /// 1-based line of the offending declaration/invocation.
  final int line;

  /// What the tree actually holds (one human line).
  final String detail;

  /// The `--> fix:` action — one pasteable command or instruction.
  final String fix;

  const BoundaryHygieneFinding({
    required this.check,
    required this.file,
    required this.line,
    required this.detail,
    required this.fix,
  });

  Map<String, dynamic> toJson() => {
    'check': check.category,
    'file': file,
    'line': line,
    'detail': detail,
    'fix': fix,
  };
}

/// The machine-verifiable verdict of one [BoundaryHygieneAuditor] pass.
class BoundaryHygieneReport {
  static const schema = 'boundary-hygiene.v1';

  final List<BoundaryHygieneFinding> findings;

  /// Files that could not be read at all (permissions, vanished mid-walk).
  final List<String> unreadable;

  const BoundaryHygieneReport({
    required this.findings,
    this.unreadable = const [],
  });

  bool get ok => findings.isEmpty;

  int countOf(BoundaryHygieneCheck check) =>
      findings.where((f) => f.check == check).length;

  Map<String, dynamic> toJson() => {
    'schema': schema,
    'ok': ok,
    'findings': findings.map((f) => f.toJson()).toList(),
    if (unreadable.isNotEmpty) 'unreadable': unreadable,
  };
}

/// Walks [projectRoot] and audits every hand-written Dart source under
/// `lib/`. (The conventional `domain`/`presentation` roots are audited only
/// beneath `lib/`; a top-level `domain/` at the repository root is NOT walked.)
class BoundaryHygieneAuditor {
  final String projectRoot;

  const BoundaryHygieneAuditor({required this.projectRoot});

  /// Directories (project-relative POSIX) where `.fromWire` is banned.
  static const forbiddenFromWireRoots = [
    'lib/src/domain',
    'lib/src/presentation',
  ];

  /// Directory (project-relative POSIX) whose files decode raw remote
  /// maps — `.fromTrusted` is banned there.
  static const remoteRoot = 'lib/src/data/remote';

  /// File-name fragment marking an MCP tool surface.
  static const mcpFileFragment = 'mcp';

  /// Name prefixes that read as domain behaviors for the bool gate.
  static const behavioralBoolPrefixes = ['is', 'has', 'can', 'should', 'needs'];

  /// Generated-file suffixes never audited.
  static const generatedSuffixes = ['.zorphy.dart', '.g.dart', '.freezed.dart'];

  BoundaryHygieneReport audit() {
    final findings = <BoundaryHygieneFinding>[];
    final unreadable = <String>[];

    final libDir = Directory(p.join(projectRoot, 'lib'));
    if (!libDir.existsSync()) {
      return const BoundaryHygieneReport(findings: []);
    }

    final files = <File>[];
    try {
      files.addAll(
        libDir
            .listSync(recursive: true, followLinks: false)
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart')),
      );
    } on FileSystemException catch (e) {
      unreadable.add('lib/: ${e.message}');
    }

    for (final file in files..sort((a, b) => a.path.compareTo(b.path))) {
      final relative = _relativePosix(file.path);
      if (_isGenerated(relative)) continue;

      String source;
      try {
        source = file.readAsStringSync();
      } on FileSystemException catch (e) {
        unreadable.add('$relative: ${e.message}');
        continue;
      }

      final parsed = parseString(
        content: source,
        path: relative,
        throwIfDiagnostics: false,
      );
      final unit = parsed.unit;
      if (parsed.errors.isNotEmpty) {
        findings.add(
          BoundaryHygieneFinding(
            check: BoundaryHygieneCheck.parseError,
            file: relative,
            line: 1,
            detail:
                'file does not parse (${parsed.errors.length} analyzer '
                'error(s)) — hygiene gates skipped for it',
            fix:
                'fix the syntax error in $relative and re-run '
                'zfa proof chain',
          ),
        );
        continue;
      }

      final visitor = _HygieneVisitor(
        file: relative,
        inForbiddenFromWireRoot: _underAny(relative, forbiddenFromWireRoots),
        inRemoteRoot: _under(relative, remoteRoot),
        isMcpFile: p.basename(relative).toLowerCase().contains(mcpFileFragment),
      )..bindLineInfo(unit.lineInfo);
      unit.visitChildren(visitor);
      findings.addAll(visitor.findings);
    }

    findings.sort((a, b) {
      final byFile = a.file.compareTo(b.file);
      return byFile != 0 ? byFile : a.line.compareTo(b.line);
    });
    return BoundaryHygieneReport(findings: findings, unreadable: unreadable);
  }

  String _relativePosix(String path) =>
      p.relative(path, from: projectRoot).replaceAll(r'\', '/');

  static bool _isGenerated(String relative) {
    if (generatedSuffixes.any(relative.endsWith)) return true;
    return p.split(relative).contains('_br_');
  }

  static bool _under(String relative, String root) =>
      relative == root || relative.startsWith('$root/');

  static bool _underAny(String relative, List<String> roots) =>
      roots.any((root) => _under(relative, root));
}

class _HygieneVisitor extends RecursiveAstVisitor<Object?> {
  _HygieneVisitor({
    required this.file,
    required this.inForbiddenFromWireRoot,
    required this.inRemoteRoot,
    required this.isMcpFile,
  });

  final String file;
  final bool inForbiddenFromWireRoot;
  final bool inRemoteRoot;
  final bool isMcpFile;

  final List<BoundaryHygieneFinding> findings = [];

  static final _behavioralName = RegExp(
    r'^(is|has|can|should|needs)[A-Z0-9_].*$',
  );

  /// Lazily-resolved line index (analyzer 14 exposes lines through
  /// `CompilationUnit.lineInfo`, not `AstNode.root`).
  LineInfo? _lineInfo;

  void bindLineInfo(LineInfo lineInfo) => _lineInfo = lineInfo;

  @override
  Object? visitConstructorDeclaration(ConstructorDeclaration node) {
    final name = node.name?.lexeme;
    if (inForbiddenFromWireRoot && name == 'fromWire') {
      findings.add(
        BoundaryHygieneFinding(
          check: BoundaryHygieneCheck.boundaryPlacement,
          file: file,
          line: _lineOf(node),
          detail:
              '.fromWire declared under a domain/presentation root — the '
              'wire codec belongs at the data/remote edge',
          fix:
              'move the .fromWire codec to lib/src/data/remote/ (decode '
              'raw wire there, pass a typed value inward)',
        ),
      );
    }
    super.visitConstructorDeclaration(node);
    return null;
  }

  @override
  Object? visitFieldDeclaration(FieldDeclaration node) {
    _auditBoolFields(node.fields, node);
    super.visitFieldDeclaration(node);
    return null;
  }

  void _auditBoolFields(
    VariableDeclarationList fields,
    FieldDeclaration owner,
  ) {
    // The `lib/src/core/config/` carve-out is DELIBERATE and path-scoped:
    // config toggles (`isEnabled`, `isFeatureXOn`) are not domain behaviors,
    // so they are exempt wherever this auditor walks — zuraffa's own `lib/`
    // tree (where the path is load-bearing) and a generated project alike.
    // The same `isEnabled` field OUTSIDE this path IS flagged; the asymmetry
    // is the path, not the name (pinned in both directions by the tests).
    if (file.startsWith('lib/src/core/config/')) return;
    final isBool = fields.type?.toSource() == 'bool';
    if (!isBool) return;
    final hasDomainBool = _hasDomainBoolAnnotation(owner);
    for (final variable in fields.variables) {
      final name = variable.name.lexeme;
      if (!_behavioralName.hasMatch(name)) continue;
      if (hasDomainBool) continue;
      findings.add(
        BoundaryHygieneFinding(
          check: BoundaryHygieneCheck.boolFlag,
          file: file,
          line: _lineOf(variable),
          detail:
              'behavioral bool "$name" lacks the @ZorphyDomainBool() '
              'marker',
          fix:
              'annotate $name with @ZorphyDomainBool() (import '
              'package:zorphy_annotation/zorphy_annotation.dart) or '
              'rename it to a non-behavioral name',
        ),
      );
    }
  }

  bool _hasDomainBoolAnnotation(FieldDeclaration owner) {
    return owner.metadata.any(
      (a) => a.name.toString().contains('ZorphyDomainBool'),
    );
  }

  @override
  Object? visitMethodInvocation(MethodInvocation node) {
    final methodName = node.methodName.name;
    if (methodName == 'fromTrusted' && _isRawRemoteIngress(node)) {
      findings.add(
        BoundaryHygieneFinding(
          check: BoundaryHygieneCheck.trustedIngress,
          file: file,
          line: _lineOf(node),
          detail:
              '.fromTrusted invoked on a raw remote/MCP map — decode with '
              '.fromWire at the boundary first',
          fix:
              'decode the raw map with .fromWire (the trust boundary) '
              'before constructing the typed value',
        ),
      );
    }
    super.visitMethodInvocation(node);
    return null;
  }

  /// A `.fromTrusted` call is a raw-ingress violation when it lives in a
  /// remote/MCP file, or when its argument is an untyped map literal or an
  /// identifier whose name reads as raw wire data ([wireDataNames]).
  ///
  /// The AST is UNRESOLVED (`parseString`), so `staticType` is always `null`
  /// and cannot decide this — the rule is purely syntactic: a map literal, or
  /// an identifier named like wire data. A value already decoded by `.fromWire`
  /// (e.g. `Product.fromTrusted(decoded)`) is NOT flagged, which is the
  /// pattern this gate exists to encourage.
  bool _isRawRemoteIngress(MethodInvocation node) {
    if (inRemoteRoot || isMcpFile) return true;
    final args = node.argumentList.arguments;
    if (args.isEmpty) return false;
    final first = args.first;
    if (first is SetOrMapLiteral) return true;
    if (first is SimpleIdentifier && _readsAsWireData(first.name)) return true;
    return false;
  }

  /// Identifier names that read as raw wire data — the syntactic stand-in for
  /// the unresolvable `Map<...>` static type on the unresolved AST.
  static const wireDataNames = {
    'raw',
    'json',
    'data',
    'map',
    'payload',
    'body',
  };

  static bool _readsAsWireData(String name) =>
      wireDataNames.contains(name.toLowerCase());

  int _lineOf(AstNode node) {
    final info = _lineInfo;
    if (info == null || node.offset < 0) return 1;
    return info.getLocation(node.offset).lineNumber;
  }
}

// Issue #2169 (ZFA-019) — deterministic contract-seam discovery.
//
// The lean `zfa verify` pass is a pure function of the source tree: it walks
// `lib/` and records the v8 contract seams a release must account for —
// `@ZorphyIntent` archetypes, `.fromWire` decode constructors,
// `zuraffa_ui`/`skin` `contractId` declarations, and `ZfaSignal` leak seams.
// Discovery is text-driven (the generator's own vocabulary in
// `utils/zorphy_annotations.dart` is text-driven for the same reason), so it
// never resolves a package and never depends on host load.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../utils/zorphy_annotations.dart';

/// One discovered seam: which [kind] of contract surface, in which [file]
/// (project-relative POSIX path), at which 1-based [line], with a one-line
/// [detail] (the matched declaration or identifier).
class ContractSeam {
  final String kind;
  final String file;
  final int line;
  final String detail;

  const ContractSeam({
    required this.kind,
    required this.file,
    required this.line,
    required this.detail,
  });

  Map<String, dynamic> toJson() => {
    'file': file,
    'line': line,
    'detail': detail,
  };
}

/// The full inventory of seams one discovery pass found.
class ContractInventory {
  final List<ContractSeam> intents;
  final List<ContractSeam> fromWire;
  final List<ContractSeam> contractIds;
  final List<ContractSeam> signals;

  const ContractInventory({
    this.intents = const [],
    this.fromWire = const [],
    this.contractIds = const [],
    this.signals = const [],
  });

  Map<String, dynamic> toJson() => {
    'intents': [for (final s in intents) s.toJson()],
    'fromWire': [for (final s in fromWire) s.toJson()],
    'contractIds': [
      for (final s in contractIds)
        {'file': s.file, 'line': s.line, 'contractId': s.detail},
    ],
    'signals': [for (final s in signals) s.toJson()],
  };
}

/// Walks a project's `lib/` tree and collects the v8 contract seams.
///
/// Generated files (`.zorphy.dart`, `.g.dart`, `.freezed.dart`, build_runner
/// `_br_/` parts) are skipped — they are outputs, never contract sources.
class ContractDiscoverer {
  final String root;

  ContractDiscoverer({required this.root});

  static final RegExp _intent = RegExp(r'@ZorphyIntent\b');
  static final RegExp _fromWire = RegExp(r'\.fromWire\s*\(');
  static final RegExp _contractId = RegExp(
    r"""contractId\s*=\s*['"]([^'"]+)['"]""",
  );
  static final RegExp _signal = RegExp(r'\bZfaSignal\s*<');

  bool _generated(String path) {
    final posix = path.replaceAll(r'\', '/');
    return posix.endsWith('.zorphy.dart') ||
        posix.endsWith('.g.dart') ||
        posix.endsWith('.freezed.dart') ||
        posix.split('/').contains('_br_');
  }

  ContractInventory discover() {
    final intents = <ContractSeam>[];
    final fromWire = <ContractSeam>[];
    final contractIds = <ContractSeam>[];
    final signals = <ContractSeam>[];

    final libDir = Directory(p.join(root, 'lib'));
    if (!libDir.existsSync()) {
      return ContractInventory();
    }

    final files = <String>[];
    for (final entity in libDir.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      if (_generated(entity.path)) continue;
      files.add(entity.path);
    }
    files.sort();

    for (final path in files) {
      final rel = p.relative(path, from: root).replaceAll(r'\', '/');
      final source = stripComments(File(path).readAsStringSync());
      final lines = source.split('\n');
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        final at = ContractSeam(
          kind: '',
          file: rel,
          line: i + 1,
          detail: line.trim(),
        );
        if (_intent.hasMatch(line)) {
          intents.add(
            ContractSeam(
              kind: 'intent',
              file: at.file,
              line: at.line,
              detail: at.detail,
            ),
          );
        }
        if (_fromWire.hasMatch(line)) {
          fromWire.add(
            ContractSeam(
              kind: 'fromWire',
              file: at.file,
              line: at.line,
              detail: at.detail,
            ),
          );
        }
        final cid = _contractId.firstMatch(line);
        if (cid != null) {
          contractIds.add(
            ContractSeam(
              kind: 'contractId',
              file: rel,
              line: i + 1,
              detail: cid.group(1)!,
            ),
          );
        }
        if (_signal.hasMatch(line)) {
          signals.add(
            ContractSeam(
              kind: 'signal',
              file: at.file,
              line: at.line,
              detail: at.detail,
            ),
          );
        }
      }
    }

    return ContractInventory(
      intents: intents,
      fromWire: fromWire,
      contractIds: contractIds,
      signals: signals,
    );
  }
}

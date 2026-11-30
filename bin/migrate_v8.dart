#!/usr/bin/env dart
// Issue #2169 (ZFA-019) — the v7 → v8 migration codemod.
//
// A read-only-by-default scanner that reports the breaking-change surfaces a
// v7 project must migrate to build against zuraffa 8.0.0-dev.1. The removed
// surfaces and their v8 replacements are the ones AGENTS.md documents
// ("Removed in v8 (intentional breaks) and their replacements"):
//
//   * legacy untyped hooks        → typed onion `ZfaMiddleware` pipeline
//     (`Hook`, `HookPhase`, `HookContext`, `HookRegistry`, `registerHook`,
//     `registerFailureHook`, `FailureHookManager`, …);
//   * standalone mock maps         → `ZfaStore.backend<T>()` + `MockScenarioPolicy`;
//   * `ZfaDocument.id` (String)    → typed `ZfaDocument.key`.
//
// Default output is a per-file report with a `--> fix:` line. `--apply`
// performs only the mechanically safe textual rewrites (the `ZfaDocument.id`
// → `ZfaDocument.key` member rename); the hook and mock migrations change
// structure and are reported, never auto-applied. `--json` emits a machine
// summary. Exit 0 when nothing needs migration, 1 when findings remain.
library;

import 'dart:convert';
import 'dart:io';

/// A removed v7 surface and how to detect / replace it.
class _Migration {
  final String id;
  final List<RegExp> detect;
  final String fix;
  final bool autoApplies;

  const _Migration({
    required this.id,
    required this.detect,
    required this.fix,
    this.autoApplies = false,
  });
}

final _migrations = <_Migration>[
  _Migration(
    id: 'legacy-hooks',
    detect: [
      RegExp(r'\bHookRegistry\b'),
      RegExp(r'\bregisterHook\s*\('),
      RegExp(r'\bregisterFailureHook\s*\('),
      RegExp(r'\bFailureHookManager\b'),
      RegExp(r'\bHookPhase\b'),
    ],
    fix: 'replace with the typed onion ZfaMiddleware / MiddlewarePipeline / '
        'ZfaContext / NextUseCase contract from the public barrel',
  ),
  _Migration(
    id: 'standalone-mock-maps',
    detect: [
      RegExp(r'\bMockMap\b'),
      RegExp(r'\bregisterMockMap\s*\('),
    ],
    fix: 'replace with ZfaStore.backend<T>() + MockScenarioPolicy',
  ),
  _Migration(
    id: 'document-id-to-key',
    detect: [RegExp(r'\bZfaDocument\b[^;\n]*\.id\b')],
    fix: 'use the typed ZfaDocument.key (the String id was dropped in v8)',
    autoApplies: true,
  ),
];

/// A single finding: which [migration], in which [file], at which 1-based
/// [line], with the offending [text].
class _Finding {
  final _Migration migration;
  final String file;
  final int line;
  final String text;

  const _Finding(this.migration, this.file, this.line, this.text);
}

List<File> _dartFilesUnder(String dir) {
  final d = Directory(dir);
  if (!d.existsSync()) return const [];
  return d
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .where((f) => !f.path.contains('/.dart_tool/'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
}

List<_Finding> _scan(List<File> files) {
  final findings = <_Finding>[];
  for (final f in files) {
    final lines = f.readAsStringSync().split('\n');
    for (var i = 0; i < lines.length; i++) {
      for (final m in _migrations) {
        for (final re in m.detect) {
          if (re.hasMatch(lines[i])) {
            findings.add(_Finding(m, f.path, i + 1, lines[i].trim()));
            break;
          }
        }
      }
    }
  }
  return findings;
}

/// Applies the auto-applicable textual rewrites for [file]; returns true when
/// the file changed.
bool _applySafeRewrites(File file) {
  final src = file.readAsStringSync();
  // ZfaDocument.id → ZfaDocument.key (member rename only; the typed key is
  // the v8 replacement). Scoped to the `ZfaDocument … .id` shape so an
  // unrelated `.id` is never touched.
  final out = src.replaceAllMapped(
    RegExp(r'(ZfaDocument\b[^;\n]*?)\.id\b'),
    (m) => '${m.group(1)}.key',
  );
  if (out == src) return false;
  file.writeAsStringSync(out);
  return true;
}

void main(List<String> args) {
  final apply = args.contains('--apply');
  final json = args.contains('--json');
  final roots = args.where((a) => !a.startsWith('--')).toList();
  final targets = roots.isEmpty ? ['lib'] : roots;

  final files = <File>[];
  for (final t in targets) {
    files.addAll(_dartFilesUnder(t));
  }

  final findings = _scan(files);

  var changed = 0;
  if (apply) {
    for (final f in files) {
      if (_applySafeRewrites(f)) changed++;
    }
  }

  if (json) {
    final byMigration = <String, int>{};
    for (final f in findings) {
      byMigration[f.migration.id] = (byMigration[f.migration.id] ?? 0) + 1;
    }
    print(const JsonEncoder.withIndent('  ').convert({
      'v7_to_v8': true,
      'findings': findings.length,
      'by_migration': byMigration,
      'applied': apply,
      'files_changed': changed,
    }));
  } else {
    if (findings.isEmpty) {
      stdout.writeln('migrate_v8: no v7 surfaces found — clean for 8.0.0-dev.1.');
    } else {
      stdout.writeln('migrate_v8: ${findings.length} v7 surface(s) to migrate:');
      String? lastFile;
      for (final f in findings) {
        if (f.file != lastFile) {
          stdout.writeln('');
          stdout.writeln('  ${f.file}');
          lastFile = f.file;
        }
        stdout.writeln('    L${f.line}: [${f.migration.id}] ${f.text}');
        stdout.writeln('      --> fix: ${f.migration.fix}');
      }
      if (apply) {
        stdout.writeln('');
        stdout.writeln('migrate_v8: applied safe rewrites to $changed file(s).');
      } else {
        stdout.writeln('');
        stdout.writeln('migrate_v8: re-run with --apply for the safe rewrites.');
      }
    }
  }

  exitCode = findings.isEmpty ? 0 : 1;
}
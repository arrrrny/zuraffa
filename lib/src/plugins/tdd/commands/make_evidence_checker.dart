// Test-list / cycle-log evidence readers for `zfa tdd make` (issue #2250).
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/routing.dart';
import '../services/cycle_log_sections.dart';
import '../services/feature_path_resolver.dart';
import '../services/declared_routing.dart';
import '../services/spec_parser.dart';
import '../services/test_list_reader.dart';
import '../tdd_plugin.dart';

class MakeEvidenceChecker {
  const MakeEvidenceChecker();

  /// The loop kind the feature's test-list row declares for
  /// [behaviorId] (bug #835), or null when the list is unreadable or the
  /// row is missing — null keeps the pre-#835 kindless routing for every
  /// legacy list. A malformed list prints a note (it is a real problem,
  /// but the kind is only an optimization over the id dispatch and other
  /// steps re-surface the malformation honestly).
  ///
  /// Issue #939: widget rows resolve as WIDGET here (the shared
  /// `TestListReader` contract parses the `## Outer loop: widget
  /// behaviors` header since bug #830) — the kind the composition
  /// fallback's widget lane and the discovery gate now consume. The
  /// pre-#939 disengage message hardcoded "is unit-kind" for every
  /// non-acceptance kind and mislabeled exactly this resolution.
  Future<BehaviorKind?> rowKind(String featureDir, String behaviorId) async {
    try {
      for (final row in await TestListReader(featureDir).read()) {
        if (row.id == behaviorId) return row.kind;
      }
    } on TestListReadException catch (e) {
      print(
        '   note: test list unreadable ( ${e.message}) — '
        'routing on id/description only',
      );
    }
    return null;
  }

  /// The row kind WITHOUT the unreadable-list note: the vacuous-green
  /// preflight (issue #1259) runs on every make — including legacy
  /// fixtures whose project carries no test list — and a note there
  /// would be noise on every legacy run. Kindless (no list, unreadable,
  /// row missing) fails open: no refusal.
  Future<BehaviorKind?> rowKindQuiet(
    String featureDir,
    String behaviorId,
  ) async {
    final listFile = File(p.join(featureDir, 'tdd', 'test-list.md'));
    if (!await listFile.exists()) return null;
    try {
      for (final row in await TestListReader(featureDir).read()) {
        if (row.id == behaviorId) return row.kind;
      }
    } on TestListReadException {
      return null;
    }
    return null;
  }

  /// Feature 071: the behavior's raw trace tokens from its test-list
  /// row (`traces:` cell) — the resolver resolves these against
  /// declared contract rows. Empty when the row is missing. Tokens are
  /// split by [SpecParser.traceTokens], so a backticked inline
  /// signature never splits mid-declaration and signature-shaped
  /// tokens never dangle (round-2 review fix 2).
  Future<List<String>> rowTraces(String featureDir, String behaviorId) async {
    try {
      for (final row in await TestListReader(featureDir).read()) {
        if (row.id != behaviorId) continue;
        return SpecParser.traceTokens(row.traces);
      }
    } on TestListReadException {
      // unreadable list: kindless/traceless routing, as pre-#835
    }
    return const [];
  }

  /// Feature 071: the spec's parsed routing declarations (markers,
  /// contract rows, persistence). A MISSING or UNREADABLE spec yields
  /// EMPTY declarations — the resolver still runs, so under
  /// --strict-routing everything is honestly undeclared (refusal), and
  /// in the fallback window the legacy branches route unchanged. A
  /// MALFORMED spec (the parser's StateError refusals) propagates to
  /// the caller (round-2 review fix 3b): swallowing it would route a
  /// declared behavior on legacy prose — the #920 regression class.
  Future<SpecDeclarations> declarationsFor(String featureDir) async {
    final specFile = File('$featureDir/spec.md');
    if (!specFile.existsSync()) return const SpecDeclarations();
    final String specMd;
    try {
      specMd = specFile.readAsStringSync();
    } on FileSystemException {
      return const SpecDeclarations(); // unreadable file: empty declarations
    }
    return SpecDeclarations(
      scenarios: SpecParser.parseScenarioTypeMarkers(specMd),
      // Issue #1485: the declared rows include the feature's
      // contracts/*.md rows — a trace bound at plan time resolves its
      // declared signature at gen time (declare once, resolve
      // everywhere). The resolver's API is unchanged.
      contractRows: SpecParser.declaredContractRows(
        specMd,
        contractFiles: DeclaredRouting.contractFiles(featureDir),
      ).rows,
      persistence: SpecParser.parsePersistenceDeclarations(specMd),
      keyEntities: const SpecParser()
          .parseKeyEntities(specMd)
          .map((e) => e.name)
          .toList(),
    );
  }

  /// Whether [behaviorId] has a red entry in the feature's cycle-log
  /// (the precondition for `make` per FR-001).
  Future<bool> hasCertifiedRed(String featureDir, String behaviorId) async {
    final file = File(p.join(featureDir, 'tdd', 'cycle-log.md'));
    if (!await file.exists()) return false;
    final raw = await file.readAsString();
    // Issue #1353: scan EVERY section — a stale non-red section from an
    // earlier failed attempt (the normal shape of a resumed run) must not
    // shadow a later certified-red section for the same behavior.
    for (final section in splitCycleLogSections(raw)) {
      final behavior = RegExp(
        r'^- behavior: (\S+)',
        multiLine: true,
      ).firstMatch(section);
      if (behavior == null || behavior.group(1) != behaviorId) continue;
      if (RegExp(r'^- kind: red$', multiLine: true).hasMatch(section)) {
        return true;
      }
    }
    return false;
  }

  /// Issue #1589: whether the watched world is UNCHANGED since the blocked
  /// verdict at [blockedAt] — the #1544 watch set, mirrored for make's
  /// implement-seam-first arm: the seam test file, the contract row
  /// (`tdd/test-list.md`), and the implementation (`lib/`, recursive) must
  /// all be OLDER than the verdict. False — the arm stands down and the
  /// existing refusal applies — when ANY watched input is newer (the
  /// unblock signal), when a watched file is GONE, or when a probe errors
  /// out (fail open, the same discipline as the run driver's
  /// unchanged-blocked-since probe: an unreadable file is a change, never a
  /// silence). A missing seam must count as a change — reading absence as
  /// "unchanged" would name a hand surface that is not on disk, where the
  /// driver's `_unchangedBlockedSince` re-drives instead.
  Future<bool> blockedWorldUnchangedSince(
    DateTime blockedAt, {
    required String projectRoot,
    required String featureDir,
    required String testPath,
  }) async {
    bool isNewerThan(File file) {
      try {
        if (!file.existsSync()) return true;
        return file.lastModifiedSync().isAfter(blockedAt);
      } on FileSystemException {
        return true;
      }
    }

    // 1. The seam file — the generated contract test the verdict ran.
    if (isNewerThan(File(testPath))) return false;
    // 2. The contract row — the test list the behavior is declared in.
    if (isNewerThan(File(p.join(featureDir, 'tdd', 'test-list.md')))) {
      return false;
    }
    // 3. The implementation — any lib/ source newer than the verdict.
    final libDir = Directory(p.join(projectRoot, 'lib'));
    if (await libDir.exists()) {
      try {
        await for (final entity in libDir.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is! File) continue;
          try {
            if ((await entity.lastModified()).isAfter(blockedAt)) return false;
          } on FileSystemException {
            return false;
          }
        }
      } on FileSystemException {
        return false;
      }
    }
    return true;
  }

  /// Behavior ids that have a red entry in the feature's cycle-log.
  Future<Set<String>> certifiedRedBehaviors(String featureDir) async {
    final file = File(p.join(featureDir, 'tdd', 'cycle-log.md'));
    if (!await file.exists()) return const {};
    final raw = await file.readAsString();
    final certified = <String>{};
    for (final section in splitCycleLogSections(raw)) {
      final behavior = RegExp(
        r'^- behavior: (\S+)',
        multiLine: true,
      ).firstMatch(section);
      if (behavior == null) continue;
      if (RegExp(r'^- kind: red$', multiLine: true).hasMatch(section)) {
        certified.add(behavior.group(1)!);
      }
    }
    return certified;
  }

  /// Whether [behaviorId] appears as a row in any feature's
  /// `tdd/test-list.md`. Returns the feature name when found.
  Future<String?> isPlannedInTestList(
    String cwd,
    String behaviorId,
    String? featureFlag,
  ) async {
    List<Directory> dirs;
    if (featureFlag != null && featureFlag.isNotEmpty) {
      // Issue #1471: resolve the reference so a bug directory
      // (`.specify/bugs/<slug>`) is scanned at its real location.
      dirs = [
        Directory(
          TddFeaturePaths.resolveWithPin(
            projectRoot: cwd,
            featureRef: featureFlag,
          ).dir,
        ),
      ];
    } else {
      final specsDir = Directory(p.join(cwd, 'specs'));
      if (!await specsDir.exists()) return null;
      dirs = specsDir.listSync().whereType<Directory>().toList()
        ..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
    }
    for (final dir in dirs) {
      final file = File(p.join(dir.path, 'tdd', 'test-list.md'));
      if (!await file.exists()) continue;
      final raw = await file.readAsString();
      for (final line in raw.split('\n')) {
        final trimmed = line.trimLeft();
        if (!trimmed.startsWith('|') || trimmed.contains('---')) continue;
        final cells = trimmed.split('|').map((s) => s.trim()).toList();
        if (cells.length > 1 && cells[1] == behaviorId) {
          return p.basename(dir.path);
        }
      }
    }
    return null;
  }

  // -------------------------------------------------------------------
  // Bug #826 — empty inner make plan pre-flight.
  // -------------------------------------------------------------------
}

/// Audit logging, stale-stub regeneration, and transactional cleanup for
/// the `zfa tdd gen` flow (issue #2250 decomposition): the adopt/repair
/// JSONL audit records, the binary-change staleness re-render, and the
/// delete-if-created helper the transactional cleanup uses.
///
/// Pure mechanical extraction from `gen_command.dart` — no behavior change.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/behavior.dart';
import '../services/i18n_key_contract.dart';
import '../services/platform_harness_context.dart';
import '../services/scenario_example.dart';
import '../services/unit_contract_shape.dart';
import '../services/vacuous_guard.dart';
import '../services/widget_scaffold.dart';
import 'gen_support.dart';

class GenAuditor {
  const GenAuditor._();

  /// Append the adoption audit record (bug #840): one JSONL line per
  /// adoption in `specs/<feature>/tdd/audit.log`.
  static Future<void> auditAdopt(
    String featureDir,
    String featureName,
    String behaviorId,
    List<String> adoptedPaths,
  ) async {
    final auditFile = File(p.join(featureDir, 'tdd', 'audit.log'));
    await auditFile.parent.create(recursive: true);
    final line = jsonEncode({
      'at': DateTime.now().toUtc().toIso8601String(),
      'action': 'adopt',
      'feature': featureName,
      'behavior': behaviorId,
      'paths': adoptedPaths,
    });
    final sink = auditFile.openWrite(mode: FileMode.append);
    sink.writeln(line);
    await sink.flush();
    await sink.close();
  }

  /// Append the repair audit record (issue #1495): one JSONL line per
  /// repair in `specs/<feature>/tdd/audit.log` — the same discipline as
  /// the #840 adoption line. Records what was dropped and how the pair
  /// was re-materialized (kept surviving halves vs regenerated halves).
  static Future<void> auditRepair(
    String featureDir,
    String featureName,
    String behaviorId,
    List<String> keptPaths,
    List<String> createdPaths,
  ) async {
    final auditFile = File(p.join(featureDir, 'tdd', 'audit.log'));
    await auditFile.parent.create(recursive: true);
    final line = jsonEncode({
      'at': DateTime.now().toUtc().toIso8601String(),
      'action': 'repair',
      'feature': featureName,
      'behavior': behaviorId,
      'dropped_record': true,
      'kept': keptPaths,
      'created': createdPaths,
    });
    final sink = auditFile.openWrite(mode: FileMode.append);
    sink.writeln(line);
    await sink.flush();
    await sink.close();
  }

  /// Detect a stub written by an OLDER binary (bug #683) and regenerate
  /// the pair when the current binary would render different content.
  /// Every awaited stage runs under the caller's shared [bounded]
  /// deadline (bug #744) — the staleness re-render is part of the bounded
  /// flow, not an unbounded tail.
  ///
  /// Option B (lenient):
  /// - the subject on disk no longer contains `UnimplementedError` → it
  ///   progressed past the stub stage (func scaffolding / implementation);
  ///   return false without touching anything;
  /// - the on-disk pair matches what the current binary would render →
  ///   return false and stay silent (FR-006 idempotency preserved);
  /// - otherwise the stub is stale → rewrite the pair with the current
  ///   writers, returning true so the caller prints the
  ///   `binary updated, stub regenerated` note. Ownership stays
  ///   `reused/reused`: the registry record is unchanged.
  ///
  /// Byte-comparison covers BOTH test and subject files (the writers are
  /// both a function of the generating binary — bug #683 covers a test
  /// half drift too). The current render is produced into a temp mirror
  /// under `<tmp>/test/tdd/<feature-slug>` + `<tmp>/lib/tdd/<feature-slug>`
  /// (the same namespaced structure as the real pair, bug #827) so the
  /// test's relative subject import resolves to a sibling on disk,
  /// byte-identical to a real `gen`. If the partial rewrite fails after
  /// touching one file, both files are restored to their pre-attempt bytes
  /// so a failed
  /// regeneration never leaves less on disk than before.
  ///
  /// Issue #1320: the second field distinguishes the regeneration CAUSE.
  /// `contractDrift` is true when the current render resolves a declared
  /// signature ([contractShape] non-null) while the owned test on disk is
  /// still the guard-only pair — the traces cell gained a contract token
  /// since generation — so the caller reports `verdict=regenerated` and
  /// prints the #1320 note instead of the binary-drift wording.
  static Future<({bool regenerated, bool contractDrift})> regenerateStaleStub({
    required Behavior behavior,
    required String featureName,
    required String testPath,
    required String subjectPath,
    required bool golden,
    required Future<T> Function<T>(Future<T> stage, String stageName) bounded,
    PlatformHarnessContext? platformContext,
    WidgetAppShell widgetShell = WidgetAppShell.zuraffaapp,
    I18nKeyTable i18nKeys = I18nKeyTable.empty,
    String? i18nImport,
    List<String> i18nExpansion = const [],
    UnitContractShape? contractShape,
    ScenarioExample? scenarioExample,
    bool flutterTest = false,
    String? projectRoot,
    String? featureDir,

    /// Issue #1388: the reuse fingerprint drifted — the declared routing
    /// changed since the owned pair was generated. The byte-equality
    /// short-circuit must NOT keep the on-disk pair in that case: the
    /// pair is re-rendered and rewritten even when the current binary
    /// would produce identical bytes (the drift is the ROUTING's, not
    /// the render's — a no-signature contract row, or a declaration
    /// added to the spec's Layer Contracts surface that no behavior's
    /// traces cell resolves, changes nothing the writers can see), so
    /// the verdict honestly reports `regenerated` and the stored
    /// fingerprint refreshes. Every other guard stays: ffi harnesses are
    /// never auto-regenerated, progressed subjects are never clobbered,
    /// and a failed rewrite still rolls back.
    bool forceRebuild = false,
  }) async {
    // Bug #835: an ffi harness is NEVER auto-regenerated. Its contract
    // seams are the implementer's wiring point — partial wiring (the
    // constants edited, a seam implemented) still contains
    // UnimplementedError, so the byte-compare below would clobber real
    // work (the same shape as the entity overwrite hazard). A stale
    // harness is self-consistent with its contract test (both generated
    // together), so the honest-red semantics survive untouched.
    if (behavior.kind == BehaviorKind.ffi) {
      return (regenerated: false, contractDrift: false);
    }
    final subjectFile = File(subjectPath);
    if (!await subjectFile.exists()) {
      return (regenerated: false, contractDrift: false);
    }
    final onDiskSubject = await bounded(
      subjectFile.readAsString(),
      'staleness: read on-disk subject',
    );
    // A progressed artifact is never clobbered by the staleness check.
    if (!onDiskSubject.contains('UnimplementedError')) {
      return (regenerated: false, contractDrift: false);
    }

    // Render the expected pair into a temp mirror (no real paths touched).
    // Bug #827: the mirror must reproduce the REAL relative test→subject
    // structure, not a hardcoded flat `test/tdd` + `lib/tdd` layout — the
    // rendered test imports its subject through a relative path computed
    // from the two paths, and a depth mismatch would make the byte
    // comparison report a false staleness (or mask a real one) for every
    // namespaced artifact.
    //
    // Writer dispatch by kind (issue #841): the mirror must render what
    // THIS binary would really write for the behavior's kind.
    final mirror = await Directory.systemTemp.createTemp('zfa_gen_stale_');
    try {
      // Issue #1513 follow-up: the mirror needs the target project's
      // package identity, or `packageSubjectImportFor` returns null inside
      // it (no pubspec in any ancestor) and every stale re-render downgrades
      // a `package:` subject import back to the lint-hostile relative shape
      // — permanently, since the reverted file then matches the mirror.
      // The mirror reproduces the real `test/tdd/<feature>/` +
      // `lib/tdd/<feature>/` layout, so seeding its root with the enclosing
      // pubspec makes the byte-compare context-consistent.
      final enclosingPubspec = GenSupport.enclosingPubspec(testPath);
      if (enclosingPubspec != null) {
        await bounded(
          enclosingPubspec.copy(p.join(mirror.path, 'pubspec.yaml')),
          'staleness: seed mirror pubspec',
        );
      }
      // Issue #1920: the feature dir the SKIN lane's adaptive slots are
      // resolved from. Every current caller passes it; a direct library
      // caller without it falls back to the canonical specs path (and the
      // resolver fails open when the spec is not there).
      final slotFeatureDir =
          featureDir ??
          (projectRoot == null
              ? null
              : p.join(projectRoot, 'specs', featureName));
      final writers = GenSupport.writersFor(
        behavior,
        platformContext: platformContext,
        widgetShell: widgetShell,
        i18nKeys: i18nKeys,
        i18nImport: i18nImport,
        i18nExpansion: i18nExpansion,
        contractShape: contractShape,
        scenarioExample: scenarioExample,
        flutterTest: flutterTest,
        // Issue #1518: the mirror's warning prints the SAME branched
        // remedy as the real write (one wording per gen output).
        projectRoot: projectRoot,
        featureDir: featureDir,
        omitVacuousMarker: true,
        // Issue #1920: the mirror must render the SAME slot-aware harness
        // as the real write, or every slot-declaring pair reports false
        // staleness forever.
        adaptiveSlots: slotFeatureDir == null
            ? const <String>[]
            : await GenSupport.adaptiveSlotsFor(
                featureDir: slotFeatureDir,
                behaviorId: behavior.id,
              ),
      );
      final mirroredTest = p.join(
        mirror.path,
        'test',
        'tdd',
        featureName,
        p.basename(testPath),
      );
      final mirroredSubject = p.join(
        mirror.path,
        'lib',
        'tdd',
        featureName,
        p.basename(subjectPath),
      );
      await bounded(
        writers.writeTest(
          behavior: behavior,
          testPath: mirroredTest,
          subjectPath: mirroredSubject,
          golden: golden,
        ),
        'staleness: render current pair (test)',
      );
      await bounded(
        writers.writeSubject(behavior: behavior, subjectPath: mirroredSubject),
        'staleness: render current pair (subject)',
      );
      final expectedTest = await bounded(
        File(mirroredTest).readAsString(),
        'staleness: read rendered test',
      );
      final expectedSubject = await bounded(
        File(mirroredSubject).readAsString(),
        'staleness: read rendered subject',
      );
      final onDiskTest = await bounded(
        File(testPath).readAsString(),
        'staleness: read on-disk test',
      );
      if (!forceRebuild &&
          expectedSubject == onDiskSubject &&
          expectedTest == onDiskTest) {
        return (regenerated: false, contractDrift: false);
      }
      // Issue #1320: the drift cause — the cell gained a contract token
      // (a declared shape resolves now) while the owned test is still the
      // guard-only pair.
      final contractDrift =
          contractShape != null && contentIsVacuousGreen(onDiskTest);

      // Rewrite the real pair; roll back if either write fails so the
      // on-disk state is exactly what it was before this attempt.
      try {
        await bounded(
          File(testPath).writeAsString(expectedTest),
          'staleness: rewrite test file',
        );
        await bounded(
          File(subjectPath).writeAsString(expectedSubject),
          'staleness: rewrite subject file',
        );
      } catch (error) {
        // Best-effort rollback: restore the pre-attempt bytes. If even
        // the rollback fails (e.g. permissions flipped mid-flight), let
        // the original error propagate so the caller sees a real failure.
        // A bounded rollback past an expired deadline aborts before the
        // write starts (the flow is dead anyway; no unbounded I/O).
        try {
          await bounded(
            File(testPath).writeAsString(onDiskTest),
            'staleness: roll back test file',
          );
          await bounded(
            File(subjectPath).writeAsString(onDiskSubject),
            'staleness: roll back subject file',
          );
        } catch (_) {
          // Ignore rollback errors; surface the original failure.
        }
        rethrow;
      }
      return (regenerated: true, contractDrift: contractDrift);
    } finally {
      if (await mirror.exists()) await mirror.delete(recursive: true);
    }
  }

  static Future<void> deleteIfCreated(String path) async {
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    }
  }
}

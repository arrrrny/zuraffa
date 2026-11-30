// Feature 071 (issue #951): the per-behavior routing provenance
// (issue #2250 decomposition of plan_command.dart). Pure: resolves each
// behavior through [RoutingResolver] and renders the durable provenance
// lines, the classified fallback kinds, and the fatal dead-end ids.
library;

import '../models/behavior.dart';
import '../models/routing.dart';
import '../services/routing_resolver.dart';
import '../services/test_list_reader.dart';

class PlanProvenanceBuilder {
  /// Issue #1186: the fallback-routed behaviors' classified kinds also
  /// come back (`fallbackKinds`, id → kind) so the plan can MIGRATE the
  /// emittable ones (`**Type**` markers) into the spec post-derivation
  /// — the one-time migration that makes the per-run fallback noise (and
  /// the strict gate's refusal on speckit-authored specs) disappear.
  ///
  /// Bug #1481: the two fallback classes are reported separately —
  /// `deadEnds` names every behavior whose fallback is the FATAL class
  /// (a unit behavior with no declared contract trace: the classifier
  /// cannot invent the row name, so `zfa tdd make` will dead-end on it),
  /// distinct from the repairable scenario-classified fallbacks.
  ///
  /// SPEC 1537 (issue #1537): the fatal class SURVIVED feature #1484 — an
  /// inline `traces:` line binding ONLY criterion-shaped tokens (`FR-001`,
  /// the resolver's `_criterionToken` skip) survives the `traceTokens`
  /// filter, binds non-empty (so #1484 keeps the unit row instead of
  /// routing a manual declaration), and passes the resolver without
  /// dangling: `kind == null` -> `RoutingUndeclared` -> `decision == unit`
  /// -> `!repairable`. The #1480 gate hides the route on the default path,
  /// but persistence-marked fallbacks are exempt and
  /// `--allow-unit-fallback` skips the gate — both reach `deadEnds`. The
  /// class is LIVE, pinned by the `#1537` group in
  /// `plan_command_bug_1481_test.dart` (red against the deletion mutant,
  /// green on HEAD) — do NOT delete it as dead code.
  ({
    Map<String, List<String>> lines,
    Map<String, BehaviorKind> fallbackKinds,
    List<String> deadEnds,
  })
  provenanceLines(
    List<({Behavior behavior, String currentId})> behaviors,
    List<BehaviorRow> preservedFfi,
    SpecDeclarations declarations,
    Map<String, List<String>> frTraces,
    Map<String, ScenarioDeclaration> scenarioMarkers, {
    Set<String> unboundTraces = const {},
    bool strict = false,
  }) {
    const resolver = RoutingResolver();
    final lines = <String, List<String>>{};
    final fallbackKinds = <String, BehaviorKind>{};
    final deadEnds = <String>[];
    String lane(BehaviorKind kind) => switch (kind) {
      BehaviorKind.acceptance => 'acceptance lane',
      BehaviorKind.widget => 'widget lane',
      BehaviorKind.unit => 'unit lane',
      BehaviorKind.ffi => 'ffi lane',
      BehaviorKind.platform => 'platform lane',
      BehaviorKind.theme => 'theme lane',
      BehaviorKind.contract => 'contract lane',
    };

    void record(String id, List<String> entry) => lines[id] = entry;

    for (final entry in behaviors) {
      final b = entry.behavior;
      final currentId = entry.currentId;
      // Rung-3 kind for spec-parsed behaviors is DECLARED only via the
      // `**Type**` marker — the parse-time sniffer kind is precisely the
      // legacy fallback being labeled, so it is NOT passed as declared.
      final result = resolver.resolve(
        row: RoutingRow(
          behaviorId: currentId,
          kind: scenarioMarkers[currentId]?.declaredType,
          traces: frTraces[currentId] ?? const [],
        ),
        declarations: declarations,
        strict: strict,
      );
      final decision = b.kind;
      if (result is RoutingDecision) {
        final first = result.provenance.firstOrNull;
        final extras = <String>[
          if (result.surface == GenerationSurface.plainFunction)
            'func surface'
          else if (result.surface == GenerationSurface.entityPipeline &&
              result.entityName != null)
            'entity pipeline: ${result.entityName}'
          else if (result.surface == GenerationSurface.viewGeneration)
            'view generation',
        ];
        final detail = extras.isEmpty ? '' : ' (${extras.join(', ')})';
        record(b.id, [
          'route: ${b.id} -> ${lane(decision)}$detail '
              '[declared: ${first?.detail ?? 'declaration'}'
              '${first?.specLine == null ? '' : ', spec line ${first!.specLine}'}]',
        ]);
        continue;
      }
      if (result is RoutingFailure) {
        if (strict) {
          // Append: several behaviors may refuse; every refusal must
          // survive (a shared fixed key would overwrite earlier ones —
          // caught by the quickstart run, feature 071).
          lines.putIfAbsent('__refused__', () => <String>[]).addAll([
            'zfa tdd plan: ${result.code.name} for behavior '
                '"${b.id}" (strict mode).',
            ...result.message.split('\n'),
          ]);
          continue;
        }
        record(b.id, [
          'route: ${b.id} -> refused [${result.code.name}: '
              '${result.message.split('\n').first}]',
        ]);
        continue;
      }
      // RoutingUndeclared — the labeled legacy fallback.
      // Bug #1481: the two fallback classes RENDER differently — a
      // scenario-classified fallback is repairable (the classifier can
      // derive the `**Type**` marker, and plan emits it this very run
      // unless --no-emit-markers), while a unit fallback is a missing
      // CONTRACT TRACE no classifier can invent: make will dead-end on
      // it. Identical prefixes hid a transient self-healing condition
      // behind a permanently fatal one.
      //
      // SPEC 1537: post-#1484 the unit-kind `RoutingUndeclared` source is
      // the criterion-only trace binding (`traces: FR-001` — the tokens
      // survive the filter and the resolver's criterion skip), NOT the
      // retired no-binding default (that routes manual). Reachable via the
      // persistence-marked exemption or `--allow-unit-fallback`; pinned
      // live by the `#1537` group in `plan_command_bug_1481_test.dart`.
      final repairable =
          decision == BehaviorKind.acceptance ||
          decision == BehaviorKind.widget;
      final hint = repairable
          ? 'add `**Type**: ${decision.name}` to the scenario'
          : 'trace FR to a declared contract row';
      if (!repairable) deadEnds.add(b.id);
      fallbackKinds[currentId] = decision;
      // Issue #1319: when the FR the behavior derives from carries a
      // `traces:` line that bound nothing, the fallback is NOT silent —
      // the author-facing warning rides the provenance record (stdout +
      // the durable artifact) so the #1308 vacuous-green dead-end
      // announces itself instead of hiding behind the legacy classifier.
      final unboundTraceWarning = unboundTraces.contains(b.sourceCriterion)
          ? 'WARNING: traces: line found in ${b.sourceCriterion} but was '
                'not bound to a contract row — check indentation'
          : null;
      record(b.id, [
        'route: ${b.id} -> ${lane(decision)} '
            '[fallback: ${repairable ? 'repairable' : 'no declared trace — make will dead-end'} — '
            '${repairable ? 'legacy description classifier matched, ' : ''}$hint]',
        ?unboundTraceWarning,
      ]);
    }
    for (final row in preservedFfi) {
      record(row.id, [
        'route: ${row.id} -> ffi lane '
            '[declared: native loop section]',
      ]);
    }
    return (lines: lines, fallbackKinds: fallbackKinds, deadEnds: deadEnds);
  }

  /// Issue #1480: numeric-aware unit-id ordering (`U2` before `U10`) for
  /// the refusal's behavior list — a plain string sort reads wrong.
  static int unitIdOrder(String a, String b) {
    final na = int.tryParse(a.replaceFirst(RegExp(r'^[^0-9]+'), ''));
    final nb = int.tryParse(b.replaceFirst(RegExp(r'^[^0-9]+'), ''));
    if (na != null && nb != null && na != nb) return na.compareTo(nb);
    return a.compareTo(b);
  }
}
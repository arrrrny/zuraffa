// Issue #1000: lane resolution + the engine/skin plan row builders
// (issue #2250 decomposition of plan_command.dart). Pure: resolves every
// behavior's lane, builds the split lane rows, and qualifies trace
// tokens — no command instance state.
library;

import '../models/behavior.dart';
import '../models/lane.dart';
import '../models/routing.dart';
import '../services/lane_split.dart';
import '../services/skin_plan_author.dart';
import '../services/spec_parser.dart';
import '../services/test_list_reader.dart';

class PlanLaneBuilder {
  /// The kinds each lane plan renders a section for (issue #1432) — the
  /// same partition the renderers in `lane_split.dart` apply. A routed
  /// behavior whose kind is outside its destination's set refuses instead
  /// of silently dropping. `contract` is deliberately absent: that path is
  /// open issue #1419.
  static const Set<BehaviorKind> _engineLaneKinds = {
    BehaviorKind.acceptance,
    BehaviorKind.platform,
    BehaviorKind.widget,
    BehaviorKind.unit,
    BehaviorKind.ffi,
  };
  static const Set<BehaviorKind> _skinLaneKinds = {
    BehaviorKind.acceptance,
    BehaviorKind.platform,
    BehaviorKind.widget,
    BehaviorKind.unit,
  };

  /// The lane contract violations (unknown lane, undeclared behavior,
  /// noFlutter) — non-empty refuses the plan (exit 2, no artifacts).
  static const _flutterReference =
      'package:fl'
      'utter';

  LaneResult resolveLanes(
    List<LaneDeclaration> lanes,
    List<Behavior> expressible,
    List<BehaviorRow> preservedFfi,
    Set<String> goldenIds, {
    Set<String> declaredBehaviorIds = const {},
    List<Behavior> contractBehaviors = const [],
  }) {
    final classification = <String, Lane>{};
    final annotations = <String, String>{};
    final refusals = <String>[];
    // The spec-derived behavior ids (plus preserved ffi rows and the
    // ids derived as contract behaviors) — the ids the derivation
    // algorithm produced. A SKIN declaration naming one of these is a
    // ROUTING declaration (the example spec's `W1, A3..A7` form) and
    // keeps the derived id's grammar; only the hand-declared W-slot
    // tokens go through the strict author contract below.
    final derivedIds = {
      ...expressible.map((b) => b.id),
      ...preservedFfi.map((r) => r.id),
      // Issue #1419: ids already derived as contract behaviors are
      // consulted BEFORE the hand-row fallthrough — a `contract:A<n>`
      // declaration in `## Lanes` joins the derived behavior (the
      // derived description, the `Interface.method` trace, the contract
      // kind, and the reconciled BLOCKED-capable state) instead of
      // clobbering it with the anonymous lane-reservation row.
      ...contractBehaviors.map((b) => b.id),
    };

    // Unknown lane names: the grammar is CORE/SKIN/BOTH.
    for (final lane in lanes) {
      final parsed = Lane.parse(lane.lane);
      if (parsed == null) {
        refusals.add(
          'lane "${lane.lane}" is not a known lane '
          '(CORE, SKIN, BOTH).',
        );
        continue;
      }
      for (final token in lane.behaviorIds) {
        // Issue #1405: the skin plan author emits ids STRICTLY matching
        // `^W\d+$` — prose in the behavior column only, no truncated
        // mid-sentence ids. A hand-declared SKIN token contaminated by
        // leaked sentence prose (a sentence split mid-fragment at a
        // comma leaves `W1 (renders the login screen pixel-perfect`)
        // is sanitized: the strict W-id is emitted and the prose
        // remainder rides the behavior column via the annotation map. A
        // token with no W-behavior at all (`Sign In header and
        // subtitle`) is refused by the plan validator — the malformed
        // outer-loop table is never ingested, at plan time, never at
        // gen/run time. Derived-behavior routing declarations and the
        // CORE/BOTH lanes pass through untouched (the documented
        // `A3 (acceptance: ...)` form is the derivation's own).
        var id = token;
        if (parsed == Lane.skin && !derivedIds.contains(token)) {
          final sanitized = SkinPlanAuthor.sanitizeDeclaredSkinToken(token);
          if (sanitized == null) {
            refusals.addAll(SkinPlanAuthor.validateSkinPlanWIds([token]));
            continue;
          }
          id = sanitized.id;
          if (sanitized.prose.isNotEmpty) annotations[id] = sanitized.prose;
        }
        // A later declaration for the same id wins (the last word is
        // the author's current intent).
        classification[id] = parsed;
        final note = lane.annotations[id];
        if (note != null) annotations[id] = note;
      }
    }

    // Undeclared derived behaviors: declarations win, gaps refuse —
    // never a silent default.
    final declaredHandIds = classification.keys.toSet();

    // Bug #1261: the golden gate is a SKIN-lane, widget-only surface.
    // Drift refuses at plan time — the same fail-fast the noFlutter
    // guard applies to the engine boundary (declarations win, inert
    // declarations are never silently carried).
    final derivedKinds = {for (final b in expressible) b.id: b.kind};
    final handGoldenIds = {
      for (final g in goldenIds)
        SkinPlanAuthor.sanitizeDeclaredSkinToken(g)?.id ?? g,
    };
    for (final lane in lanes) {
      final parsed = Lane.parse(lane.lane);
      if (parsed == null || lane.goldenIds.isEmpty) continue;
      if (parsed != Lane.skin) {
        refusals.add(
          'lane ${parsed.label} declares golden: '
          '[${lane.goldenIds.join(', ')}] — the golden gate is a SKIN '
          'lane declaration (a golden hook in an engine-side test is '
          'nonsense). --> fix: move the `golden:` declaration to the '
          'SKIN lane row.',
        );
        continue;
      }
      final undeclared = lane.goldenIds
          .where((id) => !lane.behaviorIds.contains(id))
          .toList();
      if (undeclared.isNotEmpty) {
        refusals.add(
          'golden drift: the SKIN lane declares golden: '
          '[${undeclared.join(', ')}] but those ids are not in the '
          'lane\'s `behaviors:` list. --> fix: name only behaviors the '
          'SKIN lane declares, or use `golden: true`.',
        );
      }
      for (final id in lane.goldenIds) {
        // A hand-declared id (no derived kind) is widget-kind by
        // construction (SKIN hand rows render the widget section).
        final kind = derivedKinds[id];
        if (kind != null && kind != BehaviorKind.widget) {
          refusals.add(
            'golden: "$id" is ${kind.name}-kind — the golden gate is '
            'widget-only (bug #830: a golden hook in a plain-function '
            'test is nonsense). --> fix: declare `golden:` only for '
            'widget-kind behaviors (use the list form `golden: [W1, '
            'W2]` when the lane mixes kinds).',
          );
        }
      }
    }

    for (final b in expressible) {
      final lane = classification[b.id];
      if (lane == null) {
        refusals.add(
          'behavior "${b.id}" (${b.sourceCriterion}: '
          '"${b.description}") is declared in NO lane — every '
          'spec-derived behavior must appear in a `behaviors:` list.',
        );
        continue;
      }
      // Issue #1432: a kind no section of the destination lane plan
      // renders would be dropped from the split artifacts while the route
      // log claims its lane — the silent-drop class. Refuse (the gate
      // below exits 2 writing no artifacts) instead. Home sets mirror the
      // section filters in lane_split.dart's renderers; contract rows are
      // not in this loop's behavior set — they are derived from `##
      // Layer Contracts` and counted by the contract block below
      // (issue #1419), CORE by default.
      final engineWithoutHome =
          lane.destinedForEngine && !_engineLaneKinds.contains(b.kind);
      final skinWithoutHome =
          lane.destinedForSkin && !_skinLaneKinds.contains(b.kind);
      if (engineWithoutHome || skinWithoutHome) {
        final destinations = [
          if (engineWithoutHome) 'engine',
          if (skinWithoutHome) 'skin',
        ].join(' and ');
        refusals.add(
          'behavior "${b.id}" (${b.sourceCriterion}) is '
          '${b.kind.name}-kind, which no section of the $destinations '
          'lane plan renders — the row would be dropped from the split '
          'plan while the route log claims it (issue #1432). '
          '--> fix: declare a rendered **Type** for the scenario '
          '(acceptance, widget, or unit) or move the behavior to a lane '
          'that renders it.',
        );
        continue;
      }
      // noFlutter guard (issue #1000): a behavior destined for the
      // ENGINE plan may not reference Flutter — its row text lands in
      // 04-ENGINE.md, which is pure Dart by construction.
      final rowText = '${b.description} ${b.sourceCriterion}';
      if (lane.destinedForEngine && rowText.contains(_flutterReference)) {
        refusals.add(
          'noFlutter guard: behavior "${b.id}" (${b.sourceCriterion}) is '
          'lane ${lane.label} but references $_flutterReference — the '
          'engine lane is pure Dart. --> fix: move the behavior to the '
          'SKIN lane or drop the Flutter reference.',
        );
      }
      // A Flutter-only subject kind cannot be CORE: its gen pair
      // (testWidgets + view builder) imports Flutter.
      if (lane == Lane.core &&
          (b.kind == BehaviorKind.widget || b.kind == BehaviorKind.theme)) {
        // Issue #1318: a CLASSIFIER-routed kind is a prose guess, so the
        // remedy LEADS with the marker (pre-#1318 it was buried as the
        // third option). A DECLARED kind is the author's word — the
        // marker remedy would second-guess an explicit declaration, so
        // the lane-move remedy stands byte-for-byte.
        final classifierRouted = !declaredBehaviorIds.contains(b.id);
        refusals.add(
          classifierRouted
              ? 'noFlutter guard: behavior "${b.id}" '
                    '(${b.sourceCriterion}) is routed ${b.kind.name}-kind '
                    '(a Flutter-only subject whose gen pair imports '
                    'Flutter) but declared CORE. --> fix: add **Type**: '
                    'acceptance to the scenario (classifier guess, not a '
                    'declaration).'
              : 'noFlutter guard: behavior "${b.id}" '
                    '(${b.sourceCriterion}) is routed ${b.kind.name}-kind '
                    '(a Flutter-only subject whose gen pair imports '
                    'Flutter) but declared CORE. --> fix: declare it SKIN '
                    '(or BOTH), or add `**Type**: acceptance` to the '
                    'scenario.',
        );
      }
      // Issue #1864: an acceptance behavior declared in the CORE lane
      // whose prose names a presentation verb (draws / renders /
      // displays / shows / paints) or a widget-surface noun (field /
      // placeholder / prompt / layout / screen / view / widget) is a
      // mislane — the engine lane is pure Dart by construction. The
      // noFlutter guard previously covered only the unit lane (widget /
      // theme kind + Flutter identifiers); an explicit `**Type**:
      // acceptance` marker bypassed the classifier and slipped through.
      if (lane == Lane.core &&
          b.kind == BehaviorKind.acceptance &&
          SpecParser.isPresentationMislane(b.description)) {
        refusals.add(
          'noFlutter guard: behavior "${b.id}" '
          '(${b.sourceCriterion}) is a mislane: an acceptance '
          'behavior declared in the CORE lane whose assertion text '
          'names a presentation verb or widget-surface noun '
          '(${b.description}) — the engine lane is pure Dart. '
          '--> fix: move the behavior to the SKIN lane, or reword '
          'the scenario to a controller/provider outcome.',
        );
      }
    }

    // Ffi rows default engine-side (the native boundary is engine
    // territory) unless a lane declares otherwise.
    for (final row in preservedFfi) {
      classification.putIfAbsent(row.id, () => Lane.core);
    }

    // Issue #1419: the derived contract behaviors count into the lane
    // contract. CORE by default (spec 1007: a contract test is pure
    // Dart, so it rides the engine); a CORE declaration in `## Lanes`
    // joins the derived behavior. A non-engine declaration REFUSES —
    // the SKIN plan renders no contract section, so honoring it would
    // drop the row from the split artifacts again (the silent-drop
    // class this fix closes). The engine purity guard applies too: the
    // contract rows land in 04-ENGINE.md, which is pure Dart by
    // construction.
    for (final b in contractBehaviors) {
      final declared = classification[b.id];
      if (declared != null && declared != Lane.core) {
        refusals.add(
          'lane contract: behavior "${b.id}" (${b.sourceCriterion}) is '
          'derived from the `## Layer Contracts` section — a contract '
          'test is pure Dart and rides the ENGINE lane (spec 1007); '
          'lane ${declared.label} renders no contract section, so the '
          'row would be dropped from the split plan. '
          '--> fix: move "${b.id}" to the CORE lane row (contract '
          'behaviors are engine-side by default — dropping the '
          'declaration works too).',
        );
        continue;
      }
      classification.putIfAbsent(b.id, () => Lane.core);
      final rowText = '${b.description} ${b.sourceCriterion}';
      if (rowText.contains(_flutterReference)) {
        refusals.add(
          'noFlutter guard: behavior "${b.id}" (${b.sourceCriterion}) is '
          'derived from the `## Layer Contracts` section and rides the '
          'ENGINE lane, but references $_flutterReference — the engine '
          'lane is pure Dart. --> fix: drop the $_flutterReference '
          'reference from the declared contract signature.',
        );
      }
    }

    // Hand rows: ids the declarations carry but neither the spec prose
    // nor the prior list derives — the lane's own reservation (the
    // `W1-W4` skin slots), described by the lane annotation when the
    // author wrote one.
    final handRows = <LaneRow>[];
    for (final id in declaredHandIds.difference(derivedIds).toList()..sort()) {
      final lane = classification[id]!;
      final note = annotations[id];
      handRows.add(
        LaneRow(
          id: id,
          description: note == null || note.isEmpty
              ? '${lane.label.toLowerCase()} behavior declared in '
                    '`## Lanes`'
              : note,
          traces: 'LANE:${lane.label}',
          state: 'PENDING',
          // Hand rows take the lane's natural section: SKIN/BOTH hand
          // rows are widget-kind skin slots; CORE hand rows are
          // engine units; (a BOTH hand row renders under the widget
          // section — the seam's skin half is the visible half).
          kind: lane == Lane.core ? BehaviorKind.unit : BehaviorKind.widget,
          lane: lane,
          // Bug #1261: a SKIN lane's golden declaration rides the hand
          // row too (hand SKIN rows are widget-kind by construction).
          golden: handGoldenIds.contains(id) && lane != Lane.core,
        ),
      );
      classification[id] = lane;
    }

    return LaneResult(
      classification: classification,
      handRows: handRows,
      refusals: refusals,
    );
  }

  /// Issue #1309: the split kind heuristic — the SAME rule
  /// `SplitCommand._heuristic` applies — over the CURRENT spec
  /// derivation: widget/theme rows are SKIN (their gen pair imports
  /// Flutter), everything else CORE; the preserved ffi rows are
  /// engine-side (the native boundary is engine territory) and the
  /// derived contract behaviors are engine-side too (issue #1419 —
  /// spec 1007: a contract test is pure Dart). No hand rows and no
  /// refusals: with no `## Lanes` declarations there is nothing
  /// hand-reserved and nothing to refuse.
  LaneResult heuristicLaneResolution(
    List<Behavior> expressible,
    List<BehaviorRow> preservedFfi,
    List<Behavior> contractBehaviors,
  ) {
    final classification = <String, Lane>{
      for (final b in expressible)
        b.id: b.kind == BehaviorKind.widget || b.kind == BehaviorKind.theme
            ? Lane.skin
            : Lane.core,
      for (final row in preservedFfi) row.id: Lane.core,
      // Issue #1419: the derived contract behaviors count into the
      // heuristic classification too — the stale-split regeneration
      // writes the same engine-side contract rows the Lanes path does.
      for (final b in contractBehaviors) b.id: Lane.core,
    };
    // Issue #1864 (receipt path): the same presentation-mislane guard
    // that resolveLanes applies must also fire when a split receipt
    // routes an explicitly acceptance-kind scenario to CORE via the
    // kind heuristic — otherwise the guard is bypassed and the
    // assertion slips into 04-ENGINE.md.
    final refusals = <String>[];
    for (final b in expressible) {
      final lane = classification[b.id];
      if (lane == Lane.core &&
          b.kind == BehaviorKind.acceptance &&
          SpecParser.isPresentationMislane(b.description)) {
        refusals.add(
          'noFlutter guard: behavior "${b.id}" '
          '(${b.sourceCriterion}) is a mislane: an acceptance '
          'behavior routed to the CORE lane (via the split-receipt '
          'heuristic) whose assertion text names a presentation verb '
          'or widget-surface noun (${b.description}) — the engine lane '
          'is pure Dart. --> fix: move the behavior to the SKIN lane, '
          'or reword the scenario to a controller/provider outcome.',
        );
      }
    }
    return LaneResult(
      classification: classification,
      handRows: const [],
      refusals: refusals,
    );
  }

  /// Issue #1320: resolve each trace token to its method-qualified form
  /// (`Row.method`) before the writers render the traces cell.
  ///
  /// - A token that already carries a method (`Row.method`) or names no
  ///   declared row passes through verbatim — the gen-time resolver
  ///   validates dangling method names with its own refusal.
  /// - A row with exactly ONE declared signature resolves directly.
  /// - A row with several signatures resolves by FR-prose verb match
  ///   (the method name appears as a word in the behavior description —
  ///   the same word-match the legacy classifier uses); several or zero
  ///   prose matches throw [StateError] — the caller refuses the plan
  ///   (errors-are-an-API, the #920 wrong-signature class).
  /// - A row with no declared signatures (entity/field rows) passes
  ///   through row-only: there is nothing to qualify and the declared
  ///   surface rides the entity pipeline, not the signature path.
  List<String> qualifiedTraces({
    required List<String> tokens,
    required String description,
    required String criterion,
    required String behaviorId,
    required Map<String, ContractRowDecl> contractRows,
  }) {
    final qualified = <String>[];
    for (final token in tokens) {
      if (token.contains('.') || !contractRows.containsKey(token)) {
        qualified.add(token);
        continue;
      }
      final row = contractRows[token]!;
      final names = <String>[];
      void addName(String name) {
        if (!names.contains(name)) names.add(name);
      }

      for (final s in row.signatures) {
        addName(s.name);
      }
      for (final raw in row.rawSignatures) {
        try {
          addName(Signature.parse(raw).name);
        } on FormatException {
          // A malformed signature refuses at gen (the resolver names the
          // row and the offending text); plan keeps the raw token so the
          // refusal lands where the signature is consumed.
        }
      }
      if (names.length == 1) {
        qualified.add('$token.${names.first}');
        continue;
      }
      if (names.isEmpty) {
        qualified.add(token);
        continue;
      }
      final matches = [
        for (final n in names)
          if (RegExp('\\b${RegExp.escape(n)}\\b').hasMatch(description)) n,
      ];
      if (matches.length == 1) {
        qualified.add('$token.${matches.first}');
        continue;
      }
      final proseState = matches.isEmpty
          ? 'the FR prose matches none of them'
          : 'the FR prose matches several of them';
      final suggested = matches.isEmpty ? '<method>' : matches.first;
      throw StateError(
        'behavior "$behaviorId" ($criterion) traces contract row '
        '"$token" which declares ${names.length} methods '
        '(${names.join(', ')}) — $proseState, so the declared signature '
        'is ambiguous.\n'
        '   --> fix: qualify the trace — traces: $token.$suggested — or '
        'hand-edit the lane plan traces cell to "$criterion, '
        '$token.$suggested", then re-run zfa tdd plan.',
      );
    }
    return qualified;
  }

  /// Issue #1310: the full trace set for a behavior row's traces cell
  /// — the criterion id first, then the behavior's resolved
  /// contract-row names (`frTraces[currentId]`), comma-separated. A
  /// token equal to the criterion id is dropped (no self-duplicates),
  /// and a behavior with no resolved names keeps the criterion-only
  /// cell — the pre-#1310 shape, the fallback path acceptance
  /// criterion 4 pins. The shape is exactly what TestListReader reads
  /// positionally and what RoutingResolver / make tokenize via
  /// SpecParser.traceTokens (`FR-001, Formatter.format`).
  String tracesCell(Behavior b, Map<String, List<String>> contractTraces) {
    final names = contractTraces[b.id] ?? const <String>[];
    final extra = names.where((t) => t.trim() != b.sourceCriterion).toList();
    if (extra.isEmpty) return b.sourceCriterion;
    return '${b.sourceCriterion}, ${extra.join(', ')}';
  }

  /// Issue #1401: escape pipe characters so free-text FR/AC prose can
  /// never change a table row's column count. GFM treats `\|` inside a
  /// cell as a literal pipe, and the run-side row reader
  /// (TestListReader) already splits on UNESCAPED pipes and unescapes —
  /// so the escaped form round-trips and plan/run agree on the table
  /// format for ALL spec prose. Backslashes are deliberately NOT
  /// re-escaped: the readers' contract treats `\|` as the only
  /// cell-level escape, and a lone `\` followed by any non-pipe
  /// character survives both directions unchanged.
  static String escapeCell(String text) => text.replaceAll('|', r'\|');

  /// Issue #1401: split a table row's cells on UNESCAPED pipes and
  /// unescape `\|` back to a literal pipe — the exact contract the
  /// run-side reader (TestListReader) applies. Plan's meta-index
  /// reconcile used a naive `split('|')`, so a list plan wrote
  /// containing escaped piped prose mis-split here even though run
  /// parsed it fine: writer and this reader disagreed on the file plan
  /// itself had produced (the worst of both — plan emitting a file its
  /// own re-plan leg refuses).
  static List<String> splitRowUnescapingPipes(String line) {
    final cells = <String>[];
    final buf = StringBuffer();
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == r'\' && i + 1 < line.length && line[i + 1] == '|') {
        buf.write('|');
        i++;
      } else if (ch == '|') {
        cells.add(buf.toString());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    cells.add(buf.toString());
    return cells;
  }

  /// The engine/skin plan row pair for a spec-derived behavior (issue
  /// #1000): CORE rows carry the persistence mark exactly like the
  /// legacy single-file plan; BOTH rows appear in both files (the
  /// reader dedupes by id, engine copy first).
  List<LaneRow> derivedLaneRows(
    Behavior b,
    LaneResult laneResult,
    Map<String, PersistenceDeclaration> persistenceDeclarations,
    Set<String> goldenIds,
    Map<String, List<String>> contractTraces,
  ) {
    final lane = laneResult.classification[b.id];
    if (lane == null) return const [];
    return [
      LaneRow(
        id: b.id,
        description: marked(b, persistenceDeclarations),
        // Issue #1310: the full trace set — criterion id + the resolved
        // contract-row names — so the lane plan carries the same shape
        // the test list does and the declared-signature path is
        // reachable from the split files too.
        traces: tracesCell(b, contractTraces),
        state: 'PENDING',
        kind: b.kind,
        lane: lane,
        // Bug #1261: a SKIN lane's golden declaration marks the row —
        // the ` [golden]` tag gen reads. The gate is widget-only; the
        // non-widget drift already refused above.
        golden: goldenIds.contains(b.id) && b.kind == BehaviorKind.widget,
      ),
    ];
  }

  /// The preserved ffi rows as lane rows (default CORE — the native
  /// boundary is engine territory).
  List<LaneRow> ffiLaneRows(
    List<BehaviorRow> preservedFfi,
    LaneResult laneResult,
  ) => [
    for (final row in preservedFfi)
      LaneRow(
        id: row.id,
        description: row.description,
        traces: row.traces,
        state: row.state.name.toUpperCase(),
        kind: row.kind,
        lane: laneResult.classification[row.id] ?? Lane.core,
      ),
  ];

  /// Issue #1419: the derived contract behaviors as lane rows — the
  /// description, the `Interface.method` trace, the contract kind, and
  /// the reconciled (BLOCKED-capable) state match the legacy
  /// single-file path's contract-loop rows byte for byte. The lane is
  /// the resolver's classification (CORE by default — the resolver
  /// refuses non-engine declarations, so the rows are engine-destined).
  List<LaneRow> contractLaneRows(
    List<Behavior> contractBehaviors,
    LaneResult laneResult,
  ) => [
    for (final b in contractBehaviors)
      LaneRow(
        id: b.id,
        description: b.description,
        traces: b.sourceCriterion,
        state: b.state.name.toUpperCase(),
        kind: b.kind,
        lane: laneResult.classification[b.id] ?? Lane.core,
      ),
  ];

  /// Bug #833: the plan MARKS the behavior persistence-kind — the
  /// ` [persistence]` tag makes `zfa tdd gen` generate the
  /// harness-backed test. Idempotent.
  ///
  /// Feature 071 (issue #951): the trigger is DECLARED — a `[persistent]`
  /// FR tag or a trace to a `storage:` dependency row (FR-006). The
  /// #833 keyword sniffing is retired entirely (spec AC2: storage
  /// vocabulary without a declaration stays unmarked — the keyword
  /// trigger was false-positive-prone by construction).
  String marked(
    Behavior b,
    Map<String, PersistenceDeclaration> persistenceDeclarations,
  ) => persistenceDeclarations.containsKey(b.id)
      ? PersistenceMarker.mark(b.description)
      : b.description;
}

/// The plan-time lane resolution (issue #1000) — see
/// [PlanLaneBuilder.resolveLanes].
class LaneResult {
  const LaneResult({
    required this.classification,
    required this.handRows,
    required this.refusals,
  });

  /// Every behavior id -> its lane (derived + ffi + hand rows).
  final Map<String, Lane> classification;

  /// The hand-declared lane rows (ids the `## Lanes` section reserves
  /// that the spec prose does not derive).
  final List<LaneRow> handRows;

  /// The lane contract violations (unknown lane, undeclared behavior,
  /// noFlutter) — non-empty refuses the plan (exit 2, no artifacts).
  final List<String> refusals;
}
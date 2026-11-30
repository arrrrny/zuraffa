// Bug #1745: the engine-purity gate over the declarations the ENGINE
// plan renders but no behavior row carries (issue #2250 decomposition of
// plan_command.dart). Pure: returns the refusal lines; non-empty refuses
// the plan before any artifact is written.
library;

import '../models/behavior.dart';
import '../services/spec_parser.dart';
import 'plan_contract_builder.dart';

class PlanPurityChecker {
  /// Bug #1745: the engine-purity gate over the declarations the ENGINE
  /// plan renders but no behavior row carries — the `## Layer Contracts`
  /// signatures and the `### Key Entities` fields. Both land in
  /// `04-ENGINE.md` verbatim, so both are the engine lane's purity
  /// boundary.
  ///
  /// Two rules, each naming the offending declaration the way the
  /// existing noFlutter guard does:
  ///
  /// 1. A Key Entity field or a Layer Contract signature naming a Flutter
  ///    type refuses.
  /// 2. A contract derived from the `**Presentation**` layer does NOT
  ///    default to CORE. The presentation surface is the SKIN lane's, and
  ///    the SKIN plan renders no contract section, so the silent default
  ///    emitted a presentation artifact into the engine lane — inverting
  ///    the dependency the split exists to create (the engine lane's green
  ///    came to depend on a skin artifact that may not exist yet). The
  ///    author's explicit CORE declaration in `## Lanes` is honored:
  ///    declarations win, gaps refuse — never a silent default.
  ///
  /// Non-empty refuses the plan before any artifact is written.
  List<String> enginePurityRefusals({
    required List<SpecEntity> entities,
    required List<LayerContract> layerContracts,
    required List<Behavior> contractBehaviors,
    required Set<String> declaredLaneIds,
  }) {
    final refusals = <String>[];
    for (final entity in entities) {
      for (final field in entity.fields) {
        final type = _flutterTypeIn(field.type);
        if (type == null) continue;
        refusals.add(
          'noFlutter guard: entity "${entity.name}" declares the Flutter '
          'type "$type" (field "${field.name}: ${field.type}") — the '
          'engine plan (04-ENGINE.md) is pure Dart, and the Key Entities '
          'table renders into it. --> fix: drop the Flutter type from the '
          'entity fields (the widget surface belongs to the SKIN lane).',
        );
      }
    }
    final layerOfInterface = {
      for (final contract in layerContracts)
        contract.interfaceName: contract.layer,
    };
    final signatureOfMethod = {
      for (final contract in layerContracts)
        for (final method in contract.methods)
          if (PlanContractBuilder.methodNameOf(method).isNotEmpty)
            '${contract.interfaceName}.${PlanContractBuilder.methodNameOf(method)}':
                method,
    };
    for (final behavior in contractBehaviors) {
      final iface = behavior.sourceCriterion.split('.').first;
      final layer = layerOfInterface[iface] ?? '';
      final signature = signatureOfMethod[behavior.sourceCriterion];
      final type = _flutterTypeIn('$iface ${signature ?? ''}');
      if (type != null) {
        refusals.add(
          'noFlutter guard: behavior "${behavior.id}" '
          '(${behavior.sourceCriterion}) is derived from the '
          '`## Layer Contracts` ${layer.isEmpty ? '' : '`$layer` '}'
          'declaration "${signature ?? iface}" and declares the Flutter '
          'type "$type" — the contract row renders into the engine plan '
          '(04-ENGINE.md), which is pure Dart. --> fix: drop the Flutter '
          'type from the declared contract signature.',
        );
        continue;
      }
      if (layer.toLowerCase().contains('presentation') &&
          !declaredLaneIds.contains(behavior.id)) {
        refusals.add(
          'noFlutter guard: behavior "${behavior.id}" '
          '(${behavior.sourceCriterion}) is derived from the '
          '`**Presentation**` layer contract "$iface" — a Presentation '
          'contract declares the SKIN surface, and the SKIN plan renders '
          'no contract section, so defaulting it to the CORE lane emits a '
          'presentation artifact into the engine lane (bug #1745). '
          '--> fix: declare "${behavior.id}" in the CORE lane row of '
          '`## Lanes` when the contract is pure Dart (the engine lane '
          'renders it), or drop the `**Presentation**` declaration.',
        );
      }
    }
    return refusals;
  }

  /// The Flutter TYPE names a CORE-lane declaration may not name (bug
  /// #1745). The guard was the bare [_flutterReference] substring test
  /// alone, so a CORE plan could declare `Widget`/`IconData` Key Entities
  /// and Layer Contract signatures and plan cleanly — the types rendered
  /// straight into `04-ENGINE.md`, the artifact whose own header says the
  /// engine lane is pure Dart by construction.
  static const _flutterTypeNames = [
    'Widget',
    'IconData',
    'BuildContext',
    'Color',
    'TextStyle',
  ];

  /// The first Flutter type name [text] names, or null. Whole-word
  /// matched: `IconData`/`TextStyle` are ordinary identifiers elsewhere
  /// (a `TextStyleGuide` entity is not a Flutter type), and
  /// `StatefulWidget` is a distinct type the author has to name to be
  /// flagged.
  static String? _flutterTypeIn(String text) {
    for (final name in _flutterTypeNames) {
      if (RegExp('\\b$name\\b').hasMatch(text)) return name;
    }
    return null;
  }
}
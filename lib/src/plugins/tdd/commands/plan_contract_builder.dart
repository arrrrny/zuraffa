// Issue #1007: the CONTRACT behavior derivation + reconciliation
// (issue #2250 decomposition of plan_command.dart). Pure: derives one
// `contract:<id>` behavior per declared Layer Contract method and
// reconciles freshly derived rows against the prior test list by traces.
library;

import '../models/behavior.dart';
import '../services/spec_parser.dart';
import '../services/test_list_reader.dart';

class PlanContractBuilder {
  /// Issue #1007: derive one CONTRACT behavior per declared method of
  /// the spec's Layer Contracts section — every entity method,
  /// controller method and usecase the spec declares (plus any other
  /// declared layer interface: a declared contract is a declared
  /// contract, whatever its layer label).
  ///
  /// The row's description is the STRUCTURED contract carrier the
  /// contract writers parse:
  ///
  ///     <Interface>.<method>(<params>) -> <Return> (<category>)
  ///
  /// and the traces column is the interface-qualified method name
  /// (`User.validateEmail`) — unique per declared method, stable across
  /// re-plans, and the reconciliation key for `contract:<id>` ids.
  List<Behavior> deriveContractBehaviors(
    String feature,
    List<LayerContract> layerContracts,
    Set<String> entityNames,
  ) {
    final behaviors = <Behavior>[];
    for (final contract in layerContracts) {
      final category = contractCategory(contract, entityNames);
      for (final method in contract.methods) {
        final methodName = methodNameOf(method);
        if (methodName.isEmpty) continue;
        final traces = '${contract.interfaceName}.$methodName';
        behaviors.add(
          Behavior(
            id: 'contract:A${behaviors.length + 1}',
            feature: feature,
            kind: BehaviorKind.contract,
            description:
                '${contract.interfaceName}.$method ($category contract)',
            sourceCriterion: traces,
            target: TestListReader.resolveDefaultTarget(
              'contract:A${behaviors.length + 1}',
            ),
          ),
        );
      }
    }
    return behaviors;
  }

  /// The contract category for a declared layer interface: the layer
  /// label classifies it (Entities/Entity, Presentation/Controller,
  /// Domain/UseCase), with a declared Key Entity name winning for
  /// interfaces declared under another label. Everything else is a
  /// generic interface contract — still derived, still a contract row.
  String contractCategory(LayerContract contract, Set<String> entityNames) {
    final layer = contract.layer.toLowerCase();
    if (layer.contains('entit')) return 'entity method';
    if (layer.contains('presentation') || layer.contains('controller')) {
      return 'controller method';
    }
    if (layer.contains('domain') ||
        layer.contains('usecase') ||
        layer.contains('use case')) {
      return 'usecase';
    }
    if (entityNames.contains(contract.interfaceName)) return 'entity method';
    return 'interface method';
  }

  /// The method name of a declared signature (`validateEmail(String) ->
  /// bool` -> `validateEmail`); empty when the declaration carries no
  /// callable name.
  static String methodNameOf(String signature) {
    final idx = signature.indexOf('(');
    if (idx <= 0) return '';
    return signature.substring(0, idx).trim();
  }

  /// Issue #1007: reconcile freshly derived contract behaviors against
  /// the prior test list by TRACES — an unchanged spec keeps its
  /// `contract:<id>` ids stable (and a BLOCKED/DONE row keeps its
  /// recorded state), while new declarations take the next free id.
  List<Behavior> reconcileContractBehaviors(
    List<Behavior> derived,
    Map<String, (String, BehaviorState)> prior,
  ) {
    final taken = prior.values.map((v) => v.$1).toSet();
    var counter = 1;
    String nextId() {
      while (taken.contains('contract:A$counter')) {
        counter++;
      }
      final id = 'contract:A$counter';
      taken.add(id);
      counter++;
      return id;
    }

    return [
      for (final b in derived)
        () {
          final match = prior[b.sourceCriterion];
          final id = match?.$1 ?? nextId();
          return Behavior(
            id: id,
            feature: b.feature,
            kind: b.kind,
            description: b.description,
            sourceCriterion: b.sourceCriterion,
            target: TestListReader.resolveDefaultTarget(id),
          )..state = match?.$2 ?? BehaviorState.pending;
        }(),
    ];
  }
}
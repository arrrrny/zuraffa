import 'package:zorphy_annotation/zorphy_annotation.dart';

part 'agent_tool_intents.zorphy.dart';

/// Arguments for the `ProductLookup` domain-hub tool (issue #2256).
///
/// Declared as a `@ZorphyIntent` so the generated `fromWire` IS the
/// zero-trust ingress validation: a model that sends `{'id': 42}` gets a
/// structured [FieldViolation] back instead of a crash.
@ZorphyIntent(replaySafe: true)
abstract class $ProductLookupIntent {
  /// The product's principal key.
  String get id;

  /// The maximum number of facts to return.
  int? get limit;
}

/// Arguments for the `ReviewsLookup` domain-hub tool (issue #2256).
@ZorphyIntent(replaySafe: true)
abstract class $ReviewsLookupIntent {
  /// The product whose reviews are asked for.
  String get id;
}

/// Arguments for the `AlternativesLookup` domain-hub tool (issue #2256).
@ZorphyIntent(replaySafe: true)
abstract class $AlternativesLookupIntent {
  /// The upper price bound an alternative must stay under.
  double? get maxPrice;

  /// The maximum number of alternatives to return.
  int? get limit;
}

/// Arguments for one journalled agent prompt (issue #2256).
///
/// The intent is `replaySafe`, which is what lets the `ZfaSupervisor` replay
/// an uncommitted prompt after a crash instead of surfacing it as interrupted.
@ZorphyIntent(replaySafe: true)
abstract class $AgentPromptIntent {
  /// The prompt text handed to the model.
  String get prompt;
}

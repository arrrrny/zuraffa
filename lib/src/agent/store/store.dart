/// The agent ↔ `ZfaStore` integration surface (issue #2256).
///
/// `ZfaStore` is the single domain hub for product Q&A, reviews and
/// alternatives: the agent reads its facts from the same typed, normalized
/// store the app UI observes, and writes its live session progress back into
/// it as surgical [ZorphyPatch] deltas.
///
/// - [ZfaAgentStoreBinding] — binds a runtime to the store + type registry.
/// - [AgentSessionDocument] / [AgentSessionProjector] — the canonical session
///   document and the `pi`-event → patch projection.
/// - [ProductLookupTool] / [ReviewsLookupTool] / [AlternativesLookupTool] —
///   the domain-hub tools, reading through `ZfaStore.backend<T>()`.
/// - [ToolIngress] — zero-trust `fromWire` validation with [FieldViolation]
///   feedback for malformed model arguments.
/// - [AgentCostBridge] / [AgentCancellationBridge] — cost, cancellation and
///   deadline bridging.
library;

export 'agent_runtime_bridge.dart';
export 'agent_session_document.dart';
export 'agent_session_event.dart';
export 'agent_session_projector.dart';
export 'agent_tool_intents.dart';
export 'tool_ingress.dart';
export 'zfa_agent_store_binding.dart';
export 'zfa_domain_hub.dart';

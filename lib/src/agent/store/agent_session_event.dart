import 'agent_session_document.dart';

/// One streamed agent event, in the shape a `pi`-style runtime emits
/// (issue #2256).
///
/// The projector turns a list of these into a single
/// [ZorphyPatch<AgentSessionDocument>], so a runtime that already speaks
/// `message_update` / `tool_execution_start` / `tool_execution_end` /
/// `turn_end` needs no translation layer of its own.
sealed class AgentSessionEvent {
  /// The zero-based turn this event belongs to.
  int get turn;

  const AgentSessionEvent();
}

/// A `message_update` event: a token or message delta.
final class AgentMessageDelta extends AgentSessionEvent {
  /// Creates a message delta for [turn].
  const AgentMessageDelta({
    required this.role,
    required this.text,
    required this.turn,
  });

  /// The role that produced the message.
  final AgentMessageRole role;

  /// The message text.
  final String text;

  @override
  final int turn;
}

/// A `tool_execution_start` event.
final class AgentToolStart extends AgentSessionEvent {
  /// Creates a tool-start event for [turn].
  const AgentToolStart({required this.toolName, required this.turn});

  /// The tool that started.
  final String toolName;

  @override
  final int turn;
}

/// A `tool_execution_end` event.
final class AgentToolEnd extends AgentSessionEvent {
  /// Creates a tool-end event for [turn].
  const AgentToolEnd({
    required this.toolName,
    required this.outcome,
    required this.turn,
  });

  /// The tool that ended.
  final String toolName;

  /// The call's outcome.
  final ToolCallOutcome outcome;

  @override
  final int turn;
}

/// A `turn_end` event.
final class AgentTurnEnd extends AgentSessionEvent {
  /// Creates a turn-end event for [turn].
  const AgentTurnEnd({required this.turn});

  @override
  final int turn;
}

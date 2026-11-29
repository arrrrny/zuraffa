import 'package:zorphy_annotation/zorphy_annotation.dart';

import 'agent_session_document.dart';
import 'agent_session_event.dart';

/// Projects agent runtime events into [ZorphyPatch] deltas over an
/// [AgentSessionDocument] (issue #2256).
///
/// This is the seam that makes [ZfaStore] the single source of truth for a
/// live agent session: the runtime keeps emitting its `pi`-style events, and
/// the projector folds each batch into ONE surgical patch whose `toWire()`
/// names exactly the fields the batch touched — so a reactive view rebuilds
/// only those, and a remote `ZfaLink` inspector ships only those.
///
/// ```dart
/// final patch = AgentSessionProjector.project(sessionId, events);
/// if (patch.isNotEmpty) store.applyPatch(sessionId, patch);
/// ```
abstract final class AgentSessionProjector {
  /// Folds [events] into a single patch for the session [sessionId].
  ///
  /// [base] is the session as currently stored, when the caller holds it. A
  /// message delta APPENDS to [base]'s transcript and a tool start APPENDS to
  /// [base]'s calls, so a runtime that flushes each batch as its own patch
  /// preserves the transcript and the tool history across flushes instead of
  /// leaving only the latest batch. Omit [base] for the first flush (or when
  /// the prior state is unknown), where the batch is the whole history.
  ///
  /// An empty [events] list yields the neutral (empty) patch, so a runtime
  /// that emits nothing between two flushes writes nothing to the store.
  static ZorphyPatch<AgentSessionDocument> project(
    String sessionId,
    List<AgentSessionEvent> events, {
    AgentSessionDocument? base,
  }) {
    final messages = <AgentMessage>[...?base?.messages];
    final toolCalls = <AgentToolCall>[...?base?.toolCalls];
    var turns = base?.turns ?? 0;
    var status = base?.status ?? AgentSessionStatus.idle;
    var activeTool = base?.activeTool;

    var touchesMessages = false;
    var touchesToolCalls = false;
    var touchesTurns = false;
    var touchesStatus = false;
    var touchesActiveTool = false;

    for (final event in events) {
      switch (event) {
        case AgentMessageDelta(:final role, :final text, :final turn):
          messages.add(
            AgentMessage.fromTrusted(role: role, text: text, turn: turn),
          );
          touchesMessages = true;
          status = AgentSessionStatus.running;
          touchesStatus = true;
        case AgentToolStart(:final toolName, :final turn):
          toolCalls.add(AgentToolCall.fromTrusted(name: toolName, turn: turn));
          touchesToolCalls = true;
          activeTool = toolName;
          touchesActiveTool = true;
          status = AgentSessionStatus.running;
          touchesStatus = true;
        case AgentToolEnd(:final toolName, :final outcome, :final turn):
          final completed = AgentToolCall.fromTrusted(
            name: toolName,
            turn: turn,
            outcome: outcome,
            summary: outcome.summary,
          );
          final index = toolCalls.lastIndexWhere(
            (call) => call.name == toolName && call.turn == turn,
          );
          if (index >= 0) {
            toolCalls[index] = completed;
          } else {
            toolCalls.add(completed);
          }
          touchesToolCalls = true;
          activeTool = null;
          touchesActiveTool = true;
        case AgentTurnEnd(:final turn):
          status = AgentSessionStatus.idle;
          touchesStatus = true;
          activeTool = null;
          touchesActiveTool = true;
          // The turn number is zero-based, so the completed-turn count is
          // `turn + 1`; carry the prior count forward when the stream is not
          // contiguous so a late event never lowers it.
          if (turn + 1 > turns) turns = turn + 1;
          touchesTurns = true;
      }
    }

    var patch = AgentSessionDocumentPatch();
    if (touchesStatus) patch = patch.withStatus(status);
    if (touchesMessages) {
      patch = patch.withMessages(List<AgentMessage>.unmodifiable(messages));
    }
    if (touchesToolCalls) {
      patch = patch.withToolCalls(List<AgentToolCall>.unmodifiable(toolCalls));
    }
    if (touchesActiveTool) patch = patch.withActiveTool(activeTool);
    if (touchesTurns) patch = patch.withTurns(turns);
    return patch;
  }

  /// The patch for a single `message_update` [delta].
  ///
  /// Pass [base] (the stored session) to append to the existing transcript.
  static ZorphyPatch<AgentSessionDocument> messageDelta(
    String sessionId,
    AgentMessageDelta delta, {
    AgentSessionDocument? base,
  }) => project(sessionId, [delta], base: base);

  /// The patch for a single `tool_execution_start` event.
  static ZorphyPatch<AgentSessionDocument> toolStart(
    String sessionId,
    String toolName,
    int turn, {
    AgentSessionDocument? base,
  }) => project(sessionId, [
    AgentToolStart(toolName: toolName, turn: turn),
  ], base: base);

  /// The patch for a single `tool_execution_end` event.
  static ZorphyPatch<AgentSessionDocument> toolEnd(
    String sessionId,
    String toolName,
    ToolCallOutcome outcome,
    int turn, {
    AgentSessionDocument? base,
  }) => project(sessionId, [
    AgentToolEnd(toolName: toolName, outcome: outcome, turn: turn),
  ], base: base);

  /// The patch for a single `turn_end` event.
  static ZorphyPatch<AgentSessionDocument> turnEnd(
    String sessionId,
    int turn, {
    AgentSessionDocument? base,
  }) => project(sessionId, [AgentTurnEnd(turn: turn)], base: base);
}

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
/// store.applyPatch(sessionId, patch);
/// ```
abstract final class AgentSessionProjector {
  /// Folds [events] into a single patch for the session [sessionId].
  ///
  /// An empty [events] list yields the neutral (empty) patch, so a runtime
  /// that emits nothing between two flushes writes nothing to the store.
  static ZorphyPatch<AgentSessionDocument> project(
    String sessionId,
    List<AgentSessionEvent> events,
  ) {
    var patch = AgentSessionDocumentPatch();
    for (final event in events) {
      patch = _apply(patch, event);
    }
    return patch;
  }

  /// The patch for a single `message_update` [delta].
  static ZorphyPatch<AgentSessionDocument> messageDelta(
    String sessionId,
    AgentMessageDelta delta,
  ) => project(sessionId, [delta]);

  /// The patch for a single `tool_execution_start` event.
  static ZorphyPatch<AgentSessionDocument> toolStart(
    String sessionId,
    String toolName,
    int turn,
  ) => project(sessionId, [AgentToolStart(toolName: toolName, turn: turn)]);

  /// The patch for a single `tool_execution_end` event.
  static ZorphyPatch<AgentSessionDocument> toolEnd(
    String sessionId,
    String toolName,
    ToolCallOutcome outcome,
    int turn,
  ) => project(sessionId, [
    AgentToolEnd(toolName: toolName, outcome: outcome, turn: turn),
  ]);

  /// The patch for a single `turn_end` event.
  static ZorphyPatch<AgentSessionDocument> turnEnd(
    String sessionId,
    int turn,
  ) => project(sessionId, [AgentTurnEnd(turn: turn)]);

  static AgentSessionDocumentPatch _apply(
    AgentSessionDocumentPatch patch,
    AgentSessionEvent event,
  ) {
    switch (event) {
      case AgentMessageDelta(:final role, :final text, :final turn):
        return patch.withStatus(AgentSessionStatus.running).withMessages(
          <AgentMessage>[
            AgentMessage.fromTrusted(role: role, text: text, turn: turn),
          ],
        );
      case AgentToolStart(:final toolName, :final turn):
        return patch
            .withStatus(AgentSessionStatus.running)
            .withActiveTool(toolName)
            .withToolCalls(<AgentToolCall>[
              AgentToolCall.fromTrusted(name: toolName, turn: turn),
            ]);
      case AgentToolEnd(:final toolName, :final outcome, :final turn):
        return patch.withActiveTool(null).withToolCalls(<AgentToolCall>[
          AgentToolCall.fromTrusted(
            name: toolName,
            turn: turn,
            outcome: outcome,
            summary: outcome.summary,
          ),
        ]);
      case AgentTurnEnd():
        return patch.withStatus(AgentSessionStatus.idle).withTurns(1);
    }
  }
}

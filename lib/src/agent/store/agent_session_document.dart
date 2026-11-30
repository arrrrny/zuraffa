import 'package:zorphy_annotation/zorphy_annotation.dart';

part 'agent_session_document.zorphy.dart';

/// The lifecycle status of an agent session projected into the store
/// (issue #2256).
enum AgentSessionStatus {
  /// No turn is in flight.
  idle,

  /// A turn is streaming tokens or executing tools.
  running,
}

/// Who produced one message in an agent session.
enum AgentMessageRole {
  /// The user's prompt.
  user,

  /// The assistant's streamed answer.
  assistant,

  /// A tool result surfaced back into the transcript.
  tool,
}

/// One message in an agent session transcript (issue #2256).
@ZorphyValue()
abstract class $AgentMessage {
  /// The role that produced the message.
  AgentMessageRole get role;

  /// The message text.
  String get text;

  /// The zero-based turn the message belongs to.
  int get turn;
}

/// The outcome of one tool call projected into the session (issue #2256).
@ZorphyValue()
abstract class $ToolCallOutcome {
  /// Whether the tool call succeeded.
  bool get ok;

  /// A short, human-readable summary of the result.
  String get summary;
}

/// One tool call recorded on the session (issue #2256).
@ZorphyValue()
abstract class $AgentToolCall {
  /// The tool name.
  String get name;

  /// The zero-based turn the call belongs to.
  int get turn;

  /// The call's outcome, or `null` while the tool is still running.
  $ToolCallOutcome? get outcome;

  /// A short summary of the result once the call has ended.
  String? get summary;
}

/// The canonical agent session document held in [ZfaStore] (issue #2256).
///
/// The agent runtime projects its `pi`-style event stream
/// (`message_update`, `tool_execution_start/end`, `turn_end`) into
/// [ZorphyPatch] deltas over THIS document, so the UI, the TUI and a remote
/// `ZfaLink` inspector observe live token and tool progress through surgical
/// rebuilds instead of a parallel, ad-hoc session buffer.
@ZorphyEntity(principalKey: #id)
abstract class $AgentSessionDocument {
  /// The session's stable identity.
  String get id;

  /// The session's lifecycle status.
  AgentSessionStatus get status;

  /// The transcript so far, in arrival order.
  List<$AgentMessage>? get messages;

  /// The tool calls recorded so far, in arrival order.
  List<$AgentToolCall>? get toolCalls;

  /// The name of the tool currently executing, or `null` when none is.
  String? get activeTool;

  /// The number of completed turns.
  int? get turns;
}

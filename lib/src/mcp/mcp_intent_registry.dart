// MCP runtime bridge — registered `@ZorphyIntent` dispatch (ZFA-016, #2164).
//
// The MCP server is a JSON-RPC boundary: an untrusted client sends a tool name
// and a bag of arguments. [McpIntentRegistry] is the typed seam that turns that
// bag into a validated intent and runs it through the matching [UseCase]:
//
//   1. the arguments are decoded through the intent's `fromWire` — the SAME
//      trust boundary the wire transports use — so a malformed payload is
//      rejected BEFORE any use case runs;
//   2. a valid intent is executed under a fresh [ZfaContext] rooted for the
//      `mcp` operation, and the [Result] is handed back on one channel.
//
// Nothing is auto-exposed: a tool exists only because app code registered it
// here (the issue #2046 posture). A malformed payload never throws across the
// boundary — it comes back as a rejection on the [McpIntentOutcome].

import 'dart:io';

import 'package:zuraffa_core/zuraffa_core.dart';
// ignore: implementation_imports — UseCase is kernel-internal (domain UseCase owns the public name).
import 'package:zuraffa_core/src/core/usecase/usecase.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';

/// Decodes an intent from the untrusted `tools/call` arguments.
///
/// This is the intent's `fromWire` trust boundary (typically a tear-off like
/// `GreetIntent.fromWire`): it throws on a malformed payload and never returns
/// a half-built intent.
typedef McpIntentDecode<I extends ZorphyIntentBase> =
    I Function(Map<String, Object?> arguments);

/// The outcome of an [McpIntentRegistry.dispatch].
///
/// One of three shapes, read through [known] / [accepted]:
///   * unknown tool — [known] is `false`;
///   * malformed payload — [known] is `true`, [accepted] is `false`, and
///     [rejection] carries the decoder's message;
///   * dispatched — [known] and [accepted] are `true`, [intent] is the decoded
///     intent and [result] is the use case's [Result].
final class McpIntentOutcome {
  const McpIntentOutcome._({
    required this.known,
    required this.accepted,
    this.intent,
    this.result,
    this.rejection,
  });

  /// The tool name was not registered.
  const McpIntentOutcome.unknown() : this._(known: false, accepted: false);

  /// The payload failed `fromWire` decoding; [rejection] names why.
  const McpIntentOutcome.rejected(String reason)
    : this._(known: true, accepted: false, rejection: reason);

  /// The intent decoded and the use case ran; [result] is its outcome.
  const McpIntentOutcome.dispatched(
    ZorphyIntentBase intent,
    Result<Object?, AppFailure> result,
  ) : this._(known: true, accepted: true, intent: intent, result: result);

  /// Whether a tool with this name is registered.
  final bool known;

  /// Whether the payload decoded and the use case ran.
  final bool accepted;

  /// The decoded intent (set only when [accepted]).
  final ZorphyIntentBase? intent;

  /// The use case's result (set only when [accepted]).
  final Result<Object?, AppFailure>? result;

  /// The decode failure message (set only when [known] && ![accepted]).
  final String? rejection;

  @override
  String toString() => accepted
      ? 'McpIntentOutcome(dispatched: ${intent?.runtimeType})'
      : known
      ? 'McpIntentOutcome(rejected: $rejection)'
      : 'McpIntentOutcome(unknown)';
}

/// A registry of `@ZorphyIntent` tools the MCP server exposes.
///
/// The [McpSchema] builders in the example come from
/// `src/core/module/mcp_usecase_tool.dart`; import it alongside this library
/// when building an `inputSchema`.
///
/// ```dart
/// final registry = McpIntentRegistry()
///   ..register<GreetIntent, String>(
///     name: 'greet',
///     description: 'Greets the named user.',
///     inputSchema: McpSchema.object(
///       properties: {'name': McpSchema.string()},
///       required: ['name'],
///     ),
///     useCase: GreetUseCase(),
///     decode: GreetIntent.fromWire,
///   );
///
/// final outcome = await registry.dispatch('greet', {'name': 'world'});
/// ```
final class McpIntentRegistry {
  final Map<String, _RegisteredIntent> _tools = <String, _RegisteredIntent>{};

  /// Registers a tool that decodes [decode] into intent `I` and runs it on
  /// [useCase]. Re-registering the same [name] replaces the prior registration
  /// (last write wins) so a rebuilt graph can re-wire a tool.
  void register<I extends ZorphyIntentBase, O>({
    required String name,
    required String description,
    required Map<String, Object?> inputSchema,
    required UseCase<I, O> useCase,
    required McpIntentDecode<I> decode,
  }) {
    _tools[name] = _RegisteredIntent(
      name: name,
      description: description,
      inputSchema: inputSchema,
      decode: (args) => decode(args),
      run: (intent, ctx) => useCase.call(intent as I, ctx),
    );
  }

  /// Whether a tool named [name] is registered.
  bool isRegistered(String name) => _tools.containsKey(name);

  /// The registered tool names, in registration order.
  Iterable<String> get names => _tools.keys;

  /// The MCP `tools/list` definitions for every registered tool.
  List<Map<String, Object?>> toolDefinitions() => [
    for (final tool in _tools.values)
      {
        'name': tool.name,
        'description': tool.description,
        'inputSchema': tool.inputSchema,
      },
  ];

  /// Decode [arguments] for the tool named [name] and, when valid, run it.
  ///
  /// A malformed payload is rejected cleanly (never thrown); an unknown tool is
  /// reported as such. The use case runs under a fresh root context tagged for
  /// the `mcp` operation.
  Future<McpIntentOutcome> dispatch(
    String name,
    Map<String, Object?> arguments,
  ) async {
    final tool = _tools[name];
    if (tool == null) return const McpIntentOutcome.unknown();

    final ZorphyIntentBase intent;
    try {
      intent = tool.decode(arguments);
    } catch (e, stackTrace) {
      // The client is untrusted: the rejection stays a STABLE message that
      // never echoes the decoder's exception (its text can embed payload
      // field names/values), while the detail goes to the server's log.
      stderr.writeln(
        '[mcp-intent] "$name" rejected a malformed payload: $e\n$stackTrace',
      );
      return McpIntentOutcome.rejected('Invalid arguments for "$name"');
    }

    final context = ZfaContext.root().childSpan(operation: 'mcp');
    final result = await tool.run(intent, context);
    return McpIntentOutcome.dispatched(intent, result);
  }
}

/// The type-erased registration the registry stores per tool name.
final class _RegisteredIntent {
  const _RegisteredIntent({
    required this.name,
    required this.description,
    required this.inputSchema,
    required this.decode,
    required this.run,
  });

  final String name;
  final String description;
  final Map<String, Object?> inputSchema;
  final ZorphyIntentBase Function(Map<String, Object?>) decode;
  final Future<Result<Object?, AppFailure>> Function(
    ZorphyIntentBase,
    ZfaContext,
  )
  run;
}

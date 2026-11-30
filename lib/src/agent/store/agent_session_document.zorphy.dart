part of 'agent_session_document.dart';

// ignore_for_file: UNNECESSARY_CAST
// ignore_for_file: type=lint
final class _ZorphyCopyWithSentinel {
  const _ZorphyCopyWithSentinel();
}

const Object _sentinel = _ZorphyCopyWithSentinel();

final class AgentMessage implements ZorphyValueBase {
  const AgentMessage.fromTrusted({
    required this.role,
    required this.text,
    required this.turn,
  });

  final AgentMessageRole role;

  final String text;

  final int turn;

  static const AgentMessageLenses lenses = AgentMessageLenses();

  AgentMessage copyWith({AgentMessageRole? role, String? text, int? turn}) {
    return AgentMessage.fromTrusted(
      role: role ?? this.role,
      text: text ?? this.text,
      turn: turn ?? this.turn,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AgentMessage &&
        this.role == other.role &&
        this.text == other.text &&
        this.turn == other.turn;
  }

  @override
  int get hashCode => Object.hashAll([role, text, turn]);

  @override
  String toString() => 'AgentMessage(role: $role, text: $text, turn: $turn)';

  static ZorphyBoundaryResult<AgentMessage> fromWire(Map<String, Object?> raw) {
    final violations = <FieldViolation>[];
    final Object? raw_role = raw['role'];
    AgentMessageRole? _role;
    _role = ZorphyPatchWire.enumByName<AgentMessageRole>(
      AgentMessageRole.values,
      raw_role,
      '/role',
      violations,
    );
    final Object? raw_text = raw['text'];
    String? _text;
    _text = _boundaryAs<String>(raw_text, '/text', violations);
    final Object? raw_turn = raw['turn'];
    int? _turn;
    _turn = _boundaryAs<int>(raw_turn, '/turn', violations);
    if (violations.isNotEmpty) {
      return BoundaryErr<AgentMessage>(
        targetType: 'AgentMessage',
        violations: violations,
      );
    }
    return BoundaryOk<AgentMessage>(
      AgentMessage.fromTrusted(role: _role!, text: _text!, turn: _turn!),
    );
  }

  Map<String, Object?> toWire() {
    final map = <String, Object?>{};
    map['role'] = this.role.name;
    map['text'] = this.text;
    map['turn'] = this.turn;
    return map;
  }

  static ZorphyBoundaryResult<AgentMessage> fromJson(
    Map<String, dynamic> json,
  ) {
    return AgentMessage.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [AgentMessage].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<AgentMessage, Object?>? resolvePath(String pointer) {
    return switch (pointer) {
      '/role' => ZorphyLens<AgentMessage, Object?>(
        path: '/role',
        get: (root) => root.role,
        set: (root, value) => root.copyWith(role: value as AgentMessageRole),
      ),
      '/text' => ZorphyLens<AgentMessage, Object?>(
        path: '/text',
        get: (root) => root.text,
        set: (root, value) => root.copyWith(text: value as String),
      ),
      '/turn' => ZorphyLens<AgentMessage, Object?>(
        path: '/turn',
        get: (root) => root.turn,
        set: (root, value) => root.copyWith(turn: value as int),
      ),
      _ => null,
    };
  }
}

class AgentMessageMockData {
  AgentMessageMockData._();

  static AgentMessage single({int seed = 0}) {
    return AgentMessage.fromTrusted(
      role: AgentMessageRole.values[seed % AgentMessageRole.values.length],
      text: 'text-${seed}',
      turn: seed % 97 + 837,
    );
  }

  static List<AgentMessage> list({int count = 10}) {
    return List<AgentMessage>.generate(count, (index) => single(seed: index));
  }
}

final class ToolCallOutcome implements ZorphyValueBase {
  const ToolCallOutcome.fromTrusted({required this.ok, required this.summary});

  final bool ok;

  final String summary;

  static const ToolCallOutcomeLenses lenses = ToolCallOutcomeLenses();

  ToolCallOutcome copyWith({bool? ok, String? summary}) {
    return ToolCallOutcome.fromTrusted(
      ok: ok ?? this.ok,
      summary: summary ?? this.summary,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ToolCallOutcome &&
        this.ok == other.ok &&
        this.summary == other.summary;
  }

  @override
  int get hashCode => Object.hashAll([ok, summary]);

  @override
  String toString() => 'ToolCallOutcome(ok: $ok, summary: $summary)';

  static ZorphyBoundaryResult<ToolCallOutcome> fromWire(
    Map<String, Object?> raw,
  ) {
    final violations = <FieldViolation>[];
    final Object? raw_ok = raw['ok'];
    bool? _ok;
    _ok = _boundaryAs<bool>(raw_ok, '/ok', violations);
    final Object? raw_summary = raw['summary'];
    String? _summary;
    _summary = _boundaryAs<String>(raw_summary, '/summary', violations);
    if (violations.isNotEmpty) {
      return BoundaryErr<ToolCallOutcome>(
        targetType: 'ToolCallOutcome',
        violations: violations,
      );
    }
    return BoundaryOk<ToolCallOutcome>(
      ToolCallOutcome.fromTrusted(ok: _ok!, summary: _summary!),
    );
  }

  Map<String, Object?> toWire() {
    final map = <String, Object?>{};
    map['ok'] = this.ok;
    map['summary'] = this.summary;
    return map;
  }

  static ZorphyBoundaryResult<ToolCallOutcome> fromJson(
    Map<String, dynamic> json,
  ) {
    return ToolCallOutcome.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [ToolCallOutcome].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<ToolCallOutcome, Object?>? resolvePath(String pointer) {
    return switch (pointer) {
      '/ok' => ZorphyLens<ToolCallOutcome, Object?>(
        path: '/ok',
        get: (root) => root.ok,
        set: (root, value) => root.copyWith(ok: value as bool),
      ),
      '/summary' => ZorphyLens<ToolCallOutcome, Object?>(
        path: '/summary',
        get: (root) => root.summary,
        set: (root, value) => root.copyWith(summary: value as String),
      ),
      _ => null,
    };
  }
}

class ToolCallOutcomeMockData {
  ToolCallOutcomeMockData._();

  static ToolCallOutcome single({int seed = 0}) {
    return ToolCallOutcome.fromTrusted(
      ok: (seed + 548) % 2 == 0,
      summary: 'summary-${seed}',
    );
  }

  static List<ToolCallOutcome> list({int count = 10}) {
    return List<ToolCallOutcome>.generate(
      count,
      (index) => single(seed: index),
    );
  }
}

final class AgentToolCall implements ZorphyValueBase {
  const AgentToolCall.fromTrusted({
    required this.name,
    required this.turn,
    this.outcome,
    this.summary,
  });

  final String name;

  final int turn;

  final ToolCallOutcome? outcome;

  final String? summary;

  static const AgentToolCallLenses lenses = AgentToolCallLenses();

  AgentToolCall copyWith({
    String? name,
    int? turn,
    Object? outcome = _sentinel,
    Object? summary = _sentinel,
  }) {
    return AgentToolCall.fromTrusted(
      name: name ?? this.name,
      turn: turn ?? this.turn,
      outcome: identical(outcome, _sentinel)
          ? this.outcome
          : outcome as ToolCallOutcome?,
      summary: identical(summary, _sentinel)
          ? this.summary
          : summary as String?,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AgentToolCall &&
        this.name == other.name &&
        this.turn == other.turn &&
        this.outcome == other.outcome &&
        this.summary == other.summary;
  }

  @override
  int get hashCode => Object.hashAll([name, turn, outcome, summary]);

  @override
  String toString() =>
      'AgentToolCall(name: $name, turn: $turn, outcome: $outcome, summary: $summary)';

  static ZorphyBoundaryResult<AgentToolCall> fromWire(
    Map<String, Object?> raw,
  ) {
    final violations = <FieldViolation>[];
    final Object? raw_name = raw['name'];
    String? _name;
    _name = _boundaryAs<String>(raw_name, '/name', violations);
    final Object? raw_turn = raw['turn'];
    int? _turn;
    _turn = _boundaryAs<int>(raw_turn, '/turn', violations);
    final Object? raw_outcome = raw['outcome'];
    ToolCallOutcome? _outcome;
    if (raw_outcome != null) {
      final map_outcome = _boundaryObject(raw_outcome, '/outcome', violations);
      if (map_outcome != null) {
        ToolCallOutcome.fromWire(map_outcome).fold(
          (value) {
            _outcome = value;
          },
          (error) =>
              violations.addAll(_boundaryPrefix(error.violations, '/outcome')),
        );
      }
    }
    final Object? raw_summary = raw['summary'];
    String? _summary;
    if (raw_summary != null) {
      _summary = _boundaryAs<String>(raw_summary, '/summary', violations);
    }
    if (violations.isNotEmpty) {
      return BoundaryErr<AgentToolCall>(
        targetType: 'AgentToolCall',
        violations: violations,
      );
    }
    return BoundaryOk<AgentToolCall>(
      AgentToolCall.fromTrusted(
        name: _name!,
        turn: _turn!,
        outcome: _outcome,
        summary: _summary,
      ),
    );
  }

  Map<String, Object?> toWire() {
    final map = <String, Object?>{};
    map['name'] = this.name;
    map['turn'] = this.turn;
    final _outcome = this.outcome;
    if (_outcome != null) {
      map['outcome'] = _outcome.toWire();
    }
    final _summary = this.summary;
    if (_summary != null) {
      map['summary'] = _summary;
    }
    return map;
  }

  static ZorphyBoundaryResult<AgentToolCall> fromJson(
    Map<String, dynamic> json,
  ) {
    return AgentToolCall.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [AgentToolCall].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<AgentToolCall, Object?>? resolvePath(String pointer) {
    return switch (pointer) {
      '/name' => ZorphyLens<AgentToolCall, Object?>(
        path: '/name',
        get: (root) => root.name,
        set: (root, value) => root.copyWith(name: value as String),
      ),
      '/turn' => ZorphyLens<AgentToolCall, Object?>(
        path: '/turn',
        get: (root) => root.turn,
        set: (root, value) => root.copyWith(turn: value as int),
      ),
      '/outcome' => ZorphyLens<AgentToolCall, Object?>(
        path: '/outcome',
        get: (root) => root.outcome,
        set: (root, value) => root.copyWith(outcome: value as ToolCallOutcome?),
      ),
      '/summary' => ZorphyLens<AgentToolCall, Object?>(
        path: '/summary',
        get: (root) => root.summary,
        set: (root, value) => root.copyWith(summary: value as String?),
      ),
      _ => null,
    };
  }
}

class AgentToolCallMockData {
  AgentToolCallMockData._();

  static AgentToolCall single({int seed = 0}) {
    return AgentToolCall.fromTrusted(
      name: 'name-${seed}',
      turn: seed % 97 + 837,
      summary: 'summary-${seed}',
    );
  }

  static List<AgentToolCall> list({int count = 10}) {
    return List<AgentToolCall>.generate(count, (index) => single(seed: index));
  }
}

final class AgentSessionDocument implements ZorphyEntityBase<String> {
  AgentSessionDocument.fromTrusted({
    required this.id,
    required this.status,
    List<AgentMessage>? messages,
    List<AgentToolCall>? toolCalls,
    this.activeTool,
    this.turns,
  }) : messages = messages == null ? null : List<AgentMessage>.of(messages),
       toolCalls = toolCalls == null ? null : List<AgentToolCall>.of(toolCalls);

  final String id;

  final AgentSessionStatus status;

  final List<AgentMessage>? messages;

  final List<AgentToolCall>? toolCalls;

  final String? activeTool;

  final int? turns;

  static const AgentSessionDocumentLenses lenses = AgentSessionDocumentLenses();

  static const ZorphyEntityDescriptor<AgentSessionDocument> descriptor =
      _AgentSessionDocumentDescriptor._();

  AgentSessionDocument copyWith({
    String? id,
    AgentSessionStatus? status,
    Object? messages = _sentinel,
    Object? toolCalls = _sentinel,
    Object? activeTool = _sentinel,
    Object? turns = _sentinel,
  }) {
    return AgentSessionDocument.fromTrusted(
      id: id ?? this.id,
      status: status ?? this.status,
      messages: identical(messages, _sentinel)
          ? this.messages
          : messages as List<AgentMessage>?,
      toolCalls: identical(toolCalls, _sentinel)
          ? this.toolCalls
          : toolCalls as List<AgentToolCall>?,
      activeTool: identical(activeTool, _sentinel)
          ? this.activeTool
          : activeTool as String?,
      turns: identical(turns, _sentinel) ? this.turns : turns as int?,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AgentSessionDocument &&
        this.id == other.id &&
        this.status == other.status &&
        ZorphyCollections.equals(this.messages, other.messages) &&
        ZorphyCollections.equals(this.toolCalls, other.toolCalls) &&
        this.activeTool == other.activeTool &&
        this.turns == other.turns;
  }

  @override
  int get hashCode => Object.hashAll([
    id,
    status,
    ZorphyCollections.hash(messages),
    ZorphyCollections.hash(toolCalls),
    activeTool,
    turns,
  ]);

  @override
  String toString() =>
      'AgentSessionDocument(id: $id, status: $status, messages: $messages, toolCalls: $toolCalls, activeTool: $activeTool, turns: $turns)';

  String get principalKey => id;

  static ZorphyBoundaryResult<AgentSessionDocument> fromWire(
    Map<String, Object?> raw,
  ) {
    final violations = <FieldViolation>[];
    final Object? raw_id = raw['id'];
    String? _id;
    _id = _boundaryAs<String>(raw_id, '/id', violations);
    final Object? raw_status = raw['status'];
    AgentSessionStatus? _status;
    _status = ZorphyPatchWire.enumByName<AgentSessionStatus>(
      AgentSessionStatus.values,
      raw_status,
      '/status',
      violations,
    );
    final Object? raw_messages = raw['messages'];
    List<AgentMessage>? _messages;
    if (raw_messages != null) {
      final list_messages = _boundaryList(
        raw_messages,
        '/messages',
        violations,
      );
      if (list_messages != null) {
        final decoded_messages = <AgentMessage>[];
        for (var i = 0; i < list_messages.length; i++) {
          final path_messages = '/messages' + '[$i]';
          final element_messages = _boundaryObject(
            list_messages[i],
            path_messages,
            violations,
          );
          if (element_messages != null) {
            AgentMessage.fromWire(element_messages).fold(
              (value) => decoded_messages.add(value),
              (error) => violations.addAll(
                _boundaryPrefix(error.violations, path_messages),
              ),
            );
          }
        }
        _messages = decoded_messages;
      }
    }
    final Object? raw_toolCalls = raw['toolCalls'];
    List<AgentToolCall>? _toolCalls;
    if (raw_toolCalls != null) {
      final list_toolCalls = _boundaryList(
        raw_toolCalls,
        '/toolCalls',
        violations,
      );
      if (list_toolCalls != null) {
        final decoded_toolCalls = <AgentToolCall>[];
        for (var i = 0; i < list_toolCalls.length; i++) {
          final path_toolCalls = '/toolCalls' + '[$i]';
          final element_toolCalls = _boundaryObject(
            list_toolCalls[i],
            path_toolCalls,
            violations,
          );
          if (element_toolCalls != null) {
            AgentToolCall.fromWire(element_toolCalls).fold(
              (value) => decoded_toolCalls.add(value),
              (error) => violations.addAll(
                _boundaryPrefix(error.violations, path_toolCalls),
              ),
            );
          }
        }
        _toolCalls = decoded_toolCalls;
      }
    }
    final Object? raw_activeTool = raw['activeTool'];
    String? _activeTool;
    if (raw_activeTool != null) {
      _activeTool = _boundaryAs<String>(
        raw_activeTool,
        '/activeTool',
        violations,
      );
    }
    final Object? raw_turns = raw['turns'];
    int? _turns;
    if (raw_turns != null) {
      _turns = _boundaryAs<int>(raw_turns, '/turns', violations);
    }
    if (violations.isNotEmpty) {
      return BoundaryErr<AgentSessionDocument>(
        targetType: 'AgentSessionDocument',
        violations: violations,
      );
    }
    return BoundaryOk<AgentSessionDocument>(
      AgentSessionDocument.fromTrusted(
        id: _id!,
        status: _status!,
        messages: _messages,
        toolCalls: _toolCalls,
        activeTool: _activeTool,
        turns: _turns,
      ),
    );
  }

  Map<String, Object?> toWire() {
    final map = <String, Object?>{};
    map['id'] = this.id;
    map['status'] = this.status.name;
    final _messages = this.messages;
    if (_messages != null) {
      map['messages'] = _messages.map((e) => e.toWire()).toList();
    }
    final _toolCalls = this.toolCalls;
    if (_toolCalls != null) {
      map['toolCalls'] = _toolCalls.map((e) => e.toWire()).toList();
    }
    final _activeTool = this.activeTool;
    if (_activeTool != null) {
      map['activeTool'] = _activeTool;
    }
    final _turns = this.turns;
    if (_turns != null) {
      map['turns'] = _turns;
    }
    return map;
  }

  static ZorphyBoundaryResult<AgentSessionDocument> fromJson(
    Map<String, dynamic> json,
  ) {
    return AgentSessionDocument.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [AgentSessionDocument].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<AgentSessionDocument, Object?>? resolvePath(
    String pointer,
  ) {
    return switch (pointer) {
      '/id' => ZorphyLens<AgentSessionDocument, Object?>(
        path: '/id',
        get: (root) => root.id,
        set: (root, value) => root.copyWith(id: value as String),
      ),
      '/status' => ZorphyLens<AgentSessionDocument, Object?>(
        path: '/status',
        get: (root) => root.status,
        set: (root, value) =>
            root.copyWith(status: value as AgentSessionStatus),
      ),
      '/messages' => ZorphyLens<AgentSessionDocument, Object?>(
        path: '/messages',
        get: (root) => root.messages,
        set: (root, value) =>
            root.copyWith(messages: value as List<AgentMessage>?),
      ),
      '/toolCalls' => ZorphyLens<AgentSessionDocument, Object?>(
        path: '/toolCalls',
        get: (root) => root.toolCalls,
        set: (root, value) =>
            root.copyWith(toolCalls: value as List<AgentToolCall>?),
      ),
      '/activeTool' => ZorphyLens<AgentSessionDocument, Object?>(
        path: '/activeTool',
        get: (root) => root.activeTool,
        set: (root, value) => root.copyWith(activeTool: value as String?),
      ),
      '/turns' => ZorphyLens<AgentSessionDocument, Object?>(
        path: '/turns',
        get: (root) => root.turns,
        set: (root, value) => root.copyWith(turns: value as int?),
      ),
      _ => null,
    };
  }
}

final class AgentSessionDocumentPatch
    implements ZorphyPatch<AgentSessionDocument> {
  AgentSessionDocumentPatch({
    PatchValue<String> id = const PatchValue.unchanged(),
    PatchValue<AgentSessionStatus> status = const PatchValue.unchanged(),
    PatchValue<List<AgentMessage>?> messages = const PatchValue.unchanged(),
    PatchValue<List<AgentToolCall>?> toolCalls = const PatchValue.unchanged(),
    PatchValue<String?> activeTool = const PatchValue.unchanged(),
    PatchValue<int?> turns = const PatchValue.unchanged(),
  }) : id = id,
       status = status,
       messages = messages,
       toolCalls = toolCalls,
       activeTool = activeTool,
       turns = turns;

  final PatchValue<String> id;

  final PatchValue<AgentSessionStatus> status;

  final PatchValue<List<AgentMessage>?> messages;

  final PatchValue<List<AgentToolCall>?> toolCalls;

  final PatchValue<String?> activeTool;

  final PatchValue<int?> turns;

  AgentSessionDocumentPatch withId(String value) {
    return AgentSessionDocumentPatch(
      id: PatchValue.set(value),
      status: this.status,
      messages: this.messages,
      toolCalls: this.toolCalls,
      activeTool: this.activeTool,
      turns: this.turns,
    );
  }

  AgentSessionDocumentPatch withStatus(AgentSessionStatus value) {
    return AgentSessionDocumentPatch(
      id: this.id,
      status: PatchValue.set(value),
      messages: this.messages,
      toolCalls: this.toolCalls,
      activeTool: this.activeTool,
      turns: this.turns,
    );
  }

  AgentSessionDocumentPatch withMessages(List<AgentMessage>? value) {
    return AgentSessionDocumentPatch(
      id: this.id,
      status: this.status,
      messages: PatchValue.set(value),
      toolCalls: this.toolCalls,
      activeTool: this.activeTool,
      turns: this.turns,
    );
  }

  AgentSessionDocumentPatch withToolCalls(List<AgentToolCall>? value) {
    return AgentSessionDocumentPatch(
      id: this.id,
      status: this.status,
      messages: this.messages,
      toolCalls: PatchValue.set(value),
      activeTool: this.activeTool,
      turns: this.turns,
    );
  }

  AgentSessionDocumentPatch withActiveTool(String? value) {
    return AgentSessionDocumentPatch(
      id: this.id,
      status: this.status,
      messages: this.messages,
      toolCalls: this.toolCalls,
      activeTool: PatchValue.set(value),
      turns: this.turns,
    );
  }

  AgentSessionDocumentPatch withTurns(int? value) {
    return AgentSessionDocumentPatch(
      id: this.id,
      status: this.status,
      messages: this.messages,
      toolCalls: this.toolCalls,
      activeTool: this.activeTool,
      turns: PatchValue.set(value),
    );
  }

  @override
  bool get isEmpty {
    return id.isUnchanged &&
        status.isUnchanged &&
        messages.isUnchanged &&
        toolCalls.isUnchanged &&
        activeTool.isUnchanged &&
        turns.isUnchanged;
  }

  @override
  bool get isNotEmpty {
    return !isEmpty;
  }

  @override
  AgentSessionDocument apply(covariant AgentSessionDocument target) {
    if (isEmpty) return target;
    return target.copyWith(
      id: this.id.isUnchanged ? target.id : this.id.valueOrNull,
      status: this.status.isUnchanged ? target.status : this.status.valueOrNull,
      messages: this.messages.isUnchanged
          ? target.messages
          : this.messages.valueOrNull,
      toolCalls: this.toolCalls.isUnchanged
          ? target.toolCalls
          : this.toolCalls.valueOrNull,
      activeTool: this.activeTool.isUnchanged
          ? target.activeTool
          : this.activeTool.valueOrNull,
      turns: this.turns.isUnchanged ? target.turns : this.turns.valueOrNull,
    );
  }

  @override
  AgentSessionDocumentPatch compose(ZorphyPatch<AgentSessionDocument> next) {
    if (next.isEmpty) return this;
    if (next is! AgentSessionDocumentPatch) {
      throw ArgumentError.value(
        next,
        'next',
        'AgentSessionDocumentPatch cannot compose ${next.runtimeType}',
      );
    }
    if (isEmpty) return next;
    return AgentSessionDocumentPatch(
      id: next.id.isUnchanged ? this.id : next.id,
      status: next.status.isUnchanged ? this.status : next.status,
      messages: next.messages.isUnchanged ? this.messages : next.messages,
      toolCalls: next.toolCalls.isUnchanged ? this.toolCalls : next.toolCalls,
      activeTool: next.activeTool.isUnchanged
          ? this.activeTool
          : next.activeTool,
      turns: next.turns.isUnchanged ? this.turns : next.turns,
    );
  }

  @override
  AgentSessionDocumentPatch invert(AgentSessionDocument before) {
    return AgentSessionDocumentPatch(
      id: this.id.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.id),
      status: this.status.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.status),
      messages: this.messages.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.messages),
      toolCalls: this.toolCalls.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.toolCalls),
      activeTool: this.activeTool.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.activeTool),
      turns: this.turns.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.turns),
    );
  }

  @override
  Map<String, Object?> toWire() {
    final wire = <String, Object?>{};
    if (this.id.isSet) wire['id'] = this.id.valueOrNull;
    if (this.status.isSet) wire['status'] = this.status.valueOrNull;
    if (this.messages.isSet)
      wire['messages'] = this.messages.valueOrNull
          ?.map((element) => element)
          .toList();
    if (this.toolCalls.isSet)
      wire['toolCalls'] = this.toolCalls.valueOrNull
          ?.map((element) => element)
          .toList();
    if (this.activeTool.isSet) wire['activeTool'] = this.activeTool.valueOrNull;
    if (this.turns.isSet) wire['turns'] = this.turns.valueOrNull;
    return wire;
  }

  Map<String, Object?> toEnvelope({Object? principalKey}) {
    return <String, Object?>{
      'entityType': 'AgentSessionDocument',
      'patchKind': 'AgentSessionDocument',
      'principalKey': principalKey,
      'ops': toWire(),
    };
  }

  static AgentSessionDocumentPatch diff(
    AgentSessionDocument previous,
    AgentSessionDocument next,
  ) {
    if (identical(previous, next)) return AgentSessionDocumentPatch();
    var changes = AgentSessionDocumentPatch();
    if (previous.id != next.id) changes = changes.withId(next.id);
    if (previous.status != next.status)
      changes = changes.withStatus(next.status);
    if (!zorphyCollectionEquals(previous.messages, next.messages))
      changes = changes.withMessages(next.messages);
    if (!zorphyCollectionEquals(previous.toolCalls, next.toolCalls))
      changes = changes.withToolCalls(next.toolCalls);
    if (previous.activeTool != next.activeTool)
      changes = changes.withActiveTool(next.activeTool);
    if (previous.turns != next.turns) changes = changes.withTurns(next.turns);
    return changes;
  }

  static ZorphyBoundaryResult<AgentSessionDocumentPatch> fromWire(
    Map<String, Object?> raw,
  ) {
    final violations = <FieldViolation>[];
    final ops = ZorphyPatchWire.opsOf(raw, '', violations);
    final prefix = ZorphyPatchWire.opsPathOf(raw);
    PatchValue<String>? idValue;
    if (ops != null && ops.containsKey('id')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['id'],
        '$prefix/id',
        violations,
      );
      idValue = (() {
        final idDecoded = ZorphyPatchWire.as<String>(
          rawValue,
          '$prefix/id',
          violations,
        );
        return idDecoded == null ? null : PatchValue<String>.set(idDecoded);
      })();
    }
    PatchValue<AgentSessionStatus>? statusValue;
    if (ops != null && ops.containsKey('status')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['status'],
        '$prefix/status',
        violations,
      );
      statusValue = (() {
        final statusDecoded = ZorphyPatchWire.as<AgentSessionStatus>(
          rawValue,
          '$prefix/status',
          violations,
        );
        return statusDecoded == null
            ? null
            : PatchValue<AgentSessionStatus>.set(statusDecoded);
      })();
    }
    PatchValue<List<AgentMessage>?>? messagesValue;
    if (ops != null && ops.containsKey('messages')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['messages'],
        '$prefix/messages',
        violations,
      );
      messagesValue = (() {
        if (rawValue == null) return PatchValue<List<AgentMessage>?>.set(null);
        final messagesDecoded = ZorphyPatchWire.listValue<AgentMessage>(
          rawValue,
          '$prefix/messages',
          violations,
          (element, elementPath, violations) =>
              ZorphyPatchWire.as<AgentMessage>(
                element,
                elementPath,
                violations,
              ),
        );
        return messagesDecoded == null
            ? null
            : PatchValue<List<AgentMessage>?>.set(messagesDecoded);
      })();
    }
    PatchValue<List<AgentToolCall>?>? toolCallsValue;
    if (ops != null && ops.containsKey('toolCalls')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['toolCalls'],
        '$prefix/toolCalls',
        violations,
      );
      toolCallsValue = (() {
        if (rawValue == null) return PatchValue<List<AgentToolCall>?>.set(null);
        final toolCallsDecoded = ZorphyPatchWire.listValue<AgentToolCall>(
          rawValue,
          '$prefix/toolCalls',
          violations,
          (element, elementPath, violations) =>
              ZorphyPatchWire.as<AgentToolCall>(
                element,
                elementPath,
                violations,
              ),
        );
        return toolCallsDecoded == null
            ? null
            : PatchValue<List<AgentToolCall>?>.set(toolCallsDecoded);
      })();
    }
    PatchValue<String?>? activeToolValue;
    if (ops != null && ops.containsKey('activeTool')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['activeTool'],
        '$prefix/activeTool',
        violations,
      );
      activeToolValue = (() {
        if (rawValue == null) return PatchValue<String?>.set(null);
        final activeToolDecoded = ZorphyPatchWire.as<String>(
          rawValue,
          '$prefix/activeTool',
          violations,
        );
        return activeToolDecoded == null
            ? null
            : PatchValue<String?>.set(activeToolDecoded);
      })();
    }
    PatchValue<int?>? turnsValue;
    if (ops != null && ops.containsKey('turns')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['turns'],
        '$prefix/turns',
        violations,
      );
      turnsValue = (() {
        if (rawValue == null) return PatchValue<int?>.set(null);
        final turnsDecoded = ZorphyPatchWire.as<int>(
          rawValue,
          '$prefix/turns',
          violations,
        );
        return turnsDecoded == null ? null : PatchValue<int?>.set(turnsDecoded);
      })();
    }
    if (violations.isNotEmpty) {
      return BoundaryErr<AgentSessionDocumentPatch>(
        targetType: 'AgentSessionDocumentPatch',
        violations: violations,
      );
    }
    return BoundaryOk<AgentSessionDocumentPatch>(
      AgentSessionDocumentPatch(
        id: idValue ?? const PatchValue<String>.unchanged(),
        status: statusValue ?? const PatchValue<AgentSessionStatus>.unchanged(),
        messages:
            messagesValue ?? const PatchValue<List<AgentMessage>?>.unchanged(),
        toolCalls:
            toolCallsValue ??
            const PatchValue<List<AgentToolCall>?>.unchanged(),
        activeTool: activeToolValue ?? const PatchValue<String?>.unchanged(),
        turns: turnsValue ?? const PatchValue<int?>.unchanged(),
      ),
    );
  }
}

class AgentSessionDocumentMockData {
  AgentSessionDocumentMockData._();

  static AgentSessionDocument single({int seed = 0}) {
    return AgentSessionDocument.fromTrusted(
      id: 'id-${seed}',
      status:
          AgentSessionStatus.values[seed % AgentSessionStatus.values.length],
      messages: [],
      toolCalls: [],
      activeTool: 'activetool-${seed}',
      turns: seed % 97 + 62,
    );
  }

  static List<AgentSessionDocument> list({int count = 10}) {
    return List<AgentSessionDocument>.generate(
      count,
      (index) => single(seed: index),
    );
  }

  static AgentSessionDocumentPatch samplePatch() {
    var patch = AgentSessionDocumentPatch();
    patch = patch.withId('id-${0}');
    patch = patch.withStatus(
      AgentSessionStatus.values[0 % AgentSessionStatus.values.length],
    );
    patch = patch.withActiveTool('activetool-${0}');
    patch = patch.withTurns(0 % 97 + 62);
    return patch;
  }
}

class AgentSessionDocumentWireFixtures {
  AgentSessionDocumentWireFixtures._();

  static Map<String, Object?> validMap({int seed = 0}) {
    return AgentSessionDocumentMockData.single(seed: seed).toWire();
  }

  static List<Map<String, Object?>> corruptMaps() {
    final base = validMap();
    final maps = <Map<String, Object?>>[];
    maps.add(Map<String, Object?>.of(base)..remove('id'));
    maps.add(Map<String, Object?>.of(base)..['id'] = 12345);
    maps.add(Map<String, Object?>.of(base)..remove('status'));
    maps.add(Map<String, Object?>.of(base)..['messages'] = 'not-a-list');
    maps.add(Map<String, Object?>.of(base)..['toolCalls'] = 'not-a-list');
    maps.add(Map<String, Object?>.of(base)..['activeTool'] = 12345);
    maps.add(Map<String, Object?>.of(base)..['turns'] = 'not-an-int');
    return maps;
  }
}

String _boundaryDescribe(Object? value) {
  if (value == null) return 'null';
  final text = value.toString();
  final clipped = text.length > 60 ? '${text.substring(0, 60)}…' : text;
  return '${value.runtimeType} ("$clipped")';
}

List<FieldViolation> _boundaryPrefix(
  List<FieldViolation> violations,
  String path,
) {
  return violations
      .map(
        (violation) => FieldViolation(
          path: path + violation.path,
          expected: violation.expected,
          actual: violation.actual,
        ),
      )
      .toList();
}

T? _boundaryAs<T>(Object? value, String path, List<FieldViolation> violations) {
  if (value is T) return value;
  violations.add(
    FieldViolation(
      path: path,
      expected: '$T',
      actual: _boundaryDescribe(value),
    ),
  );
  return null;
}

Map<String, Object?>? _boundaryObject(
  Object? value,
  String path,
  List<FieldViolation> violations,
) {
  if (value is Map<String, Object?>) return value;
  violations.add(
    FieldViolation(
      path: path,
      expected: 'Map<String, Object?>',
      actual: _boundaryDescribe(value),
    ),
  );
  return null;
}

List<Object?>? _boundaryList(
  Object? value,
  String path,
  List<FieldViolation> violations,
) {
  if (value is List<Object?>) return value;
  if (value is List) return List<Object?>.of(value);
  violations.add(
    FieldViolation(
      path: path,
      expected: 'List<Object?>',
      actual: _boundaryDescribe(value),
    ),
  );
  return null;
}

/// Typed lenses over [AgentMessage] — one per writable field.
///
/// Compose with `then` to reach a nested value:
/// `AgentMessage.lenses.<field>.then(<Nested>.lenses.<leaf>)`.
final class AgentMessageLenses {
  const AgentMessageLenses();

  ZorphyLens<AgentMessage, AgentMessageRole> get role =>
      const ZorphyLens<AgentMessage, AgentMessageRole>(
        path: '/role',
        get: _getRole,
        set: _setRole,
      );

  static AgentMessageRole _getRole(AgentMessage root) => root.role;

  static AgentMessage _setRole(AgentMessage root, AgentMessageRole value) =>
      root.copyWith(role: value);

  ZorphyLens<AgentMessage, String> get text =>
      const ZorphyLens<AgentMessage, String>(
        path: '/text',
        get: _getText,
        set: _setText,
      );

  static String _getText(AgentMessage root) => root.text;

  static AgentMessage _setText(AgentMessage root, String value) =>
      root.copyWith(text: value);

  ZorphyLens<AgentMessage, int> get turn => const ZorphyLens<AgentMessage, int>(
    path: '/turn',
    get: _getTurn,
    set: _setTurn,
  );

  static int _getTurn(AgentMessage root) => root.turn;

  static AgentMessage _setTurn(AgentMessage root, int value) =>
      root.copyWith(turn: value);
}

/// Typed lenses over [ToolCallOutcome] — one per writable field.
///
/// Compose with `then` to reach a nested value:
/// `ToolCallOutcome.lenses.<field>.then(<Nested>.lenses.<leaf>)`.
final class ToolCallOutcomeLenses {
  const ToolCallOutcomeLenses();

  ZorphyLens<ToolCallOutcome, bool> get ok =>
      const ZorphyLens<ToolCallOutcome, bool>(
        path: '/ok',
        get: _getOk,
        set: _setOk,
      );

  static bool _getOk(ToolCallOutcome root) => root.ok;

  static ToolCallOutcome _setOk(ToolCallOutcome root, bool value) =>
      root.copyWith(ok: value);

  ZorphyLens<ToolCallOutcome, String> get summary =>
      const ZorphyLens<ToolCallOutcome, String>(
        path: '/summary',
        get: _getSummary,
        set: _setSummary,
      );

  static String _getSummary(ToolCallOutcome root) => root.summary;

  static ToolCallOutcome _setSummary(ToolCallOutcome root, String value) =>
      root.copyWith(summary: value);
}

/// Typed lenses over [AgentToolCall] — one per writable field.
///
/// Compose with `then` to reach a nested value:
/// `AgentToolCall.lenses.<field>.then(<Nested>.lenses.<leaf>)`.
final class AgentToolCallLenses {
  const AgentToolCallLenses();

  ZorphyLens<AgentToolCall, String> get name =>
      const ZorphyLens<AgentToolCall, String>(
        path: '/name',
        get: _getName,
        set: _setName,
      );

  static String _getName(AgentToolCall root) => root.name;

  static AgentToolCall _setName(AgentToolCall root, String value) =>
      root.copyWith(name: value);

  ZorphyLens<AgentToolCall, int> get turn =>
      const ZorphyLens<AgentToolCall, int>(
        path: '/turn',
        get: _getTurn,
        set: _setTurn,
      );

  static int _getTurn(AgentToolCall root) => root.turn;

  static AgentToolCall _setTurn(AgentToolCall root, int value) =>
      root.copyWith(turn: value);

  ZorphyLens<AgentToolCall, ToolCallOutcome?> get outcome =>
      const ZorphyLens<AgentToolCall, ToolCallOutcome?>(
        path: '/outcome',
        get: _getOutcome,
        set: _setOutcome,
      );

  static ToolCallOutcome? _getOutcome(AgentToolCall root) => root.outcome;

  static AgentToolCall _setOutcome(
    AgentToolCall root,
    ToolCallOutcome? value,
  ) => root.copyWith(outcome: value);

  ZorphyLens<AgentToolCall, String?> get summary =>
      const ZorphyLens<AgentToolCall, String?>(
        path: '/summary',
        get: _getSummary,
        set: _setSummary,
      );

  static String? _getSummary(AgentToolCall root) => root.summary;

  static AgentToolCall _setSummary(AgentToolCall root, String? value) =>
      root.copyWith(summary: value);
}

/// Typed lenses over [AgentSessionDocument] — one per writable field.
///
/// Compose with `then` to reach a nested value:
/// `AgentSessionDocument.lenses.<field>.then(<Nested>.lenses.<leaf>)`.
final class AgentSessionDocumentLenses {
  const AgentSessionDocumentLenses();

  ZorphyLens<AgentSessionDocument, String> get id =>
      const ZorphyLens<AgentSessionDocument, String>(
        path: '/id',
        get: _getId,
        set: _setId,
      );

  static String _getId(AgentSessionDocument root) => root.id;

  static AgentSessionDocument _setId(AgentSessionDocument root, String value) =>
      root.copyWith(id: value);

  ZorphyLens<AgentSessionDocument, AgentSessionStatus> get status =>
      const ZorphyLens<AgentSessionDocument, AgentSessionStatus>(
        path: '/status',
        get: _getStatus,
        set: _setStatus,
      );

  static AgentSessionStatus _getStatus(AgentSessionDocument root) =>
      root.status;

  static AgentSessionDocument _setStatus(
    AgentSessionDocument root,
    AgentSessionStatus value,
  ) => root.copyWith(status: value);

  ZorphyLens<AgentSessionDocument, List<AgentMessage>?> get messages =>
      const ZorphyLens<AgentSessionDocument, List<AgentMessage>?>(
        path: '/messages',
        get: _getMessages,
        set: _setMessages,
      );

  static List<AgentMessage>? _getMessages(AgentSessionDocument root) =>
      root.messages;

  static AgentSessionDocument _setMessages(
    AgentSessionDocument root,
    List<AgentMessage>? value,
  ) => root.copyWith(messages: value);

  ZorphyLens<AgentSessionDocument, List<AgentToolCall>?> get toolCalls =>
      const ZorphyLens<AgentSessionDocument, List<AgentToolCall>?>(
        path: '/toolCalls',
        get: _getToolCalls,
        set: _setToolCalls,
      );

  static List<AgentToolCall>? _getToolCalls(AgentSessionDocument root) =>
      root.toolCalls;

  static AgentSessionDocument _setToolCalls(
    AgentSessionDocument root,
    List<AgentToolCall>? value,
  ) => root.copyWith(toolCalls: value);

  ZorphyLens<AgentSessionDocument, String?> get activeTool =>
      const ZorphyLens<AgentSessionDocument, String?>(
        path: '/activeTool',
        get: _getActiveTool,
        set: _setActiveTool,
      );

  static String? _getActiveTool(AgentSessionDocument root) => root.activeTool;

  static AgentSessionDocument _setActiveTool(
    AgentSessionDocument root,
    String? value,
  ) => root.copyWith(activeTool: value);

  ZorphyLens<AgentSessionDocument, int?> get turns =>
      const ZorphyLens<AgentSessionDocument, int?>(
        path: '/turns',
        get: _getTurns,
        set: _setTurns,
      );

  static int? _getTurns(AgentSessionDocument root) => root.turns;

  static AgentSessionDocument _setTurns(
    AgentSessionDocument root,
    int? value,
  ) => root.copyWith(turns: value);
}

/// Typed field descriptors over [AgentMessage] — one
/// `ZorphyField` per payload field, inherited fields
/// included (issue #247).
///
/// Query with the predicate methods, sort with `asc` /
/// `desc`, resolve wire pointers through
/// `AgentMessageFields.all`.
abstract final class AgentMessageFields {
  static const ZorphyField<AgentMessage, AgentMessageRole> role =
      ZorphyField<AgentMessage, AgentMessageRole>(
        name: 'role',
        jsonKey: 'role',
        pointer: '/role',
        get: _getRole,
        set: _setRole,
      );

  static const ZorphyField<AgentMessage, String> text =
      ZorphyField<AgentMessage, String>(
        name: 'text',
        jsonKey: 'text',
        pointer: '/text',
        get: _getText,
        set: _setText,
      );

  static const ZorphyField<AgentMessage, int> turn =
      ZorphyField<AgentMessage, int>(
        name: 'turn',
        jsonKey: 'turn',
        pointer: '/turn',
        get: _getTurn,
        set: _setTurn,
      );

  static final List<ZorphyField<AgentMessage, Object?>> all = List.unmodifiable(
    [role.asObject, text.asObject, turn.asObject],
  );

  static AgentMessageRole _getRole(AgentMessage root) => root.role;

  static AgentMessage _setRole(AgentMessage root, AgentMessageRole value) =>
      root.copyWith(role: value);

  static String _getText(AgentMessage root) => root.text;

  static AgentMessage _setText(AgentMessage root, String value) =>
      root.copyWith(text: value);

  static int _getTurn(AgentMessage root) => root.turn;

  static AgentMessage _setTurn(AgentMessage root, int value) =>
      root.copyWith(turn: value);
}

/// Typed field descriptors over [ToolCallOutcome] — one
/// `ZorphyField` per payload field, inherited fields
/// included (issue #247).
///
/// Query with the predicate methods, sort with `asc` /
/// `desc`, resolve wire pointers through
/// `ToolCallOutcomeFields.all`.
abstract final class ToolCallOutcomeFields {
  static const ZorphyField<ToolCallOutcome, bool> ok =
      ZorphyField<ToolCallOutcome, bool>(
        name: 'ok',
        jsonKey: 'ok',
        pointer: '/ok',
        get: _getOk,
        set: _setOk,
      );

  static const ZorphyField<ToolCallOutcome, String> summary =
      ZorphyField<ToolCallOutcome, String>(
        name: 'summary',
        jsonKey: 'summary',
        pointer: '/summary',
        get: _getSummary,
        set: _setSummary,
      );

  static final List<ZorphyField<ToolCallOutcome, Object?>> all =
      List.unmodifiable([ok.asObject, summary.asObject]);

  static bool _getOk(ToolCallOutcome root) => root.ok;

  static ToolCallOutcome _setOk(ToolCallOutcome root, bool value) =>
      root.copyWith(ok: value);

  static String _getSummary(ToolCallOutcome root) => root.summary;

  static ToolCallOutcome _setSummary(ToolCallOutcome root, String value) =>
      root.copyWith(summary: value);
}

/// Typed field descriptors over [AgentToolCall] — one
/// `ZorphyField` per payload field, inherited fields
/// included (issue #247).
///
/// Query with the predicate methods, sort with `asc` /
/// `desc`, resolve wire pointers through
/// `AgentToolCallFields.all`.
abstract final class AgentToolCallFields {
  static const ZorphyField<AgentToolCall, String> name =
      ZorphyField<AgentToolCall, String>(
        name: 'name',
        jsonKey: 'name',
        pointer: '/name',
        get: _getName,
        set: _setName,
      );

  static const ZorphyField<AgentToolCall, int> turn =
      ZorphyField<AgentToolCall, int>(
        name: 'turn',
        jsonKey: 'turn',
        pointer: '/turn',
        get: _getTurn,
        set: _setTurn,
      );

  static const ZorphyField<AgentToolCall, ToolCallOutcome?> outcome =
      ZorphyField<AgentToolCall, ToolCallOutcome?>(
        name: 'outcome',
        jsonKey: 'outcome',
        pointer: '/outcome',
        get: _getOutcome,
        set: _setOutcome,
      );

  static const ZorphyField<AgentToolCall, String?> summary =
      ZorphyField<AgentToolCall, String?>(
        name: 'summary',
        jsonKey: 'summary',
        pointer: '/summary',
        get: _getSummary,
        set: _setSummary,
      );

  static final List<ZorphyField<AgentToolCall, Object?>> all =
      List.unmodifiable([
        name.asObject,
        turn.asObject,
        outcome.asObject,
        summary.asObject,
      ]);

  static String _getName(AgentToolCall root) => root.name;

  static AgentToolCall _setName(AgentToolCall root, String value) =>
      root.copyWith(name: value);

  static int _getTurn(AgentToolCall root) => root.turn;

  static AgentToolCall _setTurn(AgentToolCall root, int value) =>
      root.copyWith(turn: value);

  static ToolCallOutcome? _getOutcome(AgentToolCall root) => root.outcome;

  static AgentToolCall _setOutcome(
    AgentToolCall root,
    ToolCallOutcome? value,
  ) => root.copyWith(outcome: value);

  static String? _getSummary(AgentToolCall root) => root.summary;

  static AgentToolCall _setSummary(AgentToolCall root, String? value) =>
      root.copyWith(summary: value);
}

/// Typed field descriptors over [AgentSessionDocument] — one
/// `ZorphyField` per payload field, inherited fields
/// included (issue #247).
///
/// Query with the predicate methods, sort with `asc` /
/// `desc`, resolve wire pointers through
/// `AgentSessionDocumentFields.all`.
abstract final class AgentSessionDocumentFields {
  static const ZorphyField<AgentSessionDocument, String> id =
      ZorphyField<AgentSessionDocument, String>(
        name: 'id',
        jsonKey: 'id',
        pointer: '/id',
        get: _getId,
        set: _setId,
      );

  static const ZorphyField<AgentSessionDocument, AgentSessionStatus> status =
      ZorphyField<AgentSessionDocument, AgentSessionStatus>(
        name: 'status',
        jsonKey: 'status',
        pointer: '/status',
        get: _getStatus,
        set: _setStatus,
      );

  static const ZorphyField<AgentSessionDocument, List<AgentMessage>?> messages =
      ZorphyField<AgentSessionDocument, List<AgentMessage>?>(
        name: 'messages',
        jsonKey: 'messages',
        pointer: '/messages',
        get: _getMessages,
        set: _setMessages,
      );

  static const ZorphyField<AgentSessionDocument, List<AgentToolCall>?>
  toolCalls = ZorphyField<AgentSessionDocument, List<AgentToolCall>?>(
    name: 'toolCalls',
    jsonKey: 'toolCalls',
    pointer: '/toolCalls',
    get: _getToolCalls,
    set: _setToolCalls,
  );

  static const ZorphyField<AgentSessionDocument, String?> activeTool =
      ZorphyField<AgentSessionDocument, String?>(
        name: 'activeTool',
        jsonKey: 'activeTool',
        pointer: '/activeTool',
        get: _getActiveTool,
        set: _setActiveTool,
      );

  static const ZorphyField<AgentSessionDocument, int?> turns =
      ZorphyField<AgentSessionDocument, int?>(
        name: 'turns',
        jsonKey: 'turns',
        pointer: '/turns',
        get: _getTurns,
        set: _setTurns,
      );

  static final List<ZorphyField<AgentSessionDocument, Object?>> all =
      List.unmodifiable([
        id.asObject,
        status.asObject,
        messages.asObject,
        toolCalls.asObject,
        activeTool.asObject,
        turns.asObject,
      ]);

  static String _getId(AgentSessionDocument root) => root.id;

  static AgentSessionDocument _setId(AgentSessionDocument root, String value) =>
      root.copyWith(id: value);

  static AgentSessionStatus _getStatus(AgentSessionDocument root) =>
      root.status;

  static AgentSessionDocument _setStatus(
    AgentSessionDocument root,
    AgentSessionStatus value,
  ) => root.copyWith(status: value);

  static List<AgentMessage>? _getMessages(AgentSessionDocument root) =>
      root.messages;

  static AgentSessionDocument _setMessages(
    AgentSessionDocument root,
    List<AgentMessage>? value,
  ) => root.copyWith(messages: value);

  static List<AgentToolCall>? _getToolCalls(AgentSessionDocument root) =>
      root.toolCalls;

  static AgentSessionDocument _setToolCalls(
    AgentSessionDocument root,
    List<AgentToolCall>? value,
  ) => root.copyWith(toolCalls: value);

  static String? _getActiveTool(AgentSessionDocument root) => root.activeTool;

  static AgentSessionDocument _setActiveTool(
    AgentSessionDocument root,
    String? value,
  ) => root.copyWith(activeTool: value);

  static int? _getTurns(AgentSessionDocument root) => root.turns;

  static AgentSessionDocument _setTurns(
    AgentSessionDocument root,
    int? value,
  ) => root.copyWith(turns: value);
}

/// The reflection-free descriptor for [AgentSessionDocument] (issue #251).
final class _AgentSessionDocumentDescriptor
    implements ZorphyEntityDescriptor<AgentSessionDocument> {
  const _AgentSessionDocumentDescriptor._();

  String get typeName {
    return 'AgentSessionDocument';
  }

  Field<AgentSessionDocument, Object?> get principalKeyField {
    return Field<AgentSessionDocument, Object?>(
      'id',
      (entity) => entity.id,
      (entity, value) => entity.copyWith(id: value as String),
    );
  }

  List<Field<AgentSessionDocument, Object?>> get fields {
    return [
      Field<AgentSessionDocument, Object?>(
        'id',
        (entity) => entity.id,
        (entity, value) => entity.copyWith(id: value as String),
      ),
      Field<AgentSessionDocument, Object?>(
        'status',
        (entity) => entity.status,
        (entity, value) => entity.copyWith(status: value as AgentSessionStatus),
      ),
      Field<AgentSessionDocument, Object?>(
        'messages',
        (entity) => entity.messages,
        (entity, value) =>
            entity.copyWith(messages: value as List<AgentMessage>?),
      ),
      Field<AgentSessionDocument, Object?>(
        'toolCalls',
        (entity) => entity.toolCalls,
        (entity, value) =>
            entity.copyWith(toolCalls: value as List<AgentToolCall>?),
      ),
      Field<AgentSessionDocument, Object?>(
        'activeTool',
        (entity) => entity.activeTool,
        (entity, value) => entity.copyWith(activeTool: value as String?),
      ),
      Field<AgentSessionDocument, Object?>(
        'turns',
        (entity) => entity.turns,
        (entity, value) => entity.copyWith(turns: value as int?),
      ),
    ];
  }

  ZorphyPatch<AgentSessionDocument> diff(
    AgentSessionDocument previous,
    AgentSessionDocument next,
  ) {
    return AgentSessionDocumentPatch.diff(previous, next);
  }

  AgentSessionDocument applyPatch(
    AgentSessionDocument entity,
    ZorphyPatch<AgentSessionDocument> patch,
  ) {
    return patch.apply(entity);
  }

  Map<String, Object?> toWire(AgentSessionDocument entity) {
    return entity.toWire();
  }

  ZorphyBoundaryResult<AgentSessionDocument> fromWire(
    Map<String, Object?> raw,
  ) {
    return AgentSessionDocument.fromWire(raw);
  }

  Object principalKeyOf(AgentSessionDocument entity) {
    return entity.id;
  }

  Field<AgentSessionDocument, Object?>? fieldByPath(String jsonPointer) {
    final name = jsonPointer.startsWith('/')
        ? jsonPointer.substring(1)
        : jsonPointer;
    for (final field in fields) {
      if (field.name == name) return field;
    }
    return null;
  }

  Set<String> conflictingPaths(
    ZorphyPatch<AgentSessionDocument> a,
    ZorphyPatch<AgentSessionDocument> b,
  ) {
    final mine = a.toWire().keys.toSet();
    final theirs = b.toWire().keys.toSet();
    return <String>{for (final key in mine.intersection(theirs)) '/$key'};
  }

  ZorphyPatch<AgentSessionDocument> composePatches(
    ZorphyPatch<AgentSessionDocument> base,
    ZorphyPatch<AgentSessionDocument> next,
  ) {
    return base.compose(next);
  }
}

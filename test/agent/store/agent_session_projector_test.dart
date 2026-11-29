import 'package:test/test.dart';
import 'package:zuraffa/agent.dart';
import 'package:zuraffa/zuraffa.dart';

void main() {
  group('AgentSessionDocument projects agent events into store patches', () {
    late ZfaStore store;

    AgentSessionDocument session() =>
        store.get<AgentSessionDocument>('session-1')!.value;

    /// Applies [patch] through the store, the way the UI observes it.
    AgentSessionDocument apply(ZorphyPatch<AgentSessionDocument> patch) =>
        store.applyPatch<AgentSessionDocument>('session-1', patch).value;

    setUp(() {
      store = ZfaStore(
        registry: ZfaTypeRegistry()
          ..register<AgentSessionDocument>(AgentSessionDocument.descriptor),
      );
      store.upsert<AgentSessionDocument>(
        AgentSessionDocument.fromTrusted(
          id: 'session-1',
          status: AgentSessionStatus.idle,
        ),
      );
    });

    test('a message delta is a surgical AgentSessionDocument patch', () {
      final patch = AgentSessionProjector.messageDelta(
        'session-1',
        const AgentMessageDelta(
          role: AgentMessageRole.assistant,
          text: 'Hello',
          turn: 0,
        ),
      );

      expect(patch.toWire().keys, containsAll(<String>['status', 'messages']));
      expect(patch.toWire().keys, isNot(contains('toolCalls')));

      final document = apply(patch);
      expect(document.status, AgentSessionStatus.running);
      expect(document.messages, hasLength(1));
      expect(document.messages!.single.text, 'Hello');
      expect(document.messages!.single.role, AgentMessageRole.assistant);
    });

    test('tool start and end are projected as patches', () {
      apply(AgentSessionProjector.toolStart('session-1', 'ProductLookup', 0));
      expect(session().activeTool, 'ProductLookup');
      expect(session().toolCalls, hasLength(1));

      apply(
        AgentSessionProjector.toolEnd(
          'session-1',
          'ProductLookup',
          const ToolCallOutcome.fromTrusted(ok: true, summary: '3 products'),
          0,
        ),
      );
      expect(session().toolCalls!.single.summary, '3 products');
      expect(session().activeTool, isNull);
    });

    test('turn end settles the session status', () {
      apply(AgentSessionProjector.turnEnd('session-1', 0));

      expect(session().status, AgentSessionStatus.idle);
      expect(session().turns, 1);
    });

    test('a batched stream folds into one patch', () {
      final patch =
          AgentSessionProjector.project('session-1', const <AgentSessionEvent>[
            AgentMessageDelta(
              role: AgentMessageRole.assistant,
              text: 'a',
              turn: 0,
            ),
            AgentToolStart(toolName: 'ReviewsLookup', turn: 0),
            AgentTurnEnd(turn: 0),
          ]);

      final document = apply(patch);
      expect(document.messages, hasLength(1));
      expect(document.toolCalls, hasLength(1));
      expect(document.status, AgentSessionStatus.idle);
      expect(document.turns, 1);
    });

    test('an empty projection is the neutral patch', () {
      final patch = AgentSessionProjector.project('session-1', const []);

      expect(patch.isEmpty, isTrue);
    });
  });
}

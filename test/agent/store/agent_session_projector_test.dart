import 'package:test/test.dart';
import 'package:zuraffa/agent.dart';
import 'package:zuraffa/zuraffa.dart';

import 'product_fixture.dart';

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

    test('message deltas append within a batch and across flushes', () {
      // Two deltas in ONE batch both survive (no replace-not-append).
      final batched = AgentSessionProjector.project('session-1', const [
        AgentMessageDelta(
          role: AgentMessageRole.assistant,
          text: 'Hel',
          turn: 0,
        ),
        AgentMessageDelta(
          role: AgentMessageRole.assistant,
          text: 'lo',
          turn: 0,
        ),
      ]);
      apply(batched);
      expect(session().messages!.map((m) => m.text), <String>['Hel', 'lo']);

      // A later flush folds against the stored session, so the transcript is
      // preserved instead of the new patch replacing it with one message.
      apply(
        AgentSessionProjector.messageDelta(
          'session-1',
          const AgentMessageDelta(
            role: AgentMessageRole.assistant,
            text: ' world',
            turn: 0,
          ),
          base: session(),
        ),
      );
      expect(session().messages!.map((m) => m.text), <String>[
        'Hel',
        'lo',
        ' world',
      ]);
    });

    test('earlier tool calls are retained when a new call starts and ends', () {
      apply(AgentSessionProjector.toolStart('session-1', 'ProductLookup', 0));
      apply(
        AgentSessionProjector.toolEnd(
          'session-1',
          'ProductLookup',
          const ToolCallOutcome.fromTrusted(ok: true, summary: '3 products'),
          0,
          base: session(),
        ),
      );
      apply(
        AgentSessionProjector.toolStart(
          'session-1',
          'ReviewsLookup',
          0,
          base: session(),
        ),
      );
      apply(
        AgentSessionProjector.toolEnd(
          'session-1',
          'ReviewsLookup',
          const ToolCallOutcome.fromTrusted(ok: true, summary: '2 reviews'),
          0,
          base: session(),
        ),
      );

      expect(session().toolCalls!.map((c) => c.name), <String>[
        'ProductLookup',
        'ReviewsLookup',
      ]);
      // The completed call is one record carrying its summary, not a separate
      // start and end pair.
      expect(
        session().toolCalls!
            .singleWhere((c) => c.name == 'ProductLookup')
            .summary,
        '3 products',
      );
      expect(session().activeTool, isNull);
    });

    test('turn end records the completed turn count, not a literal one', () {
      apply(AgentSessionProjector.turnEnd('session-1', 0, base: session()));
      apply(AgentSessionProjector.turnEnd('session-1', 1, base: session()));

      expect(session().turns, 2);
    });

    test(
      'a store-backed product answer reaches the UI as one session rebuild',
      () {
        final registry = ZfaTypeRegistry()
          ..register<AgentSessionDocument>(AgentSessionDocument.descriptor)
          ..register<ProductFixture>(ProductFixture.descriptor);
        final hub = ZfaStore(registry: registry);
        hub.upsert<AgentSessionDocument>(
          AgentSessionDocument.fromTrusted(
            id: 'session-1',
            status: AgentSessionStatus.idle,
          ),
        );
        hub.backend<ProductFixture>().seed(const <ProductFixture>[
          ProductFixture(id: 'sku-1', name: 'Widget', price: 10.0),
        ]);

        // The store-derived answer the agent would speak.
        final answer = ProductLookupTool<ProductFixture>(
          store: hub,
          registry: registry,
        ).lookup(args: <String, Object?>{'id': 'sku-1'});
        expect(answer.ok, isTrue);

        var rebuilds = 0;
        final sub = hub.watch<AgentSessionDocument>(
          'session-1',
          () => rebuilds++,
        );
        addTearDown(sub.cancel);

        // The answer reaches the UI as a single surgical session patch.
        hub.applyPatch<AgentSessionDocument>(
          'session-1',
          AgentSessionProjector.messageDelta(
            'session-1',
            AgentMessageDelta(
              role: AgentMessageRole.assistant,
              text: answer.facts.single.label,
              turn: 0,
            ),
          ),
        );

        expect(rebuilds, 1);
        expect(
          hub.get<AgentSessionDocument>('session-1')!.value.messages,
          hasLength(1),
        );
      },
    );
  });
}

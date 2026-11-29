import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/agent.dart';
import 'package:zuraffa/zuraffa.dart';

void main() {
  group('cost, cancellation and durability bridge', () {
    test('pi-style usage is piped into the ZfaCostLedger', () {
      final context = ZfaContext.root();

      AgentCostBridge.record(
        context: context,
        usage: const AgentUsage(inputTokens: 12, outputTokens: 7, cost: 0.5),
      );

      expect(context.cost.inputTokens, 12);
      expect(context.cost.outputTokens, 7);
      expect(context.cost.totalTokens, 19);
      expect(context.cost.cost, 0.5);
    });

    test(
      'cancellation and deadline bridge into an agent abort signal',
      () async {
        final context = ZfaContext.root(
          deadline: Deadline.after(const Duration(milliseconds: 5)),
        );
        final signal = AgentCancellationBridge.signal(context);

        expect(signal.aborted, isFalse);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(signal.aborted, isTrue);
      },
    );

    test(
      'prompts are journalled through the WAL and replayed by the supervisor',
      () async {
        final baseDir = await Directory.systemTemp.createTemp(
          'issue-2256-00b48d10-c692-42ee-b7bc-1df41961f4d1-wal-',
        );
        addTearDown(() async {
          if (baseDir.existsSync()) baseDir.deleteSync(recursive: true);
        });
        final journal = ZfaWalJournal(runId: 'run-1', baseDir: baseDir);
        final middleware = WalReplayMiddleware<AgentPromptIntent, String>(
          journal: journal,
        );
        final prompts = <String>[];

        Future<Result<String, AppFailure>> run(AgentPromptIntent intent) {
          return middleware.intercept(
            intent,
            ZfaMiddlewareContext(
              useCaseName: 'AgentPrompt',
              timestamp: DateTime.utc(2026),
            ),
            (i, c) async {
              prompts.add(i.prompt);
              return Result<String, AppFailure>.success('ok:${i.prompt}');
            },
          );
        }

        // A committed prompt leaves nothing to replay.
        final first = await run(AgentPromptIntent(prompt: 'hello'));
        expect(first.isSuccess, isTrue);
        expect(prompts, <String>['hello']);
        expect(await journal.uncommittedIntents(), isEmpty);

        // A crash mid-prompt leaves the intent uncommitted — the durability
        // record the supervisor reconciles on restart.
        final crashed = await middleware.intercept(
          AgentPromptIntent(prompt: 'boom'),
          ZfaMiddlewareContext(
            useCaseName: 'AgentPrompt',
            timestamp: DateTime.utc(2026),
          ),
          (i, c) async => Result<String, AppFailure>.failure(
            AppFailure.from(StateError('simulated crash before commit'), null),
          ),
        );
        expect(crashed.isFailure, isTrue);
        final uncommitted = await journal.uncommittedIntents();
        expect(uncommitted, hasLength(1));

        final replayed = <String>[];
        final supervisor = ZfaSupervisor<String>(
          journal: journal,
          replay: (record) async {
            replayed.add(record.intentDigest);
            return Result<String, AppFailure>.success('replayed');
          },
        );
        final outcome = await supervisor.supervise(
          () async => Result<String, AppFailure>.success('ok'),
        );
        expect(outcome.isSuccess, isTrue);
        expect(replayed, hasLength(1));
      },
    );
  });
}

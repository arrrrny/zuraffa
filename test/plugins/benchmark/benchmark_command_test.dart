@Tags(['slow'])
library;

// Tests for lib/src/plugins/benchmark/cli/benchmark_command.dart —
// behaviors U61–U67 of specs/015-benchmark-plugin/tdd/test-list.md.
//
// Drives the command through its real entry point: an args CommandRunner
// hosting BenchmarkCommand, with stdout captured via runZoned.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:test/test.dart';
import 'package:zuraffa/src/cli/exit_protocol.dart';

import '../../helpers/exit_code_scope.dart';
import 'package:zuraffa/src/core/verdict_envelope.dart';
import 'package:zuraffa/src/plugins/benchmark/benchmark_plugin.dart';
import 'package:zuraffa/src/plugins/benchmark/cli/benchmark_command.dart';

import 'helpers/fake_scenarios.dart';

Future<String> captureOutput(Future<void> Function() body) async {
  final output = <String>[];
  await runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) {
        output.add(line);
      },
    ),
  );
  return output.join('\n');
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('zuraffa_benchmark_cli');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  BenchmarkPlugin pluginWith(List<BenchmarkContract> scenarios) {
    final plugin = BenchmarkPlugin();
    plugin.registerScenarioProvider(_Provider(scenarios));
    return plugin;
  }

  group('BenchmarkCommand', () {
    test('list prints scenarios', () async {
      final plugin = pluginWith([
        RecordingScenario('alpha-benchmark', tags: ['db']),
        RecordingScenario('beta-benchmark'),
      ]);
      final command = BenchmarkCommand(plugin);
      final runner = CommandRunner<void>('zfa', 'test')..addCommand(command);
      await plugin.discoverAndRegisterScenarios();

      var output = '';
      final code = await withCapturedExitCode(() async {
        output = await captureOutput(() => runner.run(['benchmark', 'list']));
      });

      expect(output, contains('alpha-benchmark'));
      expect(output, contains('beta-benchmark'));
      expect(output, contains('1.0.0'));
      expect(output, contains('db'));
      expect(code, 0);
    });

    test('run reports and exits', () async {
      final plugin = pluginWith([
        RecordingScenario('healthy-benchmark'),
        ThrowingScenario('sick-benchmark', throwIn: LifecycleStage.run),
      ]);
      final command = BenchmarkCommand(plugin);
      final runner = CommandRunner<void>('zfa', 'test')..addCommand(command);
      await plugin.discoverAndRegisterScenarios();

      var output = '';
      final code = await withCapturedExitCode(() async {
        output = await captureOutput(
          () => runner.run(['benchmark', 'run', '--store', tempDir.path]),
        );
      });

      // Per-benchmark results and the aggregate verdict are printed.
      expect(output, contains('healthy-benchmark'));
      expect(output, contains('sick-benchmark'));
      expect(output.toLowerCase(), contains('error'));

      // Exit code reflects the overall status (non-zero on failure).
      expect(code, isNonZero);
    });

    test('scenario filter', () async {
      final plugin = pluginWith([
        RecordingScenario('chosen-benchmark'),
        RecordingScenario('skipped-benchmark'),
      ]);
      final command = BenchmarkCommand(plugin);
      final runner = CommandRunner<void>('zfa', 'test')..addCommand(command);
      await plugin.discoverAndRegisterScenarios();

      var output = '';
      final code = await withCapturedExitCode(() async {
        output = await captureOutput(
          () => runner.run([
            'benchmark',
            'run',
            '--scenario',
            'chosen-benchmark',
          ]),
        );
      });

      expect(output, contains('chosen-benchmark'));
      expect(output, isNot(contains('skipped-benchmark')));
      expect(code, 0);
    });

    test('dry run validates only', () async {
      final scenario = SchemaScenario('schema-cli-scenario');
      final plugin = pluginWith([scenario]);
      final command = BenchmarkCommand(plugin);
      final runner = CommandRunner<void>('zfa', 'test')..addCommand(command);
      await plugin.discoverAndRegisterScenarios();

      var output = '';
      final code = await withCapturedExitCode(() async {
        output = await captureOutput(
          () => runner.run([
            'benchmark',
            'run',
            '--dry-run',
            '--config',
            '{"entityCount": 5}',
          ]),
        );
      });

      expect(output.toLowerCase(), contains('valid'));
      // Nothing executed.
      expect(scenario.calls, isEmpty);
      expect(code, 0);
    });

    test('baseline subcommands', () async {
      final plugin = pluginWith([
        RecordingScenario(
          'baseline-scenario',
          metrics: const {'latency_p99': 100},
        ),
      ]);
      final command = BenchmarkCommand(plugin);
      final runner = CommandRunner<void>('zfa', 'test')..addCommand(command);
      await plugin.discoverAndRegisterScenarios();

      // save
      var output = await captureOutput(
        () => runner.run([
          'benchmark',
          'baseline',
          'save',
          'baseline-scenario',
          '--label',
          'v1',
          '--store',
          tempDir.path,
        ]),
      );
      expect(output, contains('v1'));

      // load
      output = await captureOutput(
        () => runner.run([
          'benchmark',
          'baseline',
          'load',
          'baseline-scenario',
          '--store',
          tempDir.path,
        ]),
      );
      expect(output, contains('latency_p99'));

      // compare (current run against the saved baseline)
      output = await captureOutput(
        () => runner.run([
          'benchmark',
          'baseline',
          'compare',
          'baseline-scenario',
          '--baseline',
          'v1',
          '--store',
          tempDir.path,
        ]),
      );
      expect(
        output.toLowerCase(),
        anyOf(contains('stable'), contains('no change')),
      );

      // list
      output = await captureOutput(
        () => runner.run([
          'benchmark',
          'baseline',
          'list',
          '--store',
          tempDir.path,
        ]),
      );
      expect(output, contains('baseline-scenario'));
    });

    test('json output', () async {
      final plugin = pluginWith([RecordingScenario('json-benchmark')]);
      final command = BenchmarkCommand(plugin);
      final runner = CommandRunner<void>('zfa', 'test')..addCommand(command);
      await plugin.discoverAndRegisterScenarios();

      var output = '';
      await withCapturedExitCode(() async {
        output = await captureOutput(
          () => runner.run(['benchmark', 'list', '--json']),
        );
      });

      // SPEC 1132 / EPIC 1 lane 2: `--json` emits the canonical
      // verdict.v1 envelope — the scenario registry rides in
      // details.scenarios (the old bare {"scenarios":[...]} shape was
      // the #1105 backlog divergence this sweep migrated).
      final decoded = jsonDecode(output) as Map<String, dynamic>;
      expect(decoded['schema'], VerdictEnvelope.canonicalSchema);
      expect(decoded['verdict'], 'pass');
      expect(decoded['exit_class'], 0);
      final scenarios =
          (decoded['details'] as Map<String, dynamic>)['scenarios']
              as List<dynamic>;
      // #1714: BenchmarkPlugin self-registers FirstPartyBenchmarkProvider
      // (issue #1149), so the registry also contains its two scenarios.
      // Scope the assertion to the recording scenario this fixture adds
      // rather than pinning a (first-party-dependent) total count.
      expect(scenarios.map((s) => s['id']), contains('json-benchmark'));
    });

    test('unknown subcommand usage', () async {
      final plugin = pluginWith([]);
      final command = BenchmarkCommand(plugin);
      final runner = CommandRunner<void>('zfa', 'test')..addCommand(command);

      var output = '';
      final code = await withCapturedExitCode(() async {
        output = await captureOutput(() async {
          try {
            await runner.run(['benchmark', 'teleport']);
          } on UsageException catch (e) {
            // The args package surfaces unknown subcommands as usage errors.
            // SPEC 917: the runner publishes the canonical usage code (2);
            // mirror it here the way CliRunner._runDispatched does.
            print(e.message);
          }
        });
      });

      expect(output.toLowerCase(), contains('usage'));
      expect(code, ExitProtocol.usage);
    });

    test('run honours --timeout (CLI flag wired to runner)', () async {
      final plugin = pluginWith([
        SlowScenario('slow-benchmark', const Duration(seconds: 2)),
      ]);
      final command = BenchmarkCommand(plugin);
      final runner = CommandRunner<void>('zfa', 'test')..addCommand(command);
      await plugin.discoverAndRegisterScenarios();

      var output = '';
      final code = await withCapturedExitCode(() async {
        output = await captureOutput(
          () => runner.run([
            'benchmark',
            'run',
            '--timeout',
            '50',
            '--store',
            tempDir.path,
          ]),
        );
      });

      // The per-scenario timeout (review finding: --timeout was parsed but
      // never applied) now fails the scenario instead of hanging.
      expect(output.toLowerCase(), contains('timed out'));
      expect(code, isNonZero);
    });

    test(
      'run --isolate executes via IsolateBenchmarkRunner (FR-007)',
      () async {
        final plugin = pluginWith([RecordingScenario('isolated-benchmark')]);
        final command = BenchmarkCommand(plugin);
        final runner = CommandRunner<void>('zfa', 'test')..addCommand(command);
        await plugin.discoverAndRegisterScenarios();

        var output = '';
        final code = await withCapturedExitCode(() async {
          output = await captureOutput(
            () => runner.run([
              'benchmark',
              'run',
              '--isolate',
              '--store',
              tempDir.path,
            ]),
          );
        });

        // FR-007 isolation is now reachable from the CLI (review finding:
        // the isolate runner was previously dead code at the CLI surface).
        expect(output, contains('isolated-benchmark'));
        expect(code, 0);
      },
    );

    test('baseline compare exits non-zero when current run errors', () async {
      final plugin = pluginWith([
        ThrowingScenario('broken-benchmark', throwIn: LifecycleStage.run),
      ]);
      final command = BenchmarkCommand(plugin);
      final runner = CommandRunner<void>('zfa', 'test')..addCommand(command);
      await plugin.discoverAndRegisterScenarios();

      // Seed an (empty) baseline so compare reaches the run step.
      await captureOutput(
        () => runner.run([
          'benchmark',
          'baseline',
          'save',
          'broken-benchmark',
          '--store',
          tempDir.path,
        ]),
      );

      var output = '';
      final code = await withCapturedExitCode(() async {
        output = await captureOutput(
          () => runner.run([
            'benchmark',
            'baseline',
            'compare',
            'broken-benchmark',
            '--store',
            tempDir.path,
          ]),
        );
      });

      // Review finding: a current run that errored must not be reported as
      // "no change" with exit 0.
      expect(output.toLowerCase(), contains('did not pass'));
      expect(code, isNonZero);
    });
  });
}

class _Provider implements BenchmarkScenarioProvider {
  _Provider(this.scenarios);

  final List<BenchmarkContract> scenarios;

  @override
  List<BenchmarkContract> provideScenarios() => scenarios;
}

import 'dart:async';

import 'package:args/command_runner.dart';
import 'package:test/test.dart';
import 'package:zuraffa/src/cli/exit_protocol.dart';
import 'package:zuraffa/src/commands/search_command.dart';

import '../helpers/exit_code_scope.dart';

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
  test('SearchCommand is registrable under a CommandRunner', () {
    final runner = CommandRunner<void>('zfa', 'Zuraffa Code Generator')
      ..addCommand(SearchCommand());
    expect(runner.commands, contains('search'));
    expect(runner.commands['search'], isA<SearchCommand>());
  });

  test('zfa search prints usage and exits with ExitProtocol.usage', () async {
    final runner = CommandRunner<void>('zfa', 'Zuraffa Code Generator')
      ..addCommand(SearchCommand());

    // The hermetic capture (#2221): the dispatch's final `exitCode` write
    // is read back inside the exit-span hold, so a parallel isolate can
    // never reset the global between the dispatch and the read.
    late String output;
    final code = await withCapturedExitCode(() async {
      output = await captureOutput(() => runner.run(['search']));
    });

    expect(output, contains('Usage: zfa search'));
    expect(output, contains('No subcommands are registered yet'));
    expect(code, ExitProtocol.usage);
  });
}

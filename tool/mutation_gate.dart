// ZFA-001 (arrrrny/zuraffa#2325) — repository entry for the mutation gate.
//
// This wrapper resolves the gate from `tool/zfa_self_host_gate/`, the hosted
// package that depends on `zuraffa_codegen` without mixing it into the root
// package's graph (the root still carries the path-sourced kernel — see
// arrrrny/zuraffa#2335). The implementation is delegated entirely to the
// published zuraffa_codegen mutation library.
import 'dart:io';

Future<void> main(List<String> args) async {
  final repoRoot = Directory.current.path;
  final gateDir = Directory('$repoRoot/tool/zfa_self_host_gate');
  if (!gateDir.existsSync()) {
    stderr.writeln(
      'mutation_gate: hosted gate package missing at ${gateDir.path}',
    );
    exit(2);
  }

  final result = await Process.run(Platform.resolvedExecutable, [
    'run',
    'mutation_gate.dart',
    ...args,
  ], workingDirectory: gateDir.path);
  stdout.write(result.stdout);
  stderr.write(result.stderr);
  exit(result.exitCode);
}

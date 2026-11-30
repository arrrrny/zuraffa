import 'package:zuraffa_core/zuraffa_core.dart';

ProgressReporter createCliProgressReporter({
  required bool verbose,
  required bool quiet,
}) {
  if (quiet) {
    return NullProgressReporter();
  }
  return CliProgressReporter(verbose: verbose);
}

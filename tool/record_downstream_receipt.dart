// ZFA-020 — record the downstream compatibility receipt.
//
// Writes `.zfa/manifests/downstream.v1.json` capturing the exact published
// pre-release line the conformance suite ran against: the Zuraffa package
// version, the resolved Zorphy v3 version, the consumer entries, and the
// commit SHA — so a release claim never rests only on Zuraffa's own unit tests.
//
// The smoke runs against PUBLISHED artifacts (no `dependency_overrides:` /
// `path:` consumer overrides); `pathOverrides: false` in the receipt records
// that invariant. The v7 consumer (`zikzak_inappwebview`) is dropped per the
// issue retitle ("no v7"); only the v8 consumer (`zuraffa_ui`) is a live
// downstream target, and its live widget suite is owned by that repository —
// this receipt pins the provider-side contract it consumes.
//
// Usage (from the repository root): dart run tool/record_downstream_receipt.dart
import 'dart:convert';
import 'dart:io';

/// Reads `version:` from a pubspec.yaml.
String _pubspecVersion(String text) {
  for (final line in text.split('\n')) {
    final match = RegExp(r'^version:\s*(\S+)').firstMatch(line);
    if (match != null) return match.group(1)!;
  }
  throw StateError('no version: line in pubspec.yaml');
}

/// Reads a hosted package's resolved `version:` from pubspec.lock.
String? _lockedVersion(String text, String package) {
  final lines = text.split('\n');
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].trimRight() == '  $package:') {
      for (var j = i + 1; j < lines.length && j < i + 8; j++) {
        final match = RegExp(
          r'^\s+version:\s*"?([^"\s]+)"?',
        ).firstMatch(lines[j]);
        if (match != null) return match.group(1);
      }
    }
  }
  return null;
}

/// The current commit SHA, or `null` when not a git checkout.
String? _headSha() {
  final result = Process.runSync('git', ['rev-parse', 'HEAD']);
  if (result.exitCode != 0) return null;
  return (result.stdout as String).trim();
}

void main() {
  final pubspec = File('pubspec.yaml').readAsStringSync();
  final lock = File('pubspec.lock').readAsStringSync();

  final zuraffaVersion = _pubspecVersion(pubspec);
  final zorphyVersion = _lockedVersion(lock, 'zorphy');
  final sha = _headSha();

  // The release-candidate consumer smoke must not carry path overrides.
  final hasOverrides = RegExp(
    r'^dependency_overrides:',
    multiLine: true,
  ).hasMatch(pubspec);

  final receipt = <String, Object?>{
    'schema': 'downstream.v1',
    'generatedAt': DateTime.now().toUtc().toIso8601String(),
    'line': 'published-pre-release',
    'pathOverrides': hasOverrides,
    'zuraffa': {'version': zuraffaVersion, 'commit': sha},
    'zorphy': {'version': zorphyVersion, 'source': 'pub.dev'},
    'consumers': {
      'zuraffa_ui': {
        'version': 'v8',
        'status': hasOverrides ? 'path-override-present' : 'published-line',
        'contract':
            'provider-side (test/integration/zuraffa_ui_v8_contract_test.dart)',
        'liveSuiteOwner': 'arrrrny/zuraffa_ui',
      },
      'zikzak_inappwebview': {
        'version': 'v7',
        'status': 'dropped',
        'reason': 'issue 2167 retitled "no v7"; v7 consumer out of scope',
      },
    },
  };

  // Not `.zfa/receipts/`: the proof chain owns that directory and grades
  // every non-proof `*.json` there as receipt drift (zuraffa#2507).
  final out = Directory('.zfa/manifests')..createSync(recursive: true);
  final file = File('${out.path}/downstream.v1.json');
  file.writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(receipt)}\n',
  );

  stdout.writeln('wrote ${file.path}');
  stdout.writeln(
    'zuraffa $zuraffaVersion @ ${sha ?? 'no-git'} | '
    'zorphy ${zorphyVersion ?? 'unknown'} | pathOverrides=$hasOverrides',
  );

  if (hasOverrides) {
    stderr.writeln(
      'ERROR: dependency_overrides present — the release-candidate smoke must '
      'run against published artifacts, not path overrides.',
    );
    exit(1);
  }
  if (zorphyVersion == null) {
    stderr.writeln('ERROR: zorphy not resolved in pubspec.lock.');
    exit(1);
  }
}

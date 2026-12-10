import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

/// `scripts/publish.sh` reads BOTH version sources and refuses to publish when
/// they disagree, so the pair is a release contract: a bump that moves one and
/// not the other stops the release instead of shipping drift.
void main() {
  test('the const matches the pubspec version', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final declared = RegExp(
      r'^version: (.+)$',
      multiLine: true,
    ).firstMatch(pubspec)!.group(1)!.trim();

    expect(version, declared);
    expect(packageVersion, declared);
  });

  test('the version is on the prerelease line', () {
    expect(version, matches(r'^\d+\.\d+\.\d+-dev\.\d+$'));
  });

  test('the publish gate reads the const, not this doc', () {
    // The gate extracts the assignment with a line matcher. A doc comment that
    // repeats the pattern makes it read the comment — measured on this file.
    final source = File('lib/src/version.dart').readAsLinesSync();
    final assignments = source.where(
      (line) => RegExp(r"version = '").hasMatch(line),
    );

    expect(assignments, hasLength(1));
    expect(assignments.single, contains("'$version'"));
  });
}

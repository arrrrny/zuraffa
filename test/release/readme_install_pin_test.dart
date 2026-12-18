// Issue #2474: the README install guide is a release surface. The fleet
// mono-version bump rewrites every `zuraffa: ^<version>` line, and a
// truncating rewrite once left `^8.0.0-dev.49-dev.49-dev.48-dev.47` behind
// while `scripts/update_fleet.sh <V> --check` kept flagging the repo.
// Grade the committed README against pubspec.yaml so the drift cannot
// ride in again unnoticed.
import 'dart:io';

import 'package:test/test.dart';

void main() {
  test('every README zuraffa install pin is the package version', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final version = RegExp(
      r'^version:\s*(\S+)',
      multiLine: true,
    ).firstMatch(pubspec)?.group(1);
    expect(version, isNotNull, reason: 'pubspec.yaml declares no version');

    final readme = File('README.md').readAsStringSync();
    final pins = RegExp(r'zuraffa:\s*\^([0-9][0-9A-Za-z.+-]*)')
        .allMatches(readme)
        .map((match) => match.group(1)!)
        .toList();

    expect(pins, isNotEmpty, reason: 'README has no zuraffa install pin');
    for (final pin in pins) {
      expect(
        pin,
        version,
        reason: 'README pins zuraffa ^$pin but pubspec.yaml is $version',
      );
    }
  });
}

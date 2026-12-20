// The framework line's order is a topological claim: a stop that depends on
// another stop must release after it (arrrrny/zuraffa#2460, #2465). The
// manifest is the v8 train's authority, and scripts/publish_fleet.sh's EDGES
// is the fleet's declared dependency graph (the legacy v7 cascade still
// carries it). Grading one against the other is what keeps the order honest:
// a dry run cannot catch a wrong order, because only a real release's handoff
// wait would surface it.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// Every `pkg|dep` line of scripts/publish_fleet.sh's EDGES heredoc.
List<(String, String)> fleetEdges(String script) {
  final lines = const LineSplitter().convert(script);
  final start = lines.indexWhere((line) => line.startsWith('EDGES='));
  if (start < 0) {
    throw StateError('no EDGES heredoc found in scripts/publish_fleet.sh');
  }
  final edges = <(String, String)>[];
  for (final line in lines.skip(start + 1)) {
    if (line.trim() == 'EOF') break;
    final parts = line.trim().split('|');
    if (parts.length == 2) edges.add((parts[0], parts[1]));
  }
  return edges;
}

void main() {
  final manifest = jsonDecode(
    File('release-train.json').readAsStringSync(),
  ) as Map<String, Object?>;
  final stops = [
    for (final stop in manifest['stops'] as List)
      (stop as Map<String, Object?>)['repo'] as String,
  ];
  final edges = fleetEdges(File('scripts/publish_fleet.sh').readAsStringSync());

  test('the manifest declares the eight framework stops exactly once', () {
    expect(stops, hasLength(8));
    expect(stops.toSet(), {
      'zuraffa_core',
      'zuraffa_codegen',
      'zuraffa',
      'zuraffa_flutter',
      'zuraffa_ui',
      'zuraffa_agent',
      'zuraffa_browser_core',
      'zuraffa_browser_agent',
    });
  });

  // Issue #2511: zuraffa_agent, zuraffa_browser_core and
  // zuraffa_browser_agent are on the same 8.0.0-dev.N line, and each consumes
  // stops that precede it, so all three come after
  // zuraffa/zuraffa_flutter/zuraffa_ui.
  test('zuraffa_agent and the browser packages are the last stops', () {
    int at(String repo) => stops.indexOf(repo);
    for (final repo in [
      'zuraffa_agent',
      'zuraffa_browser_core',
      'zuraffa_browser_agent',
    ]) {
      expect(at(repo), greaterThan(at('zuraffa')));
      expect(at(repo), greaterThan(at('zuraffa_flutter')));
      expect(at(repo), greaterThan(at('zuraffa_ui')));
    }
    expect(at('zuraffa_agent'), lessThan(at('zuraffa_browser_core')));
    // zuraffa_browser_agent composes zuraffa_agent and zuraffa_browser_core,
    // so both must be live before it releases.
    expect(at('zuraffa_browser_core'), lessThan(at('zuraffa_browser_agent')));
  });

  test('every stop releases after the fleet stops it depends on', () {
    expect(
      edges,
      isNotEmpty,
      reason: 'scripts/publish_fleet.sh declares no EDGES',
    );
    final position = {for (var i = 0; i < stops.length; i++) stops[i]: i};
    final violations = [
      for (final (package, dependency) in edges)
        if (position.containsKey(package) &&
            position.containsKey(dependency) &&
            position[package]! < position[dependency]!)
          '$package (stop ${position[package]}) depends on '
              '$dependency (stop ${position[dependency]})',
    ];
    expect(
      violations,
      isEmpty,
      reason:
          'release-train.json order violates scripts/publish_fleet.sh '
          'EDGES',
    );
  });

  // Issue #2500: the 8.0.0-dev.49 line published zuraffa_core LAST, so the
  // three Layer packages have their own order pin: the kernel, then the
  // emitter, then the facade. A manifest reorder that breaks it is exactly
  // the .49 incident, and it must fail here, not in a live publish.
  test('the three Layer stops publish in order: core, codegen, zuraffa', () {
    int at(String repo) => stops.indexOf(repo);
    expect(at('zuraffa_core'), lessThan(at('zuraffa_codegen')));
    expect(at('zuraffa_codegen'), lessThan(at('zuraffa')));
  });

  // The doc's order line is what an operator copies into a manual publish
  // (the .49 order came from one). It must be the manifest order, or the
  // manifest's authority is split in two.
  test(
    'the order documented in docs/release-train.md is the manifest order',
    () {
      final lines = const LineSplitter().convert(
        File('docs/release-train.md').readAsStringSync(),
      );
      final documented = lines
          .where((line) => line.startsWith('zuraffa_core -> '))
          .map((line) => line.split('->').map((s) => s.trim()).toList())
          .toList();
      expect(
        documented,
        isNotEmpty,
        reason: 'docs/release-train.md has no `zuraffa_core -> ...` order line',
      );
      expect(documented.first, stops);
    },
  );
}

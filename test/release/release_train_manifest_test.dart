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

  test('the manifest declares the five framework stops exactly once', () {
    expect(stops, hasLength(5));
    expect(stops.toSet(), {
      'zuraffa_core',
      'zuraffa_codegen',
      'zuraffa',
      'zuraffa_flutter',
      'zuraffa_ui',
    });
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
}

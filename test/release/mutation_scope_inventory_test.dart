// Issue #2406: a mutation scope that names a file or a test path that no
// longer exists sweeps nothing while still looking configured. This suite
// fails closed on both stale-manifest shapes: a `<file>` target missing from
// disk, and a `<command>` naming a missing test path. It also keeps the
// weights census honest: `mutation-weights.txt` must describe exactly the
// scope with a positive count per row, or the shard partition silently
// assigns a scoped file mass 0. The counts are a manual census (measured with
// a no-op sweep command); nothing else in the repo consumes the file yet.
import 'dart:io';

import 'package:test/test.dart';

final String _root = Directory.current.path;

String _read(String path) => File('$_root/$path').readAsStringSync();

bool _exists(String path) =>
    File('$_root/$path').existsSync() || Directory('$_root/$path').existsSync();

/// The `<file>` targets the manifest lists.
Set<String> scopeTargets(String xml) =>
    RegExp(r'<file>([^<]+)</file>')
        .allMatches(xml)
        .map((match) => match.group(1)!.trim())
        .toSet();

/// Every `<command>` body in the manifest.
List<String> commandTexts(String xml) =>
    RegExp(r'<command[^>]*>([^<]*)</command>')
        .allMatches(xml)
        .map((match) => match.group(1)!.trim())
        .toList();

/// True when a test-command token names a filesystem path: it carries a
/// separator, is the `test` directory itself, or ends in `.dart`.
bool _namesPath(String token) =>
    !token.startsWith('-') &&
    (token == 'test' || token.contains('/') || token.endsWith('.dart'));

/// The filesystem paths a manifest's test commands name.
Set<String> commandPaths(String xml) =>
    commandTexts(xml)
        .expand((line) => line.split(RegExp(r'\s+')))
        .where((token) => token.isNotEmpty && _namesPath(token))
        .toSet();

/// The `<path> <mutant count>` table, comments and blank lines skipped.
Map<String, int> weightsTable(String text) {
  final table = <String, int>{};
  for (final line in text.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
    final parts = trimmed.split(RegExp(r'\s+'));
    expect(parts, hasLength(2), reason: 'malformed weights row: $line');
    table[parts[0]] = int.parse(parts[1]);
  }
  return table;
}

// --- issue #2656: the enumerated production surface ------------------

/// The four scope directories the issue #2656 additions name.
const List<String> _scopeDirs = [
  'lib/src/persistence',
  'lib/src/di',
  'lib/src/sync',
  'lib/src/infrastructure/durable',
];

/// The eight core runtime files the issue #2656 lists by path.
const List<String> _coreRuntimeFiles = [
  'lib/src/sync/http_json_sync_transport.dart',
  'lib/src/persistence/persistent_store_adapter.dart',
  'lib/src/di/zuraffa_bootstrap.dart',
  'lib/src/persistence/persistent_rows.dart',
  'lib/src/testing/fault_injecting_task_storage.dart',
  'lib/src/testing/fault_injecting_outbox_storage.dart',
  'lib/src/persistence/in_memory_store_datasource.dart',
  'lib/src/data/providers/persisted_session_provider.dart',
];

/// A barrel-only file re-exports without implementing: after stripping
/// comments and directives, nothing but directives remains. The issue's
/// non-goal excludes barrel-only exports from the scope, so they must not
/// enter the census.
bool _isBarrelOnly(String path) {
  final src = File('$_root/$path').readAsStringSync();
  final stripped = src
      .replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), '')
      .replaceAll(RegExp(r'//[^\n]*'), '');
  return stripped.split('\n').every((line) {
    final t = line.trim();
    return t.isEmpty ||
        t.startsWith('import ') ||
        t.startsWith('export ') ||
        t.startsWith('part ') ||
        t.startsWith('part of');
  });
}

/// Every non-barrel Dart file under [dirs], repo-relative.
Set<String> _nonBarrelUnder(List<String> dirs) {
  final files = <String>{};
  for (final dir in dirs) {
    final root = Directory('$_root/$dir');
    if (!root.existsSync()) continue;
    for (final entity in root.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final rel = entity.path.substring('$_root/'.length);
      if (!_isBarrelOnly(rel)) files.add(rel);
    }
  }
  return files;
}

/// The issue #2656 enumerated production surface: every non-barrel file
/// under the four scope dirs plus the eight core runtime files.
Set<String> _enumeratedSurface() =>
    {..._nonBarrelUnder(_scopeDirs), ..._coreRuntimeFiles};

void main() {
  final String scope = _read('mutation-scope.xml');
  final Set<String> targets = scopeTargets(scope);

  group('mutation-scope.xml names only things that exist', () {
    test('it lists at least one file', () {
      expect(targets, isNotEmpty, reason: 'the scope lists no files');
    });

    test('every scoped file exists', () {
      final missing = targets.where((path) => !_exists(path)).toList()..sort();
      expect(missing, isEmpty, reason: 'scope names missing files: $missing');
    });

    test('every test path its command names exists', () {
      final missing = commandPaths(
        scope,
      ).where((path) => !_exists(path)).toList()..sort();
      expect(
        missing,
        isEmpty,
        reason: 'the scope command names missing paths: $missing',
      );
    });
  });

  group('mutation-weights.txt describes exactly the scope', () {
    test('every scoped file has a row and every row names a scoped file', () {
      final table = weightsTable(_read('mutation-weights.txt'));
      final stale = table.keys.toSet().difference(targets);
      final unmeasured = targets.difference(table.keys.toSet());
      expect(
        stale,
        isEmpty,
        reason: 'rows naming files the scope no longer judges: $stale',
      );
      expect(
        unmeasured,
        isEmpty,
        reason: 'scoped files sweeping with mass 0: $unmeasured',
      );
    });

    test('every weight is a positive mutant count', () {
      final table = weightsTable(_read('mutation-weights.txt'));
      for (final entry in table.entries) {
        expect(
          entry.value,
          greaterThan(0),
          reason: '${entry.key} has a stale or zero count: ${entry.value}',
        );
      }
    });
  });

  group('issue #2656: the enumerated production surface is guarded', () {
    test('every non-barrel file under the four scope dirs is in the scope',
        () {
      final unscoped = _nonBarrelUnder(_scopeDirs)
          .where((path) => !targets.contains(path))
          .toList()
        ..sort();
      expect(
        unscoped,
        isEmpty,
        reason:
            'non-barrel scope files missing from mutation-scope.xml: '
            '$unscoped',
      );
    });

    test('every listed core runtime file is in the scope', () {
      final missing = _coreRuntimeFiles
          .where((path) => !targets.contains(path))
          .toList()
        ..sort();
      expect(
        missing,
        isEmpty,
        reason: 'core runtime files missing from mutation-scope.xml: $missing',
      );
    });

    test('every enumerated surface path exists on disk', () {
      final missing =
          _enumeratedSurface().where((path) => !_exists(path)).toList()..sort();
      expect(
        missing,
        isEmpty,
        reason: 'enumerated surface paths missing from disk: $missing',
      );
    });

    test('guarded ratio over the enumerated surface is >= 0.70', () {
      final surface = _enumeratedSurface();
      final guarded = surface.where(targets.contains).length;
      final ratio = guarded / surface.length;
      expect(
        ratio,
        greaterThanOrEqualTo(0.70),
        reason:
            'guarded ${guarded}/${surface.length} '
            '${(ratio * 100).toStringAsFixed(1)}% < 70%',
      );
    });
  });
}

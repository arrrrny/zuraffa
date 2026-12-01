// AppAssetsBuilder — emits typed `AppAssets` constants from a generated
// Flutter app's pubspec `flutter: assets:` list (issue #2315, ZFA-008 /
// ZCG-010).
//
// The framework stays pure Dart (Constitution VII): the asset scan reads
// the target app's pubspec and the emitted `AppAssets` source is a plain
// Dart library of `static const String` constants — no Flutter import —
// so it analyzes clean in any package that declares the assets.
//
// Emission is deterministic (same asset list → same bytes): the asset
// list is de-duplicated and sorted before identifiers are derived, so a
// reordering of the pubspec `assets:` block never changes the output.
library;

import 'package:dart_style/dart_style.dart';

/// One emitted asset: the pubspec path and the Dart identifier derived
/// from it.
class AppAssetConstant {
  const AppAssetConstant({required this.identifier, required this.path});

  /// The `static const String` member name (a valid Dart identifier).
  final String identifier;

  /// The asset path exactly as declared in the pubspec.
  final String path;
}

/// Emits `abstract final class AppAssets` from a pubspec asset list.
class AppAssetsBuilder {
  const AppAssetsBuilder();

  static final DartFormatter _formatter = DartFormatter(
    languageVersion: DartFormatter.latestLanguageVersion,
  );

  /// Builds the `AppAssets` library source for [assets] (the raw
  /// `flutter: assets:` entries — files and `dir/` directory entries).
  String build({List<String> assets = const []}) {
    final constants = _constantsFor(assets);
    final buffer = StringBuffer()
      ..writeln('// GENERATED - DO NOT EDIT')
      ..writeln('//')
      ..writeln('// AppAssets — typed asset path constants (issue #2315).')
      ..writeln(
        '// Emitted by `zfa` from the target pubspec `flutter: assets:`',
      )
      ..writeln('// list. Regenerate with `zfa build`; never edit by hand.')
      ..writeln()
      ..writeln('abstract final class AppAssets {');

    if (constants.isEmpty) {
      buffer.writeln('  // No assets declared in pubspec.yaml.');
    } else {
      for (final c in constants) {
        buffer.writeln("  static const String ${c.identifier} = '${c.path}';");
      }
    }

    buffer.writeln('}');

    return _formatter.format(buffer.toString());
  }

  /// Derives the de-duplicated, deterministically ordered constants.
  List<AppAssetConstant> _constantsFor(List<String> assets) {
    final usedIdentifiers = <String>{};
    final result = <AppAssetConstant>[];

    // De-duplicate and sort BEFORE deriving identifiers so a colliding
    // identifier's numeric suffix follows path order, not input order —
    // a reordering of the pubspec `assets:` block never changes the output.
    final paths =
        assets.map((r) => r.trim()).where((p) => p.isNotEmpty).toSet().toList()
          ..sort();
    for (final path in paths) {
      result.add(
        AppAssetConstant(
          identifier: _identifierFor(path, usedIdentifiers),
          path: path,
        ),
      );
    }

    return result;
  }

  /// Derives a valid, collision-free camelCase identifier from [path].
  String _identifierFor(String path, Set<String> used) {
    // Strip a trailing slash (directory asset) and any leading slash.
    var base = path.replaceAll(RegExp(r'/+$'), '');
    final lastSegment = base.split('/').last;

    // Split on every non-alphanumeric boundary into words.
    final words = lastSegment
        .split(RegExp(r'[^A-Za-z0-9]+'))
        .where((w) => w.isNotEmpty)
        .toList();

    var identifier = words.isEmpty
        ? 'asset'
        : words.first.toLowerCase() +
              words
                  .skip(1)
                  .map((w) => w[0].toUpperCase() + w.substring(1).toLowerCase())
                  .join();

    // A leading digit is not a valid identifier start.
    if (identifier.isEmpty || RegExp(r'^[0-9]').hasMatch(identifier)) {
      identifier = 'asset${identifier.isEmpty ? '' : identifier}';
    }

    // Disambiguate collisions with a numeric suffix.
    var candidate = identifier;
    var suffix = 2;
    while (used.contains(candidate)) {
      candidate = '$identifier$suffix';
      suffix++;
    }
    used.add(candidate);
    return candidate;
  }
}

/// The honest verdict of a missing-asset reconciliation (issue #2315).
///
/// Never collapse a missing input into a pass: an empty declared list is
/// `ok`, but a declared asset absent from disk is a failure.
class AppAssetsVerifyResult {
  const AppAssetsVerifyResult({required this.missing});

  /// The declared assets that do not exist on disk (sorted).
  final List<String> missing;

  /// True when nothing is missing.
  bool get ok => missing.isEmpty;
}

/// Reconciles a declared asset list against what actually exists on disk.
class AppAssetsVerifier {
  const AppAssetsVerifier();

  /// Verifies [declaredAssets] against [existingPaths] (the set of paths
  /// present on disk). Pure and deterministic — the caller supplies the
  /// disk facts so the check is hermetic in tests.
  static Future<AppAssetsVerifyResult> verify({
    required List<String> declaredAssets,
    required Set<String> existingPaths,
  }) async {
    final missing = <String>[];
    for (final raw in declaredAssets) {
      final path = raw.trim();
      if (path.isEmpty) continue;
      // A directory asset (`dir/`) is satisfied when any existing path
      // lives under it.
      final isDir = path.endsWith('/');
      final present = isDir
          ? existingPaths.any((e) => e.startsWith(path))
          : existingPaths.contains(path);
      if (!present) missing.add(path);
    }
    missing.sort();
    return AppAssetsVerifyResult(missing: missing);
  }
}

/// Scans a target app's `pubspec.yaml` for its `flutter: assets:` list.
///
/// The parser is intentionally narrow (issue #2315): it reads the
/// `flutter:` block's `assets:` sequence — the only place a Flutter app
/// declares bundled assets — and returns the raw entries (files and
/// `dir/` directory entries) in declaration order. Anything it cannot
/// parse yields an empty list rather than a guess, so a malformed pubspec
/// never produces invented constants.
class AppAssetsScanner {
  const AppAssetsScanner();

  /// Returns the `flutter: assets:` entries declared in [pubspecContent].
  List<String> scan(String pubspecContent) {
    final lines = pubspecContent.split('\n');
    final assets = <String>[];

    // Locate the top-level `flutter:` block (a non-indented `flutter:`).
    var flutterIdx = -1;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].startsWith('flutter:')) {
        flutterIdx = i;
        break;
      }
    }
    if (flutterIdx < 0) return assets;

    // Walk the block's indented children looking for `  assets:`.
    var inAssets = false;
    var assetsIndent = -1;
    for (var i = flutterIdx + 1; i < lines.length; i++) {
      final line = lines[i];
      // Left the `flutter:` block (a non-indented, non-empty line).
      if (line.isNotEmpty && !line.startsWith(' ')) break;

      if (!inAssets) {
        final trimmed = line.trim();
        if (trimmed.startsWith('assets:')) {
          inAssets = true;
          assetsIndent = line.length - line.trimLeft().length;
          // Inline form `assets: [a, b]` is uncommon in Flutter pubspecs;
          // the block form below is the canonical shape.
        }
        continue;
      }

      // Inside the `assets:` block: collect `- <path>` list items at the
      // item indent (deeper than the `assets:` key).
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      if (trimmed.startsWith('- ')) {
        final value = trimmed.substring(2).trim();
        // Strip surrounding quotes if present.
        final unquoted =
            (value.startsWith('"') && value.endsWith('"')) ||
                (value.startsWith("'") && value.endsWith("'"))
            ? value.substring(1, value.length - 1)
            : value;
        if (unquoted.isNotEmpty) assets.add(unquoted);
        continue;
      }
      // A sibling key at the `assets:` indent ends the assets block.
      final indent = line.length - line.trimLeft().length;
      if (indent <= assetsIndent && trimmed.endsWith(':')) break;
    }

    return assets;
  }
}

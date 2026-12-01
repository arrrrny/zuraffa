// Issue #2315 — AppAssetsBuilder: emit typed `AppAssets` constants from a
// generated app's pubspec `flutter: assets:` list (ZFA-008 / ZCG-010).
//
// The builder scans the asset paths a target Flutter app declares in its
// pubspec and emits ONE self-contained Dart source declaring
// `abstract final class AppAssets` with a typed `static const String` per
// asset, plus the missing-asset verify that fails `zfa verify` when a
// referenced asset is absent from the pubspec or missing on disk.
library;

import 'package:test/test.dart';
import 'package:zuraffa/src/skin/builders/app_assets_builder.dart';

void main() {
  group('issue #2315 — AppAssetsBuilder.build', () {
    test('emits an abstract final class AppAssets', () {
      final src = const AppAssetsBuilder().build(
        assets: const ['assets/images/logo.png'],
      );
      expect(src, contains('abstract final class AppAssets'));
    });

    test('emits a typed static const String per asset', () {
      final src = const AppAssetsBuilder().build(
        assets: const ['assets/images/logo.png'],
      );
      expect(src, contains('static const String'));
      expect(src, contains("'assets/images/logo.png'"));
    });

    test('derives a valid Dart identifier from the asset path', () {
      final src = const AppAssetsBuilder().build(
        assets: const ['assets/images/app-icon.png'],
      );
      // `app-icon.png` -> a camelCase identifier, never a raw path with
      // dashes/dots (which would not compile).
      expect(src, contains('static const String appIcon'));
      expect(src, isNot(contains('static const String app-icon')));
    });

    test('handles directory assets (trailing slash) deterministically', () {
      final src = const AppAssetsBuilder().build(
        assets: const ['assets/fonts/'],
      );
      expect(src, contains('static const String'));
      expect(src, contains("'assets/fonts/'"));
    });

    test('emits an empty-but-valid class when there are no assets', () {
      final src = const AppAssetsBuilder().build(assets: const []);
      expect(src, contains('abstract final class AppAssets'));
    });

    test('is deterministic — same assets produce byte-identical output', () {
      const assets = ['assets/a.png', 'assets/b/c.png'];
      final a = const AppAssetsBuilder().build(assets: assets);
      final b = const AppAssetsBuilder().build(assets: assets);
      expect(a, equals(b));
    });

    test(
      'is deterministic under reorder — colliding identifiers are stable',
      () {
        // Two assets derive the same identifier (`logoPng`); the numeric
        // suffix must follow path order, not input order, so a reordering
        // of the pubspec `assets:` block never changes the emitted bytes.
        const forward = ['assets/a/logo.png', 'assets/b/logo.png'];
        const reversed = ['assets/b/logo.png', 'assets/a/logo.png'];
        final a = const AppAssetsBuilder().build(assets: forward);
        final b = const AppAssetsBuilder().build(assets: reversed);
        expect(a, equals(b));
      },
    );
  });

  group('issue #2315 — AppAssets.verifyMissing', () {
    test('passes when every declared asset exists on disk', () async {
      final result = await AppAssetsVerifier.verify(
        declaredAssets: const ['assets/images/logo.png'],
        existingPaths: const {'assets/images/logo.png'},
      );
      expect(result.missing, isEmpty);
      expect(result.ok, isTrue);
    });

    test('fails when a declared asset is missing on disk', () async {
      final result = await AppAssetsVerifier.verify(
        declaredAssets: const ['assets/images/logo.png', 'assets/audio/x.mp3'],
        existingPaths: const {'assets/images/logo.png'},
      );
      expect(result.ok, isFalse);
      expect(result.missing, contains('assets/audio/x.mp3'));
    });

    test('reports an empty missing set as ok', () async {
      final result = await AppAssetsVerifier.verify(
        declaredAssets: const [],
        existingPaths: const {},
      );
      expect(result.ok, isTrue);
      expect(result.missing, isEmpty);
    });
  });

  group('issue #2315 — AppAssetsScanner.scan', () {
    test('reads the flutter: assets: block entries in order', () {
      const pubspec = '''
name: demo
flutter:
  uses-material-design: true
  assets:
    - assets/images/logo.png
    - assets/fonts/
''';
      final assets = const AppAssetsScanner().scan(pubspec);
      expect(assets, ['assets/images/logo.png', 'assets/fonts/']);
    });

    test('returns empty when there is no flutter: block', () {
      const pubspec = 'name: demo\ndependencies:\n  foo: ^1.0.0\n';
      expect(const AppAssetsScanner().scan(pubspec), isEmpty);
    });

    test('returns empty when flutter: has no assets: key', () {
      const pubspec = 'name: demo\nflutter:\n  uses-material-design: true\n';
      expect(const AppAssetsScanner().scan(pubspec), isEmpty);
    });

    test('stops at the next sibling key under flutter:', () {
      const pubspec = '''
flutter:
  assets:
    - assets/a.png
  fonts:
    - family: Roboto
''';
      expect(const AppAssetsScanner().scan(pubspec), ['assets/a.png']);
    });

    test('strips surrounding quotes from entries', () {
      const pubspec = '''
flutter:
  assets:
    - "assets/a.png"
    - 'assets/b.png'
''';
      expect(const AppAssetsScanner().scan(pubspec), [
        'assets/a.png',
        'assets/b.png',
      ]);
    });
  });
}

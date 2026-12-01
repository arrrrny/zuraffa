import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

/// The representative v7 corpus ships under
/// `test/migration/fixtures/v7_representative_app/`. This suite runs the
/// codemod over a COPY of that corpus (the fixture itself stays pristine so a
/// rollback always has the original to restore) and asserts the pipeline
/// contract from issue #2168:
///
/// - the pre-migration corpus is present and v7-shaped;
/// - a dry run changes no file;
/// - `--apply` migrates the tree;
/// - a second run is a no-op;
/// - the original corpus is a clean rollback source.
void main() {
  final repoRoot = Directory.current.path;
  final fixtureSrc = p.join(
    repoRoot,
    'test',
    'migration',
    'fixtures',
    'v7_representative_app',
  );

  late Directory work;

  setUp(() async {
    work = await Directory.systemTemp.createTemp('v8_corpus_');
    await _copyDir(Directory(fixtureSrc), Directory(p.join(work.path, 'app')));
  });

  tearDown(() async {
    if (work.existsSync()) await work.delete(recursive: true);
  });

  test('the representative corpus is present and v7-shaped', () {
    final lib = Directory(p.join(fixtureSrc, 'lib'));
    expect(lib.existsSync(), isTrue, reason: 'corpus lib/ must exist');

    final sources = lib
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .toList();
    expect(sources, isNotEmpty);

    final joined = sources.map((f) => f.readAsStringSync()).join('\n');
    // The corpus must exercise the v7 constructs the codemod targets.
    expect(joined, contains('BackgroundUseCase'));
    expect(joined, contains('StreamUseCase'));
    expect(joined, contains('mockMap'));
    expect(joined, contains('Presenter'));
    // And a custom serializer the codemod must preserve.
    expect(joined, contains('fromJson'));
  });

  test('dry run changes no file', () async {
    final before = _snapshot(p.join(work.path, 'app'));
    final codemod = const V8Codemod();
    final report = await codemod.run(
      projectDir: p.join(work.path, 'app'),
      dryRun: true,
    );
    final after = _snapshot(p.join(work.path, 'app'));

    expect(report.filesChanged, isNotEmpty);
    expect(after, equals(before));
  });

  test('apply migrates the tree and a second run is a no-op', () async {
    final appDir = p.join(work.path, 'app');
    final codemod = const V8Codemod();

    final first = await codemod.run(projectDir: appDir);
    expect(first.filesChanged, isNotEmpty);

    final once = _snapshot(appDir);
    final second = await codemod.run(projectDir: appDir);
    final twice = _snapshot(appDir);

    expect(second.filesChanged, isEmpty, reason: 'second run must be a no-op');
    expect(twice, equals(once));

    // The migrated tree no longer carries the v7 base classes in code
    // (comments are preserved, so check the extends clause specifically).
    final joined = _readAll(appDir);
    expect(joined, isNot(contains('extends BackgroundUseCase')));
    expect(joined, isNot(contains('extends StreamUseCase')));

    // Compile/analyze gate: every migrated file must parse as valid Dart.
    // Substring assertions alone let a rewrite that stitches a dangling
    // `async`/`{...}` onto a signature stay green (issue #2168 review).
    for (final f
        in Directory(appDir)
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart'))) {
      expect(
        () => parseString(content: f.readAsStringSync()),
        returnsNormally,
        reason: '${f.path} must parse after migration',
      );
    }
  });

  test('the original fixture is a clean rollback source', () {
    // The fixture under test/ is never mutated by the suite (we copy it), so
    // it always holds the original v7 bytes a rollback restores.
    final joined = _readAll(fixtureSrc);
    expect(joined, contains('BackgroundUseCase'));
    expect(joined, contains('mockMap'));
  });
}

Map<String, String> _snapshot(String dir) {
  final out = <String, String>{};
  for (final f in Directory(dir).listSync(recursive: true).whereType<File>()) {
    out[p.relative(f.path, from: dir)] = f.readAsStringSync();
  }
  return out;
}

String _readAll(String dir) {
  final buf = StringBuffer();
  for (final f
      in Directory(dir)
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))) {
    buf.writeln(f.readAsStringSync());
  }
  return buf.toString();
}

Future<void> _copyDir(Directory src, Directory dst) async {
  await dst.create(recursive: true);
  await for (final entity in src.list(followLinks: false)) {
    final target = p.join(dst.path, p.basename(entity.path));
    if (entity is Directory) {
      await _copyDir(entity, Directory(target));
    } else if (entity is File) {
      entity.copySync(target);
    }
  }
}

@Tags(['regression', 'slow'])
library;

import 'dart:io';

import 'package:test/test.dart';
import '../helpers/project_root.dart';

Future<void> main() async {
  final projectRoot = await findProjectRoot();

  String readDoc(String relativePath) {
    final file = File('$projectRoot/$relativePath');
    if (!file.existsSync()) {
      throw StateError('Doc file not found: ${file.path}');
    }
    return file.readAsStringSync();
  }

  List<String> readWebsiteDocs() {
    final docsDir = Directory('$projectRoot/website/docs');
    if (!docsDir.existsSync()) return [];
    return docsDir
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.md') || f.path.endsWith('.mdx'))
        .map((f) => f.readAsStringSync())
        .toList();
  }

  group('Docs command consistency', () {
    test('README.md does NOT contain "zfa generate"', () {
      final content = readDoc('README.md');
      expect(
        content,
        isNot(contains('zfa generate')),
        reason:
            'README.md should not reference the removed "zfa generate" command',
      );
    });

    test('CLI_GUIDE.md does NOT contain "zfa generate"', () {
      final content = readDoc('docs/CLI_GUIDE.md');
      expect(
        content,
        isNot(contains('zfa generate')),
        reason:
            'CLI_GUIDE.md should not reference the removed "zfa generate" command',
      );
    });

    test('SKILL.md does NOT contain "zfa generate"', () {
      final content = readDoc('docs/SKILL.md');
      expect(
        content,
        isNot(contains('zfa generate')),
        reason:
            'SKILL.md should not reference the removed "zfa generate" command',
      );
    });

    test('README.md DOES contain "zfa make"', () {
      final content = readDoc('README.md');
      expect(
        content,
        contains('zfa make'),
        reason: 'README.md should reference the canonical "zfa make" command',
      );
    });

    test('CLI_GUIDE.md DOES contain "zfa make"', () {
      final content = readDoc('docs/CLI_GUIDE.md');
      expect(
        content,
        contains('zfa make'),
        reason:
            'CLI_GUIDE.md should reference the canonical "zfa make" command',
      );
    });

    test('AGENTS.md DOES contain "zfa entity create" AND "zfa make"', () {
      final content = readDoc('AGENTS.md');
      expect(
        content,
        contains('zfa entity create'),
        reason: 'AGENTS.md should reference "zfa entity create"',
      );
      expect(
        content,
        contains('zfa make'),
        reason: 'AGENTS.md should reference "zfa make"',
      );
    });

    test('README.md DOES contain "zfa build"', () {
      final content = readDoc('README.md');
      expect(
        content,
        contains('zfa build'),
        reason: 'README.md should reference "zfa build"',
      );
    });

    test('website/docs does NOT contain "zfa generate"', () {
      final docs = readWebsiteDocs();
      if (docs.isEmpty) {
        return;
      }
      for (var i = 0; i < docs.length; i++) {
        expect(
          docs[i],
          isNot(contains('zfa generate')),
          reason: 'A website/docs file should not reference "zfa generate"',
        );
      }
    });

    // v8 authoritative-guidance gate (issue #2220): the active contributor
    // surfaces must describe the v8 architecture, not the retired v7 one.
    // These reject the stale "canonical v7" / "Zuraffa v7" framing and the
    // fixed-domain-root claim that v8 deliberately breaks, and require the
    // v8 Zorphy-first vocabulary and the authoritative prerelease changelog
    // section to be present.
    test('AGENTS.md does NOT name v7 as the canonical target', () {
      final content = readDoc('AGENTS.md');
      expect(
        content,
        isNot(contains('canonical v7')),
        reason:
            'AGENTS.md must not call v7 the canonical generation workflow (v8 is)',
      );
      expect(
        content,
        isNot(contains('Zuraffa v7 assumes a fixed domain root')),
        reason:
            'AGENTS.md must not document the retired v7 fixed-domain-root assumption',
      );
    });

    test('AGENTS.md names the v8 Zorphy v3 archetype regeneration flow', () {
      final content = readDoc('AGENTS.md');
      expect(
        content,
        contains('ZorphyEntity'),
        reason: 'AGENTS.md should name the v8 Zorphy v3 class archetypes',
      );
      expect(
        content,
        contains('.zorphy.dart'),
        reason: 'AGENTS.md should describe colocated .zorphy.dart regeneration',
      );
    });

    test('README.md does NOT present v7 as the current version', () {
      final content = readDoc('README.md');
      expect(
        content,
        isNot(contains('canonical v7')),
        reason: 'README.md must not call v7 the canonical workflow',
      );
      expect(
        content,
        isNot(contains('Zuraffa v7 standardizes')),
        reason:
            'README.md must not present v7 as the current generation contract',
      );
    });

    test('README.md does NOT claim a fixed domain root', () {
      final content = readDoc('README.md');
      expect(
        content,
        isNot(contains('fixed domain root')),
        reason:
            'README.md must not frame the domain root as fixed — v8 keeps a '
            'conventional domain root by default, not a hard contract',
      );
    });

    test('docs/CLI_GUIDE.md does NOT claim fixed domain/entity roots', () {
      final content = readDoc('docs/CLI_GUIDE.md');
      expect(
        content,
        isNot(contains('fixed domain root')),
        reason:
            'CLI_GUIDE.md must not frame the domain root as fixed — v8 keeps a '
            'conventional domain root by default, not a hard contract',
      );
      expect(
        content,
        isNot(contains('fixed entity root')),
        reason:
            'CLI_GUIDE.md must not frame the entity root as fixed — v8 keeps a '
            'conventional entity root by default',
      );
    });

    test('docs/SKILL.md does NOT name v7 as the canonical target', () {
      final content = readDoc('docs/SKILL.md');
      expect(
        content,
        isNot(contains('canonical v7')),
        reason: 'docs/SKILL.md must not call v7 the canonical workflow',
      );
    });

    test('CHANGELOG.md has an authoritative 8.0.0-dev.1 section above 7.6.1', () {
      final content = readDoc('CHANGELOG.md');
      final v8Index = content.indexOf('## 8.0.0-dev.1');
      final v761Index = content.indexOf('## 7.6.1');
      expect(
        v8Index,
        isNonNegative,
        reason: 'CHANGELOG.md must carry a top-level 8.0.0-dev.1 section',
      );
      expect(
        v761Index,
        isNonNegative,
        reason: 'CHANGELOG.md must still carry the 7.6.1 section',
      );
      expect(
        v8Index,
        lessThan(v761Index),
        reason: 'the 8.0.0-dev.1 section must sit above 7.6.1 (current first)',
      );
      expect(
        content,
        isNot(contains('## [Unreleased]')),
        reason:
            'the misleading [Unreleased] headers must be consolidated into the '
            'authoritative 8.0.0-dev.1 section',
      );
    });
  });
}

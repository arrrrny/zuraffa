/// `TrackedGeneratedOutputGuard` — spec 1540 restore-or-refuse protection
/// for git-tracked hand-authored generated-name files (`.g.dart`).
///
/// ## Problem (issue #1540)
///
/// json_serializable's builder reserves `<lib>.g.dart` as the output for
/// EVERY library in `generate_for`. A pre-existing `.g.dart` with no
/// producing generator run in the current build is indistinguishable from an
/// orphaned output by filename convention, so build_runner's stale-output
/// cleanup DELETES it. When a source declares `part 'engine_event.g.dart';`,
/// `zfa build` then fails its own completeness gate
/// (`BuildCommand.verifyDeclaredPartsOrFail`) and exits non-zero — inside
/// `zfa tdd refactor` the build pass misfire-stops and the loop dead-ends
/// with no restore remedy, leaving a broken tree.
///
/// ## Contract
///
///   1. **Snapshot (pre-build)** — [capture] records the exact bytes of
///      every generated-name file that is BOTH tracked in git's index AND
///      present on disk. A file the user staged for removal (`git rm`) is
///      not in the index → not protected (intended deletion). A file the
///      user deleted unstaged pre-build does not exist at capture → not
///      protected. A file a generator legitimately rewrites still exists
///      post-build → never flagged.
///   2. **Detection (post-build)** — [detectDeleted] returns snapshot
///      members that no longer exist on disk.
///   3. **Restore** — [restore] writes the captured pre-build bytes back.
///      Restoring captured bytes (not `git checkout --`) preserves unstaged
///      hand edits. Restore never creates directories: a deletion that also
///      removed the parent directory is a larger anomaly that must be
///      refused, not silently half-repaired. Unrestorable deletions land in
///      `TrackedGeneratedRestoreResult.failed` and the caller MUST refuse
///      with [restoreRemedyLines] instead of leaving the tree broken.
///   4. **Disabled outside git** — when the project is not inside a git work
///      tree or the `git` binary is unavailable, every method degrades to a
///      no-op (empty tracking set / empty snapshot / empty detections), so
///      non-git projects keep byte-identical build behavior.
///   5. **Rewrites (issue #1953)** — [detectRewritten] reports snapshot
///      members that still exist with DIFFERENT bytes. Meaningful only on a
///      FAILED build (the caller decides): there the half-applied rewrite of
///      a tracked placeholder must not survive the failure, so the caller
///      restores the pre-build bytes and points at the `build.yaml`
///      `generate_for.exclude` fix. On a successful build a rewrite is a
///      generator legitimately producing its output and is never flagged.
///      The Hive registrar host file (`hive_registrar.dart`) is watched by
///      basename — a generated-name output with no generated suffix.
///
/// Hard constraint (issue #1540): this guard NEVER touches build_runner
/// internals or json_serializable behavior. It observes the working tree
/// through `git ls-files` (read-only) and restores deleted tracked files.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// The documentation page every remedy message references (FR-9).
const String kHandAuthoredPlaceholderDoc =
    'docs/hand-authored-g-dart-placeholders.md';

/// The generated-name suffixes the build step already special-cases
/// (`verifyDeclaredPartsOrFail`, `hasGeneratedOutputs`).
///
/// `.g.dart` and `.zorphy.dart`: json_serializable reserves `<lib>.g.dart`
/// for every library in `generate_for`, which is what makes a hand-authored
/// one indistinguishable from an orphaned output. Zorphy v3 emits colocated
/// `<library>.zorphy.dart` parts that are committed and must be regenerated
/// before publish (issue #2351).
const List<String> kGeneratedSuffixes = <String>['.g.dart', '.zorphy.dart'];

/// The Hive registrar host file (`lib/src/cache/hive_registrar.dart` in the
/// canonical layout): build_runner output in projects that enable
/// hive_ce_generator's registrar flow, yet its name carries no generated
/// suffix — so it is tracked by basename, not suffix (issue #1953).
const String kHiveRegistrarFileName = 'hive_registrar.dart';

/// One pre-build snapshot of git-tracked generated-name files.
///
/// [files] maps project-relative paths (forward slashes) to the exact bytes
/// captured before the build ran. [enabled] is false when the guard could
/// not establish git tracking (no repository, no git binary, git failure) —
/// every consumer must treat a disabled snapshot as a no-op.
class TrackedGeneratedSnapshot {
  const TrackedGeneratedSnapshot({
    this.files = const <String, List<int>>{},
    this.enabled = false,
  });

  /// Project-relative path (forward slashes) → exact pre-build bytes.
  final Map<String, List<int>> files;

  /// False when git tracking could not be established (guard disabled).
  final bool enabled;

  /// An empty, disabled snapshot — the no-op result outside git.
  static const TrackedGeneratedSnapshot disabled = TrackedGeneratedSnapshot();
}

/// The outcome of one [TrackedGeneratedOutputGuard.restore] attempt.
class TrackedGeneratedRestoreResult {
  const TrackedGeneratedRestoreResult({
    this.restored = const <String>[],
    this.failed = const <String>[],
  });

  /// Paths successfully restored to their exact pre-build bytes.
  final List<String> restored;

  /// Paths whose deletion could NOT be undone (missing bytes or failed
  /// write — e.g. the parent directory is gone). Callers must refuse.
  final List<String> failed;

  /// True when every requested deletion was restored.
  bool get fullyRestored => failed.isEmpty;
}

/// Snapshot / detect / restore service for git-tracked generated-name files.
///
/// See the library doc for the full spec-1540 contract. All filesystem and
/// git operations root at [projectRoot] (never `Directory.current` mutation).
class TrackedGeneratedOutputGuard {
  TrackedGeneratedOutputGuard({
    String? projectRoot,
    List<String>? generatedSuffixes,
  }) : projectRoot = projectRoot ?? Directory.current.path,
       generatedSuffixes = generatedSuffixes ?? kGeneratedSuffixes;

  /// Absolute project root every operation is rooted at.
  final String projectRoot;

  /// Filename suffixes treated as generated-name outputs.
  final List<String> generatedSuffixes;

  static bool _isGeneratedName(String path, List<String> suffixes) =>
      suffixes.any(path.endsWith);

  /// Tracking membership: a generated suffix, or the suffix-less Hive
  /// registrar host file (issue #1953).
  static bool _isWatchedName(String path, List<String> suffixes) =>
      _isGeneratedName(path, suffixes) ||
      p.basename(path) == kHiveRegistrarFileName;

  /// Every generated-name path tracked in git's index under [projectRoot],
  /// relative to [projectRoot] with forward slashes.
  ///
  /// Empty set when git is unavailable, [projectRoot] is not inside a work
  /// tree, or git fails for any reason — the guard is disabled, never
  /// throwing into the build's failure paths.
  Future<Set<String>> gitTrackedFiles() async {
    try {
      final result = await Process.run(
        'git',
        const ['ls-files', '-z'],
        workingDirectory: projectRoot,
        stdoutEncoding: null,
      );
      if (result.exitCode != 0) return const <String>{};
      final tracked = <String>{};
      for (final raw in utf8.decode(result.stdout as List<int>).split('\x00')) {
        final path = raw.replaceAll(p.separator, '/');
        if (path.isEmpty) continue;
        if (_isWatchedName(path, generatedSuffixes)) tracked.add(path);
      }
      return tracked;
    } on ProcessException {
      return const <String>{};
    }
  }

  /// Snapshot every tracked generated-name file that currently exists,
  /// capturing exact bytes.
  Future<TrackedGeneratedSnapshot> capture() async {
    final tracked = await gitTrackedFiles();
    if (tracked.isEmpty) {
      return TrackedGeneratedSnapshot.disabled;
    }
    final files = <String, List<int>>{};
    for (final path in tracked) {
      try {
        final file = File(p.join(projectRoot, path));
        if (!file.existsSync()) continue;
        files[path] = await file.readAsBytes();
      } catch (_) {
        // An unreadable file cannot be snapshotted — it cannot be restored
        // either, so it is simply not protected (same honesty as the gates).
      }
    }
    return TrackedGeneratedSnapshot(files: files, enabled: true);
  }

  /// Snapshot members that no longer exist on disk (deleted by the build).
  List<String> detectDeleted(TrackedGeneratedSnapshot snapshot) {
    final deleted =
        snapshot.files.keys
            .where((path) => !File(p.join(projectRoot, path)).existsSync())
            .toList()
          ..sort();
    return deleted;
  }

  /// Snapshot members that still exist but whose bytes differ from the
  /// captured pre-build bytes — rewritten by the build (issue #1953).
  ///
  /// Deletions are NOT rewrites (they belong to [detectDeleted]); a
  /// byte-identical rewrite is not a rewrite. On a FAILED build a rewrite is
  /// the half-applied clobber of a tracked placeholder, so the caller restores
  /// the pre-build bytes (the spec-1540 A4 contract). On a SUCCESSFUL build
  /// the publish-freshness gate (`--check`, issue #2351) also calls this to
  /// flag a tracked output a regeneration changed but the operator did not
  /// commit — there a rewrite is the stale-output signal, not a clobber.
  List<String> detectRewritten(TrackedGeneratedSnapshot snapshot) {
    final rewritten = <String>[];
    for (final entry in snapshot.files.entries) {
      final file = File(p.join(projectRoot, entry.key));
      if (!file.existsSync()) continue;
      try {
        if (!_sameBytes(file.readAsBytesSync(), entry.value)) {
          rewritten.add(entry.key);
        }
      } catch (_) {
        // An unreadable file cannot be byte-compared — the deletion and
        // restore gates own that anomaly, not the rewrite detector.
      }
    }
    return rewritten..sort();
  }

  static bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Restore the exact pre-build bytes of [paths] from [snapshot].
  ///
  /// Never creates directories (see the library doc): a path whose write
  /// fails lands in `TrackedGeneratedRestoreResult.failed`.
  Future<TrackedGeneratedRestoreResult> restore(
    TrackedGeneratedSnapshot snapshot,
    List<String> paths,
  ) async {
    final restored = <String>[];
    final failed = <String>[];
    for (final path in paths) {
      final bytes = snapshot.files[path];
      if (bytes == null) {
        failed.add(path);
        continue;
      }
      try {
        await File(p.join(projectRoot, path)).writeAsBytes(bytes, flush: true);
        restored.add(path);
      } catch (_) {
        failed.add(path);
      }
    }
    return TrackedGeneratedRestoreResult(restored: restored, failed: failed);
  }

  /// Resolves the convention-derived owning library of a generated-name
  /// [path]: `lib/x/engine_event.g.dart` → `lib/x/engine_event.dart`
  /// (json_serializable reserves `<lib>.g.dart` per library). Returns null
  /// when the path does not carry a generated suffix.
  static String? owningLibraryFor(String path) {
    for (final suffix in kGeneratedSuffixes) {
      if (path.endsWith(suffix)) {
        return '${path.substring(0, path.length - suffix.length)}.dart';
      }
    }
    return null;
  }

  /// The `generate_for.exclude` entry that stops a builder from claiming
  /// [path]: the convention-derived owning library for suffixed outputs,
  /// the file itself for suffix-less placeholders (`hive_registrar.dart` —
  /// the issue-#1953 workaround excludes the file itself).
  static String rewriteExcludeTargetFor(String path) =>
      owningLibraryFor(path) ?? path;

  /// The issue-#1953 remedy lines for generated-name files a FAILED build
  /// REWROTE (whose pre-build bytes the caller restored or could not): the
  /// exact `generate_for.exclude` that stops the clobber recurring, and the
  /// documentation reference. Pure function — no I/O.
  static List<String> rewriteRemedyLines(List<String> paths) {
    if (paths.isEmpty) return const <String>[];
    final lines = <String>[
      '--> fix (issue #1953): a builder claimed git-tracked generated-name '
          'file(s) as its output and clobbered them; the build then failed '
          'on the rewritten file:',
    ];
    final targets = <String>{};
    for (final path in paths) {
      lines.add('       - $path');
      targets.add(rewriteExcludeTargetFor(path));
    }
    lines.add(
      '   A failed build must not keep half-applied rewrites — the exact '
      'pre-build bytes were restored.',
    );
    for (final target in targets) {
      lines.addAll(<String>[
        '   Prevent the rewrite by excluding the file from the claiming '
            'builders in build.yaml:',
        '       json_serializable:',
        '         generate_for:',
        '           exclude: [$target]',
        '       source_gen:combining_builder:',
        '         generate_for:',
        '           exclude: [$target]',
      ]);
    }
    lines.add(
      '   (and from every other builder that emits this output — e.g. '
      'hive_ce_generator:hive_registrar_generator for Hive registrar '
      'files.)',
    );
    lines.add(
      '   See $kHandAuthoredPlaceholderDoc for the hand-authored-placeholder '
      'pattern.',
    );
    return lines;
  }

  /// The spec-1540 remedy lines for [paths]: the exact manual restore
  /// command, the recurring-deletion prevention (both `build.yaml` builder
  /// exclusions), and the documentation reference. Pure function — no I/O.
  static List<String> restoreRemedyLines(List<String> paths) {
    if (paths.isEmpty) return const <String>[];
    final lines = <String>[
      '--> fix (spec 1540): the build deleted git-tracked generated-name '
          'file(s) it did not generate:',
    ];
    for (final path in paths) {
      lines
        ..add('       - $path')
        ..add('         restore it manually with: git checkout -- $path');
    }
    final owner = owningLibraryFor(paths.first);
    if (owner != null) {
      lines.addAll(<String>[
        '   A git-tracked generated-name file with no owning generator run is a '
            'hand-authored placeholder — build_runner cleanup deletes it on '
            'every build.',
        '   Prevent the recurring deletion by excluding the owning library from '
            'BOTH builders in build.yaml:',
        '       json_serializable:',
        '         generate_for:',
        '           exclude: [$owner]',
        '       source_gen:combining_builder:',
        '         generate_for:',
        '           exclude: [$owner]',
      ]);
    }
    lines.add(
      '   See $kHandAuthoredPlaceholderDoc for the hand-authored-placeholder '
      'pattern.',
    );
    return lines;
  }

  /// Synchronously resolves which generated-name paths are tracked in git's
  /// index under [projectRoot] (ONE `git ls-files -z` subprocess).
  ///
  /// Used by the completeness gate (`verifyDeclaredPartsOrFail`), whose
  /// `bool` signature existing tests rely on must not become async; only
  /// called on the already-failing path. Empty set when git is unavailable.
  static Set<String> trackedFilesSync(String projectRoot) {
    try {
      final result = Process.runSync(
        'git',
        const ['ls-files', '-z'],
        workingDirectory: projectRoot,
        stdoutEncoding: null,
      );
      if (result.exitCode != 0) return const <String>{};
      final tracked = <String>{};
      for (final raw in utf8.decode(result.stdout as List<int>).split('\x00')) {
        final path = raw.replaceAll(p.separator, '/');
        if (path.isEmpty) continue;
        if (_isWatchedName(path, kGeneratedSuffixes)) tracked.add(path);
      }
      return tracked;
    } on ProcessException {
      return const <String>{};
    }
  }
}

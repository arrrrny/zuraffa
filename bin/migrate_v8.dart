#!/usr/bin/env dart

/// `migrate_v8` — the v7→v8 migration codemod CLI (issue #2168, ZFA-021).
///
/// Usage:
///   dart run bin/migrate_v8.dart <projectDir> [--dry-run] [--json]
///
/// The codemod rewrites a v7 application tree in place (unless `--dry-run`),
/// delegating legacy Zorphy annotation/preset conversion to the completed
/// Zorphy v3 migration path and emitting an explicit manual-migration report
/// for any construct it cannot prove type-safe.
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:zuraffa/src/migration/v8_codemod.dart';

Future<void> main(List<String> args) async {
  final parser = ArgParser()
    ..addFlag('dry-run', abbr: 'n', help: 'Report changes without writing.')
    ..addFlag('json', help: 'Emit the report as a single JSON object.')
    ..addFlag('help', abbr: 'h', help: 'Print this help.');

  final ArgResults results;
  try {
    results = parser.parse(args);
  } on FormatException catch (e) {
    stderr.writeln('migrate_v8: $e');
    exit(64);
  }

  if (results.flag('help')) {
    print(parser.usage);
    return;
  }

  final rest = results.rest;
  if (rest.isEmpty) {
    stderr.writeln('migrate_v8: missing <projectDir>');
    stderr.writeln(parser.usage);
    exit(64);
  }
  final projectDir = rest.first;
  if (!Directory(projectDir).existsSync()) {
    stderr.writeln('migrate_v8: not a directory: $projectDir');
    exit(66);
  }

  final codemod = const V8Codemod();
  final report = await codemod.run(
    projectDir: projectDir,
    dryRun: results.flag('dry-run'),
  );

  if (results.flag('json')) {
    print(
      jsonEncode({
        'filesChanged': report.filesChanged,
        'manualItems': report.manualItems
            .map(
              (m) => {
                'filePath': m.filePath,
                'spanStart': m.spanStart,
                'reason': m.reason,
                'targetApi': m.targetApi,
              },
            )
            .toList(),
      }),
    );
  } else {
    final mode = results.flag('dry-run') ? 'DRY-RUN' : 'APPLY';
    print('migrate_v8 [$mode] — ${report.filesChanged.length} file(s) changed');
    for (final f in report.filesChanged) {
      print('  ~ $f');
    }
    if (report.manualItems.isNotEmpty) {
      print('Manual migration required (${report.manualItems.length}):');
      for (final m in report.manualItems) {
        print('  ! $m');
      }
    } else {
      print('No manual items — every construct was proven type-safe.');
    }
  }

  // Exit 2 when manual work remains so CI can gate on it.
  exit(report.manualItems.isEmpty ? 0 : 2);
}

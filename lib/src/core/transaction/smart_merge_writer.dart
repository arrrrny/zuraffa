// Smart merge writer — bridges zorphy's MergeOrchestrator into
// zuraffa's file write pipeline.

import 'dart:io';

import 'package:dart_style/dart_style.dart';
import 'package:zuraffa_core/zuraffa_core.dart';
import 'package:zorphy/zorphy.dart';

/// Re-export merge types for convenience.
export 'package:zorphy/zorphy.dart'
    show MergeOrchestrator, MergeMode, MergeResult;

/// Thrown when a structural merge reports conflicts. The writer fails closed:
/// it never overwrites the existing file with half-merged content.
class SmartMergeConflictException implements Exception {
  final String path;
  final List<String> conflicts;

  SmartMergeConflictException(this.path, this.conflicts);

  @override
  String toString() =>
      'SmartMergeConflictException: $path has ${conflicts.length} '
      'merge conflict(s): ${conflicts.join('; ')}';
}

class SmartMergeWriter {
  static final DartFormatter _formatter = DartFormatter(
    languageVersion: DartFormatter.latestLanguageVersion,
  );

  static Future<void> writeMerged({
    required FileSystem fileSystem,
    required String path,
    required String newContent,
  }) async {
    try {
      String existingContent;
      try {
        existingContent = await fileSystem.read(path);
      } on FileSystemException catch (e) {
        // Only treat "file not found" as empty content.
        // Rethrow permission, access, and other failures.
        if (e.osError?.errorCode == 2 || // ENOENT (No such file or directory)
            e.message.contains('Cannot open file') ||
            e.message.contains('No such file')) {
          existingContent = '';
        } else {
          // Permission denied, access error, or other failure - rethrow
          rethrow;
        }
      }
      if (existingContent.isEmpty) {
        // File doesn't exist or is empty - safe to write directly
        await fileSystem.write(path, newContent);
        return;
      }

      // File exists with content - attempt merge
      try {
        final result = MergeOrchestrator.merge(
          existingContent: existingContent,
          generatedContent: newContent,
          mode: MergeMode.smart,
          filePath: path,
        );

        for (final conflict in result.conflicts) {
          print('[merge warning] $path: ${conflict.message}');
          print('  suggestion: ${conflict.suggestion}');
        }

        // Fail closed: a conflicted merge must never overwrite the existing
        // file with half-merged content (data preservation outranks
        // generation success).
        if (result.conflicts.isNotEmpty) {
          throw SmartMergeConflictException(
            path,
            result.conflicts.map((c) => c.message).toList(),
          );
        }

        // Zorphy's merge can return raw Dart when formatting fails. Validate
        // the result before writing, keeping the merge's original output.
        _formatter.format(result.content, uri: path);

        if (result.hasChanges && result.diffSummary.isNotEmpty) {
          print('[merge] $path: ${_summarizeDiff(result.diffSummary)}');
        }

        await fileSystem.write(path, result.content);
      } catch (mergeError) {
        // Merge failed on existing file - propagate error instead of overwriting
        print('[merge error] $path: Failed to merge: $mergeError');
        rethrow;
      }
    } catch (error) {
      // Unexpected error
      print('[error] $path: $error');
      rethrow;
    }
  }

  static String _summarizeDiff(String diffSummary) {
    final lines = diffSummary.split('\n');
    if (lines.length <= 3) return diffSummary;
    final added = lines.where((l) => l.startsWith('+')).length;
    final removed = lines.where((l) => l.startsWith('-')).length;
    final modified = lines.where((l) => l.startsWith('~')).length;
    final parts = <String>[];
    if (added > 0) parts.add('$added added');
    if (removed > 0) parts.add('$removed removed');
    if (modified > 0) parts.add('$modified modified');
    return parts.join(', ');
  }
}

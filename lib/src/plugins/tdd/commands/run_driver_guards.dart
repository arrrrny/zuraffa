/// Pure filesystem/content probes shared by the TDD run driver —
/// extracted from run_driver_core.dart to keep each file under 1500 LOC
/// (issue #2250).
library;

import 'dart:io';

import '../services/vacuous_guard.dart';
import '../services/widget_scaffold.dart';

/// Whether [file] exists and was modified after [at]. An unreadable
/// file is treated as changed (fail open — re-drive).
bool isNewerThan(File file, DateTime at) {
  try {
    if (!file.existsSync()) return false;
    return file.lastModifiedSync().isAfter(at);
  } on FileSystemException {
    return true;
  }
}

/// Whether any file under [dir] was modified after [at] (recursive; a
/// missing directory changed nothing). An unreadable entry is treated
/// as changed (fail open — re-drive).
Future<bool> treeChangedAfter(Directory dir, DateTime at) async {
  if (!await dir.exists()) return false;
  try {
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      try {
        if ((await entity.lastModified()).isAfter(at)) return true;
      } on FileSystemException {
        return true;
      }
    }
  } on FileSystemException {
    return true;
  }
  return false;
}

/// Whether the generated test at [testPath] carries the
/// [vacuousGuardMarker]. Unreadable files (deleted between
/// `_existingGeneratedTestPath`'s exists check and this read,
/// permission-denied, or a directory at the test path) fail OPEN —
/// marker absent — so the vacuous-green stop falls into the
/// fallback-remedy arm instead of crashing the whole run with an
/// unhandled FileSystemException.
bool testCarriesVacuousGuardMarker(String? testPath) {
  if (testPath == null) return false;
  try {
    return contentCarriesVacuousGuardMarker(File(testPath).readAsStringSync());
  } on FileSystemException {
    return false;
  }
}

/// Issue #1373: whether the generated test at [testPath] carries the
/// [scaffoldedMarker] (issue #912 defect 3). Unreadable files fail
/// OPEN — marker absent — mirroring the vacuous-guard probe.
bool testCarriesScaffoldedMarker(String? testPath) {
  if (testPath == null) return false;
  try {
    return contentIsScaffolded(File(testPath).readAsStringSync());
  } on FileSystemException {
    return false;
  }
}

/// Issue #1411: the generated test's CURRENT content for the
/// born-green hand-off dispatch. Null when the file is missing
/// between the path probe and this read, permission-denied, or a
/// directory — the arm then stands down (no hand-off can be trusted
/// without the content).
String? readTestContentFailOpen(String testPath) {
  try {
    return File(testPath).readAsStringSync();
  } on FileSystemException {
    return null;
  }
}

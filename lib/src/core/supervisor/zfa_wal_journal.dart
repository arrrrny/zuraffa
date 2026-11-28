import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// The discriminator for one line of a run's write-ahead log (ZFA-015).
///
/// A WAL is an append-only sequence of [ZfaWalRecordType.intent] records — the
/// pre-execution journal of an intent about to run — and
/// [ZfaWalRecordType.committed] records written once that intent's receipt is
/// verified. An intent with no matching commit record is *uncommitted* and is
/// what the supervisor replays (or surfaces as interrupted) on restart.
enum ZfaWalRecordType {
  /// A pre-execution intent record.
  intent('intent'),

  /// A commit record marking a prior intent as durably finished.
  committed('committed');

  const ZfaWalRecordType(this.wire);

  /// The on-disk discriminator string.
  final String wire;

  /// Parses a [wire] discriminator back into a type, or `null` when unknown.
  static ZfaWalRecordType? fromWire(Object? wire) {
    for (final type in values) {
      if (type.wire == wire) return type;
    }
    return null;
  }
}

/// One parsed record from a run's `wal.jsonl` (ZFA-015).
///
/// [type] is the discriminator; [intentDigest] is the canonical digest of the
/// intent the record is about; [replaySafe] and [wire] are meaningful on
/// [ZfaWalRecordType.intent] records; [sequence] is the record's 0-based
/// position in the log and [timestamp] when it was written.
@immutable
class ZfaWalRecord {
  /// Creates a WAL record.
  const ZfaWalRecord({
    required this.type,
    required this.intentDigest,
    required this.sequence,
    required this.timestamp,
    this.replaySafe = false,
    this.wire,
  });

  /// The record's discriminator.
  final ZfaWalRecordType type;

  /// The canonical digest of the intent this record concerns.
  final String intentDigest;

  /// Whether the intent is safe to replay (intent records only).
  final bool replaySafe;

  /// The intent's wire form, when it exposed one (intent records only).
  final Map<String, Object?>? wire;

  /// The record's 0-based position in the log.
  final int sequence;

  /// When the record was written.
  final DateTime timestamp;

  /// Encodes this record as a JSON map (one `wal.jsonl` line).
  Map<String, Object?> toJson() => <String, Object?>{
    'type': type.wire,
    'sequence': sequence,
    'intentDigest': intentDigest,
    if (type == ZfaWalRecordType.intent) 'replaySafe': replaySafe,
    if (wire != null) 'wire': wire,
    'at': timestamp.toIso8601String(),
  };

  /// Decodes a record from its JSON map form.
  factory ZfaWalRecord.fromJson(Map<String, Object?> json) {
    final type = ZfaWalRecordType.fromWire(json['type']);
    final rawWire = json['wire'];
    return ZfaWalRecord(
      type: type ?? ZfaWalRecordType.intent,
      intentDigest: json['intentDigest']! as String,
      sequence: (json['sequence']! as num).toInt(),
      timestamp: DateTime.parse(json['at']! as String),
      replaySafe: json['replaySafe'] as bool? ?? false,
      wire: rawWire is Map
          ? rawWire.map((key, value) => MapEntry('$key', value))
          : null,
    );
  }
}

/// A pre-execution write-ahead journal for one run (ZFA-015).
///
/// The journal owns `.zfa/runs/{runId}/wal.jsonl` ([walFile]) under [baseDir]
/// (`.zfa/runs` when [baseDir] is omitted). Every [appendIntent] and
/// [appendCommitted] call writes one JSON line and **flushes it to disk before
/// returning**, so a crash after the call leaves a durable record the next
/// process can replay. [uncommittedIntents] reports the intents that were
/// journalled but never committed — the recovery set.
class ZfaWalJournal {
  /// Creates a journal for [runId] under [baseDir] (`.zfa/runs` by default).
  ZfaWalJournal({required this.runId, Directory? baseDir})
    : baseDir = baseDir ?? Directory(p.join('.zfa', 'runs'));

  /// The run this journal records.
  final String runId;

  /// The directory that holds per-run subdirectories.
  final Directory baseDir;

  /// The run's own directory (`{baseDir}/{runId}`).
  Directory get runDir => Directory(p.join(baseDir.path, runId));

  /// The run's write-ahead log file (`{runDir}/wal.jsonl`).
  File get walFile => File(p.join(runDir.path, 'wal.jsonl'));

  /// Appends a pre-execution intent record and flushes it to disk.
  Future<void> appendIntent({
    required String intentDigest,
    required bool replaySafe,
    Map<String, Object?>? wire,
  }) async {
    final record = ZfaWalRecord(
      type: ZfaWalRecordType.intent,
      intentDigest: intentDigest,
      replaySafe: replaySafe,
      wire: wire,
      sequence: await _nextSequence(),
      timestamp: DateTime.now().toUtc(),
    );
    await _append(record);
  }

  /// Appends a commit record for [intentDigest] and flushes it to disk.
  Future<void> appendCommitted({required String intentDigest}) async {
    final record = ZfaWalRecord(
      type: ZfaWalRecordType.committed,
      intentDigest: intentDigest,
      sequence: await _nextSequence(),
      timestamp: DateTime.now().toUtc(),
    );
    await _append(record);
  }

  /// Reads every record in the log, in order.
  Future<List<ZfaWalRecord>> readRecords() async {
    final file = walFile;
    if (!file.existsSync()) return <ZfaWalRecord>[];
    final lines = await file.readAsLines();
    final records = <ZfaWalRecord>[];
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      final decoded = jsonDecode(line);
      if (decoded is Map<String, Object?>) {
        records.add(ZfaWalRecord.fromJson(decoded));
      }
    }
    return records;
  }

  /// The intents that were journalled but never committed, in log order.
  ///
  /// A commit record closes the earliest still-open intent with the same
  /// [ZfaWalRecord.intentDigest] (FIFO), so a replayed batch that re-journals
  /// an intent before committing it is reconciled deterministically.
  Future<List<ZfaWalRecord>> uncommittedIntents() async {
    final records = await readRecords();
    final open = <ZfaWalRecord>[];
    for (final record in records) {
      switch (record.type) {
        case ZfaWalRecordType.intent:
          open.add(record);
        case ZfaWalRecordType.committed:
          final index = open.indexWhere(
            (r) => r.intentDigest == record.intentDigest,
          );
          if (index >= 0) open.removeAt(index);
      }
    }
    return open;
  }

  /// Whether [intentDigest] has a commit record at or after its intent record.
  Future<bool> isCommitted(String intentDigest) async {
    final records = await readRecords();
    var sawIntent = false;
    for (final record in records) {
      if (record.intentDigest != intentDigest) continue;
      switch (record.type) {
        case ZfaWalRecordType.intent:
          sawIntent = true;
        case ZfaWalRecordType.committed:
          if (sawIntent) return true;
      }
    }
    return false;
  }

  Future<int> _nextSequence() async => (await readRecords()).length;

  Future<void> _append(ZfaWalRecord record) async {
    final file = walFile;
    file.parent.createSync(recursive: true);
    final line = jsonEncode(record.toJson());
    // `flush: true` fsyncs the write before the call returns, so the record is
    // durable against a crash the instant `append*` completes.
    await file.writeAsString('$line\n', mode: FileMode.append, flush: true);
  }
}

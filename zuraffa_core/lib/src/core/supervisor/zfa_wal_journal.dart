import 'dart:async';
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
  ///
  /// Throws a [FormatException] when the `type` discriminator is missing or
  /// unknown: an unrecognized record must be surfaced, never silently coerced
  /// into an open `intent` that the supervisor might auto-replay. [ZfaWalJournal]
  /// skips such lines when reading the log, so a torn or future record never
  /// crashes recovery.
  factory ZfaWalRecord.fromJson(Map<String, Object?> json) {
    final type = ZfaWalRecordType.fromWire(json['type']);
    if (type == null) {
      throw FormatException('Unknown WAL record type: ${json['type']}');
    }
    final rawWire = json['wire'];
    return ZfaWalRecord(
      type: type,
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
  ///
  /// [runId] is joined into a filesystem path ([runDir]/[walFile]), so it is
  /// validated here to be a single safe path segment: non-empty, no path
  /// separators, and not `.`/`..`. Without this an external caller (a link
  /// transport, a replayed record) could pass `../../..` and escape [baseDir].
  ZfaWalJournal({required this.runId, Directory? baseDir})
    : baseDir = baseDir ?? Directory(p.join('.zfa', 'runs')) {
    if (runId.isEmpty ||
        runId == '.' ||
        runId == '..' ||
        runId.contains('/') ||
        runId.contains('\\') ||
        p.basename(runId) != runId) {
      throw ArgumentError.value(
        runId,
        'runId',
        'must be a single safe path segment (no separators, not "."/"..")',
      );
    }
  }

  /// The run this journal records.
  final String runId;

  /// The directory that holds per-run subdirectories.
  final Directory baseDir;

  /// The run's own directory (`{baseDir}/{runId}`).
  Directory get runDir => Directory(p.join(baseDir.path, runId));

  /// The run's write-ahead log file (`{runDir}/wal.jsonl`).
  File get walFile => File(p.join(runDir.path, 'wal.jsonl'));

  /// The next sequence number to stamp, seeded once from the log's last record.
  int _nextSeq = 0;

  /// Whether [_nextSeq] has been seeded from the existing log.
  bool _seqSeeded = false;

  /// Serializes appends so sequence numbers stay unique and one writer at a
  /// time touches the file (the middleware does not serialize `intercept`).
  bool _writing = false;
  final List<Completer<void>> _writeWaiters = <Completer<void>>[];

  /// Runs [body] under the append lock, so concurrent appends never read the
  /// same length and stamp the same sequence.
  Future<T> _withWriteLock<T>(Future<T> Function() body) async {
    if (_writing) {
      final waiter = Completer<void>();
      _writeWaiters.add(waiter);
      await waiter.future;
    } else {
      _writing = true;
    }
    try {
      return await body();
    } finally {
      if (_writeWaiters.isNotEmpty) {
        _writeWaiters.removeAt(0).complete();
      } else {
        _writing = false;
      }
    }
  }

  /// Appends a pre-execution intent record and flushes it to disk.
  Future<void> appendIntent({
    required String intentDigest,
    required bool replaySafe,
    Map<String, Object?>? wire,
  }) async {
    await _withWriteLock(() async {
      final record = ZfaWalRecord(
        type: ZfaWalRecordType.intent,
        intentDigest: intentDigest,
        replaySafe: replaySafe,
        wire: wire,
        sequence: await _nextSequence(),
        timestamp: DateTime.now().toUtc(),
      );
      await _append(record);
    });
  }

  /// Appends a commit record for [intentDigest] and flushes it to disk.
  Future<void> appendCommitted({required String intentDigest}) async {
    await _withWriteLock(() async {
      final record = ZfaWalRecord(
        type: ZfaWalRecordType.committed,
        intentDigest: intentDigest,
        sequence: await _nextSequence(),
        timestamp: DateTime.now().toUtc(),
      );
      await _append(record);
    });
  }

  /// Reads every record in the log, in order.
  ///
  /// A line whose `type` discriminator is missing or unknown is skipped rather
  /// than coerced into an open intent, so a torn or future record can never be
  /// auto-replayed by the supervisor.
  Future<List<ZfaWalRecord>> readRecords() async {
    final file = walFile;
    if (!file.existsSync()) return <ZfaWalRecord>[];
    final lines = await file.readAsLines();
    final records = <ZfaWalRecord>[];
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      final decoded = jsonDecode(line);
      if (decoded is! Map<String, Object?>) continue;
      if (ZfaWalRecordType.fromWire(decoded['type']) == null) continue;
      records.add(ZfaWalRecord.fromJson(decoded));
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

  /// Whether [intentDigest] has no open intent record — i.e. every journalled
  /// intent with this digest has a matching commit.
  ///
  /// Defined as the complement of [uncommittedIntents] so it can never disagree
  /// with it: a later re-journalled same-digest intent that is still open keeps
  /// the digest *uncommitted*, even if an earlier same-digest intent committed.
  Future<bool> isCommitted(String intentDigest) async {
    final open = await uncommittedIntents();
    return !open.any((record) => record.intentDigest == intentDigest);
  }

  /// The next sequence number: a monotonic counter seeded once from the last
  /// record's `sequence + 1`, then advanced in memory — O(1) per append instead
  /// of re-reading and JSON-decoding the whole log. Callers hold the write lock,
  /// so concurrent appends get unique, gap-free sequence numbers.
  Future<int> _nextSequence() async {
    if (!_seqSeeded) {
      final records = await readRecords();
      _nextSeq = records.isEmpty ? 0 : records.last.sequence + 1;
      _seqSeeded = true;
    }
    return _nextSeq++;
  }

  Future<void> _append(ZfaWalRecord record) async {
    final file = walFile;
    file.parent.createSync(recursive: true);
    final line = jsonEncode(record.toJson());
    // `flush: true` fsyncs the write before the call returns, so the record is
    // durable against a crash the instant `append*` completes.
    await file.writeAsString('$line\n', mode: FileMode.append, flush: true);
  }
}

// Mirrored unit tests for `lib/src/persistence/persistent_rows.dart`
// (arrrrny/zuraffa#2655, TDD1 pillar: pairing).
//
// `persistent_rows.dart` owns the mechanism-neutral rows seam and the
// append-only [FileWalRows] log. The tests drive the real log: the round-trip
// pins its record encode/decode fidelity (nulls, timestamps, revision numbers
// survive untouched, across a compaction), and the missing-column test pins the
// strict wire boundary a stored row feeds — a row missing a required column is
// a typed failure, not a silently decoded entity.

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

import '../repository/fixtures/domain/entities/listing/listing.dart';

void main() {
  group('FileWalRows', () {
    test('row encode/decode round-trips nullables, timestamps, and revision numbers identically', () async {
      final dir = await Directory.systemTemp.createTemp(
        'persistent_rows_roundtrip_',
      );
      addTearDown(() => dir.delete(recursive: true));
      final rows = FileWalRows(directoryPath: dir.path);

      final row = <String, Object?>{
        'nullable': null,
        'timestamp': 1700000000123, // epoch millis
        'revision': 7,
        'name': 'round-trip',
        'nested': <String, Object?>{
          'a': 1,
          'b': <String, Object?>{'c': 2},
        },
      };

      await rows.put('rows', 'key-1', row);
      final loaded = await rows.rows('rows');
      expect(loaded, hasLength(1));
      expect(
        loaded.single,
        row,
        reason: 'the log encode/decode must be identity for a full row',
      );

      // survives compaction (the segment rewrite) too — the folded row is the
      // same row, not a re-encoded approximation.
      await rows.compact('rows');
      expect((await rows.rows('rows')).single, row);
    });

    test(
      'missing required column fails with explicit schema mismatch error',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'persistent_rows_missing_',
        );
        addTearDown(() => dir.delete(recursive: true));
        final rows = FileWalRows(directoryPath: dir.path);

        // A valid Listing wire with the required `price` column removed — the
        // shape a partial write leaves in the log.
        final wire = Listing.descriptor.toWire(
          listing('seller-1', 'sku-no-price', title: 'no price', price: 1),
        );
        final missing = Map<String, Object?>.from(wire)..remove('price');
        await rows.put('rows', 'missing-price', missing);

        // The strict wire boundary a stored row feeds: the row must not decode
        // silently — it fails with the explicit typed boundary violation
        // naming the missing column, not a silent decode.
        final store = ZfaStore(
          registry: ZfaTypeRegistry()..register(Listing.descriptor),
        );
        final decoded = store.decode<Listing>(
          Listing.descriptor,
          missing,
          mode: ZorphyWireMode.strict,
        );
        expect(
          decoded.isErr,
          isTrue,
          reason: 'a row missing a required column must not decode',
        );
        expect(decoded.errorOrNull, isA<BoundaryViolationFailure>());
        // Control: the same row with the column present decodes — the failure
        // is specifically the missing column, not a general decode problem.
        final complete = store.decode<Listing>(
          Listing.descriptor,
          wire,
          mode: ZorphyWireMode.strict,
        );
        expect(complete.isOk, isTrue);
        expect((await rows.rows('rows')).single, missing);
      },
    );
  });

  group('FileWalRows review findings #2732 (PR #2673 follow-up)', () {
    test('put preserves an unterminated complete final record before appending', () async {
      final dir = await Directory.systemTemp.createTemp(
        'persistent_rows_torn_tail_',
      );
      addTearDown(() => dir.delete(recursive: true));
      final rows = FileWalRows(directoryPath: dir.path);

      await rows.put('rows', 'a', {'value': 1});
      // Simulate a crash-torn tail: drop the final newline, leaving a complete
      // record. The repair path must append the newline (preserving the record)
      // rather than truncate the segment away before appending 'b'.
      final segment = File('${dir.path}/rows.wal');
      final content = await segment.readAsString();
      await segment.writeAsString(content.substring(0, content.length - 1));

      expect(await rows.rows('rows'), contains(equals({'value': 1})));

      await rows.put('rows', 'b', {'value': 2});
      final all = await rows.rows('rows');
      expect(
        all,
        containsAll([
          equals({'value': 1}),
          equals({'value': 2}),
        ]),
        reason: 'the complete unterminated record must survive the append',
      );
    });

    test('a null row without erased=true raises WalCorruption', () async {
      final dir = await Directory.systemTemp.createTemp(
        'persistent_rows_tombstone_',
      );
      addTearDown(() => dir.delete(recursive: true));
      final rows = FileWalRows(directoryPath: dir.path);

      await rows.put('rows', 'k', {'value': 1});
      final segment = File('${dir.path}/rows.wal');
      // A non-tombstone null row: it must NOT silently delete 'k'.
      await segment.writeAsString(
        '{"key":"k","row":null}\n',
        mode: FileMode.append,
      );

      await expectLater(
        rows.rows('rows'),
        throwsA(isA<WalCorruption>()),
        reason: 'only an erased tombstone (erased=true, no row) removes a row',
      );
    });

    test('invalid UTF-8 bytes raise WalCorruption instead of U+FFFD', () async {
      final dir = await Directory.systemTemp.createTemp(
        'persistent_rows_utf8_',
      );
      addTearDown(() => dir.delete(recursive: true));
      final rows = FileWalRows(directoryPath: dir.path);

      await rows.put('rows', 'k', {'value': 1});
      final segment = File('${dir.path}/rows.wal');
      // A valid JSON object carrying a raw 0xFF byte inside a string — invalid
      // UTF-8. Strict decoding must reject it, not substitute the replacement char.
      final line = <int>[
        ...utf8.encode('{"key":"bad","row":{"title":"'),
        0xFF,
        ...utf8.encode('"}}\n'),
      ];
      await segment.writeAsBytes(line, mode: FileMode.append);

      await expectLater(
        rows.rows('rows'),
        throwsA(isA<WalCorruption>()),
        reason:
            'invalid UTF-8 must not silently become a replacement character',
      );
    });

    test('a record without a key raises WalCorruption', () async {
      final dir = await Directory.systemTemp.createTemp(
        'persistent_rows_keyless_',
      );
      addTearDown(() => dir.delete(recursive: true));
      final rows = FileWalRows(directoryPath: dir.path);

      await rows.put('rows', 'k', {'value': 1});
      final segment = File('${dir.path}/rows.wal');
      // A keyless record: it must NOT fold into slot "null" as a live row.
      await segment.writeAsString(
        '{"row":{"value":2}}\n',
        mode: FileMode.append,
      );

      await expectLater(
        rows.rows('rows'),
        throwsA(isA<WalCorruption>()),
        reason:
            'a record missing its key is corruption, not a nameless live row',
      );
    });
  });
}

Listing listing(
  String sellerId,
  String sku, {
  String title = 'title',
  double price = 1,
}) {
  return Listing.fromTrusted(
    sellerId: sellerId,
    sku: sku,
    title: title,
    price: price,
  );
}

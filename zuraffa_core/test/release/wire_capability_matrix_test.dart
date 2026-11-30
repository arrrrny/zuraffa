import 'package:test/test.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

/// Wire-capability matrix (issue #2260, fleet BEHAVIOR-CONTRACT MATRIX rule).
///
/// A wire boundary is consumed through more than one path — the boundary codec
/// (`ZfaLinkEnvelope.toWire`/`fromWire`) is the single contract every ZfaLink
/// transport (Isolate / VmService / Socket) rides on. This matrix pins the
/// behavior ONCE, over every JSON field kind the wire form can carry, so a
/// codec fix cannot land on one path and leave the others drifting.
///
/// The rows are the field kinds a `toWire()` snapshot map can hold; the columns
/// are the contract every kind must satisfy: `toWire` -> `fromWire` round-trips
/// the value unchanged, and a structurally malformed frame is rejected.
void main() {
  // field kind -> a representative JSON-safe value.
  const fieldKinds = <String, Object?>{
    'string': 'hello',
    'int': 42,
    'double': 3.14,
    'bool': true,
    'null': null,
    'list': <Object?>['a', 1, false],
    'nestedMap': <String, Object?>{'k': 'v', 'n': 7},
  };

  ZfaLinkEnvelope snapshotEnvelope(Map<String, Object?> snapshot) =>
      ZfaLinkEnvelope(
        typeName: 'Matrix',
        id: 'row',
        revision: 1,
        snapshotWire: snapshot,
      );

  group('wire boundary codec round-trips every field kind', () {
    fieldKinds.forEach((kind, value) {
      test('field kind "$kind" survives toWire -> fromWire unchanged', () {
        final original = snapshotEnvelope(<String, Object?>{'field': value});

        final wire = original.toWire();
        final decoded = ZfaLinkEnvelope.fromWire(wire);

        expect(decoded.typeName, equals(original.typeName));
        expect(decoded.id, equals(original.id));
        expect(decoded.revision, equals(original.revision));
        expect(decoded.snapshotWire, equals(original.snapshotWire));
      });
    });
  });

  group('wire boundary rejects malformed frames', () {
    test('a non-string typeName is rejected', () {
      expect(
        () => ZfaLinkEnvelope.fromWire(<String, Object?>{
          'typeName': 1,
          'id': 'x',
          'revision': 1,
          'snapshot': <String, Object?>{},
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('a non-int revision is rejected', () {
      expect(
        () => ZfaLinkEnvelope.fromWire(<String, Object?>{
          'typeName': 'M',
          'id': 'x',
          'revision': 'nope',
          'snapshot': <String, Object?>{},
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('a snapshot with non-string keys is rejected', () {
      expect(
        () => ZfaLinkEnvelope.fromWire(<String, Object?>{
          'typeName': 'M',
          'id': 'x',
          'revision': 1,
          'snapshot': <Object?, Object?>{1: 'bad'},
        }),
        throwsA(isA<FormatException>()),
      );
    });
  });

  test('a wire snapshot plus a patch wire round-trips both payloads', () {
    final original = ZfaLinkEnvelope(
      typeName: 'M',
      id: 'x',
      revision: 2,
      snapshotWire: <String, Object?>{'field': 'v'},
      patchWire: <String, Object?>{'op': 'set'},
    );

    final decoded = ZfaLinkEnvelope.fromWire(original.toWire());

    expect(decoded.snapshotWire, equals(<String, Object?>{'field': 'v'}));
    expect(decoded.patchWire, equals(<String, Object?>{'op': 'set'}));
    expect(decoded.isSnapshot, isTrue);
    expect(decoded.isPatch, isTrue);
  });
}

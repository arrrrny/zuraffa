import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa/src/domain/entities/feature_contract/feature_contract.dart';

/// Conformance of the v8 store/registry/query against a REAL Zorphy-generated
/// entity (issue #2223).
///
/// The hand-written suite (`zfa_store_descriptor_and_query_test.dart`) proves
/// the store's generic contract with a fixture descriptor. This suite proves
/// the same contract against `FeatureContract` — an entity the build-runner /
/// Zorphy generator emitted (`feature_contract.zorphy.dart`), with its real
/// `_FeatureContractDescriptor`, `FeatureContractFields`, `FeatureContractPatch`
/// and `fromWire` boundary — so a defect that only shows up with generated
/// metadata (field widening, patch algebra, structured wire violations) cannot
/// hide behind a hand-written fixture.
void main() {
  FeatureContract contract(String id, {String displayName = 'Feature'}) =>
      FeatureContract.fromTrusted(id: id, displayName: displayName);

  group('generated descriptor — key & field access', () {
    final descriptor = FeatureContract.descriptor;

    test('principalKeyOf and principalKeyField read the real key', () {
      final entity = contract('feat-1', displayName: 'Alpha');
      expect(descriptor.principalKeyOf(entity), 'feat-1');
      final keyField = descriptor.principalKeyField;
      expect(keyField.name, 'id');
      expect(keyField.getValue!(entity), 'feat-1');
    });

    test('fields expose every generated field widened to Object', () {
      final names = descriptor.fields.map((f) => f.name).toList();
      expect(names, [
        'id',
        'displayName',
        'entities',
        'boundary',
        'routes',
        'xrayLayer',
        'argSchema',
      ]);
      final byPointer = FeatureContractFields.all.byPointer;
      expect(byPointer('/displayName')?.name, 'displayName');
      expect(byPointer('/missing'), isNull);
    });

    test(
      'fieldByPath resolves a generated field and rejects an unknown one',
      () {
        expect(descriptor.fieldByPath('/displayName')?.name, 'displayName');
        expect(descriptor.fieldByPath('displayName')?.name, 'displayName');
        expect(descriptor.fieldByPath('/nope'), isNull);
      },
    );
  });

  group('generated patch — diff / apply / invert', () {
    final descriptor = FeatureContract.descriptor;

    test('diff then apply reproduces the next entity', () {
      final before = contract('feat-1', displayName: 'Alpha');
      final after = contract('feat-1', displayName: 'Beta');
      final patch = descriptor.diff(before, after);
      expect(patch.isNotEmpty, isTrue);
      expect(descriptor.applyPatch(before, patch).displayName, 'Beta');
    });

    test('invert round-trips back to the original entity', () {
      final before = contract('feat-1', displayName: 'Alpha');
      final after = contract('feat-1', displayName: 'Beta');
      final patch = descriptor.diff(before, after);
      final undone = patch.invert(before);
      expect(descriptor.applyPatch(after, undone).displayName, 'Alpha');
    });
  });

  group('generated wire boundary — valid & corrupt fromWire', () {
    final descriptor = FeatureContract.descriptor;

    test('a valid wire round-trips to an equal entity', () {
      final entity = contract('feat-1', displayName: 'Alpha');
      final result = descriptor.fromWire(entity.toWire());
      expect(result.isOk, isTrue);
      expect(result.valueOrNull?.id, 'feat-1');
      expect(result.valueOrNull?.displayName, 'Alpha');
    });

    test('corrupt wire returns structured violations, never a raw cast', () {
      // Wrong types for the two required String fields: a real generated
      // fromWire must report FieldViolations, not leak TypeError/CastError.
      final result = descriptor.fromWire(<String, Object?>{
        'id': 123,
        'displayName': 456,
      });
      expect(result.isOk, isFalse);
      final error = result.fold<Object?>((_) => null, (e) => e);
      expect(error, isA<BoundaryErr<FeatureContract>>());
      final violations = (error as BoundaryErr<FeatureContract>).violations;
      expect(violations.map((v) => v.path).toSet(), {'/id', '/displayName'});
    });
  });

  group('generated entity through the store & typed query', () {
    late ZfaStore store;

    setUp(() {
      final registry = ZfaTypeRegistry()
        ..register<FeatureContract>(FeatureContract.descriptor);
      store = ZfaStore(registry: registry);
    });

    test('upsert/get/keysOf use the generated principal key', () {
      final doc = store.upsert(contract('feat-1', displayName: 'Alpha'));
      expect(doc.key, 'feat-1');
      expect(store.get<FeatureContract>('feat-1')?.value.displayName, 'Alpha');
      expect(store.keysOf<FeatureContract>().toList(), ['feat-1']);
    });

    test('typed ZorphyField filters and sorts run over generated fields', () {
      store.upsert(contract('a', displayName: 'Zeta'));
      store.upsert(contract('b', displayName: 'Alpha'));
      store.upsert(contract('c', displayName: 'Mu'));

      final ascending = store.query(
        ZfaQuery<FeatureContract>(
          orderBy: [FeatureContractFields.displayName.asc()],
        ),
      );
      expect(ascending.map((d) => d.key), ['b', 'c', 'a']);

      final filtered = store.query(
        ZfaQuery<FeatureContract>(
          where: [FeatureContractFields.displayName.equals('Mu')],
        ),
      );
      expect(filtered.map((d) => d.key), ['c']);
    });

    test('a generated key-changing patch is rejected atomically', () {
      store.upsert(contract('feat-1', displayName: 'Alpha'));
      final keyChange = FeatureContract.descriptor.diff(
        contract('feat-1'),
        contract('feat-2'),
      );
      expect(
        () => store.applyPatch<FeatureContract>('feat-1', keyChange),
        throwsStateError,
      );
      expect(store.get<FeatureContract>('feat-1')?.value.displayName, 'Alpha');
      expect(store.get<FeatureContract>('feat-2'), isNull);
      expect(store.keysOf<FeatureContract>().toList(), ['feat-1']);
    });
  });
}

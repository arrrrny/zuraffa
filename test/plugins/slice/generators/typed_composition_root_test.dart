// Spec 1119 / issue #2226 (ZFA-022) — the TYPED v8 composition root.
//
// The pre-v8 composer emitted two untyped harnesses into every slice:
//   * engine/mocks/<boundary>.dart — a `dynamic noSuchMethod` fake
//   * engine/di/slice_di.dart       — a string-keyed `Object` service
//                                     locator with one pre-wired token
//
// Requirement 3 of #2226 forbids all three shapes as the v8 slice
// contract: "No string service tokens, Object service locator, dynamic
// noSuchMethod boundary, or global mutable singleton may be the v8 slice
// contract." The composition root must be TYPED and built from the public
// v8 runtime (ZfaTypeRegistry / ZfaStore / ZfaContext), and a fresh root
// must own a fresh context + store (Requirement 4 — isolation).
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:zuraffa/src/domain/entities/feature_contract/feature_contract.dart';
import 'package:zuraffa/src/plugins/slice/generators/feature_slice_composer.dart';
import 'package:zuraffa/src/plugins/slice/models/slice_boundary.dart';

const featureId = 'checkout';

void main() {
  late Directory tempDir;
  late FeatureContract contract;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('typed_root_');
    contract = FeatureContract.fromTrusted(
      id: featureId,
      displayName: 'Checkout',
      entities: ['Cart', 'Order'],
      routes: {'/checkout'},
      xrayLayer: XRayLayer.presentation,
      boundary: SliceBoundary(
        typeName: 'CheckoutGateway',
        interfaceFile: 'lib/src/domain/repositories/checkout_gateway.dart',
        mockStrategy: 'auto',
      ),
    );
    _scaffoldProject(tempDir, contract);
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  String rootSource() {
    final root = FeatureSliceComposer.sliceRootOf(tempDir.path, featureId);
    return File(
      p.join(root, 'engine', 'di', 'slice_composition_root.dart'),
    ).readAsStringSync();
  }

  group('the v8 composition root is typed (Requirement 3)', () {
    test(
      'is built from the public ZfaTypeRegistry + ZfaStore + ZfaContext',
      () {
        FeatureSliceComposer().compose(
          projectRoot: tempDir.path,
          contract: contract,
          origin: 'contract.yaml',
        );

        final source = rootSource();
        expect(source, contains('ZfaTypeRegistry'));
        expect(source, contains('ZfaStore'));
        expect(source, contains('ZfaContext'));
      },
    );

    test('contains no dynamic noSuchMethod boundary fake', () {
      FeatureSliceComposer().compose(
        projectRoot: tempDir.path,
        contract: contract,
        origin: 'contract.yaml',
      );

      // The forbidden shape is a `noSuchMethod(Invocation …)` override —
      // a doc comment that merely mentions the word is not the fake.
      expect(
        rootSource(),
        isNot(matches(RegExp(r'noSuchMethod\s*\(\s*Invocation'))),
      );
    });

    test('contains no string-keyed Object service locator', () {
      FeatureSliceComposer().compose(
        projectRoot: tempDir.path,
        contract: contract,
        origin: 'contract.yaml',
      );

      final source = rootSource();
      expect(source, isNot(contains('Map<String, Object')));
      expect(source, isNot(contains('Object Function()')));
      expect(source, isNot(contains('SliceLocator')));
    });

    test(
      'is not a global mutable singleton — it exposes a create() factory',
      () {
        FeatureSliceComposer().compose(
          projectRoot: tempDir.path,
          contract: contract,
          origin: 'contract.yaml',
        );

        final source = rootSource();
        expect(source, contains('SliceCompositionRoot create('));
        // A top-level `final ... = ...` singleton would be the forbidden
        // global mutable singleton; the root is a class + factory instead.
        expect(
          source,
          isNot(matches(RegExp(r'^final\s+\w+\s*=\s*', multiLine: true))),
        );
      },
    );

    test('binds every declared entity type into the registry', () {
      FeatureSliceComposer().compose(
        projectRoot: tempDir.path,
        contract: contract,
        origin: 'contract.yaml',
      );

      final source = rootSource();
      expect(source, contains('Cart'));
      expect(source, contains('Order'));
      expect(source, contains('register<'));
    });

    test('the boundary port is bound by TYPE, not by a string token', () {
      FeatureSliceComposer().compose(
        projectRoot: tempDir.path,
        contract: contract,
        origin: 'contract.yaml',
      );

      final source = rootSource();
      expect(source, contains('CheckoutGateway'));
      expect(source, isNot(contains("kBoundaryToken")));
    });
  });

  group('the composition is deterministic (FR-007)', () {
    test('two composes of the same contract emit byte-identical roots', () {
      FeatureSliceComposer().compose(
        projectRoot: tempDir.path,
        contract: contract,
        origin: 'contract.yaml',
      );
      final first = rootSource();
      FeatureSliceComposer().compose(
        projectRoot: tempDir.path,
        contract: contract,
        origin: 'contract.yaml',
      );
      final second = rootSource();
      expect(second, equals(first));
    });
  });
}

void _scaffoldProject(Directory root, FeatureContract contract) {
  for (final entity in contract.entities ?? const <String>[]) {
    final dir = Directory(
      p.join(
        root.path,
        'lib',
        'src',
        'domain',
        'entities',
        entity.toLowerCase(),
      ),
    )..createSync(recursive: true);
    File(
      p.join(dir.path, '${entity.toLowerCase()}.dart'),
    ).writeAsStringSync('class $entity {}\n');
  }
  final boundaryFile = File(p.join(root.path, contract.boundary!.interfaceFile))
    ..createSync(recursive: true)
    ..writeAsStringSync('abstract class ${contract.boundary!.typeName} {}\n');
  boundaryFile.createSync(recursive: true);
}

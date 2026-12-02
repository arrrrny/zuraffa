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

  group('the generated root compiles (issue #2226 review, all severities)', () {
    test(
      'imports the boundary + entity files and passes dart analyze',
      () async {
        // Write the generated root into a scaffold whose entities really
        // extend ZorphyEntityBase<Object?> with a static `descriptor` and
        // whose boundary interface declares the port type — then run
        // `dart analyze` on it. A green analyze is the only proof the typed
        // root is real (the majors were invisible to string-matching).
        _writeAnalyzableScaffold(tempDir, contract);
        FeatureSliceComposer().compose(
          projectRoot: tempDir.path,
          contract: contract,
          origin: 'contract.yaml',
        );

        // Resolve the fixture so `package:zuraffa/...` and the relative
        // entity/boundary imports analyze for real (shared pub cache).
        final get = await Process.run(Platform.resolvedExecutable, [
          'pub',
          'get',
        ], workingDirectory: tempDir.path);
        expect(
          get.exitCode,
          equals(0),
          reason: 'fixture pub get failed:\n${get.stdout}\n${get.stderr}',
        );

        final root = FeatureSliceComposer.sliceRootOf(tempDir.path, featureId);
        final result = await Process.run(Platform.resolvedExecutable, [
          'analyze',
          p.join(root, 'engine', 'di', 'slice_composition_root.dart'),
        ], workingDirectory: tempDir.path);
        expect(
          result.exitCode,
          equals(0),
          reason:
              'generated root failed dart analyze:\n'
              '${result.stdout}\n${result.stderr}',
        );
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );

    test('emits a relative import for the boundary port file', () {
      FeatureSliceComposer().compose(
        projectRoot: tempDir.path,
        contract: contract,
        origin: 'contract.yaml',
      );

      final source = rootSource();
      // engine/di/ -> engine/repositories/checkout_gateway.dart
      expect(
        source,
        contains("import '../repositories/checkout_gateway.dart'"),
      );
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
    // A REAL Zorphy v3 entity (issue #2226 review, minor): it extends
    // ZorphyEntityBase<Object?> and exposes a `static const descriptor`, so
    // the generated `..register<$entity>($entity.descriptor)` type-checks.
    // A plain `class $entity {}` let the two majors slip through because the
    // emitted root was only string-matched, never compiled.
    File(
      p.join(dir.path, '${entity.toLowerCase()}.dart'),
    ).writeAsStringSync(_zorphyEntitySource(entity));
  }
  final boundaryFile = File(p.join(root.path, contract.boundary!.interfaceFile))
    ..createSync(recursive: true)
    ..writeAsStringSync('abstract class ${contract.boundary!.typeName} {}\n');
  boundaryFile.createSync(recursive: true);
}

/// The source of a minimal but REAL Zorphy v3 `@ZorphyEntity` — the shape the
/// generated root's `register<$entity>($entity.descriptor)` requires. Kept
/// hand-written (not `zfa`-generated) because it is a test fixture, not
/// production domain code.
String _zorphyEntitySource(String entity) {
  final snake = _snake(entity);
  return '''
import 'package:zuraffa/zuraffa.dart';

part '$snake.zorphy.dart';

@ZorphyEntity()
class $entity extends ZorphyEntityBase<Object?> {
  const $entity({required this.id});

  final String id;

  static const ZorphyEntityDescriptor<$entity> descriptor =
      _${entity}Descriptor;
}
''';
}

/// Overwrites the fixture scaffold with a COMPILABLE project: a `pubspec.yaml`
/// that path-depends on this repo's `zuraffa`, real Zorphy entity sources, and
/// a hand-written `.zorphy.dart` part supplying the `static const descriptor`
/// the generated root registers. This lets `dart analyze` (not build_runner)
/// prove the emitted root compiles — the review's required test.
void _writeAnalyzableScaffold(Directory root, FeatureContract contract) {
  final zuraffaRoot = Directory.current.path;
  File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync('''
name: typed_root_fixture
environment:
  sdk: "^3.11.0"
dependencies:
  zuraffa:
    path: $zuraffaRoot
''');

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
    final snake = _snake(entity);
    File(
      p.join(dir.path, '${entity.toLowerCase()}.dart'),
    ).writeAsStringSync(_zorphyEntitySource(entity));
    File(
      p.join(dir.path, '$snake.zorphy.dart'),
    ).writeAsStringSync(_zorphyDescriptorPartSource(entity));
  }
  File(p.join(root.path, contract.boundary!.interfaceFile))
    ..createSync(recursive: true)
    ..writeAsStringSync('abstract class ${contract.boundary!.typeName} {}\n');
}

/// A hand-written `.zorphy.dart` part providing the `static const descriptor`
/// a real `zfa build` would emit — enough for the root's `register` calls to
/// type-check under `dart analyze`. Test fixture only; never production code.
String _zorphyDescriptorPartSource(String entity) {
  return '''
part of '${_snake(entity)}.dart';

const ZorphyEntityDescriptor<$entity> _${entity}Descriptor =
    _${entity}DescriptorImpl();

final class _${entity}DescriptorImpl
    implements ZorphyEntityDescriptor<$entity> {
  const _${entity}DescriptorImpl();

  @override
  String get typeName => '$entity';
  @override
  int get schemaVersion => 1;
  @override
  Map<String, Object?> Function(Map<String, Object?> raw, int fromVersion)? get migrateWire => null;

  @override
  Field<$entity, Object?> get principalKeyField =>
      const Field('id', (e) => e.id, (e, v) => e);

  @override
  List<Field<$entity, Object?>> get fields => <Field<$entity, Object?>>[
    principalKeyField,
  ];

  @override
  ZorphyPatch<$entity> diff($entity previous, $entity next) =>
      _${entity}EmptyPatch();

  @override
  $entity applyPatch($entity entity, ZorphyPatch<$entity> patch) =>
      patch.apply(entity);

  @override
  Map<String, Object?> toWire($entity entity) => <String, Object?>{
    'id': entity.id,
  };

  @override
  ZorphyBoundaryResult<$entity> fromWire(Map<String, Object?> raw) {
    final id = raw['id'];
    if (id is! String) {
      return BoundaryErr<$entity>(
        targetType: '$entity',
        violations: const <FieldViolation>[],
      );
    }
    return BoundaryOk<$entity>($entity(id: id));
  }

  @override
  Object principalKeyOf($entity entity) => entity.id;

  @override
  Field<$entity, Object?>? fieldByPath(String jsonPointer) {
    final name = jsonPointer.replaceFirst('/', '');
    return name == 'id' ? principalKeyField : null;
  }

  @override
  Set<String> conflictingPaths(
    ZorphyPatch<$entity> a,
    ZorphyPatch<$entity> b,
  ) => a.changedPaths.intersection(b.changedPaths);

  @override
  ZorphyPatch<$entity> composePatches(
    ZorphyPatch<$entity> base,
    ZorphyPatch<$entity> next,
  ) => base.compose(next);
}

final class _${entity}EmptyPatch implements ZorphyPatch<$entity> {
  @override
  bool get isEmpty => true;

  @override
  $entity apply($entity target) => target;

  @override
  ZorphyPatch<$entity> compose(covariant ZorphyPatch<$entity> next) => next;

  @override
  ZorphyPatch<$entity> invert($entity before) => this;

  @override
  Map<String, Object?> toWire() => const <String, Object?>{};
}
''';
}

String _snake(String raw) {
  return raw
      .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]}_${m[2]}')
      .toLowerCase();
}

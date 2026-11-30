/// FeatureSliceComposer (spec 1114): composes the feature's slice tree
/// at `.zfa/slices/<feature-id>/` from a typed [FeatureContract].
///
/// The slice is the minimal base an agent receives for ONE feature:
///
/// ```
/// .zfa/slices/<id>/
///   engine/        entities, usecases, services, repositories,
///                  datasources, mocks, DI  — the contract's entities
///   skin/          views, widgets, states, routes — the contract's
///                  routes
///   contract/      contract.json (the contract JSON)
///   receipts/      the feature's specs/<id>/** receipts
///   specs/<id>/    the receipts MOUNT — `zfa tdd run <id>` resolves
///                  its feature dir here, so the cycles run inside the
///                  slice (the #1113 journal glues back through merge)
///   slice.yaml     the feature-centric manifest (slice.manifest.v2)
/// ```
///
/// Discovery rules (declared facts, deterministic; the same contract +
/// project ⇒ byte-identical engine/skin/contract content, FR-007):
///   engine/entities/<E>/    ← lib/src/domain/entities/<snake(E)>/**
///   engine/usecases/        ← lib/src/domain/usecases/** files whose
///                             name mentions the entity
///   engine/repositories/    ← lib/src/domain/repositories/** entity
///                             files + the contract boundary interface
///   engine/services/        ← lib/src/domain/services/** entity files
///   engine/datasources/     ← lib/src/data/datasources/** entity files
///   engine/mocks/           ← lib/src/data/mocks/** entity files +
///                             the generated boundary mock
///   engine/di/              ← lib/src/di/** files referencing the
///                             entity/boundary + the generated harness
///   skin/views/             ← lib/src/presentation/views/** files
///                             whose name carries a route's segments
///   skin/widgets/           ← lib/src/presentation/widgets/** route
///                             files
///   skin/states/            ← lib/src/presentation/states/** route
///                             files
///   skin/routes/router.dart ← generated: exposes EXACTLY the routes
///
/// Everything else in the project stays OUT — that is the point of the
/// slice plugin (#1114: "an agent gets only the required base for that
/// feature, not the whole app").
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../../domain/entities/feature_contract/feature_contract.dart';
import '../../../domain/entities/feature_contract/feature_contract_decorators.dart';
import '../../../domain/entities/feature_contract/xray_layer_decorators.dart';
import '../models/feature_slice_manifest.dart';
import '../receipts/slice_receipt.dart'
    show sliceReceiptFileName, sliceReceiptSkeleton;
import '_pascal_case.dart';

/// The result of composing a slice.
class FeatureSliceComposition {
  /// Absolute path to `.zfa/slices/<feature-id>`.
  final String sliceRoot;

  /// The feature-centric manifest.
  final FeatureSliceManifest manifest;

  /// Files written, relative to the slice root.
  final List<String> writtenFiles;

  const FeatureSliceComposition({
    required this.sliceRoot,
    required this.manifest,
    required this.writtenFiles,
  });
}

/// Composes feature slices from typed contracts.
class FeatureSliceComposer {
  /// Creates the composer (stateless; deterministic).
  const FeatureSliceComposer();

  /// The default slice storage root: `<projectRoot>/.zfa/slices`.
  static String slicesRootOf(String projectRoot) =>
      p.join(projectRoot, '.zfa', 'slices');

  /// The slice root for [featureId]:
  /// `<projectRoot>/.zfa/slices/<featureId>`.
  static String sliceRootOf(String projectRoot, String featureId) =>
      p.join(slicesRootOf(projectRoot), featureId);

  /// Composes the slice for [contract] under [projectRoot].
  ///
  /// Re-compose is idempotent: an existing slice dir is replaced (the
  /// composition is a pure function of the declared facts).
  FeatureSliceComposition compose({
    required String projectRoot,
    required FeatureContract contract,
    required String origin,
    String? slicesDir,
    DateTime? createdAt,
    bool force = false,
  }) {
    final root = slicesDir ?? slicesRootOf(projectRoot);
    final sliceRoot = p.join(root, contract.id);
    final written = <String>[];

    // Idempotent re-compose: wipe the previous composition.
    final existing = Directory(sliceRoot);
    if (existing.existsSync()) {
      final manifestFile = File(p.join(sliceRoot, 'slice.yaml'));
      if (!force && manifestFile.existsSync()) {
        final FeatureSliceManifest manifest;
        try {
          manifest = FeatureSliceManifest.fromYaml(
            manifestFile.readAsStringSync(),
          );
        } on FeatureSliceManifestYamlError {
          throw StateError(
            'Refusing to re-compose feature "${contract.id}": its existing '
            'slice manifest is corrupt, so worktree state cannot be verified. '
            'Use force only when discarding that slice is intentional.',
          );
        }
        if (manifest.worktreePath != null) {
          throw StateError(
            'Refusing to re-compose feature "${contract.id}": its slice '
            'is an active worktree at ${manifest.worktreePath}. Use force '
            'only when discarding that worktree is intentional.',
          );
        }
      }
      existing.deleteSync(recursive: true);
    }
    Directory(sliceRoot).createSync(recursive: true);

    final engineFiles = <FeatureSliceFile>[];
    final engineEntities = <String, List<String>>{
      for (final entity in contract.entities ?? const <String>[])
        entity: <String>[],
    };
    final skinFiles = <FeatureSliceFile>[];
    final skinRoutes = <FeatureSkinRoute>[];
    final generatedFiles = <String>[];
    final receiptsFiles = <String>[];

    // — engine: the contract's entities —
    for (final entity in contract.entities ?? const <String>[]) {
      engineFiles.addAll(
        _copyEntityEngine(
          projectRoot: projectRoot,
          sliceRoot: sliceRoot,
          entity: entity,
          engineEntities: engineEntities,
          written: written,
          featureId: contract.id,
        ),
      );
    }

    // The contract's boundary interface ALWAYS travels with the engine
    // (it is the feature's declared seam) — entity-attributed when its
    // name mentions an entity, feature-owned otherwise.
    final boundary = contract.boundary;
    if (boundary != null) {
      final source = File(p.join(projectRoot, boundary.interfaceFile));
      if (source.existsSync()) {
        final rel = p
            .join('engine', 'repositories', p.basename(source.path))
            .replaceAll('\\', '/');
        final already = engineFiles.any((f) => f.relativePath == rel);
        if (!already) {
          final bytes = _copySliceFile(
            source,
            p.join(sliceRoot, rel),
            sliceRel: rel,
            featureId: contract.id,
          );
          written.add(rel);
          engineFiles.add(
            FeatureSliceFile(
              relativePath: rel,
              layer: 'domain',
              entity: _entityMentionedBy(
                p.basenameWithoutExtension(source.path),
                contract,
              ),
              hashAtCut: _hashBytes(bytes),
            ),
          );
        }
      }
    }

    // — engine harness: the boundary mock + DI wiring (generated) —
    if (boundary != null) {
      final mockRel = 'engine/mocks/${_snake(boundary.typeName)}.dart';
      _writeGenerated(
        p.join(sliceRoot, mockRel),
        XrayLayerDecorators.stampSplit(
          source: _boundaryMockSource(boundary.typeName),
          split: XraySplit.engine,
          featureId: contract.id,
        ),
      );
      generatedFiles.add(mockRel);
      written.add(mockRel);

      final diRel = 'engine/di/slice_di.dart';
      _writeGenerated(
        p.join(sliceRoot, diRel),
        XrayLayerDecorators.stampSplit(
          source: _sliceDiSource(boundary.typeName),
          split: XraySplit.engine,
          featureId: contract.id,
        ),
      );
      generatedFiles.add(diRel);
      written.add(diRel);

      // v8 typed composition root (issue #2226, Requirement 3): the
      // canonical mock-first entrypoint. Built from the PUBLIC runtime
      // (ZfaTypeRegistry / ZfaStore / ZfaContext) — no string tokens, no
      // `Object` locator, no `dynamic noSuchMethod`, no global singleton.
      // It references app-code types (the boundary port + the contract's
      // entities), so it imports each type's copied engine file — not just
      // the package barrel — and registers only entities it resolved
      // (issue #2226 review: the emitted root must compile).
      final rootRel = 'engine/di/slice_composition_root.dart';
      final boundaryRel = _resolveEngineRelForType(
        projectRoot,
        boundary.typeName,
      );
      final registeredEntities = <String>[];
      final importRels = <String>[];
      final boundaryImport = _rootImportFor(boundaryRel);
      if (boundaryImport != null) importRels.add(boundaryImport);
      for (final entity in contract.entities ?? const <String>[]) {
        final entityImport = _rootImportFor(
          _resolveEngineRelForType(projectRoot, entity),
        );
        if (entityImport != null) {
          importRels.add(entityImport);
          registeredEntities.add(entity);
        }
      }
      _writeGenerated(
        p.join(sliceRoot, rootRel),
        XrayLayerDecorators.stampSplit(
          source: _typedCompositionRootSource(
            contract: contract,
            boundaryTypeName: boundary.typeName,
            relativeImports: importRels,
            registeredEntities: registeredEntities,
          ),
          split: XraySplit.engine,
          featureId: contract.id,
        ),
      );
      generatedFiles.add(rootRel);
      written.add(rootRel);
    }

    // — skin: the contract's routes (most specific route first, so a
    // multi-segment route claims its views before a prefix route can) —
    final routes = (contract.routes ?? const <String>{}).toList()..sort();
    final routesBySpecificity = routes.toList()
      ..sort((a, b) => _routeSegments(b).length - _routeSegments(a).length);
    for (final route in routesBySpecificity) {
      skinRoutes.add(
        FeatureSkinRoute(path: route, view: viewNameForRoute(route)),
      );
      _copyRouteSkin(
        projectRoot: projectRoot,
        sliceRoot: sliceRoot,
        route: route,
        skinFiles: skinFiles,
        written: written,
        featureId: contract.id,
      );
    }
    // Manifest records routes path-sorted (deterministic).
    skinRoutes.sort((a, b) => a.path.compareTo(b.path));
    if (routes.isNotEmpty) {
      const routerRel = 'skin/routes/router.dart';
      _writeGenerated(
        p.join(sliceRoot, routerRel),
        XrayLayerDecorators.stampSplit(
          source: _routerSource(skinRoutes),
          split: XraySplit.skin,
          featureId: contract.id,
        ),
      );
      generatedFiles.add(routerRel);
      written.add(routerRel);
    }

    // — contract: the contract JSON —
    const contractRel = 'contract/contract.json';
    final contractJson = contractJsonOf(contract, origin);
    _writeGenerated(p.join(sliceRoot, contractRel), contractJson);
    written.add(contractRel);
    final contractDigest = sha256.convert(utf8.encode(contractJson)).toString();

    // — receipts: the feature's spec tree (+ the tdd mount) —
    final specDir = Directory(p.join(projectRoot, 'specs', contract.id));
    if (specDir.existsSync()) {
      for (final entity in specDir.listSync(recursive: true)) {
        if (entity is! File) continue;
        final specRel = p
            .relative(entity.path, from: specDir.path)
            .replaceAll('\\', '/');
        if (specRel == 'compose.plan.json') continue;
        final receiptsRel = 'receipts/$specRel';
        _copyFile(entity, p.join(sliceRoot, receiptsRel));
        receiptsFiles.add(receiptsRel);
        written.add(receiptsRel);

        // The tdd mount: the SAME receipts under specs/<id>/ so the
        // tdd driver resolves its feature dir inside the slice.
        final mountRel = 'specs/${contract.id}/$specRel';
        _copyFile(entity, p.join(sliceRoot, mountRel));
        written.add(mountRel);
      }
    }

    // — receipt: the slice receipt SKELETON (spec 1116) — every
    // section `pending`; `zfa slice verify` fills it with the
    // aggregation and is the merge gate.
    const receiptRel = sliceReceiptFileName;
    _writeGenerated(
      p.join(sliceRoot, receiptRel),
      const JsonEncoder.withIndent(
        '  ',
      ).convert(sliceReceiptSkeleton(contract.id)),
    );
    written.add(receiptRel);

    // — manifest: the feature-centric record —
    final (parentBranch, parentHead) = _gitFacts(projectRoot);
    final manifest = FeatureSliceManifest(
      createdAt: createdAt ?? DateTime.now(),
      feature: contract,
      origin: origin,
      projectRoot: projectRoot,
      parentBranch: parentBranch,
      parentHead: parentHead,
      sliceRoot: p.relative(sliceRoot, from: projectRoot).replaceAll('\\', '/'),
      engineFiles: engineFiles,
      engineEntities: engineEntities,
      skinFiles: skinFiles,
      skinRoutes: skinRoutes,
      contractFile: contractRel,
      contractDigest: contractDigest,
      receiptsFiles: receiptsFiles,
      generatedFiles: generatedFiles,
    );
    const manifestRel = 'slice.yaml';
    _writeGenerated(p.join(sliceRoot, manifestRel), manifest.toYaml());
    written.add(manifestRel);

    return FeatureSliceComposition(
      sliceRoot: sliceRoot,
      manifest: manifest,
      writtenFiles: written,
    );
  }

  // ------------------------------------------------------------------
  // engine walk
  // ------------------------------------------------------------------

  List<FeatureSliceFile> _copyEntityEngine({
    required String projectRoot,
    required String sliceRoot,
    required String entity,
    required Map<String, List<String>> engineEntities,
    required List<String> written,
    required String featureId,
  }) {
    final files = <FeatureSliceFile>[];
    final variants = nameVariants(entity);

    // entities/<entity>/** — the whole owned subtree.
    for (final variant in variants) {
      final dir = Directory(
        p.join(projectRoot, 'lib', 'src', 'domain', 'entities', variant),
      );
      if (!dir.existsSync()) continue;
      for (final entityFile in dir.listSync(recursive: true)) {
        if (entityFile is! File) continue;
        if (p.extension(entityFile.path) != '.dart') continue;
        final relInside = p
            .relative(entityFile.path, from: dir.path)
            .replaceAll('\\', '/');
        final rel = 'engine/entities/$entity/$relInside';
        final bytes = _copySliceFile(
          entityFile,
          p.join(sliceRoot, rel),
          sliceRel: rel,
          featureId: featureId,
        );
        written.add(rel);
        files.add(
          FeatureSliceFile(
            relativePath: rel,
            layer: 'domain',
            entity: entity,
            hashAtCut: _hashBytes(bytes),
          ),
        );
      }
      break; // first matching variant wins — deterministic.
    }

    // Entity-mentioning files across the engine trees.
    void collectNamed(String sourceDirAbs, String engineSection, String layer) {
      final dir = Directory(sourceDirAbs);
      if (!dir.existsSync()) return;
      for (final file in dir.listSync(recursive: true)) {
        if (file is! File) continue;
        if (p.extension(file.path) != '.dart') continue;
        final base = p.basenameWithoutExtension(file.path).toLowerCase();
        if (!variants.any(base.contains)) continue;
        final sourceRel = p
            .relative(file.path, from: dir.path)
            .replaceAll('\\', '/');
        final rel = '$engineSection/$sourceRel';
        if (files.any((f) => f.relativePath == rel)) continue;
        final bytes = _copySliceFile(
          file,
          p.join(sliceRoot, rel),
          sliceRel: rel,
          featureId: featureId,
        );
        written.add(rel);
        files.add(
          FeatureSliceFile(
            relativePath: rel,
            layer: layer,
            entity: entity,
            hashAtCut: _hashBytes(bytes),
          ),
        );
      }
    }

    collectNamed(
      p.join(projectRoot, 'lib', 'src', 'domain', 'usecases'),
      'engine/usecases',
      'domain',
    );
    collectNamed(
      p.join(projectRoot, 'lib', 'src', 'domain', 'repositories'),
      'engine/repositories',
      'domain',
    );
    collectNamed(
      p.join(projectRoot, 'lib', 'src', 'domain', 'services'),
      'engine/services',
      'domain',
    );
    collectNamed(
      p.join(projectRoot, 'lib', 'src', 'data', 'datasources'),
      'engine/datasources',
      'data',
    );
    collectNamed(
      p.join(projectRoot, 'lib', 'src', 'data', 'mocks'),
      'engine/mocks',
      'data',
    );

    // Mock datasources for the entity (the mock_<entity>* convention).
    final datasources = Directory(
      p.join(projectRoot, 'lib', 'src', 'data', 'datasources'),
    );
    if (datasources.existsSync()) {
      for (final file in datasources.listSync()) {
        if (file is! File) continue;
        if (p.extension(file.path) != '.dart') continue;
        final base = p.basenameWithoutExtension(file.path).toLowerCase();
        if (!base.startsWith('mock_')) continue;
        if (!variants.any(base.contains)) continue;
        final rel = 'engine/mocks/${p.basename(file.path)}';
        if (files.any((f) => f.relativePath == rel)) continue;
        final bytes = _copySliceFile(
          file,
          p.join(sliceRoot, rel),
          sliceRel: rel,
          featureId: featureId,
        );
        written.add(rel);
        files.add(
          FeatureSliceFile(
            relativePath: rel,
            layer: 'data',
            entity: entity,
            hashAtCut: _hashBytes(bytes),
          ),
        );
      }
    }

    // DI wiring that references the entity or the boundary type.
    for (final diDirPath in [
      p.join(projectRoot, 'lib', 'src', 'di'),
      p.join(projectRoot, 'lib', 'src', 'core', 'di'),
    ]) {
      final diDir = Directory(diDirPath);
      if (!diDir.existsSync()) continue;
      for (final file in diDir.listSync(recursive: true)) {
        if (file is! File) continue;
        if (p.extension(file.path) != '.dart') continue;
        final content = file.readAsStringSync();
        final referencesEntity =
            variants.any(content.contains) || content.contains(entity);
        if (!referencesEntity) continue;
        final rel = 'engine/di/${p.basename(file.path)}';
        if (files.any((f) => f.relativePath == rel)) continue;
        final bytes = _copySliceFile(
          file,
          p.join(sliceRoot, rel),
          sliceRel: rel,
          featureId: featureId,
        );
        written.add(rel);
        files.add(
          FeatureSliceFile(
            relativePath: rel,
            layer: 'data',
            entity: entity,
            hashAtCut: _hashBytes(bytes),
          ),
        );
      }
    }

    engineEntities[entity] = [for (final file in files) file.relativePath];
    return files;
  }

  // ------------------------------------------------------------------
  // skin walk
  // ------------------------------------------------------------------

  void _copyRouteSkin({
    required String projectRoot,
    required String sliceRoot,
    required String route,
    required List<FeatureSliceFile> skinFiles,
    required List<String> written,
    required String featureId,
  }) {
    final segments = _routeSegments(route);

    void collectPresentation(
      String sourceDirAbs,
      String skinSection, {
      bool views = false,
    }) {
      final dir = Directory(sourceDirAbs);
      if (!dir.existsSync()) return;
      for (final file in dir.listSync(recursive: true)) {
        if (file is! File) continue;
        if (p.extension(file.path) != '.dart') continue;
        final base = p.basenameWithoutExtension(file.path).toLowerCase();
        final tokens = base
            .split(RegExp(r'[_\-.]'))
            .where((t) => t.isNotEmpty)
            .toSet();
        final sourceRel = p
            .relative(file.path, from: dir.path)
            .replaceAll('\\', '/');
        final rel = '$skinSection/$sourceRel';
        if (skinFiles.any((f) => f.relativePath == rel)) continue;
        if (views) {
          // A view serves the route whose segments its name carries
          // (multi-segment routes claim their specific views first —
          // the caller iterates most-specific-first).
          if (!segments.every(tokens.contains)) continue;
        } else {
          if (segments.toSet().intersection(tokens).isEmpty) continue;
        }
        final bytes = _copySliceFile(
          file,
          p.join(sliceRoot, rel),
          sliceRel: rel,
          featureId: featureId,
        );
        written.add(rel);
        skinFiles.add(
          FeatureSliceFile(
            relativePath: rel,
            layer: 'presentation',
            route: route,
            hashAtCut: _hashBytes(bytes),
          ),
        );
      }
    }

    collectPresentation(
      p.join(projectRoot, 'lib', 'src', 'presentation', 'views'),
      'skin/views',
      views: true,
    );
    collectPresentation(
      p.join(projectRoot, 'lib', 'src', 'presentation', 'widgets'),
      'skin/widgets',
    );
    final statesDir =
        Directory(
          p.join(projectRoot, 'lib', 'src', 'presentation', 'states'),
        ).existsSync()
        ? p.join(projectRoot, 'lib', 'src', 'presentation', 'states')
        : p.join(projectRoot, 'lib', 'src', 'presentation', 'state');
    collectPresentation(statesDir, 'skin/states');
  }

  // ------------------------------------------------------------------
  // generated sources (pure functions of the contract — FR-007)
  // ------------------------------------------------------------------

  /// The view class name serving [route]: `/login/forgot` →
  /// `LoginForgotView`.
  static String viewNameForRoute(String route) {
    final segments = _routeSegments(route);
    final raw = segments.map((s) => s[0].toUpperCase() + s.substring(1)).join();
    return '${raw}View';
  }

  /// The routes barrel: EXACTLY the contract's routes, nothing else
  /// routable (pure Dart — the skin slice stays Flutter-free until the
  /// agent writes skin).
  static String _routerSource(List<FeatureSkinRoute> routes) {
    final entries = routes.map((r) => "  '${r.path}': '${r.view}',").join('\n');
    return '''
// GENERATED — slice routes barrel (spec 1114).
//
// Exposes EXACTLY the feature contract's routes — nothing else is
// routable from the slice.
library;

/// The route table: contract path → the view class serving it.
const Map<String, String> sliceRoutes = <String, String>{
$entries
};

/// Resolves [path] to its view class name; an undeclared path refuses.
String viewFor(String path) {
  final view = sliceRoutes[path];
  if (view == null) {
    throw StateError(
      'unrouted slice path: \$path — declare it in the feature contract '
      '(spec 1114: the slice exposes only the contract routes)',
    );
  }
  return view;
}
''';
  }

  /// The boundary mock stub: the certified-fake shape (072 rail) for
  /// the contract's declared boundary type.
  static String _boundaryMockSource(String typeName) {
    return '''
// GENERATED — boundary mock for $typeName (spec 1114).
//
// The contract's declared seam. Bind a simulation here; until then
// every member refuses (the certified-fake rail, 072).
library;

/// The mock for the $typeName boundary.
class Fake${pascalCase(typeName)} {
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'boundary fake for $typeName: bind a simulation (spec 1114 slice '
    'composition)',
  );
}
''';
  }

  /// The slice DI harness: binds the boundary mock (pure Dart).
  static String _sliceDiSource(String typeName) {
    return '''
// GENERATED — slice DI harness (spec 1114).
library;

/// The slice locator: registration-order stable, host-free.
class SliceLocator {
  final Map<String, Object Function()> _factories =
      <String, Object Function()>{};
  final Map<String, Object> _singletons = <String, Object>{};

  void bind(String token, Object Function() factory) =>
      _factories[token] = factory;

  Object resolve(String token) {
    if (_singletons.containsKey(token)) return _singletons[token]!;
    final factory = _factories[token];
    if (factory == null) {
      throw StateError('unbound slice token: \$token (spec 1114)');
    }
    final instance = factory();
    _singletons[token] = instance;
    return instance;
  }
}

/// The boundary token this slice binds.
const String kBoundaryToken = '${_snake(typeName)}';

/// The slice's DI: the boundary mock is the only pre-wired binding.
final SliceLocator sliceDi = SliceLocator()
  ..bind(kBoundaryToken, throwUnsupported);

Object throwUnsupported() => throw UnsupportedError(
  'wire the $typeName boundary mock (spec 1114 slice composition)',
);
''';
  }

  /// The v8 TYPED composition root (issue #2226, Requirement 3).
  ///
  /// Replaces the string-keyed [SliceLocator] + `dynamic noSuchMethod`
  /// boundary fake as the slice's canonical entrypoint. Built ONLY from
  /// the public v8 runtime — [ZfaTypeRegistry], [ZfaStore], [ZfaContext]
  /// — so a fresh [create] owns a fresh registry, store and context
  /// (Requirement 4: two roots never share state). The declared boundary
  /// port is bound by its TYPE, never by a string token.
  static String _typedCompositionRootSource({
    required FeatureContract contract,
    required String boundaryTypeName,
    required List<String> relativeImports,
    required List<String> registeredEntities,
  }) {
    // `register<$e>($e.descriptor)` is emitted ONLY for entities whose source
    // the composer resolved to a copied engine file (issue #2226: `register<T>`
    // requires `T extends ZorphyEntityBase<Object?>` with a static
    // `descriptor`). An entity with no resolved declaration is left out rather
    // than emitting a call that cannot compile.
    final registrations = registeredEntities
        .map((e) => '\n    ..register<$e>($e.descriptor)')
        .join('');
    final entityList = registeredEntities.map((e) => "'$e'").join(', ');
    final imports = relativeImports.map((rel) => "import '$rel';").join('\n');
    return '''
// GENERATED — v8 typed slice composition root (issue #2226).
//
// The canonical mock-first entrypoint for the "$boundaryTypeName" feature
// slice. A fresh create() constructs a fresh typed registry + store +
// context, so two roots in one process never observe each other's state
// (Requirement 4). No string service tokens, no Object locator, no
// dynamic noSuchMethod boundary, no global mutable singleton.
library;

import 'package:zuraffa/zuraffa.dart';
$imports

/// The v8 typed composition root for this slice.
///
/// Owns EXCLUSIVE instances of the registry, store and context: callers
/// compose through [create] and dispose the returned root, never a shared
/// global. The declared port `$boundaryTypeName` is bound by its TYPE
/// (a typed adapter the realization flow swaps), never by a string token.
class SliceCompositionRoot {
  /// The entity type registry (typed descriptors, no reflection).
  final ZfaTypeRegistry registry;

  /// The Zorphy-typed store over [registry].
  final ZfaStore store;

  /// The root request context this slice dispatches under.
  final ZfaContext context;

  /// The feature's declared boundary port, bound by type.
  final $boundaryTypeName port;

  const SliceCompositionRoot._({
    required this.registry,
    required this.store,
    required this.context,
    required this.port,
  });

  /// Builds a fresh, isolated composition root bound to [port].
  ///
  /// Every call returns a root with its OWN registry / store / context —
  /// the isolation contract of Requirement 4. The port is the slice's only
  /// seam; the mock-first flow passes a certified mock here, the
  /// realization flow passes the production adapter, with no change to the
  /// domain, intents or UI documents.
  static SliceCompositionRoot create($boundaryTypeName port) {
    final registry = ZfaTypeRegistry()$registrations;
    final store = ZfaStore(registry: registry);
    final context = ZfaContext.root();
    return SliceCompositionRoot._(
      registry: registry,
      store: store,
      context: context,
      port: port,
    );
  }
}

/// The declared entity types this slice composes.
const List<String> sliceEntityTypes = <String>[$entityList];
''';
  }

  /// The contract JSON written to `contract/contract.json`.
  static String contractJsonOf(FeatureContract contract, String origin) {
    final encoder = JsonEncoder.withIndent('  ');
    final routes = (contract.routes ?? const <String>{}).toList()..sort();
    final boundary = contract.boundary;
    return encoder.convert(<String, dynamic>{
      'schema': 'feature.contract.v1',
      'id': contract.id,
      'display_name': contract.displayName,
      'entities': contract.entities ?? const <String>[],
      'routes': routes,
      'xray_layer': contract.xrayLayer?.name,
      'boundary': boundary == null
          ? null
          : <String, dynamic>{
              'type_name': boundary.typeName,
              'interface_file': boundary.interfaceFile,
              'di_registration_file': boundary.diRegistrationFile,
              'mock_strategy': boundary.mockStrategy,
            },
      'origin': origin,
      'decorator': FeatureContractDecorators.ownedLine(contract.id),
    });
  }

  // ------------------------------------------------------------------
  // helpers
  // ------------------------------------------------------------------

  static List<String> _routeSegments(String route) => route
      .split('/')
      .map((s) => s.trim().toLowerCase())
      .where((s) => s.isNotEmpty)
      .toList();

  /// The name variants an entity's files may carry: snake, kebab and
  /// concatenated lower (`UserProfile` → `user_profile`,
  /// `user-profile`, `userprofile`).
  static List<String> nameVariants(String entity) {
    final camelSplit = entity
        .replaceAllMapped(
          RegExp(r'([a-z0-9])([A-Z])'),
          (m) => '${m[1]}_${m[2]}',
        )
        .toLowerCase();
    final snake = camelSplit;
    final kebab = camelSplit.replaceAll('_', '-');
    final concatenated = camelSplit.replaceAll('_', '');
    return <String>{
      snake,
      kebab,
      concatenated,
    }.where((v) => v.isNotEmpty).toList();
  }

  static String? _entityMentionedBy(String base, FeatureContract contract) {
    final lower = base.toLowerCase();
    for (final entity in contract.entities ?? const <String>[]) {
      if (lower.contains(entity.toLowerCase())) return entity;
    }
    return null;
  }

  /// Resolves the SLICE-relative `.dart` path of the first engine file that
  /// declares [typeName] (issue #2226: the typed root must import the
  /// app-code types it references — the boundary port and every entity — not
  /// just the package barrel).
  ///
  /// Mirrors the deterministic "first matching variant wins" walk of
  /// [_copyEntityEngine]: an entity's own subtree first
  /// (`engine/entities/<entity>/**`), then the engine's
  /// usecases / repositories / services sections. Returns null when no
  /// copied engine file declares the type — the caller then omits that
  /// import rather than emitting a dangling one.
  static String? _resolveEngineRelForType(String projectRoot, String typeName) {
    final variants = nameVariants(typeName);

    bool declares(File file) {
      if (p.extension(file.path) != '.dart') return false;
      final base = p.basenameWithoutExtension(file.path).toLowerCase();
      if (base == _snake(typeName)) return true;
      try {
        return RegExp(
          r'\bclass\s+' + RegExp.escape(typeName) + r'\b',
        ).hasMatch(file.readAsStringSync());
      } catch (_) {
        return false;
      }
    }

    String? firstDeclaring(Directory dir, String engineSection) {
      if (!dir.existsSync()) return null;
      for (final file in dir.listSync(recursive: true)) {
        if (file is! File || !declares(file)) continue;
        final sourceRel = p
            .relative(file.path, from: dir.path)
            .replaceAll('\\', '/');
        return '$engineSection/$sourceRel';
      }
      return null;
    }

    // The entity's own owned subtree: engine/entities/<entity>/**.
    for (final variant in variants) {
      final hit = firstDeclaring(
        Directory(
          p.join(projectRoot, 'lib', 'src', 'domain', 'entities', variant),
        ),
        'engine/entities/$typeName',
      );
      if (hit != null) return hit;
    }

    // Entity-mentioning files across the engine trees (the order the
    // composer copies them).
    for (final entry in const [
      ('lib/src/domain/usecases', 'engine/usecases'),
      ('lib/src/domain/repositories', 'engine/repositories'),
      ('lib/src/domain/services', 'engine/services'),
    ]) {
      final hit = firstDeclaring(
        Directory(p.join(projectRoot, entry.$1)),
        entry.$2,
      );
      if (hit != null) return hit;
    }
    return null;
  }

  /// The relative import specifier from the generated root
  /// (`engine/di/slice_composition_root.dart`) to [engineRel] (a
  /// slice-relative `.dart` path), or null when [engineRel] is null.
  static String? _rootImportFor(String? engineRel) {
    if (engineRel == null) return null;
    final rel = p.relative(engineRel, from: 'engine/di').replaceAll('\\', '/');
    return rel.startsWith('.') ? rel : './$rel';
  }

  static String _snake(String raw) {
    final out = StringBuffer();
    for (var i = 0; i < raw.length; i++) {
      final c = raw[i];
      if (c == '-' || c == ' ' || c == '_') {
        out.write('_');
      } else if (c.toUpperCase() == c && c.toLowerCase() != c && i > 0) {
        out.write('_');
        out.write(c.toLowerCase());
      } else {
        out.write(c.toLowerCase());
      }
    }
    return out.toString();
  }

  /// The split the SLICE tree assigns [sliceRel] — engine/**, skin/**;
  /// everything else (contract/receipts/specs) is not layer-bearing code.
  static XraySplit sliceSplitOf(String sliceRel) {
    final normalized = sliceRel.replaceAll('\\', '/');
    if (normalized.startsWith('engine/')) return XraySplit.engine;
    if (normalized.startsWith('skin/')) return XraySplit.skin;
    return XraySplit.shared;
  }

  /// Copies [source] into the slice at [targetPath], stamping the
  /// `@FeatureOwned` + `@XrayLayer` decorators onto `.dart` files under
  /// the engine/ and skin/ halves (spec 1115, issue #1115: the slice is
  /// where the decorator PERSISTS). Returns the copied bytes so the
  /// manifest hashes the STAMPED file (hashAtCut = the file AS IT EXISTS
  /// in the slice at compose time).
  static Uint8List _copySliceFile(
    File source,
    String targetPath, {
    required String sliceRel,
    required String featureId,
  }) {
    final target = File(targetPath);
    target.parent.createSync(recursive: true);
    final split = sliceSplitOf(sliceRel);
    Uint8List bytes;
    if (targetPath.endsWith('.dart') &&
        (split == XraySplit.engine || split == XraySplit.skin)) {
      final stamped = XrayLayerDecorators.stampSplit(
        source: source.readAsStringSync(),
        split: split,
        featureId: featureId,
      );
      bytes = utf8.encode(stamped);
    } else {
      bytes = source.readAsBytesSync();
    }
    target.writeAsBytesSync(bytes);
    return bytes;
  }

  static String _hashBytes(Uint8List bytes) => sha256.convert(bytes).toString();

  /// Plain byte copy for the record mounts (receipts/, specs/) — NOT
  /// layer-bearing code, so no xray_layer decorator (spec 1115).
  static void _copyFile(File source, String targetPath) {
    final target = File(targetPath);
    target.parent.createSync(recursive: true);
    target.writeAsBytesSync(source.readAsBytesSync());
  }

  static void _writeGenerated(String targetPath, String content) {
    final target = File(targetPath);
    target.parent.createSync(recursive: true);
    target.writeAsBytesSync(utf8.encode(content));
  }

  /// Best-effort parent git facts for the manifest record.
  static (String?, String?) _gitFacts(String projectRoot) {
    try {
      final branch = Process.runSync('git', [
        'rev-parse',
        '--abbrev-ref',
        'HEAD',
      ], workingDirectory: projectRoot);
      final head = Process.runSync('git', [
        'rev-parse',
        'HEAD',
      ], workingDirectory: projectRoot);
      if (branch.exitCode != 0 || head.exitCode != 0) return (null, null);
      final branchName = branch.stdout.toString().trim();
      return (
        branchName == 'HEAD' ? null : branchName,
        head.stdout.toString().trim(),
      );
    } catch (_) {
      return (null, null);
    }
  }
}

import 'package:code_builder/code_builder.dart';

import '../../../core/builder/shared/spec_library.dart';

/// Emits the per-entity `di/<entity>_module.dart` that wires a generated
/// Zorphy v3 entity into the runtime `ZfaTypeRegistry` (issue #2165, ZFA-017).
///
/// The v8 mock-first contract resolves an entity's `ZorphyEntityDescriptor`
/// through the registry rather than by naming the type at every generic call
/// site (`ZfaStore.backend<T>()`, `ZfaQuery<T>`). The descriptor is the
/// `static const <Entity>descriptor` the zorphy builder splices onto the
/// entity source, so the module's single job is:
///
/// ```dart
/// registry.register<Product>(Product.descriptor);
/// ```
///
/// Re-registering the **identical** descriptor is a no-op by
/// [ZfaTypeRegistry.register]'s contract, so the module needs no
/// unregister-first guard — it is idempotent by construction.
///
/// 100% `package:code_builder` — zero `StringBuffer`.
class DiModuleBuilder {
  final SpecLibrary specLibrary;

  const DiModuleBuilder({this.specLibrary = const SpecLibrary()});

  /// Builds the `di/<entitySnake>_module.dart` content for [entityName].
  ///
  /// The emitted library imports the entity source (resolved relative to the
  /// `di/` directory) and the flavor-resolved core [coreImport] barrel (see
  /// `DiPlugin._resolveCoreImport` — `zuraffa_flutter` for Flutter targets,
  /// issue #512), and exposes
  /// `void register<Entity>Module(ZfaTypeRegistry registry)`.
  String buildModuleFile({
    String coreImport = 'package:zuraffa/zuraffa.dart',
    required String entityName,
    required String entitySnake,
  }) {
    // `registry.register<Entity>(Product.descriptor)` — the type argument is
    // the entity, the positional argument its generated descriptor.
    final registerStatement = refer('registry')
        .property('register')
        .call([refer('$entityName.descriptor')], {}, [refer(entityName)])
        .statement;

    final module = Method(
      (m) => m
        ..name = 'register${entityName}Module'
        ..returns = refer('void')
        ..requiredParameters.add(
          Parameter(
            (p) => p
              ..name = 'registry'
              ..type = refer('ZfaTypeRegistry'),
          ),
        )
        ..body = Block((b) => b..statements.add(registerStatement)),
    );

    final library = specLibrary.library(
      specs: [module],
      directives: [
        Directive.import(coreImport),
        Directive.import('../domain/entities/$entitySnake/$entitySnake.dart'),
      ],
    );

    return specLibrary.emitLibrary(library);
  }
}

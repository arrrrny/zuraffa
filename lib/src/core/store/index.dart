/// Zuraffa v8 store layer (ZFA-008).
///
/// The reflection-free, descriptor-driven entity store and its typed query
/// surface:
/// - [ZfaTypeRegistry] - maps an entity type to its generated descriptor
/// - [ZfaStore] / [ZfaDocument] - principal-keyed entity storage
/// - [ZfaBackend] - a mock-first partition over a store for one entity type
/// - [ZfaQuery] - typed `ZorphyField` predicates and orderings
/// - [ZfaToggleIntent] - a typed single-field toggle intent
/// - [ZfaLink] and transports - cross-process snapshot/patch sync (ZFA-009)
library;

export 'zfa_backend_partition.dart';
export 'zfa_document.dart';
export 'zfa_query.dart';
export 'zfa_store.dart';
export 'zfa_toggle_intent.dart';
export 'zfa_type_registry.dart';

// Cross-process ZfaLink transports (ZFA-009).
export 'links/index.dart';

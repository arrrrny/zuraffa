// The zuraffa_core public surface — an ALLOWLIST barrel (issue #2260).
// Adding a symbol here is a deliberate act pinned by
// test/release/public_surface_test.dart; nothing is exported "just in case".
//
// This is the hand-written runtime kernel carved out of the zuraffa
// monolith: Result/AppFailure, UseCase, ZfaStore, Signals, ZfaContext,
// onion middleware, ZfaReactionBus, ZfaSyncOutbox, the ZfaSupervisor WAL,
// boundary codecs and the ZfaLink transports. Zero tool-time dependencies.

export 'src/core/result.dart';
export 'src/core/failure.dart';
export 'src/core/cancel_token.dart';
export 'src/core/params/index.dart';
export 'src/core/context/file_system.dart';
export 'src/core/context/context_store.dart';
export 'src/core/context/progress_reporter.dart';
export 'src/core/usecase/watch_usecase.dart' show WatchUseCase;
export 'src/core/usecase/watch_usecase_intent.dart' show WatchUseCaseIntent;
export 'src/core/signals/zfa_signal.dart'
    show ZfaReadonlySignal, ZfaSignal, ZfaSignalSubscription;
export 'src/core/signals/signal.dart';
export 'src/core/signals/computed.dart';
export 'src/core/signals/signal_result.dart';
export 'src/core/usecase/zuraffa_usecase.dart';
export 'src/core/context/zuraffa_context.dart';
export 'src/core/context/zfa_context.dart';
export 'src/core/context/cancellation_token.dart';
export 'src/core/context/telemetry_span.dart';
export 'src/core/context/zfa_cost_ledger.dart';
export 'src/core/reactions/zfa_reaction.dart';
export 'src/core/reactions/zfa_reaction_bus.dart';
export 'src/core/middleware/zfa_middleware.dart'
    show ZfaMiddleware, ZfaMiddlewareContext, NextUseCase;
export 'src/core/middleware/middleware_pipeline.dart' show MiddlewarePipeline;
export 'src/core/middleware/policy_gate_middleware.dart'
    show PolicyGateMiddleware, ZfaPolicyRule, ZfaPolicyDecision;
export 'src/core/middleware/timeout_and_retry_middleware.dart'
    show TimeoutAndRetryMiddleware;
export 'src/core/middleware/telemetry_cost_middleware.dart'
    show
        TelemetryCostMiddleware,
        ZfaIntentMetadata,
        zfaIntentReplaySafe,
        zfaIntentName,
        zfaIntentDigest,
        zfaIntentToWire;
export 'src/core/supervisor/zfa_wal_journal.dart'
    show ZfaWalJournal, ZfaWalRecord, ZfaWalRecordType;
export 'src/core/middleware/wal_replay_middleware.dart'
    show WalReplayMiddleware;
export 'src/core/supervisor/zfa_supervisor.dart'
    show ZfaSupervisor, ZfaReplayHandler;
export 'src/core/store/index.dart';
export 'src/core/cache_sync/cache_policy.dart'
    show
        ZfaCachePolicy,
        ZfaCachePolicyNetworkOnly,
        ZfaCachePolicyCacheFirst,
        ZfaCachePolicyStaleWhileRevalidate,
        ZfaCachePolicyOfflineFirst;
export 'src/core/cache_sync/zfa_persistence_adapter.dart'
    show ZfaPersistenceAdapter;
export 'src/core/middleware/cache_and_persistence_middleware.dart'
    show CacheAndPersistenceMiddleware;
export 'src/core/cache_sync/zfa_sync_outbox.dart'
    show ZfaSyncOutbox, ZfaSyncEntry;
export 'src/core/cache_sync/zfa_sync_worker.dart' show ZfaSyncWorker;
export 'src/core/capability/zfa_capability_descriptor.dart'
    show ZfaCapabilityDescriptor;

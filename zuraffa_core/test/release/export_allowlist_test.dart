// Release-gate: the kernel's public barrel is an export allowlist.
//
// Issue #2259 (Layer 1) requires the public surface to be pinned by a test:
// adding an export must be a deliberate, reviewed act. This test pins the
// exact set of public library URIs re-exported by `package:zuraffa_core`.
//
// When you intentionally add a public library, add its URI to [allowedExports]
// in the same change — that edit is the review.

import 'dart:io';

import 'package:test/test.dart';

/// The complete, reviewed set of public libraries the kernel barrel exports.
const allowedExports = <String>{
  'src/core/cache_sync/cache_policy.dart',
  'src/core/cache_sync/zfa_persistence_adapter.dart',
  'src/core/cache_sync/zfa_sync_outbox.dart',
  'src/core/cache_sync/zfa_sync_worker.dart',
  'src/core/cancel_token.dart',
  'src/core/context/cancellation_token.dart',
  'src/core/context/context_store.dart',
  'src/core/context/file_system.dart',
  'src/core/context/progress_reporter.dart',
  'src/core/context/telemetry_span.dart',
  'src/core/context/zfa_context.dart',
  'src/core/context/zfa_cost_ledger.dart',
  'src/core/context/zuraffa_context.dart',
  'src/core/failure.dart',
  'src/core/middleware/cache_and_persistence_middleware.dart',
  'src/core/middleware/middleware_pipeline.dart',
  'src/core/middleware/policy_gate_middleware.dart',
  'src/core/middleware/telemetry_cost_middleware.dart',
  'src/core/middleware/timeout_and_retry_middleware.dart',
  'src/core/middleware/wal_replay_middleware.dart',
  'src/core/middleware/zfa_middleware.dart',
  'src/core/params/index.dart',
  'src/core/reactions/zfa_reaction.dart',
  'src/core/reactions/zfa_reaction_bus.dart',
  'src/core/result.dart',
  'src/core/signals/computed.dart',
  'src/core/signals/signal.dart',
  'src/core/signals/signal_result.dart',
  'src/core/signals/zfa_signal.dart',
  'src/core/store/index.dart',
  'src/core/supervisor/zfa_supervisor.dart',
  'src/core/supervisor/zfa_wal_journal.dart',
  'src/core/usecase/watch_usecase.dart',
  'src/core/usecase/watch_usecase_intent.dart',
  'src/core/usecase/zuraffa_usecase.dart',
};

/// Extracts the quoted URI from each `export '<uri>';` directive.
List<String> _exportedUris(String barrel) {
  final re = RegExp(r"""export\s+['"]([^'"]+)['"]""");
  return re.allMatches(barrel).map((m) => m.group(1)!).toList(growable: false);
}

void main() {
  group('kernel export allowlist', () {
    late String barrel;

    setUpAll(() {
      barrel = File('lib/zuraffa_core.dart').readAsStringSync();
    });

    test('barrel exports exactly the allowlisted libraries', () {
      final actual = _exportedUris(barrel).toSet();
      expect(
        actual,
        equals(allowedExports),
        reason: 'public export set drifted from the reviewed allowlist',
      );
    });

    test('every allowlisted library file exists', () {
      for (final uri in allowedExports) {
        final file = File('lib/$uri');
        expect(
          file.existsSync(),
          isTrue,
          reason: 'allowlisted export lib/$uri is missing',
        );
      }
    });
  });
}

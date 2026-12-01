// v7 representative corpus — hook registration (issue #2168).
//
// v7 UseCaseHook / EngagementHook registration becomes v8 typed onion
// middleware. The codemod flags this for manual migration to ZfaMiddleware /
// MiddlewarePipeline, preserving retry/cancellation semantics.
import 'package:zuraffa/zuraffa.dart';

class AuditHook extends UseCaseHook {
  @override
  void onExecute(HookContext context) {
    // v7 pre-execution hook; v8 has no blocking/veto pre phase.
    _audit.record(context.usecaseName);
  }
}

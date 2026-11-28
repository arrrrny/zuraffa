/// Zuraffa v8 cross-process link layer (ZFA-009).
///
/// Transports that synchronize [ZfaDocument] snapshots and [ZorphyPatch]
/// streams between two [ZfaStore]s across a process boundary:
/// - [ZfaLink] / [ZfaLinkEnvelope] / [ZfaLinkBinding] - the transport contract,
///   the wire-or-typed envelope, and the typed store binding with revision
///   gap detection
/// - [IsolateZfaLink] - the zero-serialization `SendPort`/`ReceivePort` fast path
/// - [VmServiceZfaLink] - the VM-service `toWire()`/`fromWire` codec bridge
/// - [VmServiceRpcZfaLink] - the JSON-RPC adapter that frames envelopes as
///   VM-service requests and unwraps `streamNotify` events
/// - [SocketZfaLink] - the NDJSON-framed socket transport
/// - [ZfaRevisionTracker] - per-id revision gap detection
library;

export 'isolate_zfa_link.dart';
export 'socket_zfa_link.dart';
export 'vm_service_zfa_link.dart';
export 'zfa_link.dart';

# X-Ray E2E Testing (v8)

Drive a Zuraffa app from a test through the `ext.zuraffa.*` probe surface:
fast in-process checks inside `flutter test`, and live runs against an iOS
Simulator, Android Emulator or macOS app over the VM Service.

This guide replaces the retired v7 `api_plugin` workflow. See
[api-plugin-testing.md](api-plugin-testing.md) for the deprecation pointer.

> **Status (2026-12-23).** The v8 X-Ray stack is landing in stages. Everything
> marked **pending** below is tracked upstream and is not runnable yet.
>
> | Surface | State |
> | --- | --- |
> | Probe seam `ZfaXraySeam` / `ZfaXrayProbe`, tree + diff capture (`zuraffa_ui`) | shipped |
> | Matchers `expectXrayCoherent`, `matchesXrayUiTree` (`package:zuraffa/zuraffa_testing.dart`) | shipped |
> | `ext.zuraffa.ui.*` action probes, `ext.zuraffa.store.seed`, `ext.zuraffa.task.waitIdle` | **pending** `arrrrny/zuraffa_flutter#110`, `arrrrny/zuraffa_codegen#1361` |
> | Unified `ZfaE2eDriver` at `package:zuraffa_flutter/zuraffa_flutter_testing.dart` | **pending** `arrrrny/zuraffa_flutter#111`, emitted by `arrrrny/zuraffa_codegen#1431` |

## The v8 model

In v7, `zfa api <Entity>` generated a bridge backed by `GetIt` and `Hive`, and a
test drove it through a Python `call_api.sh` script that opened a WebSocket and
slept between calls.

In v8 the app exposes one small probe surface, named `ext.zuraffa.<suffix>` and
registered only in debug builds (the generated registration is assert-gated).
A test talks to that surface over one of two interchangeable transports:

- **in-process** (headless, inside `flutter test`) — read the probe seam
  directly; no VM Service is involved.
- **live** (iOS Simulator, Android Emulator, macOS) — JSON-RPC over the VM
  Service WebSocket.

The extension names and answer shapes are the contract; the transport is a
detail that the unified driver will hide.

| v7 | v8 |
| --- | --- |
| `zfa api <Entity>` + `<entity>_api_bridge.dart` | `ext.zuraffa.*` probes fed by the X-Ray seam |
| `ZuraffaApiBridge` + `GetIt` lookups | probe registry `ZfaXraySeam` |
| `Hive` setup in the test | `ext.zuraffa.store.seed` (**pending**) |
| Python `call_api.sh` + `websockets` | `package:vm_service` (or any JSON-RPC client) |
| `Future.delayed` between calls | deterministic waits `ui.waitIdle`, `task.waitIdle` (**pending**) |

## The probe contract

### Naming

Every probe is a VM Service extension whose name starts with
`ext.zuraffa.`. The helpers in `xray_matchers.dart` are the single source of
truth for that convention:

```dart
import 'package:zuraffa/zuraffa_testing.dart';

isXrayExtension('ext.zuraffa.tree');            // true
xrayExtensions(registeredNames);                // sorted, deduplicated
xrayExtensionOf('tree', probeToExtension);      // 'ext.zuraffa.<suffix>'
```

### Release safety

`ZfaXrayProbe` is debug/profile-only: `ZfaXraySeam.install` refuses it in a
release build, so a release build folds the capture surface away. The VM
Service extensions are narrower still: the generated `zfa_xray.dart`
registers every `ext.zuraffa.*` handler inside an `assert`, and asserts are
enabled only in debug builds, so the probes answer on the VM Service in debug
builds only today.

### Answers

| Probe | Answer |
| --- | --- |
| `ext.zuraffa.describe` | `route`, `path`, `storeTypes`, `intents`, `streams`, `ui` (bool), `lastDispatchFailure` |
| `ext.zuraffa.tree` | `{tree: <snapshot JSON>}`, or `{failure: {...}}`; the snapshot is `{enabled, root}`; only answered when `ui` is true |
| `ext.zuraffa.query` / `dispatch` / `navigate` / `stream.*` | probe-specific JSON |
| `ext.zuraffa.diff` | `{diff: <diff JSON>}`; the diff carries `enabled`, `added`, `removed`, `changed`, `moved`, `before`, `after` |
| `ext.zuraffa.ui.act` / `ui.query` / `store.seed` / `task.waitIdle` | **pending** (`zuraffa_flutter#110`, `zuraffa_codegen#1361`) |

### Matchers

`package:zuraffa/zuraffa_testing.dart` ships the assertions every E2E test
relies on:

```dart
import 'dart:convert';

import 'package:zuraffa/zuraffa_testing.dart';

// `describe` is the decoded ext.zuraffa.describe answer and `tree` the
// decoded ext.zuraffa.tree answer: {tree: <snapshot JSON>} or {failure: …}.
final snapshot =
    jsonDecode(tree['tree'] as String) as Map<String, Object?>;
expectXrayCoherent(describe, tree: {'tree': snapshot});

// Match the snapshot's root node: every expected key must exist at the
// same level, and a node's type is `name`, not `type`.
expect(
  matchesXrayUiTree(snapshot, {
    'root': {'name': 'CheckoutScreen'}, // your root node's node type
  }),
  isTrue,
);
```

`expectXrayCoherent` checks that `route` and `path` are absolute, that
`storeTypes` / `intents` / `streams` are lists of unique non-empty names, that
`ui` is a bool, and that a tree is answered only when a UI hook is attached. An
incoherent answer fails with the typed `AppFailure` code
`xray.describe.incoherent`, never a raw exception.

## Headless: in-process `flutter test`

A mounted surface installs a `ZfaXrayProbe` into the process-wide
`ZfaXraySeam`. The app's generated `zfa_xray.dart` registers a
`ZfaXrayUiHook` through `zfaXrayRegisterUiHook`; `zuraffa_ui` supplies the
implementation that forwards the winning probe's providers to
`ext.zuraffa.tree` / `ext.zuraffa.diff`. A widget test can read the same seam
without any VM Service:

```dart
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zuraffa/zuraffa_testing.dart';
import 'package:zuraffa_ui/dynamic_ui.dart';

// The app's generated bridge (path is app-specific).
import 'package:my_app/zfa_xray.dart';

void main() {
  testWidgets('the mounted screen answers a coherent X-Ray tree',
      (tester) async {
    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();

    // The screen mounted its own probe while building; read the winner.
    final probe = ZfaXraySeam.activeProbe;
    expect(probe, isNotNull);

    // probe.treeJson() is the snapshot itself: {enabled, root}.
    final snapshot =
        jsonDecode(probe!.treeJson()!) as Map<String, Object?>;
    expect(snapshot['enabled'], isTrue);
    expect(snapshot['root'], isA<Map>());

    // The app's generated describe answer (zfa_xray.dart).
    final describe =
        jsonDecode(zfaXrayDescribeJson()) as Map<String, Object?>;

    // expectXrayCoherent reads the extension answer shape, which wraps
    // the snapshot under `tree`.
    expectXrayCoherent(describe, tree: {'tree': snapshot});
  });
}
```

`ZfaXraySeam.reset()` in a `tearDown` clears probes between tests.

## Live device: VM Service over WebSocket

Start the app in debug mode, keep the VM Service URI it prints, and call the
probes as JSON-RPC service extensions. `isSystemIsolate` only marks isolates
that are *likely* system code and the isolate list order is unspecified, so
select the isolate that actually answers `ext.zuraffa.describe` rather than the
first non-system one.

```bash
flutter run -d macos
# A Dart VM Service on macOS is available at:
#   http://127.0.0.1:57363/nK4du51zEKA=/
```

A complete Dart client (`package:vm_service`, a dev dependency of the test
package, not of this runtime facade):

```dart
import 'dart:convert';

import 'package:vm_service/vm_service.dart';
import 'package:vm_service/vm_service_io.dart';

Future<void> main(List<String> args) async {
  final http = Uri.parse(args.single);           // http://host:port/token=/
  final ws = http.replace(
    scheme: 'ws',
    path: '${http.path.endsWith('/') ? http.path : '${http.path}/'}ws',
  );

  final service = await vmServiceConnectUri(ws.toString());
  try {
    final vm = await service.getVM();
    // The probes live on the Flutter main isolate, but isSystemIsolate is
    // only a hint and the list order is unspecified: keep the first
    // non-system isolate that answers ext.zuraffa.describe.
    String? isolateId;
    for (final isolate in vm.isolates!) {
      if (isolate.isSystemIsolate == true) continue;
      try {
        await service.callServiceExtension(
          'ext.zuraffa.describe',
          isolateId: isolate.id,
        );
        isolateId = isolate.id;
        break;
      } on RPCError {
        continue;
      }
    }
    if (isolateId == null) {
      throw StateError('No isolate answers ext.zuraffa.describe');
    }

    for (final probe in ['describe', 'tree', 'diff']) {
      final answer = await service.callServiceExtension(
        'ext.zuraffa.$probe',
        isolateId: isolateId,
      );
      // ignore: avoid_print
      print(jsonEncode(answer.json));
    }
  } finally {
    await service.dispose();
  }
}
```

Run it while the app is up:

```bash
dart run tool/xray_probe.dart 'http://127.0.0.1:57363/nK4du51zEKA=/'
```

The same call from Python, if you prefer the v7 habit:

```python
import asyncio, json, websockets

async def main():
    uri = 'ws://127.0.0.1:57363/nK4du51zEKA=/ws'
    iso = 'isolates/7671355826297799'  # the isolate answering ext.zuraffa.describe
    async with websockets.connect(uri) as ws:
        await ws.send(json.dumps({
            'jsonrpc': '2.0',
            'method': 'ext.zuraffa.tree',
            'params': {'isolateId': iso},
            'id': '1',
        }))
        print(json.loads(await ws.recv()))

asyncio.run(main())
```

## The unified `ZfaE2eDriver` (pending)

`arrrrny/zuraffa_flutter#111` replaces the two transports above with one test
API, emitted by `arrrrny/zuraffa_codegen#1431` into
`package:zuraffa_flutter/zuraffa_flutter_testing.dart`. The design contract:

```dart
// The same test body runs against both backends.
Future<void> checkoutE2e(ZfaE2eDriver driver) async {
  await driver.seedStore(TodoDescriptor, [todo]);
  await driver.navigate('/todos');
  await driver.ui.waitFor('todo-list');
  await driver.ui.tap('todo-add');
  await driver.ui.enterText('todo-title', 'Buy milk');
  await driver.waitForTaskIdle(taskName: 'saveTodo');
  await driver.ui.waitIdle();
}
```

- `ZfaWidgetE2eDriver(WidgetTester tester, ...)` — in-process, for the PR gate.
- `ZfaVmServiceE2eDriver.connect(Uri vmServiceUri)` — live, auto-discovering the
  main Flutter isolate from either an `http://.../` or a `ws://.../ws` URI.
- `ZfaVmServiceE2eDriver.launch(...)` parses the VM Service URI out of
  `flutter run -d <device>` for a zero-setup local run.
- State/domain plane: `describe()`, `seedStore<T>(descriptor, entities)`,
  `queryStore<T>(...)`, `dispatch(intent)`, `navigate(route)`,
  `waitForTaskIdle({taskName, timeout})`.
- UI plane: `ui.tree()`, `ui.diff()`, `ui.waitFor(contractId)`,
  `ui.readText(contractId)`, `ui.tap(contractId)`, `ui.enterText(contractId,
  text)`, `ui.toggle(contractId)`, `ui.select(contractId, option)`,
  `ui.scrollTo(contractId)`, `ui.waitIdle()`.

Until that lands, use the two transports above and expect structured
diagnostics from the probe answers, not from an opaque `TimeoutException`.

## Troubleshooting

### `Method not found` even though the extension is registered

The VM Service needs `isolateId` in every custom-extension call, and it must be
the isolate that answers `ext.zuraffa.describe` (never a system isolate; see
the live recipe for how to find it). HTTP GET does not work for custom
extensions; use the WebSocket JSON-RPC transport.

### The tree probe answers `null`

No surface has installed a probe, or the app is in release mode. Check
`ZfaXraySeam.isAttached` and `ZfaXraySeam.probes`; `ZfaXraySeam.install`
returns `false` (instead of retaining the probe) in a release build.

### `GetIt` / `Hive` errors

Those are v7 symptoms. The v8 surface has no `GetIt` or `Hive` dependency; if
you are still seeing them, the app is running the retired `api_plugin` bridge.
Remove it and install the v8 seam with `zfaXrayInstall` instead.

---

## Appendix — decision record: facade base-only narrowing (#2580)

Recorded 2026-12-24 as the follow-up to PR #2578 (which carries the recipe
rewrite and the status-table correction; in flight). This section records the
acceptance narrowing itself; the two are complementary and this section is
additive.

- **`xray_matchers.dart` is base-only by design.** The facade matcher file is
  generated (`zuraffa_codegen` emits only `xrayExtensionPrefix`,
  `isXrayExtension`, `xrayExtensionOf`, `xrayExtensions`, `expectXrayCoherent`
  and `matchesXrayUiTree`, plus a private helper) and is never hand-edited.
  Acceptance item 1 of #2575 is accepted as **base-only matchers in the
  facade**: the facade validates the base `ext.zuraffa.describe` /
  `ext.zuraffa.tree` / `ext.zuraffa.ui-tree` contract, not the full extended
  surface.
- **The extended contract is tracked in `zuraffa_flutter`.** The extended
  `ext.zuraffa.ui.*` action probes, `ext.zuraffa.store.seed` and
  `ext.zuraffa.task.waitIdle` are Flutter-only and are shipped and validated
  by `ZfaE2eDriver` (`arrrrny/zuraffa_flutter#110` and `#111`, both shipped).
- **Facade-level extended matchers need the codegen emitter first.** If the
  facade is ever to carry extended matchers, the `zuraffa_codegen` emitter must
  support `ext.zuraffa.ui.*` / `store.seed` / `task.waitIdle`
  (`arrrrny/zuraffa_codegen#1361`) before `xray_matchers.dart` is regenerated.
- Item 2 of #2575 (docs recipes) is covered by PR #2578.

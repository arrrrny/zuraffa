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
> | `ZuraffaAppRunner.xrayRegistrar` debug/profile attach point (`zuraffa_flutter`) | shipped |
> | `ext.zuraffa.ui.*` action probes, `ext.zuraffa.store.seed`, `ext.zuraffa.task.waitIdle` | **pending** `arrrrny/zuraffa_flutter#110`, `arrrrny/zuraffa_codegen#1361` |
> | Unified `ZfaE2eDriver` at `package:zuraffa_flutter/zuraffa_flutter_testing.dart` | **pending** `arrrrny/zuraffa_flutter#111`, emitted by `arrrrny/zuraffa_codegen#1431` |

## The v8 model

In v7, `zfa api <Entity>` generated a bridge backed by `GetIt` and `Hive`, and a
test drove it through a Python `call_api.sh` script that opened a WebSocket and
slept between calls.

In v8 the app exposes one small probe surface, named `ext.zuraffa.<suffix>` and
registered only in debug/profile builds. A test talks to that surface over one
of two interchangeable transports:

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

Probes exist only in debug and profile builds. `ZfaXrayProbe` is refused by
`ZfaXraySeam.install` in a release build, and `ZuraffaAppRunner` calls the
registrar's `attach` / `detach` inside `!kReleaseMode`, so a release build
folds the whole surface away.

### Answers

| Probe | Answer |
| --- | --- |
| `ext.zuraffa.describe` | `route`, `path`, `storeTypes`, `intents`, `streams`, `ui` (bool) |
| `ext.zuraffa.tree` | `{tree: {...}}`, or `{failure: {...}}`; only answered when `ui` is true |
| `ext.zuraffa.query` / `dispatch` / `navigate` / `stream.*` | probe-specific JSON |
| `ext.zuraffa.diff` | `{enabled, added, removed, changed, moved}` |
| `ext.zuraffa.ui.act` / `ui.query` / `store.seed` / `task.waitIdle` | **pending** (`zuraffa_flutter#110`, `zuraffa_codegen#1361`) |

### Matchers

`package:zuraffa/zuraffa_testing.dart` ships the assertions every E2E test
relies on:

```dart
import 'package:zuraffa/zuraffa_testing.dart';

expectXrayCoherent(describe, tree: tree);

expect(
  matchesXrayUiTree(tree['tree'], {'type': 'ZfaApp'}),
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
`ZfaXraySeam`; the app's generated `zfa_xray.dart` hook implements
`ZfaXrayHook` and forwards the winning probe's providers to
`ext.zuraffa.tree` / `ext.zuraffa.diff`. A widget test can read the same seam
without any VM Service:

```dart
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zuraffa/zuraffa_testing.dart';
import 'package:zuraffa_ui/dynamic_ui.dart';

void main() {
  testWidgets('the mounted screen answers a coherent X-Ray tree',
      (tester) async {
    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();

    // The screen mounted its own probe while building; read the winner.
    final probe = ZfaXraySeam.activeProbe;
    expect(probe, isNotNull);

    final tree = jsonDecode(probe!.treeJson()!) as Map<String, Object?>;
    expect(tree['tree'], isA<Map>());

    // The app's generated describe answer, e.g. from its zfa_xray.dart hook.
    final describe = <String, Object?>{
      'route': '/',
      'path': '/',
      'storeTypes': <String>[],
      'intents': <String>[],
      'streams': <String>[],
      'ui': true,
    };
    expectXrayCoherent(describe, tree: tree);
  });
}
```

`ZfaXraySeam.reset()` in a `tearDown` clears probes between tests.

## Live device: VM Service over WebSocket

Start the app in debug or profile mode, keep the VM Service URI it prints, and
call the probes as JSON-RPC service extensions. The main Flutter isolate is the
one with `isSystemIsolate == false`.

```bash
flutter run -d macos
# A Dart VM Service on macOS is available at:
#   http://127.0.0.1:57363/nK4du51zEKA=/
```

A complete Dart client (`package:vm_service`, a dev dependency of the test
package, not of this runtime facade):

```dart
import 'dart:convert';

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
    final isolate = vm.isolates!.firstWhere(
      (isolate) => isolate.isSystemIsolate != true,
    );

    for (final probe in ['describe', 'tree', 'diff']) {
      final answer = await service.callServiceExtension(
        'ext.zuraffa.$probe',
        isolateId: isolate.id,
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
    iso = 'isolates/7671355826297799'  # from getVM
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
the main isolate (not a system isolate). HTTP GET does not work for custom
extensions; use the WebSocket JSON-RPC transport.

### The tree probe answers `null`

No surface has installed a probe, or the app is in release mode. Check
`ZfaXraySeam.isAttached` and `ZfaXraySeam.probes`; `ZfaXraySeam.install`
returns `false` (instead of retaining the probe) in a release build.

### `GetIt` / `Hive` errors

Those are v7 symptoms. The v8 surface has no `GetIt` or `Hive` dependency; if
you are still seeing them, the app is running the retired `api_plugin` bridge.
Remove it and attach the X-Ray registrar instead.

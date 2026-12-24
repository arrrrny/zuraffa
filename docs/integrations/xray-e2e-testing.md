# X-Ray E2E Testing (v8)

Drive a Zuraffa app from a test through the `ext.zuraffa.*` probe surface:
fast in-process checks inside `flutter test`, and live runs against an iOS
Simulator, Android Emulator or macOS app over the VM Service.

This guide replaces the retired v7 `api_plugin` workflow. See
[api-plugin-testing.md](api-plugin-testing.md) for the deprecation pointer.

> **Status (2026-12-24).** The v8 X-Ray stack is complete for E2E:
> the unified `ZfaE2eDriver` is shipped in `package:zuraffa_flutter`
> (`zuraffa_flutter_testing.dart`, emitted by `zuraffa_codegen#1431` with the
> `ui.*` / `store.seed` / `task.waitIdle` probes from
> `zuraffa_flutter#110` + `zuraffa_codegen#1361`). The facade
> `package:zuraffa/zuraffa_testing.dart` keeps the base matchers
> (`expectXrayCoherent`, `matchesXrayUiTree`); the extended `ext.zuraffa.*`
> contract is validated by the `ZfaE2eDriver`, which is the supported way to
> drive a real app. The low-level raw transports below are still available for
> tools that want the JSON-RPC surface directly.
>
> | Surface | State |
> | --- | --- |
> | Probe seam `ZfaXraySeam` / `ZfaXrayProbe`, tree + diff capture (`zuraffa_ui`) | shipped |
> | Base matchers `expectXrayCoherent`, `matchesXrayUiTree` (`package:zuraffa/zuraffa_testing.dart`) | shipped |
> | `ext.zuraffa.ui.*` action probes, `ext.zuraffa.store.seed`, `ext.zuraffa.task.waitIdle` | shipped — driven by `ZfaE2eDriver` (`zuraffa_flutter#110`, `zuraffa_codegen#1361`) |
> | Unified `ZfaE2eDriver` at `package:zuraffa_flutter/zuraffa_flutter_testing.dart` | shipped — emitted by `zuraffa_codegen#1431` (`zuraffa_flutter#111`) |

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
detail that the unified driver hides.

| v7 | v8 |
| --- | --- |
| `zfa api <Entity>` + `<entity>_api_bridge.dart` | `ext.zuraffa.*` probes fed by the X-Ray seam |
| `ZuraffaApiBridge` + `GetIt` lookups | probe registry `ZfaXraySeam` |
| `Hive` setup in the test | `ext.zuraffa.store.seed` via `ZfaE2eDriver.seedStore` |
| Python `call_api.sh` + `websockets` | `ZfaE2eDriver` (or `package:vm_service` directly) |
| `Future.delayed` between calls | deterministic waits `ui.waitIdle` / `waitForTaskIdle` via `ZfaE2eDriver` |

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
builds only.

### Answers

| Probe | Answer |
| --- | --- |
| `ext.zuraffa.describe` | `route`, `path`, `storeTypes`, `intents`, `streams`, `ui` (bool), `lastDispatchFailure` |
| `ext.zuraffa.tree` | `{tree: <snapshot JSON>}`, or `{failure: {...}}`; the snapshot is `{enabled, root}`; only answered when `ui` is true |
| `ext.zuraffa.query` / `dispatch` / `navigate` / `stream.*` | probe-specific JSON |
| `ext.zuraffa.diff` | `{diff: <diff JSON>}`; the diff carries `enabled`, `added`, `removed`, `changed`, `moved`, `before`, `after` |
| `ext.zuraffa.ui.act` / `ui.query` / `store.seed` / `task.waitIdle` | driven by `ZfaE2eDriver.ui` / `ZfaE2eDriver.seedStore` / `waitForTaskIdle` (shipped) |

### Matchers

`package:zuraffa/zuraffa_testing.dart` ships the base assertions the E2E tests
rely on. They validate the facade-level `describe` / `tree` contract:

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

The **extended** contract — the `ui.*` action probes, `store.seed` and
`task.waitIdle` — is not in the facade matchers (they are Flutter-only and
live in the driver, below). Use `ZfaE2eDriver` for those; use the base matchers
when you already hold raw `describe` / `tree` answers.

## Headless: in-process `flutter test` (the PR gate)

The unified driver runs the same test body against an in-process backend.
`ZfaWidgetE2eDriver` drives a mounted widget test through the app's in-process
X-Ray seam (`probes`), so no VM Service is involved and the test runs fast in
`flutter test`:

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:zuraffa_flutter/zuraffa_flutter_testing.dart';

void main() {
  testWidgets('the checkout screen drives end to end in-process',
      (tester) async {
    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();

    // `app` is the application under test; `app.call` is its in-process
    // X-Ray probe seam callback — the seam the app exposes (the
    // `ZfaXraySeam`/`ZfaXrayProbe` it installs, answering `ext.zuraffa.*`
    // probes) — with signature
    // (String extension, [Map request]) => Future<Map<String, Object?>>.
    // Supply your app's probe seam as `probes`; the driver throws
    // `ZfaE2eUnavailable` when it is absent.
    final driver = ZfaWidgetE2eDriver(tester, probes: app.call);

    // State/domain plane.
    final described = await driver.describe();
    expect(described['route'], '/checkout');
    await driver.seedStore(products, const [aProduct, bProduct]);
    final found = await driver.queryStore(products);
    expect(found, hasLength(2));
    await driver.dispatch('RefreshCheckout');
    await driver.navigate('/confirm');
    // /confirm keeps the checkout controls (checkout.submit) in the example app;
    // if a route replaces them, target a control that still exists or navigate
    // after the checkout interactions.
    await driver.waitForTaskIdle(taskName: 'saveOrder');

    // UI plane — the extended ext.zuraffa.ui.* / store.seed / task.waitIdle
    // contract, one call per action.
    await driver.ui.waitFor('checkout.submit');
    expect(await driver.ui.readText('checkout.total'), isNotEmpty);
    await driver.ui.tap('checkout.submit');
    await driver.ui.enterText('checkout.email', 'a@b.c');
    await driver.ui.toggle('checkout.gift');
    await driver.ui.select('checkout.currency', 'USD');
    await driver.ui.scrollTo('checkout.submit');

    final before = await driver.ui.tree();
    await driver.ui.tap('checkout.submit');
    final diff = await driver.ui.diff(before: before);
    expect(diff.added, isNotEmpty); // diff carries added/removed/changed/moved
    await driver.ui.waitIdle();

    await driver.close();
  });
}
```

`ZfaWidgetE2eDriver(tester, {probes, timeout})` — `probes` is the app's
in-process seam and is required (the driver throws `ZfaE2eUnavailable` when it
is absent). The default UI wait budget is 10s; pass `timeout:` to raise it.
`ZfaXraySeam.reset()` in a `tearDown` clears probes between tests when you drive
the seam directly.

## Live device: VM Service (iOS / Android / macOS)

The same driver speaks the live protocol over the VM Service WebSocket.
`ZfaVmServiceE2eDriver.connect` attaches to a running debug app; `launch` starts
`flutter run`, parses the VM Service URI and attaches for a zero-setup local
run. The driver owns the process for `launch` — `close()` kills it.

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:zuraffa_flutter/zuraffa_flutter_testing.dart';

Future<void> main() async {
  // Zero-setup: starts the app and attaches.
  final driver = await ZfaVmServiceE2eDriver.launch(
    device: 'macos', // or 'simulator' / 'emulator'
    onOutput: print,
  );
  try {
    expect((await driver.describe())['route'], '/');
    await driver.ui.tap('home.tap-me');
    await driver.ui.waitIdle();
    await driver.waitForTaskIdle();
  } finally {
    await driver.close(); // kills the `flutter run` it started
  }
}
```

To attach to an already-running debug app instead, pass the VM Service URI (the
`http://…/token=/` printed by `flutter run`); the driver normalizes it to the
`ws://…/ws` endpoint and auto-discovers the main Flutter isolate:

```dart
final driver = await ZfaVmServiceE2eDriver.connect(
  Uri.parse('http://127.0.0.1:57363/nK4du51zEKA=/'),
);
```

`connect(timeout:)` (default 30s) bounds only the connection to the VM
Service, not the waits that follow. `ui.waitFor` / `ui.waitIdle` and
`waitForTaskIdle` carry their own per-call `timeout` (or the driver default),
and `launch` defaults to two minutes rather than 30 seconds — configure the
budget for the operation you intend to change.

## The unified `ZfaE2eDriver` API

`package:zuraffa_flutter/zuraffa_flutter_testing.dart` re-exports the driver
and its transports. One test body runs against both backends; only the driver
construction differs:

- `ZfaWidgetE2eDriver(tester, {probes, timeout})` — in-process, for `flutter
  test` / the PR gate.
- `ZfaVmServiceE2eDriver.connect(uri, {timeout})` — live, to a running app.
- `ZfaVmServiceE2eDriver.launch(...)` — live, zero-setup `flutter run`.

State/domain plane (`ZfaE2eDriver`):

- `describe()` — the current `ext.zuraffa.describe` answer.
- `seedStore<T>(ZfaE2eStore<T> descriptor, Iterable<T> entities)` —
  `ext.zuraffa.store.seed`; upserts and answers the record count.
- `queryStore<T>(descriptor, {where, orderBy, limit, offset})` —
  `ext.zuraffa.query` over the store.
- `dispatch(intent, {arguments})` / `navigate(route, {pathParameters,
  queryParameters})` — the `dispatch` / `navigate` probes.
- `waitForTaskIdle({taskName, timeout})` — `ext.zuraffa.task.waitIdle`;
  awaits durable quiescence instead of `Future.delayed`.
- `close()` — releases the backend.

UI plane (`ZfaE2eUi`, the `ext.zuraffa.ui.*` probes):

- `tree()`, `diff({before})`, `waitFor(contractId)`, `readText(contractId)`.
- `tap(contractId)`, `enterText(contractId, text)`, `toggle(contractId)`,
  `select(contractId, option)`, `scrollTo(contractId)`, `waitIdle()`.

A store descriptor encodes/decodes one entity type:

```dart
final ZfaE2eStore<Product> products = ZfaE2eStore<Product>(
  name: 'Product',
  encode: (product) => product.toWire(),
  decode: Product.fromWire,
);
```

## Low-level transports (JSON-RPC directly)

When a tool wants the raw surface rather than the driver, call the probes as
JSON-RPC service extensions. `isSystemIsolate` only marks isolates that are
*likely* system code and the isolate list order is unspecified, so select the
isolate that actually answers `ext.zuraffa.describe` rather than the first
non-system one.

Start the app in debug mode and keep the VM Service URI it prints:

```bash
flutter run -d macos
# A Dart VM Service on macOS is available at:
#   http://127.0.0.1:57363/nK4du51zEKA=/
```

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

Expect structured diagnostics from the probe answers (typed
`ZfaE2eUnavailable` / `ZfaE2eProtocolError` / `ZfaE2eFailure`), not from an
opaque `TimeoutException`.

## Troubleshooting

### `Method not found` even though the extension is registered

The VM Service needs `isolateId` in every custom-extension call, and it must be
the isolate that answers `ext.zuraffa.describe` (never a system isolate; see
the live recipe for how to find it). HTTP GET does not work for custom
extensions; use the WebSocket JSON-RPC transport. With the driver, a
`ZfaE2eUnavailable` means the app did not answer the extension — check the probe
is registered and the app is a debug build.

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

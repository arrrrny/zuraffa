# VM Service API Plugin (retired)

> **Deprecated in v8.** The `zfa api` plugin, the `ZuraffaApiBridge` backed by
> `GetIt` and `Hive`, and the Python `call_api.sh` workflow documented here
> belong to v7. They are no longer the supported way to drive a running
> Zuraffa app from a test.
>
> Use [X-Ray E2E Testing](xray-e2e-testing.md) instead: the `ext.zuraffa.*`
> probe surface, the in-process `flutter test` transport, the live VM Service
> transport, and the matchers in
> `package:zuraffa/zuraffa_testing.dart`.
>
> The retired v7 guide is preserved in git history (last updated 2026-07-09).

## Where the v7 pieces went

| v7 | v8 replacement |
| --- | --- |
| `zfa api <Entity>` + generated `<entity>_api_bridge.dart` | `ext.zuraffa.*` probes fed by the X-Ray seam |
| `ZuraffaApiBridge` + `GetIt` lookups | probe registry `ZfaXraySeam` |
| `Hive` setup in tests | `ext.zuraffa.store.seed` (**shipped**, driven by `ZfaE2eDriver.seedStore` — `arrrrny/zuraffa_flutter#110`) |
| Python `call_api.sh` + `websockets` | `package:vm_service` over the VM Service WebSocket |
| `Future.delayed` between calls | deterministic waits `ui.waitIdle`, `task.waitIdle` (**shipped**, via `ZfaE2eDriver.waitForTaskIdle` — `arrrrny/zuraffa_flutter#110`) |
| ad-hoc `isolateId` discovery | `ZfaVmServiceE2eDriver.connect` (**shipped** — `arrrrny/zuraffa_flutter#111`) |

The UseCase RPC bridge in [vm-service-api-bridge.md](vm-service-api-bridge.md)
belongs to the same retired v7 surface and is preserved for reference; the
supported v8 workflow is the X-Ray guide above.

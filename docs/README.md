# Zuraffa Documentation

## Guides

- [CLI Guide](CLI_GUIDE.md) - Every `zfa` command, flag, and workflow
- [Local CI with zuraffa_ci](local-ci-guide.md) - Replay an app's GitHub CI on your machine: `zci init`, the adapter, exit codes, mutation and hooks
- [Caching](CACHING.md) - Cache tiers, invalidation, and offline behavior
- [Tunnel](tunnel.md) - `zfa tunnel`: wrap a local app port with a Cloudflare tunnel (quick/named/token modes, Access recipe, kill/restart semantics)
- [Skill](SKILL.md) - Agent-facing skill definition for driving `zfa`
- [Vision](VISION.md) - Project pillars and roadmap principles
- [v8 Migration Guide](migration-v8.md) - Historical v7 → v8 reference: what v8 removed. The automated codemod is not yet shipped (open #2168); the authoritative migration inventory is in [AGENTS.md](../AGENTS.md) and [CHANGELOG.md](../CHANGELOG.md)
- [Release Train](release-train.md) - The framework release train: stop order, lockstep parity, and the live gate

## TDD Workflow

- [ZFA TDD Cycle — External Agent Guideline](zfa-tdd-guide.md) - From zero to a completed engine+skin TDD cycle: setup, spec authoring, plan, run, verify, misfire protocol

## Architecture

- [Writing Zuraffa Packages](writing_zuraffa_packages.md) - Greenfield guide: create, generate, consume, and publish zuraffa-native packages and federated plugins
- [Package Migration Guide](package_migration_guide.md) - Brownfield playbook: convert an existing Dart/Flutter package into a zuraffa package or federated plugin, rebuilt test-first (automated by the `zuraffa-migrate` speckit extension)
- [Offline-First Sync Plugin (retired v7)](architecture/offline-first-sync.md) - Local-first persistence with background synchronization

## Integrations

- [VM Service API Bridge (retired)](integrations/vm-service-api-bridge.md) - Retired v7 debug RPC bridge for UseCases via `dart:developer.registerExtension`
- [X-Ray E2E Testing](integrations/xray-e2e-testing.md) - v8 probe surface, in-process `flutter test` and live VM Service transports, and the X-Ray matchers
- [API Plugin Development & Testing (retired)](integrations/api-plugin-testing.md) - Deprecated v7 guide; points at the v8 X-Ray E2E testing guide

---

_Documentation auto-generated and maintained by the `/docs` skill_
_Last updated: 2026-12-17_

// Issue #2303 — the zuraffa_testing harness.
//
// This suite pins the four harness pieces the issue asks for:
//
//   1. ZfaProofHarness — an isolated ZfaStore + ZfaReactionBus +
//      VirtualClockProvider + deterministic ZfaContext, with ZfaCostLedger
//      assertions (test/testing/proof_harness_test.dart, spec 2303).
//   2. WorldDifferentialGate<T> — the same command stream executed against a
//      reference in-memory world and a target driver world, asserting
//      identical Result<T, AppFailure> outcomes (differential mismatch
//      detection).
//   3. FaultInjectingDataSource<T> / FaultInjectingService<S> — deterministic
//      call-count, predicate and deadline fault injection (no `Impl` suffix).
library;

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa/src/testing/fault_injecting_adapter.dart';
import 'package:zuraffa/src/testing/world_differential_gate.dart';
import 'package:zuraffa/src/testing/zfa_proof_harness.dart';

/// A minimal hand-written `@ZorphyEntity`-shaped fixture (the same pattern the
/// store's own tests use) so the proof harness can exercise a real ZfaStore
/// without a code-generation round-trip.
class _Widget implements ZorphyEntityBase<String> {
  const _Widget({required this.id, required this.label});

  final String id;
  final String label;

  _Widget copyWith({String? id, String? label}) =>
      _Widget(id: id ?? this.id, label: label ?? this.label);

  Map<String, Object?> toWire() => {'id': id, 'label': label};

  static ZorphyBoundaryResult<_Widget> fromWire(Map<String, Object?> raw) {
    final id = raw['id'];
    final label = raw['label'];
    if (id is! String || label is! String) {
      return const BoundaryErr<_Widget>(
        targetType: '_Widget',
        violations: <FieldViolation>[],
      );
    }
    return BoundaryOk<_Widget>(_Widget(id: id, label: label));
  }

  static const ZorphyEntityDescriptor<_Widget> descriptor = _WidgetDescriptor();

  static const Field<_Widget, Object?> idField = Field('id', _getId, _setId);
  static const Field<_Widget, Object?> labelField = Field(
    'label',
    _getLabel,
    _setLabel,
  );

  static Object? _getId(_Widget w) => w.id;
  static Object? _getLabel(_Widget w) => w.label;
  static _Widget _setId(_Widget w, Object? v) => w.copyWith(id: v as String);
  static _Widget _setLabel(_Widget w, Object? v) =>
      w.copyWith(label: v as String);
}

class _WidgetDescriptor implements ZorphyEntityDescriptor<_Widget> {
  const _WidgetDescriptor();

  @override
  String get typeName => '_Widget';

  @override
  Field<_Widget, Object?> get principalKeyField => _Widget.idField;

  @override
  List<Field<_Widget, Object?>> get fields => const <Field<_Widget, Object?>>[
    _Widget.idField,
    _Widget.labelField,
  ];

  @override
  ZorphyPatch<_Widget> diff(_Widget previous, _Widget next) =>
      throw UnimplementedError('the proof harness tests never diff');

  @override
  _Widget applyPatch(_Widget entity, ZorphyPatch<_Widget> patch) =>
      patch.apply(entity);

  @override
  Map<String, Object?> toWire(_Widget entity) => entity.toWire();

  @override
  ZorphyBoundaryResult<_Widget> fromWire(Map<String, Object?> raw) =>
      _Widget.fromWire(raw);

  @override
  Object principalKeyOf(_Widget entity) => entity.id;

  @override
  Field<_Widget, Object?>? fieldByPath(String jsonPointer) =>
      jsonPointer.replaceFirst('/', '') == 'id'
      ? _Widget.idField
      : _Widget.labelField;

  @override
  Set<String> conflictingPaths(
    ZorphyPatch<_Widget> a,
    ZorphyPatch<_Widget> b,
  ) => a.changedPaths.intersection(b.changedPaths);

  @override
  ZorphyPatch<_Widget> composePatches(
    ZorphyPatch<_Widget> base,
    ZorphyPatch<_Widget> next,
  ) => base.compose(next);
}

void main() {
  group('ZfaProofHarness — isolated store, clock, context, cost (2303)', () {
    test('store is isolated per harness and resolves a registered entity', () {
      final harness = ZfaProofHarness(seed: 7)
        ..registry.register<_Widget>(_Widget.descriptor);
      final other = ZfaProofHarness(seed: 7)
        ..registry.register<_Widget>(_Widget.descriptor);

      harness.store.upsert(const _Widget(id: 'w1', label: 'one'));
      expect(harness.store.get<_Widget>('w1')?.value.label, 'one');
      expect(
        other.store.get<_Widget>('w1'),
        isNull,
        reason: 'two harnesses must not share store state',
      );
    });

    test('VirtualClockProvider is seed-deterministic and never wall-clock', () {
      final a = ZfaProofHarness(seed: 42);
      final b = ZfaProofHarness(seed: 42);
      expect(a.clock.now, b.clock.now);
      a.clock.advance(const Duration(seconds: 5));
      expect(a.clock.now.difference(b.clock.now), const Duration(seconds: 5));
      expect(b.clock.now, isNot(a.clock.now));
    });

    test('context is deterministic for a fixed seed and baggage', () {
      final a = ZfaProofHarness(seed: 1, baggage: const {'run': 'x'});
      final b = ZfaProofHarness(seed: 1, baggage: const {'run': 'x'});
      expect(a.context.baggage, b.context.baggage);
      expect(a.context.baggage['run'], 'x');
    });

    test('cost ledger assertions pass on match and fail on mismatch', () {
      final harness = ZfaProofHarness();
      harness.recordCost(inputTokens: 10, outputTokens: 5, cost: 0.25);
      expect(harness.costSnapshot.totalTokens, 15);
      expect(
        () => harness.expectCost(inputTokens: 10, outputTokens: 5, cost: 0.25),
        returnsNormally,
      );
      expect(
        () => harness.expectCost(inputTokens: 11),
        throwsA(isA<StateError>()),
      );
      expect(
        () => harness.expectCost(outputTokens: 6),
        throwsA(isA<StateError>()),
      );
      expect(() => harness.expectCost(cost: 0.5), throwsA(isA<StateError>()));
    });
  });

  group(
    'WorldDifferentialGate<T> — differential mismatch detection (2303)',
    () {
      test('identical worlds produce a matched report', () async {
        final gate = const WorldDifferentialGate<int>();
        final reference = InMemoryZfaWorld<int>();
        final target = InMemoryZfaWorld<int>();
        final commands = <WorldCommand<int>>[
          () async => const Result<int, AppFailure>.success(1),
          () async => const Result<int, AppFailure>.success(2),
        ];

        final report = await gate.compare(
          reference: reference,
          target: target,
          commands: commands,
        );

        expect(report.matched, isTrue);
        expect(report.rows, hasLength(2));
        expect(report.rows.every((r) => r.matched), isTrue);
      });

      test('a drifting target is detected as a mismatch', () async {
        final gate = const WorldDifferentialGate<int>();
        final reference = InMemoryZfaWorld<int>();
        // The target world returns a different success payload on the 2nd call.
        final target = InMemoryZfaWorld<int>(
          transform: (index, result) =>
              index == 1 ? const Result<int, AppFailure>.success(99) : result,
        );
        final commands = <WorldCommand<int>>[
          () async => const Result<int, AppFailure>.success(1),
          () async => const Result<int, AppFailure>.success(2),
        ];

        final report = await gate.compare(
          reference: reference,
          target: target,
          commands: commands,
        );

        expect(report.matched, isFalse);
        expect(report.rows.first.matched, isTrue);
        expect(report.rows.last.matched, isFalse);
      });

      test('success vs failure across worlds is a mismatch', () async {
        final gate = const WorldDifferentialGate<int>();
        final reference = InMemoryZfaWorld<int>();
        final target = InMemoryZfaWorld<int>(
          transform: (index, result) => Result<int, AppFailure>.failure(
            AppFailure.timeout(message: 'boom', isRetryable: true),
          ),
        );

        final report = await gate.compare(
          reference: reference,
          target: target,
          commands: <WorldCommand<int>>[
            () async => const Result<int, AppFailure>.success(1),
          ],
        );

        expect(report.matched, isFalse);
      });

      test('identical failures across worlds match', () async {
        final gate = const WorldDifferentialGate<int>();
        final failure = AppFailure.timeout(
          message: 'down',
          isRetryable: true,
          code: 'E_DOWN',
        );
        final reference = InMemoryZfaWorld<int>();
        final target = InMemoryZfaWorld<int>();

        final report = await gate.compare(
          reference: reference,
          target: target,
          commands: <WorldCommand<int>>[
            () async => Result<int, AppFailure>.failure(failure),
          ],
        );

        expect(report.matched, isTrue);
      });

      test(
        'structurally different failures across worlds are a mismatch',
        () async {
          final gate = const WorldDifferentialGate<int>();
          final reference = InMemoryZfaWorld<int>(
            transform: (index, result) => Result<int, AppFailure>.failure(
              AppFailure.timeout(message: 'a', isRetryable: true, code: 'E_A'),
            ),
          );
          final target = InMemoryZfaWorld<int>(
            transform: (index, result) => Result<int, AppFailure>.failure(
              AppFailure.network(message: 'b', isRetryable: true, code: 'E_B'),
            ),
          );

          final report = await gate.compare(
            reference: reference,
            target: target,
            commands: <WorldCommand<int>>[
              () async => const Result<int, AppFailure>.success(1),
            ],
          );

          expect(report.matched, isFalse);
          expect(report.rows.single.matched, isFalse);
        },
      );

      test('an empty command stream is vacuously matched', () async {
        final gate = const WorldDifferentialGate<int>();
        final report = await gate.compare(
          reference: InMemoryZfaWorld<int>(),
          target: InMemoryZfaWorld<int>(),
          commands: const <WorldCommand<int>>[],
        );
        expect(report.matched, isTrue);
        expect(report.rows, isEmpty);
      });
    },
  );

  group('FaultInjecting adapters — deterministic injection (2303)', () {
    test('call-count fault fires on the Nth call and counts calls', () async {
      final injector = FaultInjector(failOnCall: 2);
      final source = FaultInjectingDataSource<int>(
        read: () async => 7,
        injector: injector,
      );

      expect(await source.next(), 7);
      expect(source.callCount, 1);
      expect(
        () => source.next(),
        throwsA(
          isA<AppFailure>().having((f) => f.isRetryable, 'isRetryable', isTrue),
        ),
      );
      expect(source.callCount, 2);
    });

    test('predicate fault fires only when the predicate matches', () async {
      final injector = FaultInjector(predicate: (arg) => arg is int && arg < 0);
      final service = FaultInjectingService<int>(
        call: (request) async => request as int,
        injector: injector,
      );

      final ok = await service.callWithFault(5);
      expect(ok.isSuccess, isTrue);
      final bad = await service.callWithFault(-1);
      expect(bad.isFailure, isTrue);
      expect(service.callCount, 2);
    });

    test('deadline fault fires once the virtual clock passes it', () async {
      final clock = VirtualClockProvider(0);
      final injector = FaultInjector(
        deadline: clock.now.add(const Duration(seconds: 1)),
        clock: clock.call,
      );
      final service = FaultInjectingService<int>(
        call: (request) async => request as int,
        injector: injector,
      );

      expect((await service.callWithFault(1)).isSuccess, isTrue);
      clock.advance(const Duration(seconds: 2));
      expect((await service.callWithFault(1)).isFailure, isTrue);
    });

    test('no fault configured delegates every call', () async {
      final source = FaultInjectingDataSource<int>(read: () async => 3);
      expect(await source.next(), 3);
      expect(await source.next(), 3);
      expect(source.callCount, 2);

      final service = FaultInjectingService<int>(call: (r) async => r as int);
      expect((await service.callWithFault(4)).getOrNull(), 4);
      expect(service.callCount, 1);
    });
  });
}

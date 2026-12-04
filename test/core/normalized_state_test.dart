import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

void main() {
  group('AsyncSlice<T>', () {
    test('idle() builds an AsyncSliceIdle with no data', () {
      final slice = AsyncSlice<int>.idle();
      expect(slice, isA<AsyncSliceIdle<int>>());
    });

    test('loading() builds an AsyncSliceLoading', () {
      final slice = AsyncSlice<String>.loading();
      expect(slice, isA<AsyncSliceLoading<String>>());
    });

    test('ready(data) carries data and defaults isRefreshing to false', () {
      final slice = AsyncSlice<int>.ready(42);
      expect(slice, isA<AsyncSliceReady<int>>());
      final ready = slice as AsyncSliceReady<int>;
      expect(ready.data, 42);
      expect(ready.isRefreshing, isFalse);
    });

    test('ready(data, isRefreshing: true) marks a background refresh', () {
      final slice = AsyncSlice<int>.ready(7, isRefreshing: true);
      final ready = slice as AsyncSliceReady<int>;
      expect(ready.data, 7);
      expect(ready.isRefreshing, isTrue);
    });

    test('failed(failure) carries the failure with no stale data', () {
      final slice = AsyncSlice<int>.failed(AppFailure.network(message: 'boom'));
      expect(slice, isA<AsyncSliceFailed<int>>());
      final failed = slice as AsyncSliceFailed<int>;
      expect(failed.failure, isA<NetworkFailure>());
      expect(failed.failure.message, 'boom');
      expect(failed.staleData, isNull);
    });

    test('failed(failure, staleData: x) keeps the last known value', () {
      final slice = AsyncSlice<int>.failed(
        AppFailure.timeout(message: 'slow'),
        staleData: 99,
      );
      final failed = slice as AsyncSliceFailed<int>;
      expect(failed.failure, isA<TimeoutFailure>());
      expect(failed.staleData, 99);
    });

    // #2222: the failed variant exposes STATICALLY typed fields — the field
    // types below are the compile-time proof (`AppFailure` / `T?`). The old
    // `Object?` workaround accepted invalid values like
    // `AsyncSlice<int>.failed('wrong', staleData: 'also wrong')`; those calls
    // are now compile-time type errors at the call site.
    test('failed variant fields are statically typed', () {
      final AsyncSlice<int> slice = AsyncSlice<int>.failed(
        AppFailure.network(message: 'boom'),
        staleData: 99,
      );
      final AsyncSliceFailed<int> failed = slice as AsyncSliceFailed<int>;
      final AppFailure failure = failed.failure;
      final int? stale = failed.staleData;
      expect(failure, isA<NetworkFailure>());
      expect(stale, 99);
    });

    test('failed accepts every AppFailure union variant the codebase uses', () {
      final failures = <AppFailure>[
        AppFailure.network(message: 'net'),
        AppFailure.timeout(message: 'timeout'),
        AppFailure.boundaryViolation(message: 'boundary'),
        AppFailure.policyDenied(message: 'policy'),
        AppFailure.notFound(message: 'not-found'),
        AppFailure.conflict(message: 'conflict'),
        AppFailure.cancelled(message: 'cancelled'),
        AppFailure.interrupted(message: 'interrupted'),
        AppFailure.storage(message: 'storage'),
        AppFailure.unexpected(message: 'unexpected'),
      ];
      for (final failure in failures) {
        final failed = AsyncSlice<int>.failed(failure) as AsyncSliceFailed<int>;
        expect(failed.failure, same(failure));
        expect(failed.staleData, isNull);
      }
    });

    group('equality and copyWith', () {
      test('failed slices with equal fields are equal', () {
        final a = AsyncSlice<int>.failed(
          AppFailure.network(message: 'boom'),
          staleData: 1,
        );
        final b = AsyncSlice<int>.failed(
          AppFailure.network(message: 'boom'),
          staleData: 1,
        );
        expect(a, equals(b));
        expect(a.hashCode, equals(b.hashCode));
      });

      test('failed slices differing in stale data are not equal', () {
        final a = AsyncSlice<int>.failed(AppFailure.network(message: 'boom'));
        final b = AsyncSlice<int>.failed(
          AppFailure.network(message: 'boom'),
          staleData: 2,
        );
        expect(a, isNot(equals(b)));
      });

      test('copyWith replaces stale data and keeps the failure', () {
        final original =
            AsyncSlice<int>.failed(
                  AppFailure.network(message: 'boom'),
                  staleData: 1,
                )
                as AsyncSliceFailed<int>;
        final updated = original.copyWith(staleData: 2);
        expect(updated.failure, same(original.failure));
        expect(updated.staleData, 2);
      });

      test('copyWith keeps stale data when the sentinel is passed', () {
        final original =
            AsyncSlice<int>.failed(
                  AppFailure.network(message: 'boom'),
                  staleData: 1,
                )
                as AsyncSliceFailed<int>;
        final updated = original.copyWith();
        expect(updated.staleData, 1);
      });
    });

    group('when matcher', () {
      test('dispatches every variant to its callback', () {
        String label(AsyncSlice<int> slice) => slice.when<String>(
          asyncSliceIdle: (_) => 'idle',
          asyncSliceLoading: (_) => 'loading',
          asyncSliceReady: (s) => 'ready:${s.data}',
          asyncSliceFailed: (s) => 'failed:${s.failure.message}',
        );

        expect(label(AsyncSlice<int>.idle()), 'idle');
        expect(label(AsyncSlice<int>.loading()), 'loading');
        expect(label(AsyncSlice<int>.ready(5)), 'ready:5');
        expect(
          label(AsyncSlice<int>.failed(AppFailure.network(message: 'x'))),
          'failed:x',
        );
      });

      test('maybeWhen falls back to orElse for an unmatched variant', () {
        final slice = AsyncSlice<int>.ready(1);
        final value = slice.maybeWhen<String>(
          asyncSliceReady: (s) => 'ready:${s.data}',
          orElse: () => 'other',
        );
        expect(value, 'ready:1');
      });
    });

    // #2222 requirement 6 (wire round trips for failed slices) is NARROWED
    // here as a PROPOSAL pending the #2222 owner's approval — issue #2222
    // accepts a narrowing only with that approval, and none is recorded yet,
    // so this is proposed, not satisfied or approved. The reason: `AsyncSlice<T>`
    // is declared with `@ZorphyUnion` / `@ZorphyValue`, NOT `@ZorphyEntity`,
    // so `zfa build` emits no `toWire`/`fromWire`/`ZorphyBoundaryResult`
    // surface for it — there is no slice wire codec to round-trip. The proposed
    // boundary for the failed variant is the `AppFailure` codec it carries: a
    // corrupt `failure` payload (bad `message` type, unknown discriminator)
    // decodes to a structured `BoundaryErr` of `FieldViolation`s, never a raw
    // `TypeError`/`CastError` escaping (test/core/failure_test.dart 'wire
    // round-trip'). The full wire round trips #2222 requires stay tracked in
    // follow-up issue #2343; a future `@ZorphyEntity`-backed slice wire surface
    // would re-open requirement 6 with the full round-trip + corrupt-payload
    // matrix.
    group('boundary', () {
      test('corrupt AppFailure payload yields structured violations', () {
        final result = AppFailure.fromWire(<String, Object?>{
          'kind': 'network',
          'message': 42,
        });
        expect(result, isA<BoundaryErr<AppFailure>>());
        final err = result as BoundaryErr<AppFailure>;
        expect(err.violations, isNotEmpty);
        expect(err.violations.every((v) => v.path.isNotEmpty), isTrue);
      });

      test('unknown discriminator yields a structured violation', () {
        final result = AppFailure.fromWire(<String, Object?>{'kind': 'nope'});
        expect(result, isA<BoundaryErr<AppFailure>>());
      });
    });
  });

  group('ZfaFeatureState', () {
    late _TestFeatureState state;

    setUp(() => state = _TestFeatureState());

    test('bind + slice round-trips a typed AsyncSlice by id', () {
      state.bind('sku-1', AsyncSlice<int>.ready(10));
      final slice = state.slice<int>('sku-1');
      expect(slice, isNotNull);
      expect((slice! as AsyncSliceReady<int>).data, 10);
    });

    test('ids lists every bound principal key', () {
      state.bind('a', AsyncSlice<int>.idle());
      state.bind('b', AsyncSlice<int>.loading());
      expect(state.ids, {'a', 'b'});
    });

    test('contains reports presence and unbind removes', () {
      state.bind('x', AsyncSlice<int>.idle());
      expect(state.contains('x'), isTrue);
      final removed = state.unbind('x');
      expect(removed, isA<AsyncSliceIdle<int>>());
      expect(state.contains('x'), isFalse);
      expect(state.slice<int>('x'), isNull);
    });

    test('slice<T> throws when the bound slice has the wrong type', () {
      state.bind('n', AsyncSlice<int>.ready(1));
      expect(() => state.slice<String>('n'), throwsStateError);
    });

    test('dispose drops every slice', () {
      state.bind('a', AsyncSlice<int>.idle());
      state.bind('b', AsyncSlice<int>.idle());
      state.dispose();
      expect(state.ids, isEmpty);
    });
  });
}

class _TestFeatureState extends ZfaFeatureState {
  _TestFeatureState();
}

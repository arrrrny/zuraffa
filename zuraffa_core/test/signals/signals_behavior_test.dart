// Behavior test for the kernel's reactive primitive (Layer 1, issue #2259).
//
// Exercises the public `ZfaSignal` / `ZfaComputed` / `ZfaStateSignal` surface
// through the package barrel, proving the extracted kernel slice is wired and
// behaves: read, write, subscribe, computed derivation, and disposal.

import 'package:test/test.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

void main() {
  group('ZfaSignal', () {
    test('holds an initial value and updates', () {
      final signal = ZfaSignal<int>(1);
      expect(signal.value, 1);
      signal.value = 2;
      expect(signal.value, 2);
      signal.dispose();
    });

    test('notifies subscribers on change', () {
      final signal = ZfaSignal<int>(0);
      final seen = <int>[];
      final sub = signal.listen(seen.add);
      // listen emits the current value immediately, then on each change.
      signal.value = 10;
      signal.value = 20;
      expect(seen, [0, 10, 20]);
      sub.cancel();
      signal.dispose();
    });

    test('a cancelled subscription stops notifications', () {
      final signal = ZfaSignal<int>(0);
      final seen = <int>[];
      final sub = signal.listen(seen.add);
      sub.cancel();
      signal.value = 5;
      expect(seen, [0]); // only the immediate emission, no change after cancel
      signal.dispose();
    });

    test('writing after dispose throws and isDisposed is true', () {
      final signal = ZfaSignal<int>(0);
      signal.dispose();
      expect(signal.isDisposed, isTrue);
      expect(() => signal.value = 5, throwsStateError);
    });
  });

  group('ZfaStateSignal', () {
    test('updates state through the inherited signal surface', () {
      final state = ZfaStateSignal<String>('idle');
      expect(state.value, 'idle');
      state.value = 'ready';
      expect(state.value, 'ready');
      state.dispose();
    });
  });

  group('ZfaComputed', () {
    test('derives from its source signal and recomputes on change', () {
      final source = ZfaSignal<int>(2);
      final doubled = ZfaComputed<int>([source], () => source.value * 2);
      expect(doubled.value, 4);
      source.value = 5;
      expect(doubled.value, 10);
      doubled.dispose();
      source.dispose();
    });
  });

  group('Result / AppFailure kernel types', () {
    test('Result.success and Result.failure round-trip', () {
      const ok = Success<int, AppFailure>(7);
      expect(ok.isSuccess, isTrue);
      expect(ok.fold((v) => v, (_) => -1), 7);

      final err = Failure<int, AppFailure>(AppFailure.from(Exception('boom')));
      expect(err.isFailure, isTrue);
      expect(err.fold((v) => v, (_) => -1), -1);
    });
  });
}

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa/src/domain/entities/feature_contract/feature_contract.dart';

/// The committed value carried by a ready [AsyncSlice].
T readyData<T>(AsyncSlice<T> slice) => (slice as AsyncSliceReady<T>).data;

void main() {
  group('ZfaUiState<T>', () {
    late ZfaTypeRegistry registry;
    late ZfaStore store;
    late FeatureContract initialEntity;

    setUp(() {
      registry = ZfaTypeRegistry()
        ..register<FeatureContract>(FeatureContract.descriptor);
      store = ZfaStore(registry: registry);
      initialEntity = FeatureContract.fromTrusted(
        id: 'feat-1',
        displayName: 'Alpha',
      );
      store.upsert(initialEntity);
    });

    test('preview is non-committing and fans out draft value', () {
      final uiState = ZfaUiState<FeatureContract>(
        store: store,
        activeQuery: ZfaQuery<FeatureContract>(),
        activeKey: 'feat-1',
      );

      expect(uiState.previewValue.displayName, 'Alpha');
      expect(uiState.editDraft, isNull);

      final patch = FeatureContract.descriptor.diff(
        initialEntity,
        initialEntity.copyWith(displayName: 'Beta'),
      );

      uiState.preview(patch);

      expect(uiState.editDraft, isNotNull);
      expect(uiState.previewValue.displayName, 'Beta');
      // Store remains unchanged
      expect(store.get<FeatureContract>('feat-1')?.value.displayName, 'Alpha');

      uiState.dispose();
    });

    test('commit applies patch to store and updates views', () {
      final uiState = ZfaUiState<FeatureContract>(
        store: store,
        activeQuery: ZfaQuery<FeatureContract>(),
        activeKey: 'feat-1',
      );

      final patch = FeatureContract.descriptor.diff(
        initialEntity,
        initialEntity.copyWith(displayName: 'Gamma'),
      );

      uiState.preview(patch);
      expect(uiState.previewValue.displayName, 'Gamma');

      uiState.commit();

      expect(uiState.editDraft, isNull);
      expect(store.get<FeatureContract>('feat-1')?.value.displayName, 'Gamma');
      expect(uiState.previewValue.displayName, 'Gamma');

      uiState.dispose();
    });

    test('undo uses patch.invert(before) to restore exact previous value', () {
      final uiState = ZfaUiState<FeatureContract>(
        store: store,
        activeQuery: ZfaQuery<FeatureContract>(),
        activeKey: 'feat-1',
      );

      final patch = FeatureContract.descriptor.diff(
        initialEntity,
        initialEntity.copyWith(displayName: 'Delta'),
      );

      uiState.preview(patch);
      uiState.commit();
      expect(store.get<FeatureContract>('feat-1')?.value.displayName, 'Delta');

      uiState.undo();
      expect(store.get<FeatureContract>('feat-1')?.value.displayName, 'Alpha');

      uiState.dispose();
    });

    test('disposal releases resources and prevents post-dispose changes', () {
      final uiState = ZfaUiState<FeatureContract>(
        store: store,
        activeQuery: ZfaQuery<FeatureContract>(),
        activeKey: 'feat-1',
      );

      uiState.dispose();
      expect(uiState.isDisposed, isTrue);
      expect(() => uiState.preview(FeatureContractPatch()), throwsStateError);
    });

    test('commit fans out to other ZfaUiState instances on the same key', () {
      final writer = ZfaUiState<FeatureContract>(
        store: store,
        activeQuery: ZfaQuery<FeatureContract>(),
        activeKey: 'feat-1',
      );
      final observer = ZfaUiState<FeatureContract>(
        store: store,
        activeQuery: ZfaQuery<FeatureContract>(),
        activeKey: 'feat-1',
      );

      final patch = FeatureContract.descriptor.diff(
        initialEntity,
        initialEntity.copyWith(displayName: 'Beta'),
      );
      writer.preview(patch);
      writer.commit();
      // The observer refreshed without acting on its own.
      expect(readyData(observer.slice).displayName, 'Beta');

      writer.undo();
      expect(readyData(observer.slice).displayName, 'Alpha');

      writer.dispose();
      observer.dispose();
    });

    test('activeKey change clears the draft and the undo history', () {
      store.upsert(
        FeatureContract.fromTrusted(id: 'feat-2', displayName: 'Bravo'),
      );
      final uiState = ZfaUiState<FeatureContract>(
        store: store,
        activeQuery: ZfaQuery<FeatureContract>(),
        activeKey: 'feat-1',
      );

      final commitPatch = FeatureContract.descriptor.diff(
        initialEntity,
        initialEntity.copyWith(displayName: 'Beta'),
      );
      uiState.preview(commitPatch);
      uiState.commit(); // undo entry recorded against 'feat-1'
      uiState.preview(commitPatch); // a draft is active when the key changes
      expect(uiState.editDraft, isNotNull);

      uiState.activeKey = 'feat-2';

      expect(uiState.activeKey, 'feat-2');
      // The draft did not travel to the new key, so previewValue and the
      // slice show B's committed value, never A's draft overlaid on B.
      expect(uiState.editDraft, isNull);
      expect(uiState.previewValue.displayName, 'Bravo');
      expect(readyData(uiState.slice).displayName, 'Bravo');
      // The undo history was inverted against 'feat-1' and did not survive
      // the switch: undo on the fresh stack trips the debug assert (asserts
      // are enabled under dart test).
      expect(() => uiState.undo(), throwsA(isA<AssertionError>()));

      uiState.dispose();
    });

    test(
      'slice publishes the draft-overlaid value while a draft is active',
      () {
        final uiState = ZfaUiState<FeatureContract>(
          store: store,
          activeQuery: ZfaQuery<FeatureContract>(),
          activeKey: 'feat-1',
        );

        expect(readyData(uiState.slice).displayName, 'Alpha');

        final patch = FeatureContract.descriptor.diff(
          initialEntity,
          initialEntity.copyWith(displayName: 'Beta'),
        );
        uiState.preview(patch);

        // sliceSignal observes the preview without the store changing.
        expect(readyData(uiState.slice).displayName, 'Beta');
        expect(uiState.previewValue.displayName, 'Beta');
        expect(
          store.get<FeatureContract>('feat-1')?.value.displayName,
          'Alpha',
        );

        uiState.commit();
        expect(readyData(uiState.slice).displayName, 'Beta');
        expect(store.get<FeatureContract>('feat-1')?.value.displayName, 'Beta');

        uiState.dispose();
      },
    );

    test('failed commit leaves no undo entry behind', () {
      final uiState = ZfaUiState<FeatureContract>(
        store: store,
        activeQuery: ZfaQuery<FeatureContract>(),
        activeKey: 'feat-1',
      );

      final patch = FeatureContract.descriptor.diff(
        initialEntity,
        initialEntity.copyWith(displayName: 'Gamma'),
      );
      uiState.preview(patch);
      store.remove<FeatureContract>('feat-1'); // doc disappears before commit

      expect(uiState.commit, throwsA(isA<AppFailure>()));
      expect(uiState.slice, isA<AsyncSliceFailed<FeatureContract>>());
      // No inverse was recorded, so the stack is empty: undo trips the
      // debug assert rather than applying a stale inverse.
      expect(() => uiState.undo(), throwsA(isA<AssertionError>()));

      uiState.dispose();
    });

    test('failed undo keeps the inverse and retries after restore', () {
      final uiState = ZfaUiState<FeatureContract>(
        store: store,
        activeQuery: ZfaQuery<FeatureContract>(),
        activeKey: 'feat-1',
      );

      final patch = FeatureContract.descriptor.diff(
        initialEntity,
        initialEntity.copyWith(displayName: 'Delta'),
      );
      uiState.preview(patch);
      uiState.commit(); // 'feat-1' is Delta; the inverse is recorded

      store.remove<FeatureContract>('feat-1');
      expect(uiState.undo, throwsA(isA<AppFailure>())); // entry stays

      store.upsert(initialEntity); // restore the committed entity
      uiState.undo(); // the retry now succeeds
      expect(store.get<FeatureContract>('feat-1')?.value.displayName, 'Alpha');
      // The successful undo consumed the entry.
      expect(() => uiState.undo(), throwsA(isA<AssertionError>()));

      uiState.dispose();
    });

    test('undo restores explicit null and leaves unchanged fields intact', () {
      // 'entities' starts null; the commit sets it to a list while leaving
      // every other field unchanged. Undo must restore the explicit null
      // (not the empty-list default) and keep displayName at its committed
      // value — the unchanged field the patch never touched.
      expect(initialEntity.entities, isNull);

      final uiState = ZfaUiState<FeatureContract>(
        store: store,
        activeQuery: ZfaQuery<FeatureContract>(),
        activeKey: 'feat-1',
      );

      final next = initialEntity.copyWith(entities: <String>['alpha']);
      uiState.preview(FeatureContract.descriptor.diff(initialEntity, next));
      uiState.commit();

      final committed = store.get<FeatureContract>('feat-1')!.value;
      expect(committed.entities, <String>['alpha']);
      expect(committed.displayName, 'Alpha'); // unchanged field preserved

      uiState.undo();

      final restored = store.get<FeatureContract>('feat-1')!.value;
      expect(restored.entities, isNull); // explicit null restored, not []
      expect(restored.displayName, 'Alpha'); // unchanged field still intact

      uiState.dispose();
    });

    test('maxUndoDepth caps the undo history, dropping the oldest entries', () {
      final uiState = ZfaUiState<FeatureContract>(
        store: store,
        activeQuery: ZfaQuery<FeatureContract>(),
        activeKey: 'feat-1',
        maxUndoDepth: 2,
      );

      var current = initialEntity;
      for (final name in ['Beta', 'Gamma', 'Delta']) {
        final next = current.copyWith(displayName: name);
        uiState.preview(FeatureContract.descriptor.diff(current, next));
        uiState.commit();
        current = next;
      }

      // Only the two newest inverses survive; the Alpha entry was dropped.
      uiState.undo();
      expect(store.get<FeatureContract>('feat-1')?.value.displayName, 'Gamma');
      uiState.undo();
      expect(store.get<FeatureContract>('feat-1')?.value.displayName, 'Beta');
      expect(() => uiState.undo(), throwsA(isA<AssertionError>()));

      uiState.dispose();
    });

    test(
      'disposal during commit does not report the applied write as failure',
      () {
        // A key watcher disposes the state while applyPatch runs. The write
        // still lands, and commit() must not throw a StateError from the
        // disposed post-write signals (issue #2242 review).
        final uiState = ZfaUiState<FeatureContract>(
          store: store,
          activeQuery: ZfaQuery<FeatureContract>(),
          activeKey: 'feat-1',
        );

        final patch = FeatureContract.descriptor.diff(
          initialEntity,
          initialEntity.copyWith(displayName: 'Beta'),
        );
        uiState.preview(patch);

        late ZfaStoreSubscription sub;
        sub = store.watch<FeatureContract>('feat-1', () {
          sub.cancel();
          uiState.dispose();
        });

        // Must not throw even though dispose() ran mid-write.
        uiState.commit();
        expect(uiState.isDisposed, isTrue);
        expect(store.get<FeatureContract>('feat-1')?.value.displayName, 'Beta');
      },
    );

    test('re-entrant commit during a store notification is rejected', () {
      // A watcher re-enters commit() while the outer commit's applyPatch is
      // still in flight. The inner call is rejected with a StateError and
      // records no history, so the outer commit leaves exactly one inverse
      // and undo restores the pre-commit value (issue #2242 review).
      final uiState = ZfaUiState<FeatureContract>(
        store: store,
        activeQuery: ZfaQuery<FeatureContract>(),
        activeKey: 'feat-1',
      );

      final patch = FeatureContract.descriptor.diff(
        initialEntity,
        initialEntity.copyWith(displayName: 'Beta'),
      );
      uiState.preview(patch);

      var innerRejected = false;
      late ZfaStoreSubscription sub;
      sub = store.watch<FeatureContract>('feat-1', () {
        sub.cancel();
        try {
          uiState.commit();
        } on StateError {
          innerRejected = true;
        }
      });

      uiState.commit();
      expect(innerRejected, isTrue);
      expect(store.get<FeatureContract>('feat-1')?.value.displayName, 'Beta');

      // Exactly one inverse was recorded: undo restores Alpha, then the
      // stack is empty.
      uiState.undo();
      expect(store.get<FeatureContract>('feat-1')?.value.displayName, 'Alpha');
      expect(() => uiState.undo(), throwsA(isA<AssertionError>()));

      uiState.dispose();
    });

    test(
      'a draft installed during a commit notification survives the commit',
      () {
        // During A's commit notification a watcher selects B and previews a
        // draft for B. The outer commit must not clear B's newer draft
        // (issue #2242 review).
        store.upsert(
          FeatureContract.fromTrusted(id: 'feat-2', displayName: 'Bravo'),
        );
        final uiState = ZfaUiState<FeatureContract>(
          store: store,
          activeQuery: ZfaQuery<FeatureContract>(),
          activeKey: 'feat-1',
        );

        final aPatch = FeatureContract.descriptor.diff(
          initialEntity,
          initialEntity.copyWith(displayName: 'Beta'),
        );
        uiState.preview(aPatch);

        final feat2 = store.get<FeatureContract>('feat-2')!.value;
        final bPatch = FeatureContract.descriptor.diff(
          feat2,
          feat2.copyWith(displayName: 'Charlie'),
        );

        late ZfaStoreSubscription sub;
        sub = store.watch<FeatureContract>('feat-1', () {
          sub.cancel();
          uiState.activeKey = 'feat-2';
          uiState.preview(bPatch);
        });

        uiState.commit();

        // B is active and its draft survived the outer commit's cleanup.
        expect(uiState.activeKey, 'feat-2');
        expect(uiState.editDraft, isNotNull);
        expect(uiState.previewValue.displayName, 'Charlie');
        // A's committed value still landed.
        expect(store.get<FeatureContract>('feat-1')?.value.displayName, 'Beta');

        uiState.dispose();
      },
    );

    test('undo survives a key change during its store notification', () {
      // A watcher changes activeKey while undo's applyPatch runs, clearing
      // the undo stack. undo() must not throw removing an entry that is
      // already gone, and the inverse must still apply (issue #2242 review).
      store.upsert(
        FeatureContract.fromTrusted(id: 'feat-2', displayName: 'Bravo'),
      );
      final uiState = ZfaUiState<FeatureContract>(
        store: store,
        activeQuery: ZfaQuery<FeatureContract>(),
        activeKey: 'feat-1',
      );

      final patch = FeatureContract.descriptor.diff(
        initialEntity,
        initialEntity.copyWith(displayName: 'Beta'),
      );
      uiState.preview(patch);
      uiState.commit(); // 'feat-1' is Beta; the inverse is recorded

      late ZfaStoreSubscription sub;
      sub = store.watch<FeatureContract>('feat-1', () {
        sub.cancel();
        uiState.activeKey = 'feat-2';
      });

      // Must not throw even though the stack was cleared mid-undo.
      uiState.undo();
      expect(store.get<FeatureContract>('feat-1')?.value.displayName, 'Alpha');
      expect(uiState.activeKey, 'feat-2');

      uiState.dispose();
    });
  });
}

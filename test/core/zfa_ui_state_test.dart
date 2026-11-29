import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa/src/domain/entities/feature_contract/feature_contract.dart';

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
  });
}

import 'package:zorphy_annotation/zorphy_annotation.dart';

import '../failure.dart';
import '../signals/zfa_signal.dart';
import '../store/zfa_query.dart';
import '../store/zfa_store.dart';
import 'async_slice.dart';

/// Typed active query, principal key identity, edit draft, preview/undo lifecycle
/// over a [ZfaStore] (v8, ZFA-012).
///
/// [ZfaUiState] manages optimistic editing and draft previews for a single entity
/// instance identified by [activeKey] of type [T]. It provides non-committing
/// [preview] overlays, atomic [commit] writes through the store, patch-algebra-based
/// [undo] using [ZorphyPatch.invert], and reactive signal fan-out.
class ZfaUiState<T extends ZorphyEntityBase<Object?>> {
  ZfaUiState({
    required ZfaStore store,
    required ZfaQuery<T> activeQuery,
    required Object activeKey,
  }) : _store = store,
       _activeQuerySignal = ZfaSignal<ZfaQuery<T>>(activeQuery),
       _activeKeySignal = ZfaSignal<Object>(activeKey),
       _editDraftSignal = ZfaSignal<ZorphyPatch<T>?>(null),
       _sliceSignal = ZfaSignal<AsyncSlice<T>>(AsyncSlice<T>.idle()) {
    _syncSlice();
  }

  final ZfaStore _store;
  final ZfaSignal<ZfaQuery<T>> _activeQuerySignal;
  final ZfaSignal<Object> _activeKeySignal;
  final ZfaSignal<ZorphyPatch<T>?> _editDraftSignal;
  final ZfaSignal<AsyncSlice<T>> _sliceSignal;

  final List<ZorphyPatch<T>> _undoStack = <ZorphyPatch<T>>[];
  bool _disposed = false;

  ZfaQuery<T> get activeQuery => _activeQuerySignal.value;
  set activeQuery(ZfaQuery<T> query) {
    _assertNotDisposed();
    _activeQuerySignal.value = query;
  }

  Object get activeKey => _activeKeySignal.value;
  set activeKey(Object key) {
    _assertNotDisposed();
    _activeKeySignal.value = key;
    _syncSlice();
  }

  ZorphyPatch<T>? get editDraft => _editDraftSignal.value;

  ZfaReadonlySignal<AsyncSlice<T>> get sliceSignal => _sliceSignal;

  AsyncSlice<T> get slice => _sliceSignal.value;

  /// The current entity view: preview draft applied over committed store value,
  /// or pure store value when no draft is active. Throws when no entity is stored.
  T get previewValue {
    _assertNotDisposed();
    final doc = _store.get<T>(activeKey);
    if (doc == null) {
      throw AppFailure.notFound(
        message: 'No entity stored for key "$activeKey".',
        resourceId: '$activeKey',
      );
    }
    final draft = _editDraftSignal.value;
    if (draft == null || draft.isEmpty) {
      return doc.value;
    }
    return _store.preview<T>(activeKey, draft).value;
  }

  bool get isDisposed => _disposed;

  void _syncSlice() {
    if (_disposed) return;
    try {
      final doc = _store.get<T>(activeKey);
      if (doc != null) {
        _sliceSignal.value = AsyncSlice<T>.ready(doc.value);
      } else {
        _sliceSignal.value = AsyncSlice<T>.idle();
      }
    } catch (e) {
      _sliceSignal.value = AsyncSlice<T>.failed(AppFailure.from(e));
    }
  }

  /// Overlay [draftPatch] non-committingly without modifying the store.
  void preview(ZorphyPatch<T> draftPatch) {
    _assertNotDisposed();
    // Validate preview against store doc existence and key stability via store.preview
    try {
      _store.preview<T>(activeKey, draftPatch);
      _editDraftSignal.value = draftPatch;
      _syncSlice();
    } catch (e) {
      _sliceSignal.value = AsyncSlice<T>.failed(AppFailure.from(e));
      rethrow;
    }
  }

  /// Commit the active [editDraft] atomically to the store via [ZfaStore.applyPatch].
  void commit() {
    _assertNotDisposed();
    final draft = _editDraftSignal.value;
    if (draft == null || draft.isEmpty) return;

    try {
      final docBefore = _store.get<T>(activeKey);
      if (docBefore == null) {
        throw AppFailure.notFound(
          message: 'No entity stored for key "$activeKey".',
          resourceId: '$activeKey',
        );
      }
      // Record undo inverse before applying
      final undoPatch = draft.invert(docBefore.value);
      _undoStack.add(undoPatch);

      _store.applyPatch<T>(activeKey, draft);
      _editDraftSignal.value = null;
      _syncSlice();
    } catch (e) {
      final failure = AppFailure.from(e);
      final doc = _store.get<T>(activeKey);
      _sliceSignal.value = AsyncSlice<T>.failed(failure, staleData: doc?.value);
      rethrow;
    }
  }

  /// Undo the last commit using patch inversion ([ZorphyPatch.invert]).
  void undo() {
    _assertNotDisposed();
    if (_undoStack.isEmpty) return;
    final undoPatch = _undoStack.removeLast();
    try {
      _store.applyPatch<T>(activeKey, undoPatch);
      _editDraftSignal.value = null;
      _syncSlice();
    } catch (e) {
      final failure = AppFailure.from(e);
      final doc = _store.get<T>(activeKey);
      _sliceSignal.value = AsyncSlice<T>.failed(failure, staleData: doc?.value);
      rethrow;
    }
  }

  /// Dispose signals and clean up resources.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _activeQuerySignal.dispose();
    _activeKeySignal.dispose();
    _editDraftSignal.dispose();
    _sliceSignal.dispose();
  }

  void _assertNotDisposed() {
    if (_disposed) {
      throw StateError('ZfaUiState has been disposed.');
    }
  }
}

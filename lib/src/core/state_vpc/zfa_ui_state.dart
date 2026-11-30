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
    this.maxUndoDepth,
  }) : _store = store,
       _activeQuerySignal = ZfaSignal<ZfaQuery<T>>(activeQuery),
       _activeKeySignal = ZfaSignal<Object>(activeKey),
       _editDraftSignal = ZfaSignal<ZorphyPatch<T>?>(null),
       _sliceSignal = ZfaSignal<AsyncSlice<T>>(AsyncSlice<T>.idle()) {
    _watchActiveKey();
    _syncSlice();
  }

  final ZfaStore _store;
  final ZfaSignal<ZfaQuery<T>> _activeQuerySignal;
  final ZfaSignal<Object> _activeKeySignal;
  final ZfaSignal<ZorphyPatch<T>?> _editDraftSignal;
  final ZfaSignal<AsyncSlice<T>> _sliceSignal;

  /// Each undo entry carries the principal key its inverse patch was computed
  /// against, so [undo] applies the inverse to the committed entity even if
  /// the active key changed after the commit (issue #2242 review).
  final List<({Object key, ZorphyPatch<T> patch})> _undoStack =
      <({Object key, ZorphyPatch<T> patch})>[];

  /// Optional cap on the undo history depth. Beyond the cap the oldest
  /// entries are dropped (issue #2242 review); `null` (the default) or a
  /// non-positive value leaves the history unbounded.
  final int? maxUndoDepth;

  /// The [ZfaStore.watch] subscription for [activeKey]: any commit, undo or
  /// remove from ANY writer — including another [ZfaUiState] on the same
  /// key — refreshes this instance's slice. Re-bound whenever [activeKey]
  /// changes and cancelled in [dispose].
  ZfaStoreSubscription? _storeWatch;

  bool _disposed = false;

  void _watchActiveKey() {
    _storeWatch = _store.watch<T>(activeKey, _syncSlice);
  }

  void _trimUndoStack() {
    final cap = maxUndoDepth;
    if (cap == null || cap <= 0) return;
    while (_undoStack.length > cap) {
      _undoStack.removeAt(0);
    }
  }

  ZfaQuery<T> get activeQuery => _activeQuerySignal.value;
  set activeQuery(ZfaQuery<T> query) {
    _assertNotDisposed();
    _activeQuerySignal.value = query;
  }

  Object get activeKey => _activeKeySignal.value;
  set activeKey(Object key) {
    _assertNotDisposed();
    if (key == _activeKeySignal.value) return;
    _activeKeySignal.value = key;
    // The draft and the undo history belong to the previous entity: the
    // draft would overlay the new key, and the undo entries were inverted
    // against the previous entity's value (issue #2242 review).
    _editDraftSignal.value = null;
    _undoStack.clear();
    _storeWatch?.cancel();
    _watchActiveKey();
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
      if (doc == null) {
        _sliceSignal.value = AsyncSlice<T>.idle();
        return;
      }
      // Publish the draft-overlaid value while a draft is active, using the
      // same non-committing store.preview as previewValue, so sliceSignal
      // consumers observe the preview without the store changing.
      final draft = _editDraftSignal.value;
      final value = draft == null || draft.isEmpty
          ? doc.value
          : _store.preview<T>(activeKey, draft).value;
      _sliceSignal.value = AsyncSlice<T>.ready(value);
    } catch (e, st) {
      st.toString();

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
    } catch (e, st) {
      _sliceSignal.value = AsyncSlice<T>.failed(AppFailure.from(e));
      Error.throwWithStackTrace(e, st);
    }
  }

  /// Commit the active [editDraft] atomically to the store via [ZfaStore.applyPatch].
  ///
  /// The undo inverse is recorded only after the store write succeeds, so a
  /// rejected patch leaves no stale entry on the undo stack. On failure the
  /// slice is published as [AsyncSlice.failed] carrying the last committed
  /// value as `staleData` and the error is rethrown; the failed slice stays
  /// until the next successful state sync — a [preview], a successful
  /// [commit]/[undo], or an [activeKey] change — clears it.
  void commit() {
    _assertNotDisposed();
    final draft = _editDraftSignal.value;
    assert(
      draft != null && draft.isNotEmpty,
      'commit() called with no active edit draft — call preview() first.',
    );
    if (draft == null || draft.isEmpty) return;

    try {
      final docBefore = _store.get<T>(activeKey);
      if (docBefore == null) {
        throw AppFailure.notFound(
          message: 'No entity stored for key "$activeKey".',
          resourceId: '$activeKey',
        );
      }
      // Compute the undo inverse before the write ...
      final undoPatch = draft.invert(docBefore.value);

      // Capture the write's target key: a key watcher fired by applyPatch can
      // set activeKey mid-write, which clears _undoStack. Recording the inverse
      // under the post-write activeKey would attach the previous entity's
      // inverse to the new key (issue #2242 review).
      final targetKey = activeKey;
      _store.applyPatch<T>(targetKey, draft);
      // ... but record it only once the write succeeded, and only while the
      // target key is still active. A commit that did not switch keys still
      // records its inverse.
      if (activeKey == targetKey) {
        _undoStack.add((key: targetKey, patch: undoPatch));
      }
      _trimUndoStack();
      _editDraftSignal.value = null;
      _syncSlice();
    } catch (e, st) {
      final failure = AppFailure.from(e);
      final doc = _store.get<T>(activeKey);
      _sliceSignal.value = AsyncSlice<T>.failed(failure, staleData: doc?.value);
      Error.throwWithStackTrace(e, st);
    }
  }

  /// Undo the last commit using patch inversion ([ZorphyPatch.invert]).
  ///
  /// The inverse is applied to the principal key it was committed against,
  /// not necessarily the currently active key, and the entry is popped only
  /// after the store applies it — a failed undo keeps the entry so a retry
  /// after the entity is restored can still apply it.
  void undo() {
    _assertNotDisposed();
    assert(
      _undoStack.isNotEmpty,
      'undo() called with an empty undo stack — nothing to undo.',
    );
    if (_undoStack.isEmpty) return;
    final entry = _undoStack.last;
    try {
      _store.applyPatch<T>(entry.key, entry.patch);
      _undoStack.removeLast();
      _editDraftSignal.value = null;
      _syncSlice();
    } catch (e, st) {
      final failure = AppFailure.from(e);
      final doc = _store.get<T>(entry.key);
      _sliceSignal.value = AsyncSlice<T>.failed(failure, staleData: doc?.value);
      Error.throwWithStackTrace(e, st);
    }
  }

  /// Dispose signals and clean up resources.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _storeWatch?.cancel();
    _storeWatch = null;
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

import 'package:zorphy_annotation/zorphy_annotation.dart';

import 'package:zuraffa_core/zuraffa_core.dart';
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

  /// Guards against re-entrant [commit]/[undo] while a store write is in
  /// flight. [ZfaStore.applyPatch] runs key watchers synchronously before it
  /// returns, so a watcher can call back into the same instance; letting that
  /// inner call record an inverse would scramble the undo order (issue #2242
  /// review). A re-entrant call is rejected and records no history.
  bool _writing = false;

  /// Identifies the draft currently installed in [_editDraftSignal]. It is
  /// bumped every time a new draft is installed or the draft is cleared, so a
  /// [commit]/[undo] can clear only the draft it started with and never wipe a
  /// newer draft a watcher installed during the write (issue #2242 review).
  int _draftGeneration = 0;

  void _installDraft(ZorphyPatch<T>? draft) {
    _editDraftSignal.value = draft;
    _draftGeneration++;
  }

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
    _installDraft(null);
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
      _installDraft(draftPatch);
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
  ///
  /// A store key watcher fires synchronously inside [ZfaStore.applyPatch] and
  /// may re-enter this instance. A re-entrant [commit]/[undo] is rejected with
  /// a [StateError] and records no history; a watcher that disposes this state
  /// during the write leaves the (already applied) write reported as success;
  /// and a watcher that switches [activeKey] or installs a newer draft keeps
  /// that newer state instead of having it cleared here (issue #2242 review).
  void commit() {
    _assertNotDisposed();
    if (_writing) {
      throw StateError(
        'commit() re-entered while a store write is in flight — commit/undo '
        'are not reentrant (issue #2242 review).',
      );
    }
    final draft = _editDraftSignal.value;
    assert(
      draft != null && draft.isNotEmpty,
      'commit() called with no active edit draft — call preview() first.',
    );
    if (draft == null || draft.isEmpty) return;

    final generation = _draftGeneration;
    _writing = true;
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
      // A watcher fired by applyPatch may have disposed this state, switched
      // the active key, or installed a newer draft. The write already
      // succeeded, so the post-write bookkeeping below must neither throw from
      // disposed signals nor clobber that newer state (issue #2242 review).
      if (_disposed) return;
      // ... but record the inverse only once the write succeeded, and only
      // while the target key is still active. A commit that did not switch
      // keys still records its inverse.
      if (activeKey == targetKey) {
        _undoStack.add((key: targetKey, patch: undoPatch));
        _trimUndoStack();
      }
      // Clear only the draft this commit started with: a watcher may have
      // installed a newer draft for the (possibly new) active key.
      if (_draftGeneration == generation) {
        _installDraft(null);
      }
      _syncSlice();
    } catch (e, st) {
      if (!_disposed) {
        final failure = AppFailure.from(e);
        final doc = _store.get<T>(activeKey);
        _sliceSignal.value = AsyncSlice<T>.failed(
          failure,
          staleData: doc?.value,
        );
      }
      Error.throwWithStackTrace(e, st);
    } finally {
      _writing = false;
    }
  }

  /// Undo the last commit using patch inversion ([ZorphyPatch.invert]).
  ///
  /// The inverse is applied to the principal key it was committed against,
  /// not necessarily the currently active key, and the entry is removed only
  /// after the store applies it — a failed undo keeps the entry so a retry
  /// after the entity is restored can still apply it. A key watcher that
  /// changes [activeKey] during the write clears the stack; the captured entry
  /// is then already gone, so nothing further is removed. A re-entrant
  /// [undo]/[commit] is rejected with a [StateError] (issue #2242 review).
  void undo() {
    _assertNotDisposed();
    if (_writing) {
      throw StateError(
        'undo() re-entered while a store write is in flight — commit/undo are '
        'not reentrant (issue #2242 review).',
      );
    }
    assert(
      _undoStack.isNotEmpty,
      'undo() called with an empty undo stack — nothing to undo.',
    );
    if (_undoStack.isEmpty) return;
    final entry = _undoStack.last;
    final generation = _draftGeneration;
    _writing = true;
    try {
      _store.applyPatch<T>(entry.key, entry.patch);
      // A watcher fired by applyPatch may have disposed this state or changed
      // the active key (whose setter clears the stack). The inverse already
      // applied, so the post-write bookkeeping must not throw or remove an
      // unrelated entry (issue #2242 review).
      if (_disposed) return;
      // Remove only the captured entry, and only if it is still present: a key
      // change during the write already cleared the stack, and a bare
      // removeLast would then throw — or drop a newer commit's inverse.
      final index = _undoStack.lastIndexOf(entry);
      if (index >= 0) _undoStack.removeAt(index);
      if (_draftGeneration == generation) {
        _installDraft(null);
      }
      _syncSlice();
    } catch (e, st) {
      if (!_disposed) {
        final failure = AppFailure.from(e);
        final doc = _store.get<T>(entry.key);
        _sliceSignal.value = AsyncSlice<T>.failed(
          failure,
          staleData: doc?.value,
        );
      }
      Error.throwWithStackTrace(e, st);
    } finally {
      _writing = false;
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

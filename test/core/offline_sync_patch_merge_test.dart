import 'package:test/test.dart';
import 'package:zuraffa_core/src/core/cache_sync/zfa_sync_outbox.dart';
import 'package:zuraffa_core/src/core/cache_sync/zfa_sync_worker.dart';
import 'package:zuraffa_core/src/core/failure.dart';
import 'package:zuraffa_core/src/core/store/zfa_type_registry.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';

// ZFA-011 (issue #2159): offline-first ZfaSyncOutbox + ZfaSyncWorker.
//
// The outbox enqueues `ZorphyPatch<T>` + `intentDigest()` mutations while the
// device is offline; the worker drains it with a deterministic three-way merge
// built on the descriptor seam:
//
//   1. remotePatch = descriptor.diff(baseSnapshot, serverEntity)
//   2. conflicts   = descriptor.conflictingPaths(remotePatch, localPatch)
//   3. conflicts.isEmpty  -> descriptor.composePatches(remotePatch, localPatch)
//                           applied to the base (atomic-replace list semantics)
//   4. conflicts.isNotEmpty -> AppFailure.conflict(localPatchWire, remotePatchWire)
//
// The fixture below is hand-written @ZorphyEntity-shaped code (the ZFA-008
// idiom) so the merge contract is exercised without a code-generation
// round-trip. It carries two independent scalar fields (`title`, `body`) plus a
// list field (`tags`) whose edits replace the whole list atomically.

void main() {
  group('ZfaSyncOutbox', () {
    test('enqueues a patch with its base snapshot and intent digest', () {
      final outbox = ZfaSyncOutbox<_Doc>();
      final base = const _Doc(id: 'd1', title: 'old', body: 'b', tags: ['a']);

      final entry = outbox.enqueue(
        key: 'd1',
        localPatch: _DocPatch.diff(
          base,
          const _Doc(id: 'd1', title: 'new', body: 'b', tags: ['a']),
        ),
        baseSnapshot: base,
        intentDigest: 'UpdateDoc:abc',
      );

      expect(outbox.isEmpty, isFalse);
      expect(outbox.pending, hasLength(1));
      expect(entry.key, 'd1');
      expect(entry.intentDigest, 'UpdateDoc:abc');
      expect(entry.localPatch.isNotEmpty, isTrue);
    });

    test('dequeue removes only the named entry', () {
      final outbox = ZfaSyncOutbox<_Doc>();
      final base = const _Doc(id: 'd1', title: 'old', body: 'b', tags: []);
      final first = outbox.enqueue(
        key: 'd1',
        localPatch: _DocPatch.diff(
          base,
          const _Doc(id: 'd1', title: 'x', body: 'b', tags: []),
        ),
        baseSnapshot: base,
      );
      outbox.enqueue(
        key: 'd2',
        localPatch: _DocPatch.diff(
          base,
          const _Doc(id: 'd1', title: 'y', body: 'b', tags: []),
        ),
        baseSnapshot: base,
      );

      expect(outbox.dequeue(first.id), isTrue);
      expect(outbox.pending, hasLength(1));
      expect(outbox.dequeue('missing'), isFalse);
    });
  });

  group('ZfaSyncWorker three-way merge', () {
    ZfaTypeRegistry registry() =>
        ZfaTypeRegistry()..register<_Doc>(_Doc.descriptor);

    test('disjoint local/server edits auto-merge without data loss', () {
      final worker = ZfaSyncWorker<_Doc>(
        registry: registry(),
        outbox: ZfaSyncOutbox<_Doc>(),
      );
      final base = const _Doc(
        id: 'd1',
        title: 'old',
        body: 'old body',
        tags: ['a'],
      );
      // Local edited the title; server edited the body. Disjoint -> clean merge.
      final localPatch = _DocPatch.diff(
        base,
        const _Doc(id: 'd1', title: 'new', body: 'old body', tags: ['a']),
      );
      final server = const _Doc(
        id: 'd1',
        title: 'old',
        body: 'new body',
        tags: ['a'],
      );

      final result = worker.merge(
        baseSnapshot: base,
        localPatch: localPatch,
        serverEntity: server,
      );

      expect(result.isSuccess, isTrue);
      final merged = result.getOrNull()!;
      expect(merged.title, 'new'); // local edit kept
      expect(merged.body, 'new body'); // server edit kept
      expect(merged.tags, ['a']); // untouched
    });

    test('a list-field edit replaces the whole list atomically on merge', () {
      final worker = ZfaSyncWorker<_Doc>(
        registry: registry(),
        outbox: ZfaSyncOutbox<_Doc>(),
      );
      final base = const _Doc(
        id: 'd1',
        title: 't',
        body: 'b',
        tags: ['a', 'b'],
      );
      // Local replaced the tag list; server edited the title. Disjoint fields.
      final localPatch = _DocPatch.diff(
        base,
        const _Doc(id: 'd1', title: 't', body: 'b', tags: ['x', 'y', 'z']),
      );
      final server = const _Doc(
        id: 'd1',
        title: 'server title',
        body: 'b',
        tags: ['a', 'b'],
      );

      final result = worker.merge(
        baseSnapshot: base,
        localPatch: localPatch,
        serverEntity: server,
      );

      expect(result.isSuccess, isTrue);
      final merged = result.getOrNull()!;
      expect(merged.tags, [
        'x',
        'y',
        'z',
      ]); // atomic replacement, not an index diff
      expect(merged.title, 'server title');
    });

    test(
      'overlapping field edits surface AppFailure.conflict with both wires',
      () {
        final worker = ZfaSyncWorker<_Doc>(
          registry: registry(),
          outbox: ZfaSyncOutbox<_Doc>(),
        );
        final base = const _Doc(id: 'd1', title: 'old', body: 'b', tags: []);
        // Both local and server changed the title -> true field collision.
        final localPatch = _DocPatch.diff(
          base,
          const _Doc(id: 'd1', title: 'local', body: 'b', tags: []),
        );
        final server = const _Doc(
          id: 'd1',
          title: 'server',
          body: 'b',
          tags: [],
        );

        final result = worker.merge(
          baseSnapshot: base,
          localPatch: localPatch,
          serverEntity: server,
        );

        expect(result.isFailure, isTrue);
        final failure = result.getFailureOrNull()!;
        expect(failure, isA<ConflictFailure>());
        final conflict = failure as ConflictFailure;
        expect(conflict.localPatchWire, {'title': 'local'});
        expect(conflict.remotePatchWire, {'title': 'server'});
      },
    );

    test('flush drains a clean entry, keeps a conflicting one', () async {
      final outbox = ZfaSyncOutbox<_Doc>();
      final worker = ZfaSyncWorker<_Doc>(registry: registry(), outbox: outbox);
      final base = const _Doc(
        id: 'd1',
        title: 'old',
        body: 'old body',
        tags: [],
      );
      final clean = outbox.enqueue(
        key: 'd1',
        localPatch: _DocPatch.diff(
          base,
          const _Doc(id: 'd1', title: 'new', body: 'old body', tags: []),
        ),
        baseSnapshot: base,
        intentDigest: 'UpdateDoc:clean',
      );
      final conflictBase = const _Doc(
        id: 'd2',
        title: 'old',
        body: 'b',
        tags: [],
      );
      final conflicting = outbox.enqueue(
        key: 'd2',
        localPatch: _DocPatch.diff(
          conflictBase,
          const _Doc(id: 'd2', title: 'local', body: 'b', tags: []),
        ),
        baseSnapshot: conflictBase,
        intentDigest: 'UpdateDoc:conflict',
      );

      final server = <Object, _Doc>{
        'd1': const _Doc(id: 'd1', title: 'old', body: 'new body', tags: []),
        'd2': const _Doc(id: 'd2', title: 'server', body: 'b', tags: []),
      };

      final results = await worker.flush(
        fetchServer: (key) async => server[key],
      );

      expect(results, hasLength(2));
      // The clean entry merged and was dequeued.
      expect(outbox.pending.map((e) => e.id), isNot(contains(clean.id)));
      // The conflicting entry stayed in the outbox for a later resolution.
      expect(outbox.pending.map((e) => e.id), contains(conflicting.id));
    });

    test(
      'flush threads the merged entity across stacked edits on one key',
      () async {
        // Two offline edits on d1: the first changes the title, the second (made
        // against the post-first-edit state) changes the body. The server has
        // seen NEITHER. Without threading, the second entry would diff its base
        // against the untouched server, read the title reversion as a remote
        // change, and silently undo edit 1.
        final outbox = ZfaSyncOutbox<_Doc>();
        final worker = ZfaSyncWorker<_Doc>(
          registry: registry(),
          outbox: outbox,
        );
        final base = const _Doc(
          id: 'd1',
          title: 'old',
          body: 'old body',
          tags: [],
        );
        final afterEdit1 = const _Doc(
          id: 'd1',
          title: 'new',
          body: 'old body',
          tags: [],
        );
        final afterEdit2 = const _Doc(
          id: 'd1',
          title: 'new',
          body: 'new body',
          tags: [],
        );
        outbox.enqueue(
          key: 'd1',
          localPatch: _DocPatch.diff(base, afterEdit1),
          baseSnapshot: base,
        );
        outbox.enqueue(
          key: 'd1',
          localPatch: _DocPatch.diff(afterEdit1, afterEdit2),
          baseSnapshot: afterEdit1,
        );

        var serverReads = 0;
        final results = await worker.flush(
          fetchServer: (key) async {
            serverReads++;
            return base; // the server has seen neither edit
          },
        );

        expect(results, hasLength(2));
        expect(results.every((r) => r.isSuccess), isTrue);
        final merged2 = results[1].getOrNull()!;
        expect(merged2.title, 'new'); // edit 1 survives
        expect(merged2.body, 'new body'); // edit 2 applied on top
        // The second entry merged against the threaded result, not a fresh read.
        expect(serverReads, 1);
        expect(outbox.isEmpty, isTrue);
      },
    );

    test(
      'a delete since the base conflicts a non-empty patch and keeps it',
      () async {
        final outbox = ZfaSyncOutbox<_Doc>();
        final worker = ZfaSyncWorker<_Doc>(
          registry: registry(),
          outbox: outbox,
        );
        final base = const _Doc(id: 'd1', title: 'old', body: 'b', tags: []);
        final entry = outbox.enqueue(
          key: 'd1',
          localPatch: _DocPatch.diff(
            base,
            const _Doc(id: 'd1', title: 'local', body: 'b', tags: []),
          ),
          baseSnapshot: base,
        );

        final results = await worker.flush(fetchServer: (key) async => null);

        expect(results, hasLength(1));
        expect(results.first.isFailure, isTrue);
        final failure = results.first.getFailureOrNull()!;
        expect(failure, isA<ConflictFailure>());
        expect(failure.message, contains('deleted'));
        // The entry stayed queued — replaying it would resurrect the deleted
        // entity.
        expect(outbox.pending.map((e) => e.id), contains(entry.id));
      },
    );

    test('a delete since the base drains an empty patch as a no-op', () async {
      final outbox = ZfaSyncOutbox<_Doc>();
      final worker = ZfaSyncWorker<_Doc>(registry: registry(), outbox: outbox);
      final base = const _Doc(id: 'd1', title: 'old', body: 'b', tags: []);
      outbox.enqueue(
        key: 'd1',
        localPatch: const _DocPatch(), // nothing to replay
        baseSnapshot: base,
      );

      final results = await worker.flush(fetchServer: (key) async => null);

      expect(results, hasLength(1));
      expect(results.first.isSuccess, isTrue);
      expect(outbox.isEmpty, isTrue);
    });

    test(
      'identical local and server edits on one field merge, not conflict',
      () {
        final worker = ZfaSyncWorker<_Doc>(
          registry: registry(),
          outbox: ZfaSyncOutbox<_Doc>(),
        );
        final base = const _Doc(id: 'd1', title: 'old', body: 'b', tags: []);
        // Both sides made the SAME title edit — conflictingPaths flags /title,
        // but the values agree, so there is nothing to resolve.
        final localPatch = _DocPatch.diff(
          base,
          const _Doc(id: 'd1', title: 'agreed', body: 'b', tags: []),
        );
        final server = const _Doc(
          id: 'd1',
          title: 'agreed',
          body: 'b',
          tags: [],
        );

        final result = worker.merge(
          baseSnapshot: base,
          localPatch: localPatch,
          serverEntity: server,
        );

        expect(result.isSuccess, isTrue);
        expect(result.getOrNull()!.title, 'agreed');
      },
    );

    test('a genuine value collision on one field still conflicts', () {
      final worker = ZfaSyncWorker<_Doc>(
        registry: registry(),
        outbox: ZfaSyncOutbox<_Doc>(),
      );
      final base = const _Doc(id: 'd1', title: 'old', body: 'b', tags: []);
      final localPatch = _DocPatch.diff(
        base,
        const _Doc(id: 'd1', title: 'local', body: 'b', tags: []),
      );
      final server = const _Doc(id: 'd1', title: 'server', body: 'b', tags: []);

      final result = worker.merge(
        baseSnapshot: base,
        localPatch: localPatch,
        serverEntity: server,
      );

      expect(result.isFailure, isTrue);
      final conflict = result.getFailureOrNull()! as ConflictFailure;
      expect(conflict.localPatchWire, {'title': 'local'});
      expect(conflict.remotePatchWire, {'title': 'server'});
    });

    test(
      'flush blocks subsequent same-key entries when an earlier entry conflicts (CR-A)',
      () async {
        final outbox = ZfaSyncOutbox<_Doc>();
        final worker = ZfaSyncWorker<_Doc>(
          registry: registry(),
          outbox: outbox,
        );
        final base = const _Doc(id: 'd1', title: 'old', body: 'b', tags: []);

        // Entry 1 for d1 will conflict
        outbox.enqueue(
          key: 'd1',
          localPatch: _DocPatch.diff(
            base,
            const _Doc(id: 'd1', title: 'local1', body: 'b', tags: []),
          ),
          baseSnapshot: base,
        );
        // Entry 2 for d1 would otherwise merge
        outbox.enqueue(
          key: 'd1',
          localPatch: _DocPatch.diff(
            base,
            const _Doc(id: 'd1', title: 'local2', body: 'b', tags: []),
          ),
          baseSnapshot: base,
        );

        final results = await worker.flush(
          fetchServer: (key) async =>
              const _Doc(id: 'd1', title: 'server', body: 'b', tags: []),
        );

        expect(
          results,
          hasLength(1),
        ); // only entry 1 processed, entry 2 blocked by unresolved key
        expect(results.first.isFailure, isTrue);
        expect(outbox.pending, hasLength(2)); // both remain queued
      },
    );

    test(
      'flush preserves accumulated results and stops gracefully when fetchServer throws (CR-B)',
      () async {
        final outbox = ZfaSyncOutbox<_Doc>();
        final worker = ZfaSyncWorker<_Doc>(
          registry: registry(),
          outbox: outbox,
        );
        final base = const _Doc(id: 'd1', title: 'old', body: 'b', tags: []);

        outbox.enqueue(
          key: 'd1',
          localPatch: _DocPatch.diff(
            base,
            const _Doc(id: 'd1', title: 'new1', body: 'b', tags: []),
          ),
          baseSnapshot: base,
        );
        outbox.enqueue(
          key: 'd2',
          localPatch: _DocPatch.diff(
            base,
            const _Doc(id: 'd2', title: 'new2', body: 'b', tags: []),
          ),
          baseSnapshot: base,
        );

        var calls = 0;
        final results = await worker.flush(
          fetchServer: (key) async {
            calls++;
            if (key == 'd2') throw Exception('Network error');
            return base;
          },
        );

        expect(results, hasLength(1));
        expect(results.first.isSuccess, isTrue);
        expect(calls, 2);
      },
    );
  });
}

/// A hand-written `@ZorphyEntity`-shaped fixture with two scalar fields and one
/// list field, so disjoint scalar edits, atomic list replacement and a true
/// field collision can all be exercised through the descriptor seam.
class _Doc implements ZorphyEntityBase<String> {
  const _Doc({
    required this.id,
    required this.title,
    required this.body,
    required this.tags,
  });

  final String id;
  final String title;
  final String body;
  final List<String> tags;

  _Doc copyWith({
    String? id,
    String? title,
    String? body,
    List<String>? tags,
  }) => _Doc(
    id: id ?? this.id,
    title: title ?? this.title,
    body: body ?? this.body,
    tags: tags ?? this.tags,
  );

  Map<String, Object?> toWire() => {
    'id': id,
    'title': title,
    'body': body,
    'tags': tags,
  };

  static ZorphyBoundaryResult<_Doc> fromWire(Map<String, Object?> raw) {
    final id = raw['id'];
    final title = raw['title'];
    final body = raw['body'];
    final tags = raw['tags'];
    if (id is! String ||
        title is! String ||
        body is! String ||
        tags is! List<String>) {
      return const BoundaryErr<_Doc>(targetType: '_Doc', violations: []);
    }
    return BoundaryOk<_Doc>(_Doc(id: id, title: title, body: body, tags: tags));
  }

  static const ZorphyEntityDescriptor<_Doc> descriptor = _DocDescriptor();
}

final class _DocDescriptor implements ZorphyEntityDescriptor<_Doc> {
  const _DocDescriptor();

  @override
  String get typeName => '_Doc';
  @override
  int get schemaVersion => 1;
  @override
  Map<String, Object?> Function(Map<String, Object?> raw, int fromVersion)?
  get migrateWire => null;

  @override
  Field<_Doc, Object?> get principalKeyField => Field<_Doc, Object?>(
    'id',
    (d) => d.id,
    (d, v) => d.copyWith(id: v! as String),
  );

  @override
  List<Field<_Doc, Object?>> get fields => [
    Field<_Doc, Object?>(
      'id',
      (d) => d.id,
      (d, v) => d.copyWith(id: v! as String),
    ),
    Field<_Doc, Object?>(
      'title',
      (d) => d.title,
      (d, v) => d.copyWith(title: v! as String),
    ),
    Field<_Doc, Object?>(
      'body',
      (d) => d.body,
      (d, v) => d.copyWith(body: v! as String),
    ),
    Field<_Doc, Object?>(
      'tags',
      (d) => d.tags,
      (d, v) => d.copyWith(tags: v! as List<String>),
    ),
  ];

  @override
  ZorphyPatch<_Doc> diff(_Doc previous, _Doc next) =>
      _DocPatch.diff(previous, next);

  @override
  _Doc applyPatch(_Doc entity, ZorphyPatch<_Doc> patch) => patch.apply(entity);

  @override
  Map<String, Object?> toWire(_Doc entity) => entity.toWire();

  @override
  ZorphyBoundaryResult<_Doc> fromWire(Map<String, Object?> raw) =>
      _Doc.fromWire(raw);

  @override
  Object principalKeyOf(_Doc entity) => entity.id;

  @override
  Field<_Doc, Object?>? fieldByPath(String jsonPointer) {
    final name = jsonPointer.startsWith('/')
        ? jsonPointer.substring(1)
        : jsonPointer;
    for (final field in fields) {
      if (field.name == name) return field;
    }
    return null;
  }

  @override
  Set<String> conflictingPaths(ZorphyPatch<_Doc> a, ZorphyPatch<_Doc> b) =>
      a.conflictingPaths(b);

  @override
  ZorphyPatch<_Doc> composePatches(
    ZorphyPatch<_Doc> base,
    ZorphyPatch<_Doc> next,
  ) => base.compose(next);
}

final class _DocPatch implements ZorphyPatch<_Doc> {
  const _DocPatch({
    this.title = const PatchUnchanged<String>(),
    this.body = const PatchUnchanged<String>(),
    this.tags = const PatchUnchanged<List<String>>(),
  });

  final PatchValue<String> title;
  final PatchValue<String> body;
  final PatchValue<List<String>> tags;

  static _DocPatch diff(_Doc previous, _Doc next) => _DocPatch(
    title: previous.title == next.title
        ? const PatchUnchanged<String>()
        : PatchSet<String>(next.title),
    body: previous.body == next.body
        ? const PatchUnchanged<String>()
        : PatchSet<String>(next.body),
    tags: _listEquals(previous.tags, next.tags)
        ? const PatchUnchanged<List<String>>()
        : PatchSet<List<String>>(next.tags),
  );

  @override
  bool get isEmpty => title.isUnchanged && body.isUnchanged && tags.isUnchanged;

  @override
  bool get isNotEmpty => !isEmpty;

  @override
  _Doc apply(_Doc target) {
    if (isEmpty) return target;
    var result = target;
    title.fold(() {}, (v) => result = result.copyWith(title: v));
    body.fold(() {}, (v) => result = result.copyWith(body: v));
    tags.fold(() {}, (v) => result = result.copyWith(tags: v));
    return result;
  }

  @override
  ZorphyPatch<_Doc> compose(covariant ZorphyPatch<_Doc> next) {
    if (next is! _DocPatch) return next;
    if (next.isEmpty) return this;
    if (isEmpty) return next;
    return _DocPatch(
      title: next.title.isSet ? next.title : title,
      body: next.body.isSet ? next.body : body,
      tags: next.tags.isSet ? next.tags : tags,
    );
  }

  @override
  ZorphyPatch<_Doc> invert(_Doc before) => _DocPatch(
    title: title.isSet
        ? PatchSet<String>(before.title)
        : const PatchUnchanged<String>(),
    body: body.isSet
        ? PatchSet<String>(before.body)
        : const PatchUnchanged<String>(),
    tags: tags.isSet
        ? PatchSet<List<String>>(List<String>.of(before.tags))
        : const PatchUnchanged<List<String>>(),
  );

  @override
  Map<String, Object?> toWire() => <String, Object?>{
    if (title case PatchSet<String>(:final value)) 'title': value,
    if (body case PatchSet<String>(:final value)) 'body': value,
    if (tags case PatchSet<List<String>>(:final value)) 'tags': value,
  };
}

bool _listEquals(List<String> a, List<String> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

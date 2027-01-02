part of 'zfa_e2e_driver.dart';

/// Tree traversal over the generated `ZfaE2eNode` (issue #1998: the DTO is a Zorphy archetype, so traversal lives in an extension).
extension ZfaE2eNodeFlattened on ZfaE2eNode {
  /// Every node of this subtree, depth first, this one included.
  Iterable<ZfaE2eNode> get flattened sync* {
    yield this;
    for (final child in children) {
      yield* child.flattened;
    }
  }

  /// The node carrying [contractId], or `null`.
  ZfaE2eNode? find(String contractId) {
    for (final node in flattened) {
      if (node.contractId == contractId) return node;
    }
    return null;
  }
}

/// Strict Zorphy wire adapters for the e2e DTOs (issue #1998).
///
/// Decoding uses the generated strict `fromWire`; encoding re-emits the
/// exact legacy wire shape (nulls and the empty-`children` key omitted,
/// bounds via the generated strict rect `toWire`, children recursive) so
/// the emitted protocol is byte-compatible with the pre-#1998 emitter.
final class ZfaE2eWireCodec {
  /// Strict decode of one UI tree node from the wire, preserving the
  /// legacy tolerant shapes (issue #1998): a non-map answer defaults to
  /// the defensive node, a map-key `children` map applies the key as
  /// fallbackId, a list or map `bounds` normalizes to the strict map,
  /// and the #1927 `resolvedText` precedence feeds the effective
  /// `text`. Anything the strict codec rejects throws
  /// `ZfaE2eProtocolError`.
  static ZfaE2eNode decodeNode(Object? raw, {String fallbackId = ''}) {
    if (raw is! Map<String, Object?>) {
      return ZfaE2eNode(contractId: fallbackId);
    }
    final normalized = _normalizeNodeWire(raw, fallbackId);
    final decoded = ZfaE2eNode.fromWire(
      normalized,
      mode: ZorphyWireMode.strict,
    );
    return switch (decoded) {
      BoundaryOk<ZfaE2eNode>(:final value) => value,
      BoundaryErr<ZfaE2eNode>(:final violations) => throw ZfaE2eProtocolError(
        'ZfaE2eNode',
        normalized,
        detail: 'boundary violations: $violations',
      ),
    };
  }

  /// The structural diff between two trees, by contract id (issue
  /// #2121: a structural node equality replaces the generated `==`
  /// for the changed computation, because the generated `==` compares
  /// `value` with `==`, which is identity for a Map/List).
  static ZfaE2eTreeDiff treeDiffBetween(ZfaE2eNode before, ZfaE2eNode after) {
    final beforeById = <String, ZfaE2eNode>{
      for (final node in before.flattened) node.contractId: node,
    };
    final afterById = <String, ZfaE2eNode>{
      for (final node in after.flattened) node.contractId: node,
    };
    final added = <String>[
      for (final id in afterById.keys)
        if (!beforeById.containsKey(id)) id,
    ]..sort();
    final removed = <String>[
      for (final id in beforeById.keys)
        if (!afterById.containsKey(id)) id,
    ]..sort();
    final changed = <String>[];
    for (final entry in afterById.entries) {
      final previous = beforeById[entry.key];
      if (previous != null && !_sameZfaE2eNode(previous, entry.value)) {
        changed.add(entry.key);
      }
    }
    changed.sort();
    return ZfaE2eTreeDiff(added: added, removed: removed, changed: changed);
  }

  /// Encodes one node to the exact legacy wire shape (issue #1998):
  /// nulls and the empty-`children` key are omitted, bounds use the
  /// generated strict rect `toWire`, and children recurse through this
  /// shim so a leaf carries no `children` key — byte-compatible with
  /// the pre-#1998 emitter.
  static Map<String, Object?> encodeNode(ZfaE2eNode node) {
    return <String, Object?>{
      'contractId': node.contractId,
      if (node.text != null) 'text': node.text,
      if (node.value != null) 'value': node.value,
      'enabled': node.enabled,
      'visible': node.visible,
      if (node.bounds != null) 'bounds': node.bounds!.toWire(),
      if (node.children.isNotEmpty)
        'children': <Object?>[
          for (final child in node.children) encodeNode(child),
        ],
    };
  }

  /// Canonicalizes one legacy node wire map (or a map-children entry) to
  /// the strict Zorphy wire shape: contractId fallback, effective text
  /// via the #1927 precedence, bounds list-or-map to a coerced map, and
  /// a map-key `children` map to a list with the key as fallbackId
  /// (recursively). Omitted children stay omitted (the strict codec
  /// defaults them to empty).
  static Map<String, Object?> _normalizeNodeWire(
    Map<String, Object?> raw,
    String fallbackId,
  ) {
    final normalized = <String, Object?>{};
    final contractId = raw['contractId'];
    normalized['contractId'] = (contractId is String && contractId.isNotEmpty)
        ? contractId
        : fallbackId;
    final text = _textOf(raw);
    if (text != null) normalized['text'] = text;
    if (raw.containsKey('value')) normalized['value'] = raw['value'];
    if (raw.containsKey('enabled')) normalized['enabled'] = raw['enabled'];
    if (raw.containsKey('visible')) normalized['visible'] = raw['visible'];
    final rawBounds = raw['bounds'];
    if (rawBounds != null) {
      normalized['bounds'] = _normalizeRectWire(rawBounds);
    }
    final rawChildren = raw['children'];
    if (rawChildren is Map) {
      final children = <Map<String, Object?>>[];
      for (final entry in rawChildren.entries) {
        final key = entry.key;
        if (key is! String) {
          throw ZfaE2eProtocolError(
            'ZfaE2eNode',
            raw,
            detail: 'children map key must be a String, got ${key.runtimeType}',
          );
        }
        children.add(_normalizeNodeWire(_asMap(entry.value), key));
      }
      normalized['children'] = children;
    } else if (rawChildren is List) {
      normalized['children'] = [
        for (final child in rawChildren) _normalizeNodeWire(_asMap(child), ''),
      ];
    } else if (rawChildren != null) {
      throw ZfaE2eProtocolError(
        'ZfaE2eNode',
        raw,
        detail: 'children has unsupported shape ${rawChildren.runtimeType}',
      );
    }
    return normalized;
  }

  static Map<String, Object?> _asMap(Object? value) {
    return value is Map<String, Object?> ? value : <String, Object?>{};
  }

  /// Canonicalizes one legacy bounds value (map or list-of-four, the
  /// legacy rect wire shapes, non-numeric edges defaulting to zero as
  /// the old `_number` did) to the strict rect map.
  static Map<String, Object?> _normalizeRectWire(Object? raw) {
    if (raw is Map<String, Object?>) {
      return <String, Object?>{
        'left': _e2eDouble(raw['left']),
        'top': _e2eDouble(raw['top']),
        'width': _e2eDouble(raw['width']),
        'height': _e2eDouble(raw['height']),
      };
    }
    if (raw is List && raw.length >= 4) {
      return <String, Object?>{
        'left': _e2eDouble(raw[0]),
        'top': _e2eDouble(raw[1]),
        'width': _e2eDouble(raw[2]),
        'height': _e2eDouble(raw[3]),
      };
    }
    // Legacy default: an unrecognised bounds shape is a zero rect.
    return const <String, Object?>{
      'left': 0,
      'top': 0,
      'width': 0,
      'height': 0,
    };
  }

  static double _e2eDouble(Object? value) {
    return value is num ? value.toDouble() : 0;
  }

  /// Structural node equality (issue #2121): the generated `==`
  /// compares `value` with `==`, which is identity for a Map/List, so
  /// two decodes of equal collection-valued state would false-diff.
  /// Compares nodes recursively — scalars, the collection-valued
  /// `value` (maps/lists recurse), bounds, and children — so equal
  /// collection-valued state is not a contract-ID change.
  static bool _sameZfaE2eNode(ZfaE2eNode a, ZfaE2eNode b) {
    if (a.contractId != b.contractId ||
        a.text != b.text ||
        a.enabled != b.enabled ||
        a.visible != b.visible) {
      return false;
    }
    if (!_sameZfaE2eValue(a.value, b.value)) return false;
    if (!_sameZfaE2eBounds(a.bounds, b.bounds)) return false;
    if (a.children.length != b.children.length) return false;
    for (var i = 0; i < a.children.length; i++) {
      if (!_sameZfaE2eNode(a.children[i], b.children[i])) return false;
    }
    return true;
  }

  /// Structural equality for a node's collection-valued `value`
  /// (issue #2121): maps and lists recurse, primitives use `==`.
  static bool _sameZfaE2eValue(Object? a, Object? b) {
    if (identical(a, b)) return true;
    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final entry in a.entries) {
        if (!b.containsKey(entry.key)) return false;
        if (!_sameZfaE2eValue(entry.value, b[entry.key])) return false;
      }
      return true;
    }
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_sameZfaE2eValue(a[i], b[i])) return false;
      }
      return true;
    }
    return a == b;
  }

  /// Structural equality for two bounds rects (issue #2121): compares
  /// the edges directly so the node equality does not depend on the
  /// generated `==` shape.
  static bool _sameZfaE2eBounds(ZfaE2eRect? a, ZfaE2eRect? b) {
    if (a == null || b == null) return a == b;
    return a.left == b.left &&
        a.top == b.top &&
        a.width == b.width &&
        a.height == b.height;
  }
}

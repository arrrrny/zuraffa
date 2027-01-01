// Tests for lib/src/testing/xray_matchers.dart — the X-Ray VM-service helpers
// and the coherence contract an X-Ray E2E test relies on. Every assertion uses
// real VM-service-shaped payloads (maps/lists/bools/strings), never a stub of
// the helper itself.
//
// Note on matchesXrayUiTree: its public signature types the EXPECTED argument
// as Map<String, Object?>. Map values may themselves be lists or scalars, so
// the `expected is List` and scalar arms of the private _xrayMatches recursion
// ARE reachable through the public entry — a nested list value recurses into
// the list branch (see the nested-list test below). This file exercises every
// branch; nothing is unreachable by the published signature.
import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart' show AppFailure;
import 'package:zuraffa/zuraffa_testing.dart';

AppFailure incoherent(Object? describe, {Map<String, Object?>? tree}) {
  try {
    expectXrayCoherent(
      describe is Map<String, Object?> ? describe : <String, Object?>{},
      tree: tree,
    );
    fail('expected expectXrayCoherent to throw');
  } on AppFailure catch (failure) {
    return failure;
  }
}

Map<String, Object?> coherentDescribe({
  String route = '/api/checkout',
  String path = '/v1/checkout',
  Object? storeTypes = const <Object?>['orders', 'payments'],
  Object? intents = const <Object?>['Checkout'],
  Object? streams = const <Object?>['order.stream'],
  Object? ui = true,
}) {
  return <String, Object?>{
    'route': route,
    'path': path,
    'storeTypes': storeTypes,
    'intents': intents,
    'streams': streams,
    'ui': ui,
  };
}

void main() {
  group('isXrayExtension', () {
    test('true for an ext.zuraffa.* name', () {
      expect(isXrayExtension('ext.zuraffa.describe'), isTrue);
      expect(isXrayExtension('ext.zuraffa.tree'), isTrue);
    });

    test('false for a non-xray extension name', () {
      expect(isXrayExtension('ext.other.probe'), isFalse);
      expect(isXrayExtension('describe'), isFalse);
      expect(isXrayExtension(''), isFalse);
    });

    test('false for a non-String name', () {
      expect(isXrayExtension(42), isFalse);
      expect(isXrayExtension(null), isFalse);
      expect(isXrayExtension(<String>[]), isFalse);
    });
  });

  group('xrayExtensionOf', () {
    test('prefixes the mapped extension suffix', () {
      expect(
        xrayExtensionOf('describe', {'describe': 'describe'}),
        'ext.zuraffa.describe',
      );
    });

    test('null when the probe is not in the table', () {
      expect(xrayExtensionOf('missing', {'describe': 'describe'}), isNull);
    });

    test('null for an empty table', () {
      expect(xrayExtensionOf('describe', <String, String>{}), isNull);
    });
  });

  group('xrayExtensions', () {
    test('keeps only ext.zuraffa.* names', () {
      expect(
        xrayExtensions(<String>[
          'ext.zuraffa.tree',
          'ext.other.drop',
          'ext.zuraffa.describe',
        ]),
        <String>['ext.zuraffa.describe', 'ext.zuraffa.tree'],
      );
    });

    test('sorts and deduplicates', () {
      expect(
        xrayExtensions(<String>[
          'ext.zuraffa.tree',
          'ext.zuraffa.describe',
          'ext.zuraffa.tree',
        ]),
        <String>['ext.zuraffa.describe', 'ext.zuraffa.tree'],
      );
    });

    test('empty for no xray names', () {
      expect(xrayExtensions(<String>['ext.other.drop']), isEmpty);
      expect(xrayExtensions(<String>[]), isEmpty);
    });
  });

  group('expectXrayCoherent — accepts a coherent describe', () {
    test('passes a well-formed describe', () {
      expect(() => expectXrayCoherent(coherentDescribe()), returnsNormally);
    });

    test(
      'passes a tree answer when ui is true and the tree carries a tree',
      () {
        expect(
          () => expectXrayCoherent(
            coherentDescribe(),
            tree: <String, Object?>{
              'tree': <String, Object?>{'root': 'x'},
            },
          ),
          returnsNormally,
        );
      },
    );

    test('passes a tree answer carrying a structured failure', () {
      expect(
        () => expectXrayCoherent(
          coherentDescribe(),
          tree: <String, Object?>{
            'failure': <String, Object?>{'code': 'x'},
          },
        ),
        returnsNormally,
      );
    });
  });

  group('expectXrayCoherent — rejects incoherent describe answers', () {
    test('route must be absolute', () {
      final failure = incoherent(coherentDescribe(route: 'api/checkout'));
      expect(failure.code, 'xray.describe.incoherent');
      expect(failure.message, contains('route'));
    });

    test('path must be absolute', () {
      final failure = incoherent(coherentDescribe(path: 'v1/checkout'));
      expect(failure.code, 'xray.describe.incoherent');
      expect(failure.message, contains('path'));
    });

    test('storeTypes must be a list', () {
      final failure = incoherent(coherentDescribe(storeTypes: 'orders'));
      expect(failure.message, contains('storeTypes'));
    });

    test('intents must be a list', () {
      final failure = incoherent(coherentDescribe(intents: 'Checkout'));
      expect(failure.message, contains('intents'));
    });

    test('streams must be a list', () {
      final failure = incoherent(coherentDescribe(streams: 42));
      expect(failure.message, contains('streams'));
    });

    test('a list entry must be a non-empty name', () {
      final failure = incoherent(
        coherentDescribe(storeTypes: <Object?>['ok', '']),
      );
      expect(failure.message, contains('non-name'));
    });

    test('a list entry must be a String', () {
      final failure = incoherent(coherentDescribe(intents: <Object?>[7]));
      expect(failure.message, contains('non-name'));
    });

    test('a list must not repeat a name', () {
      final failure = incoherent(
        coherentDescribe(streams: <Object?>['a', 'a']),
      );
      expect(failure.message, contains('repeats'));
    });

    test('ui must be a bool', () {
      final failure = incoherent(coherentDescribe(ui: 'yes'));
      expect(failure.message, contains('ui'));
    });

    test('a tree is refused when describe.ui is false', () {
      final failure = incoherent(
        coherentDescribe(ui: false),
        tree: <String, Object?>{
          'tree': <String, Object?>{'root': 'x'},
        },
      );
      expect(failure.message, contains('ui is false'));
    });

    test('a tree answer needs a tree or a structured failure', () {
      final failure = incoherent(
        coherentDescribe(),
        tree: <String, Object?>{'unexpected': 1},
      );
      expect(failure.message, contains('neither a tree nor a failure'));
    });

    test('an empty describe is refused (no absolute route/path)', () {
      final failure = incoherent(<String, Object?>{});
      expect(failure.code, 'xray.describe.incoherent');
    });
  });

  group('matchesXrayUiTree — expected is a Map (the public signature)', () {
    test('a map matches when every expected key is present and equal', () {
      expect(
        matchesXrayUiTree(
          <String, Object?>{'root': 'x', 'extra': 1},
          <String, Object?>{'root': 'x'},
        ),
        isTrue,
      );
    });

    test('a map missing a key does not match', () {
      expect(
        matchesXrayUiTree(
          <String, Object?>{'root': 'x'},
          <String, Object?>{'other': 'x'},
        ),
        isFalse,
      );
    });

    test('a map value mismatch does not match', () {
      expect(
        matchesXrayUiTree(
          <String, Object?>{'root': 'y'},
          <String, Object?>{'root': 'x'},
        ),
        isFalse,
      );
    });

    test('nested maps match recursively', () {
      expect(
        matchesXrayUiTree(
          <String, Object?>{
            'root': <String, Object?>{
              'child': <String, Object?>{'leaf': 1},
            },
          },
          <String, Object?>{
            'root': <String, Object?>{
              'child': <String, Object?>{'leaf': 1},
            },
          },
        ),
        isTrue,
      );
    });

    test('a nested value mismatch does not match', () {
      expect(
        matchesXrayUiTree(
          <String, Object?>{
            'root': <String, Object?>{'leaf': 2},
          },
          <String, Object?>{
            'root': <String, Object?>{'leaf': 1},
          },
        ),
        isFalse,
      );
    });

    test('an empty expected map matches any map actual', () {
      expect(
        matchesXrayUiTree(<String, Object?>{'a': 1}, <String, Object?>{}),
        isTrue,
      );
    });

    test('a List actual does not match a Map expected', () {
      expect(
        matchesXrayUiTree(<Object?>[1, 2], <String, Object?>{'a': 1}),
        isFalse,
      );
    });

    test('a scalar actual does not match a Map expected', () {
      expect(matchesXrayUiTree('x', <String, Object?>{'a': 1}), isFalse);
      expect(matchesXrayUiTree(null, <String, Object?>{'a': 1}), isFalse);
    });

    test('a nested list expected value reaches the list branch', () {
      final actual = <String, Object?>{
        'children': <Object?>[
          <String, Object?>{'name': 'a'},
          <String, Object?>{'name': 'b'},
        ],
      };
      expect(
        matchesXrayUiTree(actual, <String, Object?>{
          'children': <Object?>[
            <String, Object?>{'name': 'a'},
            <String, Object?>{'name': 'b'},
          ],
        }),
        isTrue,
      );
      // a length mismatch on the nested list is still a mismatch
      expect(
        matchesXrayUiTree(actual, <String, Object?>{
          'children': <Object?>[
            <String, Object?>{'name': 'a'},
          ],
        }),
        isFalse,
      );
    });
  });
}

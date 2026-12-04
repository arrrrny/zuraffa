import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

/// Barrel symbol-visibility gate (ZFA-002 / arrrrny/zuraffa#2326).
///
/// The curated `lib/zuraffa.dart` re-exports an **explicit** symbol allowlist
/// (one `export … show …` per source library) and structurally hides every
/// compiler-only `Zfa*Descriptor` type. This is the consumer-side oracle for
/// that contract: it runs against the committed, generator-owned barrel through
/// the `tool/zuraffa_oracle` resolver package (the emitted package is
/// byte-locked and carries no test dev dependency of its own).
///
/// Two independent halves:
///
/// - **Visible** — [curatedTypes] references every curated symbol through
///   `package:zuraffa`; if the barrel stopped re-exporting one, this file would
///   not compile, so the whole gate fails red.
/// - **Hidden** — the emitted barrel is parsed with the analyzer (never a regex
///   over source) and asserted to carry a `show` allowlist on every `package:`
///   export, to show exactly the curated set, and to show no `*Descriptor`.
void main() {
  // Compile-time visibility: every curated symbol must resolve through the
  // facade barrel. A missing re-export breaks compilation of this test file.
  final curatedTypes = <Type>[
    Result,
    AppFailure,
    ZfaContext,
    ZfaSignal,
    ZfaComputed,
    ZfaReactionBus,
    ZfaStore,
    ZfaQuery,
    ZfaSyncOutbox,
    ZfaUseCase,
    ZfaStreamUseCase,
    ZorphyEntity,
    ZorphyState,
    ZorphyIntent,
  ];

  final barrel = File('../../zuraffa/lib/zuraffa.dart').readAsStringSync();
  final unit = parseString(content: barrel).unit;
  final exports = unit.directives.whereType<ExportDirective>().toList();

  /// The shown names of every `package:` export, in source order.
  List<String> shownNames() => [
    for (final directive in exports)
      for (final combinator in directive.combinators)
        if (combinator is ShowCombinator)
          for (final name in combinator.shownNames) name.name,
  ];

  test('every curated symbol is re-exported by the facade barrel', () {
    expect(curatedTypes, hasLength(14));
  });

  test(
    'every package: export carries a show allowlist (no blanket export)',
    () {
      final packageExports = exports
          .where((d) => (d.uri.stringValue ?? '').startsWith('package:'))
          .toList();
      expect(packageExports, isNotEmpty);
      for (final directive in packageExports) {
        final uri = directive.uri.stringValue;
        final hasShow = directive.combinators.any((c) => c is ShowCombinator);
        expect(
          hasShow,
          isTrue,
          reason:
              "export '$uri' must have a show clause — a blanket export "
              're-exports the whole library, descriptors included',
        );
      }
    },
  );

  test('the shown set is exactly the curated allowlist', () {
    final expected = <String>{
      'AppFailure',
      'Result',
      'ZfaComputed',
      'ZfaContext',
      'ZfaQuery',
      'ZfaReactionBus',
      'ZfaSignal',
      'ZfaStore',
      'ZfaStreamUseCase',
      'ZfaSyncOutbox',
      'ZfaUseCase',
      'ZorphyEntity',
      'ZorphyIntent',
      'ZorphyState',
    };
    expect(shownNames().toSet(), expected);
  });

  test('no compiler-only *Descriptor type is re-exported', () {
    for (final name in shownNames()) {
      expect(
        name.endsWith('Descriptor'),
        isFalse,
        reason: '$name is a compiler-only descriptor and must stay hidden',
      );
    }
  });

  test('the curated runtime + annotation symbols are all present', () {
    final shown = shownNames().toSet();
    for (final symbol in <String>[
      'Result',
      'AppFailure',
      'ZfaContext',
      'ZfaSignal',
      'ZfaComputed',
      'ZfaReactionBus',
      'ZfaStore',
      'ZfaQuery',
      'ZfaSyncOutbox',
      'ZfaUseCase',
      'ZfaStreamUseCase',
      'ZorphyEntity',
      'ZorphyState',
      'ZorphyIntent',
    ]) {
      expect(shown, contains(symbol), reason: '$symbol must be re-exported');
    }
  });
}

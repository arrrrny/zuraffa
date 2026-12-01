@Tags(['integration'])
library;

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

/// ZFA-020 — downstream v8 consumer contract (provider side).
///
/// `zuraffa_ui` v8 is an external consumer of this package; its live widget
/// suite is owned by that repository. This file pins the PROVIDER-SIDE contract
/// that consumer relies on, against the published pre-release line (no v7):
///
/// * a generated polymorphic `UiNode` tree resolves the SHARED base path and a
///   SUBTYPE path through `fromWire` (the discriminator selects the subtype);
/// * a `contractId` is preserved into [ZfaController.dispatch] and reaches
///   every use case in the cascade via [ZfaContext.baggage];
/// * malformed UI JSON is rejected through `fromWire` (a [BoundaryErr]), never
///   applied and never throwing a raw [CastError].
///
/// The consumer (`zuraffa_ui`) builds `UiNode` with the same Zorphy v3
/// archetypes; the wire codec and discriminator contract exercised here is the
/// one its generated `fromWire` consumes.
sealed class UiNode implements ZorphyEntityBase<String> {
  const UiNode();

  String get contractId;

  Map<String, Object?> toWire();
}

/// The shared container path: a node with children.
final class ContainerNode extends UiNode {
  const ContainerNode({required this.contractId, required this.children});

  @override
  final String contractId;
  final List<UiNode> children;

  @override
  Map<String, Object?> toWire() => {
    'type': 'container',
    'contractId': contractId,
    'children': children.map((c) => c.toWire()).toList(),
  };
}

/// A subtype path: a leaf carrying a label.
final class TextLeaf extends UiNode {
  const TextLeaf({required this.contractId, required this.label});

  @override
  final String contractId;
  final String label;

  @override
  Map<String, Object?> toWire() => {
    'type': 'text',
    'contractId': contractId,
    'label': label,
  };
}

/// The polymorphic wire decoder a generated `UiNode.fromWire` mirrors: the
/// `type` discriminator selects the subtype; the shared `contractId` is read on
/// every path. A malformed frame is a [BoundaryErr], never a throw.
ZorphyBoundaryResult<UiNode> decodeUiNode(Map<String, Object?> raw) {
  final type = raw['type'];
  final contractId = raw['contractId'];
  if (contractId is! String) {
    return const BoundaryErr<UiNode>(targetType: 'UiNode', violations: []);
  }
  switch (type) {
    case 'container':
      final children = raw['children'];
      if (children is! List) {
        return const BoundaryErr<UiNode>(targetType: 'UiNode', violations: []);
      }
      final decoded = <UiNode>[];
      for (final child in children) {
        if (child is! Map<String, Object?>) {
          return const BoundaryErr<UiNode>(
            targetType: 'UiNode',
            violations: [],
          );
        }
        final result = decodeUiNode(child);
        if (result is BoundaryErr<UiNode>) {
          return result;
        }
        decoded.add((result as BoundaryOk<UiNode>).value);
      }
      return BoundaryOk<UiNode>(
        ContainerNode(contractId: contractId, children: decoded),
      );
    case 'text':
      final label = raw['label'];
      if (label is! String) {
        return const BoundaryErr<UiNode>(targetType: 'UiNode', violations: []);
      }
      return BoundaryOk<UiNode>(TextLeaf(contractId: contractId, label: label));
    default:
      return const BoundaryErr<UiNode>(targetType: 'UiNode', violations: []);
  }
}

/// A minimal domain/UI state for the controller dispatch contract.
final class _UiState implements ZorphyStateBase {
  const _UiState();
}

/// An intent carrying replay metadata so the dispatch digest is tracked.
final class _RenderIntent implements ZorphyIntentBase {
  const _RenderIntent(this.node);

  final UiNode node;

  String intentDigest() => 'render:${node.contractId}';

  Map<String, Object?> toWire() => {'node': node.toWire()};
}

void main() {
  group('zuraffa_ui v8 — polymorphic UiNode fromWire', () {
    test('resolves the shared container path and preserves contractId', () {
      final wire = const ContainerNode(
        contractId: 'hero',
        children: [TextLeaf(contractId: 'title', label: 'Hello')],
      ).toWire();

      final result = decodeUiNode(wire);

      expect(result, isA<BoundaryOk<UiNode>>());
      final node = (result as BoundaryOk<UiNode>).value;
      expect(node, isA<ContainerNode>());
      expect(node.contractId, 'hero');
      final container = node as ContainerNode;
      expect(container.children.single, isA<TextLeaf>());
      expect(container.children.single.contractId, 'title');
    });

    test('resolves a subtype (text leaf) path', () {
      final result = decodeUiNode(
        const TextLeaf(contractId: 'title', label: 'Hi').toWire(),
      );

      expect(result, isA<BoundaryOk<UiNode>>());
      final node = (result as BoundaryOk<UiNode>).value;
      expect(node, isA<TextLeaf>());
      expect((node as TextLeaf).label, 'Hi');
      expect(node.contractId, 'title');
    });

    test(
      'rejects malformed UI JSON through fromWire (BoundaryErr, no throw)',
      () {
        // Missing contractId.
        expect(
          decodeUiNode(const {'type': 'text', 'label': 'x'}),
          isA<BoundaryErr<UiNode>>(),
        );
        // Unknown discriminator.
        expect(
          decodeUiNode(const {'type': 'video', 'contractId': 'c'}),
          isA<BoundaryErr<UiNode>>(),
        );
        // Wrong-typed field.
        expect(
          decodeUiNode(const {'type': 'text', 'contractId': 'c', 'label': 3}),
          isA<BoundaryErr<UiNode>>(),
        );
        // A malformed nested child invalidates the whole container.
        expect(
          decodeUiNode(const {
            'type': 'container',
            'contractId': 'c',
            'children': <Object?>[
              {'type': 'text', 'contractId': 'x'},
            ],
          }),
          isA<BoundaryErr<UiNode>>(),
        );
      },
    );
  });

  group('zuraffa_ui v8 — contractId preserved into dispatch', () {
    test('dispatch stamps sourceContractId into the cascade baggage', () async {
      String? seenInRunner;
      final controller = ZfaController<_UiState, _UiState>(
        initialDomain: const _UiState(),
        initialUi: const _UiState(),
        runner: (intent, ctx) async {
          seenInRunner = ctx.baggage['sourceContractId'];
          return Result<Object?, AppFailure>.success(intent);
        },
      );

      final result = await controller.dispatch<_RenderIntent, Object>(
        _RenderIntent(const TextLeaf(contractId: 'title', label: 'Hi')),
        sourceContractId: 'title',
      );

      expect(result, isA<Success<Object?, AppFailure>>());
      expect(seenInRunner, 'title');
      controller.dispose();
    });
  });
}

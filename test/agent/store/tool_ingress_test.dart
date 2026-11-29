import 'package:test/test.dart';
import 'package:zuraffa/agent.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';

void main() {
  group('zero-trust tool ingress validates every argument bag', () {
    test('a valid bag decodes to the typed tool intent', () {
      final result = ProductLookupIntent.fromWire({'id': 'sku-1', 'limit': 5});

      expect(result.isOk, isTrue);
      expect(result.valueOrNull?.id, 'sku-1');
      expect(result.valueOrNull?.limit, 5);
    });

    test('a malformed bag answers FieldViolation feedback, never a crash', () {
      final result = ProductLookupIntent.fromWire({'id': 42});

      expect(result.isOk, isFalse);
      final violations = result.fold<List<FieldViolation>>(
        (_) => <FieldViolation>[],
        (error) => error.violations,
      );
      expect(violations, isNotEmpty);
      expect(violations.first.path, '/id');
    });

    test('the feedback renders as a model-readable message', () {
      final result = ProductLookupIntent.fromWire({'id': 42});

      final feedback = ToolIngress.feedback(result);

      expect(feedback, contains('/id'));
      expect(feedback, contains('expected'));
    });
  });
}

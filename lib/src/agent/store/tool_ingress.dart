import 'package:zorphy_annotation/zorphy_annotation.dart';

/// Validates one LLM tool-call argument bag at the zero-trust ingress
/// (issue #2256).
///
/// Every tool the agent exposes takes its arguments from a model, which is an
/// untrusted source: a malformed bag must become structured [FieldViolation]
/// feedback the model can correct, never a `TypeError`, a `CastError` or a
/// half-built intent. The decode is the intent's own generated `fromWire` —
/// the SAME trust boundary the wire transports use — so there is exactly one
/// definition of "well-formed arguments" per tool.
abstract final class ToolIngress {
  /// Decodes [args] through [decode], the intent's `fromWire`.
  static ZorphyBoundaryResult<I> validate<I>(
    Map<String, Object?> args,
    ZorphyBoundaryResult<I> Function(Map<String, Object?>) decode,
  ) => decode(args);

  /// Renders [result] as the feedback a model can act on.
  ///
  /// A success renders the empty string (nothing to correct); a failure
  /// renders one `path expected X but got Y` line per violation, which is the
  /// shape a model needs to repair its own arguments.
  static String feedback(ZorphyBoundaryResult<Object?> result) =>
      result.fold<String>(
        (_) => '',
        (error) => error.violations
            .map((v) => '${v.path} expected ${v.expected} but got ${v.actual}')
            .join('\n'),
      );
}

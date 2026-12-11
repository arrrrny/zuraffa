import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

void main() {
  group('ZfaSyncEntityReport', () {
    test('carries its outcome, delivered count and failure', () {
      final failure = AppFailure.network(message: 'down', code: 'test.down');
      final report = ZfaSyncEntityReport(
        'Listing',
        ZfaSyncOutcome.deferred,
        delivered: 0,
        failure: failure,
      );

      expect(report.entityType, 'Listing');
      expect(report.outcome, ZfaSyncOutcome.deferred);
      expect(report.delivered, 0);
      expect(report.failure, same(failure));
    });

    test('delivered defaults to zero', () {
      const report = ZfaSyncEntityReport('Listing', ZfaSyncOutcome.empty);

      expect(report.delivered, 0);
      expect(report.failure, isNull);
    });

    test('toString names the outcome and appends a failure when present', () {
      expect(
        const ZfaSyncEntityReport('Listing', ZfaSyncOutcome.flushed).toString(),
        'ZfaSyncEntityReport(Listing: ZfaSyncOutcome.flushed)',
      );
      expect(
        ZfaSyncEntityReport(
          'Listing',
          ZfaSyncOutcome.deferred,
          failure: AppFailure.network(message: 'down', code: 'test.down'),
        ).toString(),
        'ZfaSyncEntityReport(Listing: ZfaSyncOutcome.deferred, failure: down)',
      );
    });
  });

  group('ZfaSyncReport', () {
    ZfaSyncEntityReport flushed(String name, [int delivered = 1]) =>
        ZfaSyncEntityReport(name, ZfaSyncOutcome.flushed, delivered: delivered);

    test('ok is true for an empty report', () {
      expect(const ZfaSyncReport(<String, ZfaSyncEntityReport>{}).ok, isTrue);
    });

    test('ok is true when every outbox made progress', () {
      final report = ZfaSyncReport(<String, ZfaSyncEntityReport>{
        'Listing': flushed('Listing'),
        'Workout': const ZfaSyncEntityReport('Workout', ZfaSyncOutcome.empty),
      });

      expect(report.ok, isTrue);
    });

    test(
      'a conflict is a local decision, so it does not make the tick not-ok',
      () {
        final report = ZfaSyncReport(<String, ZfaSyncEntityReport>{
          'Listing': const ZfaSyncEntityReport(
            'Listing',
            ZfaSyncOutcome.conflicted,
          ),
        });

        expect(report.ok, isTrue);
      },
    );

    test('ok is false when any outbox was deferred', () {
      final report = ZfaSyncReport(<String, ZfaSyncEntityReport>{
        'Listing': flushed('Listing'),
        'Workout': const ZfaSyncEntityReport(
          'Workout',
          ZfaSyncOutcome.deferred,
        ),
      });

      expect(report.ok, isFalse);
    });

    test('delivered sums every entity report', () {
      final report = ZfaSyncReport(<String, ZfaSyncEntityReport>{
        'Listing': flushed('Listing', 3),
        'Workout': flushed('Workout', 4),
        'Offer': const ZfaSyncEntityReport('Offer', ZfaSyncOutcome.empty),
      });

      expect(report.delivered, 7);
    });

    test('delivered is zero for an empty report', () {
      expect(const ZfaSyncReport(<String, ZfaSyncEntityReport>{}).delivered, 0);
    });

    test('conflicts filters the conflicted entries', () {
      final report = ZfaSyncReport(<String, ZfaSyncEntityReport>{
        'Listing': flushed('Listing'),
        'Workout': const ZfaSyncEntityReport(
          'Workout',
          ZfaSyncOutcome.conflicted,
        ),
        'Offer': const ZfaSyncEntityReport('Offer', ZfaSyncOutcome.deferred),
      });

      expect(report.conflicts.single.entityType, 'Workout');
    });

    test('deferred filters the deferred entries', () {
      final report = ZfaSyncReport(<String, ZfaSyncEntityReport>{
        'Listing': flushed('Listing'),
        'Workout': const ZfaSyncEntityReport(
          'Workout',
          ZfaSyncOutcome.conflicted,
        ),
        'Offer': const ZfaSyncEntityReport('Offer', ZfaSyncOutcome.deferred),
      });

      expect(report.deferred.single.entityType, 'Offer');
    });

    test('entries is the map it was constructed with', () {
      final entries = <String, ZfaSyncEntityReport>{
        'Listing': flushed('Listing'),
      };

      expect(ZfaSyncReport(entries).entries, same(entries));
    });
  });
}

import 'package:finpilot/app/router_redirect.dart';
import 'package:finpilot/core/errors/data_failure.dart';
import 'package:finpilot/features/reconciliation/domain/reconciliation.dart';
import 'package:finpilot/shared/money/money.dart';
import 'package:finpilot/shared/validation/validators.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

void main() {
  group('Money.tryParseSigned', () {
    test('accepts plain, separated, prefixed and negative whole amounts', () {
      expect(Money.tryParseSigned('500'), const Money(500));
      expect(Money.tryParseSigned('125,000'), const Money(125000));
      expect(Money.tryParseSigned('-500'), const Money(-500));
      expect(Money.tryParseSigned('- 500'), const Money(-500));
      expect(Money.tryParseSigned('-2,500'), const Money(-2500));
      expect(Money.tryParseSigned('-RWF 5,000'), const Money(-5000));
      expect(Money.tryParseSigned('RWF -5,000'), const Money(-5000));
      expect(Money.tryParseSigned('rwf 5 000'), const Money(5000));
      expect(Money.tryParseSigned('  -7  '), const Money(-7));
      expect(Money.tryParseSigned('0'), Money.zero);
    });

    test('negative zero is just zero', () {
      expect(Money.tryParseSigned('-0'), Money.zero);
      expect(Money.tryParseSigned('-0')!.isNegative, isFalse);
    });

    test(
      'rejects decimals, a plus sign, doubled or trailing signs, and empty input',
      () {
        for (final bad in [
          '',
          ' ',
          '-',
          'RWF',
          '-RWF',
          '+500',
          '--5',
          '5-',
          '-RWF -5',
          '-12.5',
          '1e3',
          'abc',
          '5 -',
        ]) {
          expect(Money.tryParseSigned(bad), isNull, reason: 'input "$bad"');
        }
      },
    );

    test('rejects amounts too large to be safe, in either direction', () {
      expect(Money.tryParseSigned('1' * 16), isNull);
      expect(Money.tryParseSigned('-${'1' * 16}'), isNull);
      expect(
        Money.tryParseSigned('-${'9' * 15}'),
        const Money(-999999999999999),
      );
    });

    test('the unsigned parser still refuses negatives', () {
      expect(Money.tryParse('-500'), isNull);
    });

    test('format and parse round-trip for negative amounts', () {
      for (final v in [-1, -999, -123456789]) {
        expect(Money.tryParseSigned(Money(v).format()), Money(v));
      }
    });
  });

  group('Validators.signedAmount', () {
    test('accepts balances that may be negative and rejects the rest', () {
      expect(Validators.signedAmount('125,000'), isNull);
      expect(Validators.signedAmount('-2,500'), isNull);
      expect(Validators.signedAmount('0'), isNull);
      expect(Validators.signedAmount(''), isNotNull);
      expect(Validators.signedAmount(null), isNotNull);
      expect(Validators.signedAmount('12.5'), isNotNull);
      expect(Validators.signedAmount('abc'), isNotNull);
    });
  });

  group('ReconciliationPreview', () {
    test('reads the database row and knows whether it would adjust', () {
      final p = ReconciliationPreview.fromRow({
        'calculated_balance': 100000,
        'observed_balance': '125000',
        'difference': 25000.0,
      });
      expect(p.calculated, const Money(100000));
      expect(p.observed, const Money(125000));
      expect(p.difference, const Money(25000));
      expect(p.willAdjust, isTrue);
    });

    test('a zero difference does not adjust', () {
      final p = ReconciliationPreview.fromRow({
        'calculated_balance': 5,
        'observed_balance': 5,
        'difference': 0,
      });
      expect(p.willAdjust, isFalse);
    });

    test('negative values survive parsing', () {
      final p = ReconciliationPreview.fromRow({
        'calculated_balance': -500,
        'observed_balance': -2000,
        'difference': -1500,
      });
      expect(p.difference, const Money(-1500));
      expect(p.calculated.isNegative, isTrue);
    });
  });

  group('ReconciliationRun', () {
    Map<String, dynamic> row({
      String status = 'adjusted',
      String source = 'user_verified',
      String? reference = 'Bank app',
    }) => {
      'id': 'run-1',
      'calculated_balance': 100000,
      'observed_balance': 125000,
      'difference': 25000,
      'status': status,
      'source': source,
      'source_reference': reference,
      'created_at': '2026-12-01T09:30:00.123456+00:00',
    };

    test('reads every field', () {
      final r = ReconciliationRun.fromRow(row());
      expect(r.id, 'run-1');
      expect(r.calculated, const Money(100000));
      expect(r.observed, const Money(125000));
      expect(r.difference, const Money(25000));
      expect(r.status, ReconciliationStatus.adjusted);
      expect(r.sourceReference, 'Bank app');
      expect(r.createdAt.toUtc().hour, 9);
    });

    test('maps each status, and an unknown one safely to failed', () {
      expect(
        ReconciliationRun.fromRow(row(status: 'reconciled')).status,
        ReconciliationStatus.reconciled,
      );
      expect(
        ReconciliationRun.fromRow(row(status: 'review_required')).status,
        ReconciliationStatus.reviewRequired,
      );
      expect(
        ReconciliationRun.fromRow(row(status: 'something_new')).status,
        ReconciliationStatus.failed,
      );
    });

    test('sources have plain-language names and SMS is never one of them', () {
      expect(
        ReconciliationRun.fromRow(row(source: 'user_verified')).sourceLabel,
        'Checked by you',
      );
      expect(
        ReconciliationRun.fromRow(row(source: 'csv_statement')).sourceLabel,
        'Statement file',
      );
      expect(
        ReconciliationRun.fromRow(row(source: 'provider_api')).sourceLabel,
        'Connected provider',
      );
      expect(
        ReconciliationRun.fromRow(row(source: 'sms')).sourceLabel,
        'Other',
      );
    });

    test('a missing reference is null', () {
      expect(
        ReconciliationRun.fromRow(row(reference: null)).sourceReference,
        isNull,
      );
    });
  });

  group('database error codes', () {
    DataFailure fromServer(String message) =>
        mapDataError(sb.PostgrestException(message: message));

    test(
      'BALANCE_CHANGED has its own code so the screen can refresh the comparison',
      () {
        final f = fromServer('BALANCE_CHANGED');
        expect(f.code, DataFailureCode.balanceChanged);
        expect(f.message, isNot(contains('BALANCE_CHANGED')));
      },
    );

    test('the other reconciliation codes become plain validation messages', () {
      for (final code in [
        'EXPECTED_BALANCE_REQUIRED',
        'INVALID_RECONCILIATION_ARGUMENTS',
        'UNTRUSTED_RECONCILIATION_SOURCE',
      ]) {
        final f = fromServer(code);
        expect(f.code, DataFailureCode.validation, reason: code);
        expect(f.message, isNot(contains('_')), reason: code);
      }
    });
  });

  group('routes', () {
    test('build the account check locations', () {
      expect(Routes.reconcile('abc'), '/accounts/abc/reconcile');
      expect(Routes.reconciliations('abc'), '/accounts/abc/reconciliations');
    });

    test('signed-out people cannot reach them, signed-in people can', () {
      for (final loc in [
        '/accounts/abc/reconcile',
        '/accounts/abc/reconciliations',
      ]) {
        expect(
          computeRedirect(
            session: SessionStatus.signedOut,
            onboardingCompleted: null,
            location: loc,
          ),
          Routes.login,
          reason: loc,
        );
        expect(
          computeRedirect(
            session: SessionStatus.signedIn,
            onboardingCompleted: true,
            location: loc,
          ),
          isNull,
          reason: loc,
        );
        expect(
          computeRedirect(
            session: SessionStatus.signedIn,
            onboardingCompleted: false,
            location: loc,
          ),
          Routes.onboarding,
          reason: loc,
        );
      }
    });
  });
}

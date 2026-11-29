import 'package:finpilot/shared/money/money.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Money.format', () {
    test('groups thousands and prefixes the currency', () {
      expect(const Money(0).format(), 'RWF 0');
      expect(const Money(999).format(), 'RWF 999');
      expect(const Money(1000).format(), 'RWF 1,000');
      expect(const Money(1234567).format(), 'RWF 1,234,567');
    });

    test('puts the minus sign before the currency for overdrawn amounts', () {
      expect(const Money(-5000).format(), '-RWF 5,000');
      expect(const Money(-1).format(), '-RWF 1');
    });

    test('handles amounts beyond 32 bits exactly', () {
      expect(
        const Money(9007199254740993).format(),
        'RWF 9,007,199,254,740,993',
      );
    });
  });

  group('Money.tryParse', () {
    test('accepts plain, separated and prefixed whole amounts', () {
      expect(Money.tryParse('5000'), const Money(5000));
      expect(Money.tryParse('5,000'), const Money(5000));
      expect(Money.tryParse('5 000'), const Money(5000));
      expect(Money.tryParse('RWF 12,500'), const Money(12500));
      expect(Money.tryParse('  rwf1,000  '), const Money(1000));
      expect(Money.tryParse('0'), Money.zero);
    });

    test('rejects decimals, signs, letters and empty input', () {
      for (final bad in [
        '',
        '  ',
        '12.5',
        '12,5.0',
        '-100',
        '+100',
        'abc',
        '10 000 RWF',
        'RWF',
        '1e3',
      ]) {
        expect(Money.tryParse(bad), isNull, reason: 'input "$bad"');
      }
    });

    test('rejects amounts too large to be safe', () {
      expect(Money.tryParse('1' * 16), isNull);
      expect(Money.tryParse('9' * 15), const Money(999999999999999));
    });

    test('format and parse round-trip', () {
      for (final v in [0, 1, 999, 1000, 123456789]) {
        expect(Money.tryParse(Money(v).format()), Money(v));
      }
    });
  });

  group('Money arithmetic', () {
    test('adds, subtracts and negates without floating point', () {
      expect(const Money(100) + const Money(250), const Money(350));
      expect(const Money(100) - const Money(250), const Money(-150));
      expect(-const Money(100), const Money(-100));
      expect(const Money(-1).isNegative, isTrue);
      expect(Money.zero.isNegative, isFalse);
    });

    test('equal amounts are equal and ordered', () {
      expect(const Money(5), const Money(5));
      expect(const Money(5).hashCode, const Money(5).hashCode);
      expect(const Money(5).compareTo(const Money(9)), lessThan(0));
    });
  });
}

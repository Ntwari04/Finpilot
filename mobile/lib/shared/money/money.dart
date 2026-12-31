import 'package:intl/intl.dart';

/// An amount of Rwandan francs held as an integer, never a floating-point value.
///
/// RWF has no minor unit in everyday use, so the integer is whole francs. This matches the database, where
/// every amount is a `bigint`. Negative values are allowed because balances can be overdrawn.
class Money implements Comparable<Money> {
  const Money(this.amount);

  static const currencyCode = 'RWF';
  static const zero = Money(0);

  final int amount;

  bool get isNegative => amount < 0;
  bool get isPositive => amount > 0;

  Money operator +(Money other) => Money(amount + other.amount);
  Money operator -(Money other) => Money(amount - other.amount);
  Money operator -() => Money(-amount);

  static final NumberFormat _grouped = NumberFormat('#,##0', 'en');

  /// `RWF 1,234`, or `-RWF 1,234` when negative.
  String format() {
    final text = '$currencyCode ${_grouped.format(amount.abs())}';
    return isNegative ? '-$text' : text;
  }

  /// Parses what a person types: digits with optional thousands separators (`,` or spaces) and an optional
  /// leading `RWF`. Decimals are rejected because the franc has no decimal part here. Returns null if the
  /// text is not a whole, non-negative amount.
  static Money? tryParse(String input) {
    var text = input.trim().toUpperCase();
    if (text.startsWith(currencyCode)) {
      text = text.substring(currencyCode.length);
    }
    text = text.replaceAll(RegExp(r'[,\s]'), '');
    if (text.isEmpty || !RegExp(r'^\d{1,15}$').hasMatch(text)) return null;
    return Money(int.parse(text));
  }

  /// Like [tryParse] but also accepts a leading minus sign, for balances that can be overdrawn. The minus may
  /// come before or after an optional `RWF` prefix. Returns null for anything that is not a whole amount.
  static Money? tryParseSigned(String input) {
    var text = input.trim().toUpperCase();
    var negative = false;
    if (text.startsWith('-')) {
      negative = true;
      text = text.substring(1).trim();
    }
    if (text.startsWith(currencyCode)) {
      text = text.substring(currencyCode.length).trim();
    }
    if (text.startsWith('-')) {
      if (negative) return null; // a second minus sign
      negative = true;
      text = text.substring(1);
    }
    final magnitude = tryParse(text);
    if (magnitude == null) return null;
    return negative ? Money(-magnitude.amount) : magnitude;
  }

  @override
  int compareTo(Money other) => amount.compareTo(other.amount);

  @override
  bool operator ==(Object other) => other is Money && other.amount == amount;

  @override
  int get hashCode => amount.hashCode;

  @override
  String toString() => format();
}

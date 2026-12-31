import '../money/money.dart';

/// Form validators. Each returns an error message, or null when the value is acceptable.
/// Server-side rules remain authoritative; these only give quick feedback.
class Validators {
  Validators._();

  static final _email = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$');

  static String? email(String? value) {
    final v = value?.trim() ?? '';
    if (v.isEmpty) return 'Enter your email address.';
    if (v.length > 254 || !_email.hasMatch(v)) {
      return 'Enter a valid email address.';
    }
    return null;
  }

  /// Sign-in only checks presence; the server decides whether the password is right.
  static String? passwordPresent(String? value) {
    if ((value ?? '').isEmpty) return 'Enter your password.';
    return null;
  }

  static const minPasswordLength = 10;

  static String? newPassword(String? value) {
    final v = value ?? '';
    if (v.isEmpty) return 'Choose a password.';
    if (v.length < minPasswordLength) {
      return 'Use at least $minPasswordLength characters.';
    }
    if (v.trim().isEmpty) return 'The password cannot be only spaces.';
    return null;
  }

  static String? fullName(String? value) {
    final v = value?.trim() ?? '';
    if (v.isEmpty) return 'Enter your name.';
    if (v.length > 80) return 'Use 80 characters or fewer.';
    return null;
  }

  /// An amount that must be a whole number of francs greater than zero.
  static String? positiveAmount(String? value) {
    final amount = Money.tryParse(value ?? '');
    if (amount == null) {
      return 'Enter a whole amount in RWF, for example 5,000.';
    }
    if (amount.amount <= 0) return 'Enter an amount greater than zero.';
    return null;
  }

  /// Optional: a whole amount above zero.
  static String? creditLimit(String? value) {
    if ((value ?? '').trim().isEmpty) return null;
    final money = Money.tryParse(value!);
    return money == null || money.amount == 0
        ? 'Enter a whole amount above zero, or leave empty.'
        : null;
  }

  /// Optional: a day of the month.
  static String? dayOfMonth(String? value) {
    final text = (value ?? '').trim();
    if (text.isEmpty) return null;
    final day = int.tryParse(text);
    return day == null || day < 1 || day > 31
        ? 'Enter a day from 1 to 31, or leave empty.'
        : null;
  }

  /// An opening balance: a whole number of francs, zero allowed.
  static String? openingBalance(String? value) {
    if ((value ?? '').trim().isEmpty) return null; // blank means zero
    if (Money.tryParse(value!) == null) {
      return 'Enter a whole amount in RWF, for example 5,000.';
    }
    return null;
  }

  /// A balance that may be negative (an overdrawn account), as a whole number of francs.
  static String? signedAmount(String? value) {
    if (Money.tryParseSigned(value ?? '') == null) {
      return 'Enter the balance as a whole number of RWF, for example 125,000 or -2,500.';
    }
    return null;
  }

  static String? accountName(String? value) {
    final v = value?.trim() ?? '';
    if (v.isEmpty) return 'Enter a name for the account.';
    if (v.length > 80) return 'Use 80 characters or fewer.';
    return null;
  }

  static String? description(String? value) {
    if ((value ?? '').length > 500) return 'Use 500 characters or fewer.';
    return null;
  }

  static String? reason(String? value) {
    final v = value?.trim() ?? '';
    if (v.length < 3) return 'Enter a reason of at least 3 characters.';
    if (v.length > 200) return 'Use 200 characters or fewer.';
    return null;
  }
}

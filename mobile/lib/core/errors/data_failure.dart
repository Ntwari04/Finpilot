import 'dart:async';
import 'dart:io';

import 'package:supabase_flutter/supabase_flutter.dart' as sb;

enum DataFailureCode {
  network,
  readOnly,
  idempotencyReused,
  balanceChanged,
  notFound,
  validation,
  conflict,
  unknown,
}

/// A failure that is safe to show to the person using the app. Never carries server text.
class DataFailure implements Exception {
  const DataFailure(this.code, this.message);

  final DataFailureCode code;
  final String message;

  @override
  String toString() => 'DataFailure($code)';
}

/// Turns a Supabase / network exception into a [DataFailure].
///
/// The database raises errors whose message is a stable code (for example `ACCOUNT_ARCHIVED`). Those codes
/// are matched here and replaced with plain-language text; the raw message is never shown.
DataFailure mapDataError(Object error) {
  if (error is DataFailure) return error;

  if (error is SocketException ||
      error is TimeoutException ||
      error is sb.AuthRetryableFetchException) {
    return const DataFailure(
      DataFailureCode.network,
      'Cannot reach FinPilot. Check your connection and try again.',
    );
  }

  if (error is sb.PostgrestException) {
    final text = error.message;
    for (final entry in _known.entries) {
      if (text.contains(entry.key)) return entry.value;
    }
  }

  return const DataFailure(
    DataFailureCode.unknown,
    'Something went wrong. Please try again.',
  );
}

const _known = <String, DataFailure>{
  'ACCOUNT_DELETION_PENDING': DataFailure(
    DataFailureCode.readOnly,
    'Your account is scheduled for deletion and is read-only. Cancel the deletion to make changes.',
  ),
  'ACCOUNT_ARCHIVED': DataFailure(
    DataFailureCode.conflict,
    'That account is archived.',
  ),
  'ACCOUNT_NOT_FOUND_OR_NOT_OWNED': DataFailure(
    DataFailureCode.notFound,
    'That account could not be found.',
  ),
  'TRANSACTION_NOT_FOUND': DataFailure(
    DataFailureCode.notFound,
    'That entry could not be found.',
  ),
  'IDEMPOTENCY_KEY_REUSED': DataFailure(
    DataFailureCode.idempotencyReused,
    'This entry may already have been saved. Check Activity before trying again.',
  ),
  'DUPLICATE_SOURCE_REFERENCE': DataFailure(
    DataFailureCode.conflict,
    'That reference has already been used.',
  ),
  'BUDGET_OVER_ALLOCATED': DataFailure(
    DataFailureCode.validation,
    'That is more than is available to allocate this month.',
  ),
  'PLANNED_INCOME_REQUIRED': DataFailure(
    DataFailureCode.validation,
    'Enter the income you expect, as a whole number of RWF.',
  ),
  'INVALID_BUDGET_MODE': DataFailure(
    DataFailureCode.validation,
    'That budget mode is not available.',
  ),
  'INVALID_MONTH': DataFailure(DataFailureCode.validation, 'Choose a month.'),
  'CATEGORY_NOT_ALLOWED_FOR_TYPE': DataFailure(
    DataFailureCode.validation,
    'Transfers and balance adjustments do not have a category.',
  ),
  'IMPORT_HAS_INVALID_ROWS': DataFailure(
    DataFailureCode.validation,
    'Some rows cannot be imported. Review them and confirm to import the rest.',
  ),
  'IMPORT_TOO_MANY_ROWS': DataFailure(
    DataFailureCode.validation,
    'A file can have at most 2,000 rows. Split it and import the parts one at a time.',
  ),
  'IMPORT_EMPTY': DataFailure(
    DataFailureCode.validation,
    'There are no rows to import.',
  ),
  'BALANCE_CHANGED': DataFailure(
    DataFailureCode.balanceChanged,
    'Your account changed while you were checking. Review the new comparison.',
  ),
  'EXPECTED_BALANCE_REQUIRED': DataFailure(
    DataFailureCode.validation,
    'Review the comparison before confirming.',
  ),
  'INVALID_RECONCILIATION_ARGUMENTS': DataFailure(
    DataFailureCode.validation,
    'Enter the balance as a whole number of RWF.',
  ),
  'UNTRUSTED_RECONCILIATION_SOURCE': DataFailure(
    DataFailureCode.validation,
    'That source cannot be used to check a balance.',
  ),
  'TRANSFER_ALREADY_REVERSED': DataFailure(
    DataFailureCode.conflict,
    'This transfer has already been reversed.',
  ),
  'TRANSFER_NOT_FOUND': DataFailure(
    DataFailureCode.notFound,
    'That transfer could not be found.',
  ),
  'TRANSACTION_ALREADY_REVERSED': DataFailure(
    DataFailureCode.conflict,
    'This entry has already been reversed.',
  ),
  'TRANSACTION_TYPE_CANNOT_BE_REVERSED_HERE': DataFailure(
    DataFailureCode.validation,
    'This kind of entry cannot be reversed here.',
  ),
  'REVERSAL_REASON_REQUIRED': DataFailure(
    DataFailureCode.validation,
    'Enter a reason of at least 3 characters.',
  ),
  'INVALID_TRANSACTION_DATE': DataFailure(
    DataFailureCode.validation,
    'Choose a date between the year 2000 and tomorrow.',
  ),
  'INVALID_AMOUNT': DataFailure(
    DataFailureCode.validation,
    'Enter an amount greater than zero.',
  ),
  'INVALID_TRANSFER_ARGUMENTS': DataFailure(
    DataFailureCode.validation,
    'Enter an amount greater than zero.',
  ),
  'TRANSFER_ACCOUNTS_MUST_DIFFER': DataFailure(
    DataFailureCode.validation,
    'Choose two different accounts.',
  ),
  'CATEGORY_TYPE_MISMATCH': DataFailure(
    DataFailureCode.validation,
    'That category does not fit this kind of entry.',
  ),
  'CATEGORY_NOT_FOUND': DataFailure(
    DataFailureCode.validation,
    'That category could not be found.',
  ),
  'INPUT_TOO_LONG': DataFailure(
    DataFailureCode.validation,
    'One of the fields is too long.',
  ),
};

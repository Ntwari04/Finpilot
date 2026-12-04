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
  'SUGGESTION_NOT_FOUND': DataFailure(
    DataFailureCode.notFound,
    'That suggestion could not be found.',
  ),
  'SUGGESTION_ALREADY_DECIDED': DataFailure(
    DataFailureCode.conflict,
    'You have already decided on that suggestion.',
  ),
  'INVALID_DECISION': DataFailure(
    DataFailureCode.validation,
    'Choose approve or dismiss.',
  ),
  'INVALID_WEEK': DataFailure(
    DataFailureCode.validation,
    'Choose a week that has finished.',
  ),
  'INVALID_STATUS': DataFailure(
    DataFailureCode.validation,
    'That list is not available.',
  ),
  'INVALID_KIND': DataFailure(
    DataFailureCode.validation,
    'Choose spending or income.',
  ),
  'INVALID_LIMIT': DataFailure(
    DataFailureCode.validation,
    'That page of entries is not available.',
  ),
  'INVALID_RANGE': DataFailure(
    DataFailureCode.validation,
    'Choose between 1 and 24 months.',
  ),
  'INVALID_RECURRING_KIND': DataFailure(
    DataFailureCode.validation,
    'Choose whether this is a bill or income.',
  ),
  'INVALID_NAME': DataFailure(
    DataFailureCode.validation,
    'Enter a name of 1 to 80 characters.',
  ),
  'INVALID_FREQUENCY': DataFailure(
    DataFailureCode.validation,
    'Choose how often this repeats.',
  ),
  'INVALID_START_DATE': DataFailure(
    DataFailureCode.validation,
    'Choose a date within the last year or the next three years.',
  ),
  'INVALID_RECURRING_STATUS': DataFailure(
    DataFailureCode.validation,
    'That change is not available.',
  ),
  'RECURRING_ITEM_NOT_FOUND': DataFailure(
    DataFailureCode.notFound,
    'That schedule could not be found.',
  ),
  'RECURRING_CANCELLED': DataFailure(
    DataFailureCode.conflict,
    'This schedule was cancelled and cannot be changed. Add a new one instead.',
  ),
  'OCCURRENCE_NOT_FOUND': DataFailure(
    DataFailureCode.notFound,
    'That due date could not be found.',
  ),
  'OCCURRENCE_SKIPPED': DataFailure(
    DataFailureCode.conflict,
    'That due date was skipped. Bring it back to record a payment.',
  ),
  'OCCURRENCE_HAS_PAYMENTS': DataFailure(
    DataFailureCode.conflict,
    'A payment has been recorded for this one, so it cannot be skipped.',
  ),
  'INVALID_TARGET_DATE': DataFailure(
    DataFailureCode.validation,
    'Choose a target date from today up to fifty years ahead.',
  ),
  'INVALID_DATE': DataFailure(
    DataFailureCode.validation,
    'Choose a date that is not in the future.',
  ),
  'INVALID_CONTRIBUTION_KIND': DataFailure(
    DataFailureCode.validation,
    'That change is not available.',
  ),
  'INVALID_DUE_DAY': DataFailure(
    DataFailureCode.validation,
    'Enter a day of the month from 1 to 31.',
  ),
  'INVALID_LEAD_DAYS': DataFailure(
    DataFailureCode.validation,
    'Choose between 0 and 14 days ahead.',
  ),
  'INVALID_QUIET_HOURS': DataFailure(
    DataFailureCode.validation,
    'Quiet hours must start and end at different times.',
  ),
  'INVALID_TOKEN': DataFailure(
    DataFailureCode.validation,
    'This phone could not be set up for push messages.',
  ),
  'INVALID_PLATFORM': DataFailure(
    DataFailureCode.validation,
    'This phone could not be set up for push messages.',
  ),
  'NOTIFICATION_NOT_FOUND': DataFailure(
    DataFailureCode.notFound,
    'That reminder could not be found.',
  ),
  'DEBT_NOT_FOUND': DataFailure(
    DataFailureCode.notFound,
    'That debt could not be found.',
  ),
  'DEBT_ARCHIVED': DataFailure(
    DataFailureCode.conflict,
    'This debt is archived. Bring it back to change it.',
  ),
  'DEBT_OVERPAYMENT': DataFailure(
    DataFailureCode.validation,
    'The part that reduces the debt is more than is still owed.',
  ),
  'DEBT_BALANCE_BELOW_PAID': DataFailure(
    DataFailureCode.validation,
    'The starting balance cannot be less than what has already been paid off.',
  ),
  'TOO_MANY_DEBTS': DataFailure(
    DataFailureCode.validation,
    'You have reached the limit of 50 debts. Archive one you no longer need.',
  ),
  'GOAL_NOT_FOUND': DataFailure(
    DataFailureCode.notFound,
    'That goal could not be found.',
  ),
  'GOAL_ARCHIVED': DataFailure(
    DataFailureCode.conflict,
    'This goal is archived. Bring it back to change it.',
  ),
  'GOAL_INSUFFICIENT_SAVED': DataFailure(
    DataFailureCode.validation,
    'You cannot take out more than has been set aside for this goal.',
  ),
  'WITHDRAWAL_CANNOT_LINK_TRANSFER': DataFailure(
    DataFailureCode.validation,
    'Taking money out cannot be based on a transfer.',
  ),
  'GOAL_TRANSFER_REQUIRED': DataFailure(
    DataFailureCode.validation,
    'Only a transfer into an account can be used here.',
  ),
  'GOAL_TRANSFER_REVERSED': DataFailure(
    DataFailureCode.conflict,
    'That transfer was reversed, so it cannot be used.',
  ),
  'GOAL_TRANSFER_WRONG_ACCOUNT': DataFailure(
    DataFailureCode.validation,
    'That transfer went into a different account than the one this goal is kept in.',
  ),
  'GOAL_TRANSFER_OVER_ALLOCATED': DataFailure(
    DataFailureCode.validation,
    'That is more than is left of that transfer. Choose a smaller amount or another transfer.',
  ),
  'TOO_MANY_GOALS': DataFailure(
    DataFailureCode.validation,
    'You have reached the limit of 50 goals. Archive one you no longer need.',
  ),
  'TOO_MANY_RECURRING_ITEMS': DataFailure(
    DataFailureCode.validation,
    'You have reached the limit of 200 schedules. Cancel one you no longer need.',
  ),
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
  // Detected transactions. Keep these last: shorter codes would otherwise match inside longer ones above.
  'FEATURE_DISABLED': DataFailure(
    DataFailureCode.conflict,
    'This feature is not available yet.',
  ),
  'ALREADY_DECIDED': DataFailure(
    DataFailureCode.conflict,
    'You have already decided on that.',
  ),
  'NOT_FOUND': DataFailure(
    DataFailureCode.notFound,
    'That could not be found.',
  ),
};

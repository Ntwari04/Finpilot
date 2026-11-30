import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// Earliest date the database accepts (migration 006). Future dates are not offered at all.
final DateTime kEarliestEntryDate = DateTime(2000);

/// The timestamp to record for an entry on [day]: the current time if it is today, otherwise midday.
/// Midday keeps a past date on the same calendar day in any time zone.
DateTime entryTimestamp(DateTime day, {DateTime? now}) {
  final current = now ?? DateTime.now();
  final sameDay =
      day.year == current.year &&
      day.month == current.month &&
      day.day == current.day;
  return sameDay ? current : DateTime(day.year, day.month, day.day, 12);
}

/// A tappable date field that opens the date picker.
class EntryDateField extends StatelessWidget {
  const EntryDateField({
    super.key,
    required this.date,
    required this.onChanged,
  });

  final DateTime date;
  final ValueChanged<DateTime> onChanged;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () async {
        final today = DateTime.now();
        final picked = await showDatePicker(
          context: context,
          initialDate: date,
          firstDate: kEarliestEntryDate,
          lastDate: DateTime(today.year, today.month, today.day),
        );
        if (picked != null) onChanged(picked);
      },
      child: InputDecorator(
        decoration: const InputDecoration(
          labelText: 'Date',
          suffixIcon: Icon(Icons.calendar_today_outlined),
        ),
        child: Text(DateFormat.yMMMd().format(date)),
      ),
    );
  }
}

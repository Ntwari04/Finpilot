import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:csv/csv.dart';

import '../../../shared/money/money.dart';

/// Limits, mirrored by the database (which checks them again).
const kMaxCsvBytes = 2 * 1024 * 1024;
const kMaxImportRows = 2000;
const kMaxDescriptionLength = 500;
const kMaxReferenceLength = 100;

/// A problem with the file as a whole. The message is safe to show.
class CsvFileException implements Exception {
  const CsvFileException(this.message);

  final String message;

  @override
  String toString() => 'CsvFileException($message)';
}

/// SHA-256 of the file, used to recognise a file that was imported before.
String sha256Hex(Uint8List bytes) => sha256.convert(bytes).toString();

/// A parsed file: non-blank rows with trimmed cells, and each row's line number in the file (the header is
/// line 1) so errors can point at the right place.
class CsvDocument {
  const CsvDocument({required this.rows, required this.lineNumbers});

  final List<List<String>> rows;
  final List<int> lineNumbers;

  int get columnCount => rows.fold(0, (most, r) => math.max(most, r.length));
}

/// Decodes and parses [bytes] as a CSV file. The delimiter (comma, semicolon, tab ...) is detected.
CsvDocument parseCsvBytes(Uint8List bytes) {
  if (bytes.isEmpty) throw const CsvFileException('The file is empty.');
  if (bytes.length > kMaxCsvBytes) {
    throw const CsvFileException(
      'The file is larger than 2 MB. Split it into smaller files and import them one at a time.',
    );
  }
  if (bytes.contains(0)) {
    throw const CsvFileException(
      'This does not look like a CSV text file. Export your statement as CSV and try again.',
    );
  }

  String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    throw const CsvFileException(
      'The file is not UTF-8 text. In your spreadsheet app, save it as "CSV UTF-8" and try again.',
    );
  }
  if (text.startsWith('﻿')) text = text.substring(1);

  final List<List<dynamic>> raw;
  try {
    raw = Csv(skipEmptyLines: false).decode(text);
  } catch (_) {
    throw const CsvFileException('The file could not be read as CSV.');
  }

  final rows = <List<String>>[];
  final lines = <int>[];
  for (var i = 0; i < raw.length; i++) {
    final cells = raw[i].map((c) => c.toString().trim()).toList();
    if (cells.every((c) => c.isEmpty)) continue;
    rows.add(cells);
    lines.add(i + 1);
  }

  if (rows.isEmpty) throw const CsvFileException('The file has no rows.');
  if (rows.length > kMaxImportRows + 1) {
    throw const CsvFileException(
      'A file can have at most 2,000 rows. Split it into smaller files and import them one at a time.',
    );
  }
  final doc = CsvDocument(rows: rows, lineNumbers: lines);
  if (doc.columnCount < 2) {
    throw const CsvFileException(
      'Only one column was found. Check that the file is a CSV with a date and an amount.',
    );
  }
  return doc;
}

// ---------------------------------------------------------------------------------------------------------
// Mapping
// ---------------------------------------------------------------------------------------------------------

enum CsvDateFormat {
  yearMonthDay('2026-11-30 (year-month-day)'),
  dayMonthYear('30/11/2026 (day/month/year)'),
  monthDayYear('11/30/2026 (month/day/year)');

  const CsvDateFormat(this.label);

  final String label;
}

enum AmountLayout {
  /// One column; a minus sign (or brackets) means money out.
  oneColumn('One amount column (negative means money out)'),

  /// Separate columns for money in and money out.
  separateColumns('Separate money in and money out columns');

  const AmountLayout(this.label);

  final String label;
}

/// Which column holds what. Column numbers are zero-based.
class ColumnMapping {
  const ColumnMapping({
    required this.hasHeader,
    required this.dateColumn,
    required this.dateFormat,
    required this.layout,
    this.amountColumn,
    this.moneyInColumn,
    this.moneyOutColumn,
    this.descriptionColumn,
    this.referenceColumn,
  });

  final bool hasHeader;
  final int dateColumn;
  final CsvDateFormat dateFormat;
  final AmountLayout layout;
  final int? amountColumn;
  final int? moneyInColumn;
  final int? moneyOutColumn;
  final int? descriptionColumn;
  final int? referenceColumn;

  /// A problem with the choices themselves (not with any row), or null if they can be used.
  String? validate(int columnCount) {
    bool outOfRange(int? c) => c != null && (c < 0 || c >= columnCount);

    if (outOfRange(dateColumn)) return 'Choose the date column.';
    final roles = <String, int?>{'date': dateColumn};
    if (layout == AmountLayout.oneColumn) {
      if (amountColumn == null || outOfRange(amountColumn)) {
        return 'Choose the amount column.';
      }
      roles['amount'] = amountColumn;
    } else {
      if (moneyInColumn == null || outOfRange(moneyInColumn)) {
        return 'Choose the money in column.';
      }
      if (moneyOutColumn == null || outOfRange(moneyOutColumn)) {
        return 'Choose the money out column.';
      }
      roles['money in'] = moneyInColumn;
      roles['money out'] = moneyOutColumn;
    }
    if (outOfRange(descriptionColumn) || outOfRange(referenceColumn)) {
      return 'One of the chosen columns does not exist in this file.';
    }
    if (descriptionColumn != null) roles['description'] = descriptionColumn;
    if (referenceColumn != null) roles['reference'] = referenceColumn;

    final byColumn = <int, String>{};
    for (final entry in roles.entries) {
      final column = entry.value!;
      final existing = byColumn[column];
      if (existing != null) {
        return 'The same column cannot be both the $existing and the ${entry.key}.';
      }
      byColumn[column] = entry.key;
    }
    return null;
  }
}

List<String> _tokens(String name) => name
    .toLowerCase()
    .split(RegExp(r'[^a-z0-9]+'))
    .where((t) => t.isNotEmpty)
    .toList();

bool _hasAny(String name, List<String> words) {
  final tokens = _tokens(name);
  final joined = name.toLowerCase();
  return words.any(
    (w) => w.contains(' ') ? joined.contains(w) : tokens.contains(w),
  );
}

/// Best-guess mapping from the header names and sample values. The person can change every choice.
ColumnMapping guessMapping(CsvDocument doc, {DateTime? today}) {
  final now = today ?? DateTime.now();
  final first = doc.rows.first;

  bool looksLikeData(String cell) =>
      CsvDateFormat.values.any(
        (f) => parseDateText(cell, f, now).value != null,
      ) ||
      parseAmountText(cell).value != null;
  final hasHeader = !first.any((c) => c.isNotEmpty && looksLikeData(c));

  final header = hasHeader ? first : List<String>.filled(doc.columnCount, '');
  int? find(bool Function(String name) test) {
    for (var i = 0; i < header.length; i++) {
      if (test(header[i])) return i;
    }
    return null;
  }

  final dateColumn = find((n) => _hasAny(n, ['date', 'booked', 'posted'])) ?? 0;
  final moneyIn = find(
    (n) => _hasAny(n, [
      'credit',
      'deposit',
      'received',
      'money in',
      'paid in',
      'in',
    ]),
  );
  final moneyOut = find(
    (n) => _hasAny(n, [
      'debit',
      'withdrawal',
      'withdrawn',
      'spent',
      'money out',
      'paid out',
      'out',
    ]),
  );
  var amountColumn = find((n) => _hasAny(n, ['amount', 'value', 'sum']));
  final descriptionColumn = find(
    (n) => _hasAny(n, [
      'description',
      'narration',
      'details',
      'memo',
      'particulars',
      'remarks',
      'note',
      'narrative',
    ]),
  );
  final referenceColumn = find(
    (n) => _hasAny(n, [
      'reference',
      'ref',
      'id',
      'txn',
      'receipt',
      'transaction id',
      'transaction number',
    ]),
  );

  final separate =
      amountColumn == null &&
      moneyIn != null &&
      moneyOut != null &&
      moneyIn != moneyOut;

  if (amountColumn == null && !separate) {
    // Fall back to the first column after the date whose sample values read as amounts.
    final start = hasHeader ? 1 : 0;
    for (var c = 0; c < doc.columnCount && amountColumn == null; c++) {
      if (c == dateColumn) continue;
      final samples = doc.rows
          .skip(start)
          .take(5)
          .map((r) => c < r.length ? r[c] : '')
          .where((v) => v.isNotEmpty);
      if (samples.isNotEmpty &&
          samples.every((v) => parseAmountText(v).value != null)) {
        amountColumn = c;
      }
    }
  }

  // Date format: try each layout on the sample values and keep the one that reads the most of them. A few
  // junk rows therefore cannot flip the guess. Ties (such as 03/04/2026, which is valid both ways) go to
  // year-first, then day-first, then month-first.
  final samples = doc.rows
      .skip(hasHeader ? 1 : 0)
      .take(50)
      .map((r) => dateColumn < r.length ? r[dateColumn] : '')
      .where((v) => v.isNotEmpty)
      .toList();
  var format = CsvDateFormat.dayMonthYear;
  var best = 0;
  for (final candidate in [
    CsvDateFormat.yearMonthDay,
    CsvDateFormat.dayMonthYear,
    CsvDateFormat.monthDayYear,
  ]) {
    final reads = samples
        .where((v) => parseDateText(v, candidate, now).value != null)
        .length;
    if (reads > best) {
      best = reads;
      format = candidate;
    }
  }

  return ColumnMapping(
    hasHeader: hasHeader,
    dateColumn: dateColumn,
    dateFormat: format,
    layout: separate ? AmountLayout.separateColumns : AmountLayout.oneColumn,
    amountColumn: separate ? null : amountColumn,
    moneyInColumn: separate ? moneyIn : null,
    moneyOutColumn: separate ? moneyOut : null,
    descriptionColumn: descriptionColumn,
    referenceColumn: referenceColumn == dateColumn ? null : referenceColumn,
  );
}

// ---------------------------------------------------------------------------------------------------------
// Cell parsing
// ---------------------------------------------------------------------------------------------------------

/// Parses a date in the chosen layout. Any time of day after the date is ignored. Rejects impossible dates
/// (31/02), years before 2000, and dates after tomorrow.
({DateTime? value, String? error}) parseDateText(
  String input,
  CsvDateFormat format,
  DateTime today,
) {
  final text = input.trim().split(RegExp(r'[T ]')).first;
  if (text.isEmpty) return (value: null, error: 'The date is empty.');

  final RegExp pattern;
  switch (format) {
    case CsvDateFormat.yearMonthDay:
      pattern = RegExp(r'^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})$');
    case CsvDateFormat.dayMonthYear:
    case CsvDateFormat.monthDayYear:
      pattern = RegExp(r'^(\d{1,2})[-/.](\d{1,2})[-/.](\d{4})$');
  }
  final match = pattern.firstMatch(text);
  if (match == null) {
    return (value: null, error: '"$input" is not a date in the chosen format.');
  }
  final a = int.parse(match.group(1)!);
  final b = int.parse(match.group(2)!);
  final c = int.parse(match.group(3)!);
  final (year, month, day) = switch (format) {
    CsvDateFormat.yearMonthDay => (a, b, c),
    CsvDateFormat.dayMonthYear => (c, b, a),
    CsvDateFormat.monthDayYear => (c, a, b),
  };

  final date = DateTime(year, month, day);
  if (date.year != year || date.month != month || date.day != day) {
    return (value: null, error: '"$input" is not a real calendar date.');
  }
  if (year < 2000) {
    return (value: null, error: '"$input" is before the year 2000.');
  }
  final tomorrow = DateTime(
    today.year,
    today.month,
    today.day,
  ).add(const Duration(days: 1));
  if (date.isAfter(
    DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 23, 59, 59),
  )) {
    return (value: null, error: '"$input" is in the future.');
  }
  return (value: date, error: null);
}

final _plainNumber = RegExp(r'^\d+(\.\d+)?$');
final _commaThousands = RegExp(r'^\d{1,3}(,\d{3})+(\.\d+)?$');
final _spaceThousands = RegExp(r'^\d{1,3}( \d{3})+(\.\d+)?$');

/// Parses an amount of whole francs. Accepts thousands separators (comma or space), a leading or trailing
/// minus, brackets for negatives, an RWF/FRW prefix or suffix, and a zero-only fraction (`1,500.00`).
/// Rejects real decimals and European-style `1.234,50`, which cannot be told apart from other formats.
({int? value, String? error}) parseAmountText(String input) {
  var t = input.replaceAll('\u00A0', ' ').trim();
  if (t.isEmpty) return (value: null, error: 'The amount is empty.');

  String stripCurrency(String text) => text
      .replaceFirst(RegExp(r'^(RWF|FRW)\s*', caseSensitive: false), '')
      .replaceFirst(RegExp(r'\s*(RWF|FRW)$', caseSensitive: false), '')
      .trim();

  var negative = false;
  if (t.startsWith('(') && t.endsWith(')')) {
    negative = true;
    t = t.substring(1, t.length - 1).trim();
  }
  // The currency code can come before or after the sign ("RWF -500", "-RWF 500"), so strip it around the sign.
  t = stripCurrency(t);
  if (t.startsWith('-')) {
    if (negative) {
      return (value: null, error: '"$input" is not an amount we can read.');
    }
    negative = true;
    t = t.substring(1).trim();
  } else if (t.startsWith('+')) {
    t = t.substring(1).trim();
  }
  t = stripCurrency(t);
  if (t.endsWith('-')) {
    if (negative) {
      return (value: null, error: '"$input" is not an amount we can read.');
    }
    negative = true;
    t = t.substring(0, t.length - 1).trim();
  }

  if (!(_plainNumber.hasMatch(t) ||
      _commaThousands.hasMatch(t) ||
      _spaceThousands.hasMatch(t))) {
    return (
      value: null,
      error:
          '"$input" is not an amount we can read. Use whole francs, for example 5,000.',
    );
  }
  final dot = t.indexOf('.');
  if (dot != -1) {
    final fraction = t.substring(dot + 1);
    if (fraction.length >= 3) {
      // "1.000" is one franc in some formats and one thousand in others. Guessing wrong would be a
      // thousand-fold error, so refuse instead of guessing.
      return (
        value: null,
        error:
            '"$input" could mean different amounts depending on the number format. Remove the dot.',
      );
    }
    if (fraction.replaceAll('0', '').isNotEmpty) {
      return (
        value: null,
        error: '"$input" has decimals. Amounts must be whole francs.',
      );
    }
    t = t.substring(0, dot);
  }
  final digits = t.replaceAll(RegExp(r'[, ]'), '');
  if (digits.length > 15) return (value: null, error: '"$input" is too large.');
  final value = int.parse(digits);
  return (value: negative ? -value : value, error: null);
}

// ---------------------------------------------------------------------------------------------------------
// Rows
// ---------------------------------------------------------------------------------------------------------

enum ImportRowType {
  income('income'),
  expense('expense');

  const ImportRowType(this.dbValue);

  final String dbValue;
}

/// One row ready to send to the server.
class ImportRow {
  const ImportRow({
    required this.row,
    required this.date,
    required this.amount,
    required this.type,
    this.description,
    this.externalId,
  });

  /// Line number in the file.
  final int row;
  final DateTime date;

  /// Always positive; [type] says which way it moves.
  final Money amount;
  final ImportRowType type;
  final String? description;
  final String? externalId;

  String get isoDate =>
      '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  Map<String, Object?> toJson() => {
    'row': row,
    'date': isoDate,
    'amount': amount.amount,
    'type': type.dbValue,
    'description': description,
    'external_id': externalId,
  };
}

/// A row that cannot be imported, with the reason in plain language.
class RowIssue {
  const RowIssue(this.row, this.message);

  final int row;
  final String message;
}

class ParsedRows {
  const ParsedRows({required this.rows, required this.issues});

  final List<ImportRow> rows;
  final List<RowIssue> issues;

  Money get totalIn => rows
      .where((r) => r.type == ImportRowType.income)
      .fold(Money.zero, (s, r) => s + r.amount);
  Money get totalOut => rows
      .where((r) => r.type == ImportRowType.expense)
      .fold(Money.zero, (s, r) => s + r.amount);
}

/// Turns the file's rows into import rows using [mapping]. Every row either becomes an [ImportRow] or a
/// [RowIssue]; none is dropped silently.
ParsedRows parseRows(
  CsvDocument doc,
  ColumnMapping mapping, {
  DateTime? today,
}) {
  final now = today ?? DateTime.now();
  final rows = <ImportRow>[];
  final issues = <RowIssue>[];

  String cell(List<String> r, int? c) =>
      (c == null || c < 0 || c >= r.length) ? '' : r[c];

  for (var i = mapping.hasHeader ? 1 : 0; i < doc.rows.length; i++) {
    final r = doc.rows[i];
    final line = doc.lineNumbers[i];

    final date = parseDateText(
      cell(r, mapping.dateColumn),
      mapping.dateFormat,
      now,
    );
    if (date.value == null) {
      issues.add(RowIssue(line, date.error!));
      continue;
    }

    ImportRowType type;
    int magnitude;
    if (mapping.layout == AmountLayout.oneColumn) {
      final amount = parseAmountText(cell(r, mapping.amountColumn));
      if (amount.value == null) {
        issues.add(RowIssue(line, amount.error!));
        continue;
      }
      if (amount.value == 0) {
        issues.add(RowIssue(line, 'The amount is zero.'));
        continue;
      }
      type = amount.value! > 0 ? ImportRowType.income : ImportRowType.expense;
      magnitude = amount.value!.abs();
    } else {
      final inText = cell(r, mapping.moneyInColumn);
      final outText = cell(r, mapping.moneyOutColumn);
      var moneyIn = 0;
      var moneyOut = 0;
      String? problem;
      if (inText.isNotEmpty) {
        final p = parseAmountText(inText);
        if (p.value == null) {
          problem = 'Money in: ${p.error}';
        } else {
          moneyIn = p.value!.abs();
        }
      }
      if (problem == null && outText.isNotEmpty) {
        final p = parseAmountText(outText);
        if (p.value == null) {
          problem = 'Money out: ${p.error}';
        } else {
          moneyOut = p.value!.abs();
        }
      }
      if (problem != null) {
        issues.add(RowIssue(line, problem));
        continue;
      }
      if (moneyIn > 0 && moneyOut > 0) {
        issues.add(RowIssue(line, 'The row has both money in and money out.'));
        continue;
      }
      if (moneyIn == 0 && moneyOut == 0) {
        issues.add(RowIssue(line, 'The row has no amount.'));
        continue;
      }
      type = moneyIn > 0 ? ImportRowType.income : ImportRowType.expense;
      magnitude = moneyIn > 0 ? moneyIn : moneyOut;
    }

    final reference = cell(r, mapping.referenceColumn);
    if (reference.length > kMaxReferenceLength) {
      issues.add(
        RowIssue(
          line,
          'The reference is longer than $kMaxReferenceLength characters.',
        ),
      );
      continue;
    }

    var description = cell(r, mapping.descriptionColumn);
    if (description.length > kMaxDescriptionLength) {
      description = description.substring(0, kMaxDescriptionLength);
    }

    rows.add(
      ImportRow(
        row: line,
        date: date.value!,
        amount: Money(magnitude),
        type: type,
        description: description.isEmpty ? null : description,
        externalId: reference.isEmpty ? null : reference,
      ),
    );
  }
  return ParsedRows(rows: rows, issues: issues);
}

/// A small example shown to people who are not sure what the file should look like.
const kCsvExample =
    'Date,Description,Amount\n'
    '2026-11-01,Salary,500000\n'
    '2026-11-03,Market,-12500\n'
    '2026-11-05,Airtime,-2000\n';

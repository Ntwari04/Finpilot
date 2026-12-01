import 'dart:convert';
import 'dart:typed_data';

import 'package:finpilot/features/imports/domain/csv_import.dart';
import 'package:finpilot/shared/money/money.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));

final today = DateTime(2026, 12, 1);

CsvDocument doc(String csv) => parseCsvBytes(bytes(csv));

CsvFileException fileError(String csv) {
  try {
    doc(csv);
  } on CsvFileException catch (e) {
    return e;
  }
  fail('expected a CsvFileException');
}

void main() {
  group('parseCsvBytes', () {
    test('reads a simple comma file and trims cells', () {
      final d = doc('Date, Description ,Amount\n2026-11-01, Salary ,500000\n');
      expect(d.rows, [
        ['Date', 'Description', 'Amount'],
        ['2026-11-01', 'Salary', '500000'],
      ]);
      expect(d.lineNumbers, [1, 2]);
      expect(d.columnCount, 3);
    });

    test('detects semicolon and tab delimiters', () {
      expect(doc('Date;Amount\n2026-11-01;500\n').rows[1], [
        '2026-11-01',
        '500',
      ]);
      expect(doc('Date\tAmount\n2026-11-01\t500\n').rows[1], [
        '2026-11-01',
        '500',
      ]);
    });

    test('handles quoted fields with commas, quotes and line breaks', () {
      final d = doc(
        'Date,Description,Amount\n2026-11-01,"Market, Kigali ""Nyabugogo""",-500\n2026-11-02,"two\nlines",-100\n',
      );
      expect(d.rows[1][1], 'Market, Kigali "Nyabugogo"');
      expect(d.rows[2][1], 'two\nlines');
      expect(d.rows[2][2], '-100');
    });

    test('handles Windows line endings and a missing final newline', () {
      final d = doc('Date,Amount\r\n2026-11-01,500\r\n2026-11-02,600');
      expect(d.rows, hasLength(3));
      expect(d.rows[2], ['2026-11-02', '600']);
    });

    test('strips a UTF-8 byte-order mark, as spreadsheets add', () {
      final d = parseCsvBytes(
        Uint8List.fromList([
          0xEF,
          0xBB,
          0xBF,
          ...utf8.encode('Date,Amount\n2026-11-01,5\n'),
        ]),
      );
      expect(d.rows.first.first, 'Date');
    });

    test('drops blank lines but keeps the real line numbers of the rest', () {
      final d = doc(
        'Date,Amount\n\n2026-11-01,500\n,\n   ,  \n2026-11-02,600\n',
      );
      expect(d.rows, hasLength(3));
      expect(d.lineNumbers, [1, 3, 6]);
    });

    test('keeps non-English text intact', () {
      expect(
        doc('Date,Description\n2026-11-01,Café – Inyange ✓\n').rows[1][1],
        'Café – Inyange ✓',
      );
    });

    test(
      'rejects an empty file, binary data, non-UTF-8 text and a single column, each with a plain message',
      () {
        expect(fileError('').message, contains('empty'));
        expect(
          () => parseCsvBytes(Uint8List(0)),
          throwsA(isA<CsvFileException>()),
        );
        expect(
          () => parseCsvBytes(
            Uint8List.fromList([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00]),
          ),
          throwsA(
            isA<CsvFileException>().having(
              (e) => e.message,
              'message',
              contains('CSV text file'),
            ),
          ),
        );
        expect(
          () => parseCsvBytes(
            Uint8List.fromList([0x44, 0xE9, 0x62, 0x69, 0x74, 0x2C, 0x31]),
          ),
          throwsA(
            isA<CsvFileException>().having(
              (e) => e.message,
              'message',
              contains('UTF-8'),
            ),
          ),
        );
        expect(fileError('Amount\n500\n600\n').message, contains('one column'));
      },
    );

    test('rejects a file with only blank lines', () {
      expect(fileError('\n\n  \n').message, contains('no rows'));
    });

    test('rejects a file over 2 MB', () {
      final big = Uint8List(kMaxCsvBytes + 1)
        ..fillRange(0, kMaxCsvBytes + 1, 0x61);
      expect(
        () => parseCsvBytes(big),
        throwsA(
          isA<CsvFileException>().having(
            (e) => e.message,
            'message',
            contains('2 MB'),
          ),
        ),
      );
    });

    test('allows exactly 2,000 data rows and rejects 2,001', () {
      String file(int n) =>
          'Date,Amount\n${List.generate(n, (i) => '2026-11-01,${i + 1}').join('\n')}\n';
      expect(doc(file(kMaxImportRows)).rows, hasLength(kMaxImportRows + 1));
      expect(fileError(file(kMaxImportRows + 1)).message, contains('2,000'));
    });

    test('the file hash is stable and sensitive to every byte', () {
      final a = bytes('Date,Amount\n2026-11-01,500\n');
      final b = bytes('Date,Amount\n2026-11-01,501\n');
      expect(sha256Hex(a), sha256Hex(bytes('Date,Amount\n2026-11-01,500\n')));
      expect(sha256Hex(a), isNot(sha256Hex(b)));
      expect(sha256Hex(a), matches(RegExp(r'^[0-9a-f]{64}$')));
    });
  });

  group('parseAmountText', () {
    int? ok(String s) {
      final r = parseAmountText(s);
      expect(r.error, isNull, reason: 'input "$s"');
      return r.value;
    }

    test('reads whole amounts in the common spellings', () {
      expect(ok('5000'), 5000);
      expect(ok('5,000'), 5000);
      expect(ok('1,234,567'), 1234567);
      expect(ok('1 234 567'), 1234567);
      expect(ok('1 234 567'), 1234567);
      expect(ok(' 7 '), 7);
      expect(ok('0'), 0);
    });

    test('reads signs, brackets and currency codes', () {
      expect(ok('-500'), -500);
      expect(ok('- 500'), -500);
      expect(ok('+500'), 500);
      expect(ok('(500)'), -500);
      expect(ok('500-'), -500);
      expect(ok('RWF 5,000'), 5000);
      expect(ok('5,000 RWF'), 5000);
      expect(ok('-RWF 500'), -500);
      expect(ok('frw 1,000'), 1000);
      expect(ok('(RWF 2,500)'), -2500);
    });

    test('accepts a zero fraction of one or two digits', () {
      expect(ok('1500.00'), 1500);
      expect(ok('1,500.00'), 1500);
      expect(ok('1500.0'), 1500);
      expect(ok('-12,000.00'), -12000);
    });

    String? error(String s) {
      final r = parseAmountText(s);
      expect(r.value, isNull, reason: 'input "$s" should not parse');
      expect(r.error, isNotNull);
      return r.error;
    }

    test('refuses real decimals', () {
      expect(error('12.5'), contains('decimals'));
      expect(error('1,234.50'), contains('decimals'));
      expect(error('0.01'), contains('decimals'));
    });

    test(
      'refuses formats that could be read two ways, rather than guess a thousand-fold error',
      () {
        expect(error('1.000'), contains('different amounts'));
        expect(error('1.000.000'), isNotNull);
        expect(error('1.234,50'), isNotNull);
        expect(error('12,50'), isNotNull);
        expect(error('1.234'), isNotNull);
        expect(error('1,000,00'), isNotNull);
        expect(error('1,2345'), isNotNull);
      },
    );

    test('refuses junk, doubled signs and values that are too large', () {
      for (final bad in [
        '',
        '  ',
        'abc',
        '--5',
        '(-5)',
        '5--',
        '1e3',
        '5 5',
        'RWF',
        '-',
        '()',
        '12a',
      ]) {
        error(bad);
      }
      expect(error('1${'0' * 15}'), contains('too large'));
      expect(ok('9' * 15), int.parse('9' * 15));
    });
  });

  group('parseDateText', () {
    DateTime? date(String s, CsvDateFormat f) {
      final r = parseDateText(s, f, today);
      expect(r.error, isNull, reason: 'input "$s"');
      return r.value;
    }

    String? error(String s, CsvDateFormat f) {
      final r = parseDateText(s, f, today);
      expect(r.value, isNull, reason: 'input "$s" should not parse');
      return r.error;
    }

    test('year-month-day with several separators and a time of day', () {
      const f = CsvDateFormat.yearMonthDay;
      expect(date('2026-11-30', f), DateTime(2026, 11, 30));
      expect(date('2026/11/30', f), DateTime(2026, 11, 30));
      expect(date('2026.1.3', f), DateTime(2026, 1, 3));
      expect(date('2026-11-30 14:05:00', f), DateTime(2026, 11, 30));
      expect(date('2026-11-30T14:05:00Z', f), DateTime(2026, 11, 30));
    });

    test(
      'day-first and month-first give different dates for the same text',
      () {
        expect(
          date('03/04/2026', CsvDateFormat.dayMonthYear),
          DateTime(2026, 4, 3),
        );
        expect(
          date('03/04/2026', CsvDateFormat.monthDayYear),
          DateTime(2026, 3, 4),
        );
        expect(
          date('30-11-2026', CsvDateFormat.dayMonthYear),
          DateTime(2026, 11, 30),
        );
        expect(
          date('11/30/2026', CsvDateFormat.monthDayYear),
          DateTime(2026, 11, 30),
        );
      },
    );

    test('rejects dates that do not exist, including leap-year cases', () {
      expect(
        error('31/02/2026', CsvDateFormat.dayMonthYear),
        contains('real calendar date'),
      );
      expect(
        error('29/02/2025', CsvDateFormat.dayMonthYear),
        contains('real calendar date'),
      );
      expect(
        date('29/02/2024', CsvDateFormat.dayMonthYear),
        DateTime(2024, 2, 29),
      );
      expect(error('2026-13-01', CsvDateFormat.yearMonthDay), isNotNull);
      expect(error('2026-00-10', CsvDateFormat.yearMonthDay), isNotNull);
      expect(error('2026-11-00', CsvDateFormat.yearMonthDay), isNotNull);
    });

    test(
      'rejects the wrong layout, two-digit years, empty text, and years before 2000',
      () {
        expect(
          error('2026-11-30', CsvDateFormat.dayMonthYear),
          contains('not a date in the chosen format'),
        );
        expect(error('30/11/26', CsvDateFormat.dayMonthYear), isNotNull);
        expect(error('', CsvDateFormat.yearMonthDay), contains('empty'));
        expect(error('yesterday', CsvDateFormat.yearMonthDay), isNotNull);
        expect(
          error('31/12/1999', CsvDateFormat.dayMonthYear),
          contains('before the year 2000'),
        );
        expect(
          date('01/01/2000', CsvDateFormat.dayMonthYear),
          DateTime(2000, 1, 1),
        );
      },
    );

    test('allows today and tomorrow but not later', () {
      expect(
        date('2026-12-01', CsvDateFormat.yearMonthDay),
        DateTime(2026, 12, 1),
      );
      expect(
        date('2026-12-02', CsvDateFormat.yearMonthDay),
        DateTime(2026, 12, 2),
      );
      expect(
        error('2026-12-03', CsvDateFormat.yearMonthDay),
        contains('future'),
      );
    });
  });

  group('guessMapping', () {
    test('finds date, amount and description from ordinary headers', () {
      final m = guessMapping(
        doc(
          'Date,Description,Amount\n2026-11-01,Salary,500000\n2026-11-03,Market,-12500\n',
        ),
        today: today,
      );
      expect(m.hasHeader, isTrue);
      expect(m.dateColumn, 0);
      expect(m.descriptionColumn, 1);
      expect(m.amountColumn, 2);
      expect(m.layout, AmountLayout.oneColumn);
      expect(m.dateFormat, CsvDateFormat.yearMonthDay);
      expect(m.validate(3), isNull);
    });

    test('recognises separate debit and credit columns', () {
      final m = guessMapping(
        doc(
          'Transaction Date,Narration,Debit,Credit,Balance\n01/11/2026,Salary,,500000,500000\n03/11/2026,Market,12500,,487500\n',
        ),
        today: today,
      );
      expect(m.layout, AmountLayout.separateColumns);
      expect(m.moneyInColumn, 3);
      expect(m.moneyOutColumn, 2);
      expect(m.descriptionColumn, 1);
      expect(m.dateColumn, 0);
      expect(m.amountColumn, isNull);
    });

    test(
      'picks the bank reference column by whole-word match, not by accident',
      () {
        final m = guessMapping(
          doc(
            'Date,Paid in,Paid out,Details,Transaction ID\n01/11/2026,500,,Salary,T1\n',
          ),
          today: today,
        );
        expect(m.referenceColumn, 4);
        expect(m.moneyInColumn, 1);
        expect(m.moneyOutColumn, 2);
      },
    );

    test(
      'guesses day-first when a first number exceeds 12, month-first when a second does',
      () {
        expect(
          guessMapping(
            doc('Date,Amount\n25/11/2026,5\n03/12/2026,6\n'),
            today: today,
          ).dateFormat,
          CsvDateFormat.dayMonthYear,
        );
        expect(
          guessMapping(
            doc('Date,Amount\n11/25/2026,5\n10/03/2026,6\n'),
            today: today,
          ).dateFormat,
          CsvDateFormat.monthDayYear,
        );
      },
    );

    test('defaults to day-first when the dates are ambiguous', () {
      expect(
        guessMapping(
          doc('Date,Amount\n03/04/2026,5\n05/06/2026,6\n'),
          today: today,
        ).dateFormat,
        CsvDateFormat.dayMonthYear,
      );
    });

    test('a few junk rows do not flip the date-format guess', () {
      final junk = List.generate(5, (i) => 'soon,$i').join('\n');
      expect(
        guessMapping(
          doc('Date,Amount\n2026-11-01,5\n2026-11-02,6\n$junk\n'),
          today: today,
        ).dateFormat,
        CsvDateFormat.yearMonthDay,
      );
      expect(
        guessMapping(
          doc('Date,Amount\n25/11/2026,5\n26/11/2026,6\nTOTAL,11\n'),
          today: today,
        ).dateFormat,
        CsvDateFormat.dayMonthYear,
      );
      expect(
        guessMapping(
          doc('Date,Amount\n11/25/2026,5\n11/26/2026,6\nTOTAL,11\n'),
          today: today,
        ).dateFormat,
        CsvDateFormat.monthDayYear,
      );
    });

    test('dates with a time of day are still recognised as year-first', () {
      expect(
        guessMapping(
          doc('Date,Amount\n2026-11-01 08:30:00,5\n2026-11-02T09:00:00,6\n'),
          today: today,
        ).dateFormat,
        CsvDateFormat.yearMonthDay,
      );
    });

    test('a file of only unreadable dates falls back to day-first', () {
      expect(
        guessMapping(
          doc('Date,Amount\nsoon,5\nlater,6\n'),
          today: today,
        ).dateFormat,
        CsvDateFormat.dayMonthYear,
      );
    });

    test(
      'detects a file with no header row and finds the amount column from the values',
      () {
        final m = guessMapping(
          doc('2026-11-01,Salary,500000\n2026-11-03,Market,-12500\n'),
          today: today,
        );
        expect(m.hasHeader, isFalse);
        expect(m.dateColumn, 0);
        expect(m.amountColumn, 2);
      },
    );

    test('a header row is not mistaken for data', () {
      expect(
        guessMapping(
          doc('Booked,Memo,Value\n2026-11-01,x,5\n'),
          today: today,
        ).hasHeader,
        isTrue,
      );
    });
  });

  group('ColumnMapping.validate', () {
    ColumnMapping m({
      int date = 0,
      AmountLayout layout = AmountLayout.oneColumn,
      int? amount = 1,
      int? inCol,
      int? outCol,
      int? desc,
      int? ref,
    }) => ColumnMapping(
      hasHeader: true,
      dateColumn: date,
      dateFormat: CsvDateFormat.yearMonthDay,
      layout: layout,
      amountColumn: amount,
      moneyInColumn: inCol,
      moneyOutColumn: outCol,
      descriptionColumn: desc,
      referenceColumn: ref,
    );

    test(
      'accepts a complete one-column mapping and a complete two-column mapping',
      () {
        expect(m().validate(3), isNull);
        expect(
          m(
            layout: AmountLayout.separateColumns,
            amount: null,
            inCol: 1,
            outCol: 2,
          ).validate(3),
          isNull,
        );
      },
    );

    test('requires the amount column(s)', () {
      expect(m(amount: null).validate(3), contains('amount column'));
      expect(
        m(
          layout: AmountLayout.separateColumns,
          amount: null,
          inCol: 1,
        ).validate(4),
        contains('money out'),
      );
      expect(
        m(
          layout: AmountLayout.separateColumns,
          amount: null,
          outCol: 1,
        ).validate(4),
        contains('money in'),
      );
    });

    test('refuses one column doing two jobs', () {
      expect(m(amount: 0).validate(3), contains('same column'));
      expect(m(desc: 1).validate(3), contains('same column'));
      expect(
        m(
          layout: AmountLayout.separateColumns,
          amount: null,
          inCol: 1,
          outCol: 1,
        ).validate(3),
        contains('same column'),
      );
    });

    test('refuses columns that are not in the file', () {
      expect(m(amount: 5).validate(3), isNotNull);
      expect(m(date: 4).validate(3), contains('date column'));
      expect(m(desc: 9).validate(3), isNotNull);
    });
  });

  group('parseRows', () {
    ParsedRows parse(String csv, ColumnMapping? mapping) {
      final d = doc(csv);
      return parseRows(
        d,
        mapping ?? guessMapping(d, today: today),
        today: today,
      );
    }

    test(
      'one signed column: positive is income, negative is expense, with file line numbers',
      () {
        final p = parse(
          'Date,Description,Amount\n2026-11-01,Salary,500000\n\n2026-11-03,Market,-12500\n',
          null,
        );
        expect(p.issues, isEmpty);
        expect(p.rows, hasLength(2));
        expect(p.rows[0].row, 2);
        expect(p.rows[0].type, ImportRowType.income);
        expect(p.rows[0].amount, const Money(500000));
        expect(p.rows[1].row, 4, reason: 'the blank line 3 still counts');
        expect(p.rows[1].type, ImportRowType.expense);
        expect(
          p.rows[1].amount,
          const Money(12500),
          reason: 'the amount itself is always positive',
        );
        expect(p.totalIn, const Money(500000));
        expect(p.totalOut, const Money(12500));
      },
    );

    test('separate columns choose the side by which one is filled', () {
      final p = parse(
        'Date,Narration,Debit,Credit\n01/11/2026,Salary,,"500,000"\n03/11/2026,Market,"12,500",\n',
        null,
      );
      expect(p.issues, isEmpty);
      expect(p.rows.map((r) => r.type), [
        ImportRowType.income,
        ImportRowType.expense,
      ]);
      expect(p.rows.map((r) => r.amount.amount), [500000, 12500]);
      expect(p.rows.first.date, DateTime(2026, 11, 1));
    });

    test('a minus sign in a money-out column is tolerated', () {
      final p = parse('Date,Debit,Credit\n01/11/2026,-500,\n', null);
      expect(p.rows.single.type, ImportRowType.expense);
      expect(p.rows.single.amount.amount, 500);
    });

    test(
      'every bad row becomes an issue with its line number and reason, none is dropped silently',
      () {
        const csv =
            'Date,Description,Amount\n'
            '2026-11-01,ok,100\n' //          2 ok
            '2026-02-31,bad date,100\n' //    3
            '2026-11-02,zero,0\n' //          4
            '2026-11-03,words,abc\n' //       5
            '2026-11-04,decimals,12.5\n' //   6
            ',missing date,100\n' //          7
            '2026-11-05,ambiguous,1.000\n' // 8
            '2026-11-06,ok too,-50\n'; //     9
        final p = parse(csv, null);
        expect(p.rows.map((r) => r.row), [2, 9]);
        expect(p.issues.map((i) => i.row), [3, 4, 5, 6, 7, 8]);
        expect(p.issues[0].message, contains('real calendar date'));
        expect(p.issues[1].message, contains('zero'));
        expect(p.issues[3].message, contains('decimals'));
        expect(p.issues[4].message, contains('date is empty'));
        expect(p.issues[5].message, contains('different amounts'));
        expect(
          p.rows.length + p.issues.length,
          8,
          reason: 'every data row is accounted for',
        );
      },
    );

    test('both money in and money out, or neither, is an issue', () {
      final p = parse(
        'Date,Debit,Credit\n01/11/2026,5,5\n02/11/2026,,\n03/11/2026,x,\n',
        null,
      );
      expect(p.rows, isEmpty);
      expect(p.issues[0].message, contains('both money in and money out'));
      expect(p.issues[1].message, contains('no amount'));
      expect(p.issues[2].message, startsWith('Money out'));
    });

    test('bank references are kept, and an over-long one is an issue', () {
      final p = parse(
        'Date,Amount,Reference\n2026-11-01,5,TXN-1\n2026-11-02,6,${'x' * 101}\n2026-11-03,7,\n',
        null,
      );
      expect(p.rows.map((r) => r.externalId), ['TXN-1', null]);
      expect(p.issues.single.row, 3);
      expect(p.issues.single.message, contains('reference'));
    });

    test(
      'descriptions are trimmed, empty ones become null, over-long ones are cut to 500',
      () {
        final p = parse(
          'Date,Description,Amount\n2026-11-01,  Lunch  ,-5\n2026-11-02,,-6\n2026-11-03,${'y' * 600},-7\n',
          null,
        );
        expect(p.rows[0].description, 'Lunch');
        expect(p.rows[1].description, isNull);
        expect(p.rows[2].description, hasLength(kMaxDescriptionLength));
      },
    );

    test('a file without a header row has its first row imported', () {
      final d = doc('2026-11-01,Salary,500\n2026-11-02,Rent,-200\n');
      final p = parseRows(d, guessMapping(d, today: today), today: today);
      expect(p.rows, hasLength(2));
      expect(p.rows.first.row, 1);
    });

    test(
      'a header the person says is not a header makes the first row an issue instead of data',
      () {
        final d = doc('Date,Amount\n2026-11-01,5\n');
        final asData = ColumnMapping(
          hasHeader: false,
          dateColumn: 0,
          dateFormat: CsvDateFormat.yearMonthDay,
          layout: AmountLayout.oneColumn,
          amountColumn: 1,
        );
        final p = parseRows(d, asData, today: today);
        expect(p.rows, hasLength(1));
        expect(
          p.issues.single.row,
          1,
          reason: 'the header line is reported, not hidden',
        );
      },
    );

    test('the wrong date format is reported row by row', () {
      final d = doc('Date,Amount\n25/11/2026,5\n');
      final p = parseRows(
        d,
        const ColumnMapping(
          hasHeader: true,
          dateColumn: 0,
          dateFormat: CsvDateFormat.monthDayYear,
          layout: AmountLayout.oneColumn,
          amountColumn: 1,
        ),
        today: today,
      );
      expect(p.rows, isEmpty);
      expect(p.issues.single.message, contains('real calendar date'));
    });

    test(
      'JSON for the server has the expected shape, with a zero-padded ISO date and a positive amount',
      () {
        final p = parse(
          'Date,Description,Amount,Reference\n2026-01-05,Fee,-1500,T-9\n',
          null,
        );
        expect(p.rows.single.toJson(), {
          'row': 2,
          'date': '2026-01-05',
          'amount': 1500,
          'type': 'expense',
          'description': 'Fee',
          'external_id': 'T-9',
        });
      },
    );

    test(
      'real-world statement: semicolons, thousands separators, quoted descriptions, bank ids',
      () {
        const csv =
            'Booking date;Details;Money out;Money in;Ref\n'
            '01/11/2026;"Salary; November";;"1 500 000";S-1\n'
            '02/11/2026;Rent;"250 000";;S-2\n'
            '03/11/2026;"Mobile money, MTN";"5,000";;S-3\n';
        final p = parse(csv, null);
        expect(p.issues, isEmpty);
        expect(p.rows.map((r) => (r.type, r.amount.amount, r.externalId)), [
          (ImportRowType.income, 1500000, 'S-1'),
          (ImportRowType.expense, 250000, 'S-2'),
          (ImportRowType.expense, 5000, 'S-3'),
        ]);
        expect(p.rows.first.description, 'Salary; November');
      },
    );
  });
}

import '../../../shared/money/money.dart';

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? num.parse(value).toInt();
  return 0;
}

DateTime _date(Object? value) {
  final parts = (value as String).split('-');
  return DateTime(
    int.parse(parts[0]),
    int.parse(parts[1]),
    int.parse(parts[2].substring(0, 2)),
  );
}

/// What kind of statement a finding is, so the person can tell fact from forecast.
enum FindingLabel {
  /// Recorded in the ledger: what happened.
  actual('actual'),

  /// Scheduled or expected, not money received or paid.
  forecast('forecast'),

  /// Something that may be a mistake and needs the person to look.
  check('check'),

  /// A limit of the data: the review may be incomplete.
  uncertain('uncertain');

  const FindingLabel(this.dbValue);

  final String dbValue;

  static FindingLabel fromDb(String? value) => FindingLabel.values.firstWhere(
    (l) => l.dbValue == value,
    orElse: () => FindingLabel.uncertain,
  );
}

/// The records a finding rests on.
class Evidence {
  const Evidence({required this.kind, required this.count});

  /// entries, occurrences, debts, categories or none.
  final String kind;
  final int count;

  /// "Based on 3 entries." or null when there is nothing to point at.
  String? get description {
    if (count <= 0) return null;
    final noun = switch (kind) {
      'entries' => count == 1 ? 'entry' : 'entries',
      'occurrences' => count == 1 ? 'scheduled item' : 'scheduled items',
      'debts' => count == 1 ? 'debt' : 'debts',
      'categories' => count == 1 ? 'category' : 'categories',
      _ => null,
    };
    return noun == null ? null : 'Based on $count $noun.';
  }
}

class Finding {
  const Finding({
    required this.kind,
    required this.label,
    required this.text,
    required this.amount,
    required this.evidence,
  });

  final String kind;
  final FindingLabel label;

  /// The sentence, written by the database from its own figures.
  final String text;
  final Money? amount;
  final Evidence evidence;

  factory Finding.fromJson(Map<String, dynamic> json) {
    final e = Map<String, dynamic>.from((json['evidence'] as Map?) ?? const {});
    return Finding(
      kind: json['kind'] as String,
      label: FindingLabel.fromDb(json['label'] as String?),
      text: json['text'] as String,
      amount: json['amount'] == null ? null : Money(_asInt(json['amount'])),
      evidence: Evidence(
        kind: (e['kind'] as String?) ?? 'none',
        count: _asInt(e['count']),
      ),
    );
  }
}

class WeeklyReview {
  const WeeklyReview({
    required this.weekStart,
    required this.weekEnd,
    required this.title,
    required this.isLatest,
    required this.previousWeekStart,
    required this.nextWeekStart,
    required this.dataThrough,
    required this.entryCount,
    required this.findings,
  });

  final DateTime weekStart;
  final DateTime weekEnd;
  final String title;
  final bool isLatest;
  final DateTime previousWeekStart;

  /// Null when this is the latest finished week.
  final DateTime? nextWeekStart;

  /// The date of the most recent entry, or null if nothing is recorded.
  final DateTime? dataThrough;
  final int entryCount;
  final List<Finding> findings;

  List<Finding> withLabel(FindingLabel label) => [
    for (final f in findings)
      if (f.label == label) f,
  ];

  factory WeeklyReview.fromJson(Map<String, dynamic> json) => WeeklyReview(
    weekStart: _date(json['week_start']),
    weekEnd: _date(json['week_end']),
    title: json['title'] as String,
    isLatest: json['is_latest'] == true,
    previousWeekStart: _date(json['previous_week_start']),
    nextWeekStart: json['next_week_start'] == null
        ? null
        : _date(json['next_week_start']),
    dataThrough: json['data_through'] == null
        ? null
        : _date(json['data_through']),
    entryCount: _asInt(json['entry_count']),
    findings: [
      for (final f in (json['findings'] as List? ?? const []))
        Finding.fromJson(Map<String, dynamic>.from(f as Map)),
    ],
  );
}

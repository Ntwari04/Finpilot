import '../../../shared/money/money.dart';
import 'weekly_review.dart';

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? num.parse(value).toInt();
  return 0;
}

enum SuggestionStatus {
  pending('pending'),
  approved('approved'),
  dismissed('dismissed'),
  expired('expired');

  const SuggestionStatus(this.dbValue);

  final String dbValue;

  static SuggestionStatus fromDb(String? value) =>
      SuggestionStatus.values.firstWhere(
        (s) => s.dbValue == value,
        orElse: () => SuggestionStatus.pending,
      );
}

/// What happened when the person decided.
enum DecisionResult {
  approved,
  dismissed,

  /// The entry was categorised or reversed in the meantime, so nothing was changed.
  expired,
}

/// The entry a suggestion is about.
class SuggestedEntry {
  const SuggestedEntry({
    required this.id,
    required this.description,
    required this.transactionType,
    required this.amount,
    required this.date,
    required this.accountName,
  });

  final String id;
  final String? description;
  final String transactionType;
  final Money amount;
  final DateTime date;
  final String accountName;

  bool get isIncome =>
      transactionType == 'income' || transactionType == 'interest';
}

/// A proposal from the AI Manager. It changes nothing until the person approves it.
class AiSuggestion {
  const AiSuggestion({
    required this.id,
    required this.status,
    required this.entry,
    required this.suggestedCategoryId,
    required this.suggestedCategoryName,
    required this.confidence,
    required this.reason,
    required this.evidenceCount,
    required this.isStale,
    this.appliedCategoryName,
    this.decidedAt,
  });

  final String id;
  final SuggestionStatus status;
  final SuggestedEntry entry;
  final String suggestedCategoryId;
  final String suggestedCategoryName;

  /// 0 to 100, from the database.
  final int confidence;
  final String reason;
  final int evidenceCount;

  /// The entry has been categorised or reversed since, so this no longer applies.
  final bool isStale;
  final String? appliedCategoryName;
  final DateTime? decidedAt;

  /// Plain words for the number, so it is never shown as a promise.
  String get confidenceText => confidence >= 80
      ? 'Quite sure ($confidence%)'
      : confidence >= 65
      ? 'Fairly sure ($confidence%)'
      : 'Not very sure ($confidence%)';

  factory AiSuggestion.fromJson(Map<String, dynamic> json) {
    final t = Map<String, dynamic>.from(json['transaction'] as Map);
    return AiSuggestion(
      id: json['id'] as String,
      status: SuggestionStatus.fromDb(json['status'] as String?),
      entry: SuggestedEntry(
        id: t['id'] as String,
        description: t['description'] as String?,
        transactionType: t['transaction_type'] as String,
        amount: Money(_asInt(t['amount'])),
        date: DateTime.parse(t['transaction_date'] as String).toLocal(),
        accountName: (t['account_name'] as String?) ?? '',
      ),
      suggestedCategoryId: json['suggested_category_id'] as String,
      suggestedCategoryName: (json['suggested_category_name'] as String?) ?? '',
      confidence: _asInt(json['confidence']),
      reason: (json['reason'] as String?) ?? '',
      evidenceCount: ((json['evidence_ids'] as List?) ?? const []).length,
      isStale: json['is_stale'] == true,
      appliedCategoryName: json['applied_category_name'] as String?,
      decidedAt: json['decided_at'] == null
          ? null
          : DateTime.parse(json['decided_at'] as String).toLocal(),
    );
  }
}

abstract class AiRepository {
  /// The review for the week starting on [weekStart] (any day in it), or the latest finished week when null.
  /// Read-only: it changes nothing.
  Future<WeeklyReview> weeklyReview(DateTime? weekStart);

  /// Looks for new suggestions and returns how many were created. Changes no entries.
  Future<int> findSuggestions();

  Future<List<AiSuggestion>> suggestions(SuggestionStatus status);

  /// Approving applies [categoryId] (or the suggested category) as the entry's category, exactly as if the person
  /// had chosen it by hand. Dismissing changes nothing.
  Future<DecisionResult> decide({
    required String suggestionId,
    required bool approve,
    String? categoryId,
  });
}

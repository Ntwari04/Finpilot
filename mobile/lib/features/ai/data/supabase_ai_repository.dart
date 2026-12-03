import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../../../core/errors/data_failure.dart';
import '../domain/ai_suggestion.dart';
import '../domain/weekly_review.dart';

class SupabaseAiRepository implements AiRepository {
  SupabaseAiRepository(this._client);

  final sb.SupabaseClient _client;

  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } catch (e) {
      throw mapDataError(e);
    }
  }

  @override
  Future<WeeklyReview> weeklyReview(DateTime? weekStart) => _guard(() async {
    final result = await _client.rpc(
      'get_weekly_review',
      params: {
        'p_week_start': weekStart == null
            ? null
            : '${weekStart.year.toString().padLeft(4, '0')}-${weekStart.month.toString().padLeft(2, '0')}-${weekStart.day.toString().padLeft(2, '0')}',
      },
    );
    return WeeklyReview.fromJson(Map<String, dynamic>.from(result as Map));
  });

  @override
  Future<int> findSuggestions() => _guard(() async {
    final result = await _client.rpc('suggest_categories');
    return (result as num).toInt();
  });

  @override
  Future<List<AiSuggestion>> suggestions(SuggestionStatus status) =>
      _guard(() async {
        final result = await _client.rpc(
          'get_ai_suggestions',
          params: {'p_status': status.dbValue},
        );
        return [
          for (final s in (result as List))
            AiSuggestion.fromJson(Map<String, dynamic>.from(s as Map)),
        ];
      });

  @override
  Future<DecisionResult> decide({
    required String suggestionId,
    required bool approve,
    String? categoryId,
  }) => _guard(() async {
    final result = await _client.rpc(
      'decide_ai_suggestion',
      params: {
        'p_suggestion_id': suggestionId,
        'p_decision': approve ? 'approve' : 'dismiss',
        'p_category_id': approve ? categoryId : null,
      },
    );
    return switch (result as String) {
      'approved' => DecisionResult.approved,
      'expired' => DecisionResult.expired,
      _ => DecisionResult.dismissed,
    };
  });
}

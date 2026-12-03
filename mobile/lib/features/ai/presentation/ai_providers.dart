import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/presentation/auth_providers.dart';
import '../domain/ai_suggestion.dart';
import '../domain/weekly_review.dart';

/// Supplied in `main()` (real Supabase) or by tests (fakes).
final aiRepositoryProvider = Provider<AiRepository>(
  (ref) => throw UnimplementedError('aiRepositoryProvider must be overridden'),
);

/// The weekly review for the week containing the date, or the latest finished week when null.
final weeklyReviewProvider = FutureProvider.autoDispose
    .family<WeeklyReview?, DateTime?>((ref, weekStart) async {
      final user = await ref.watch(authUserProvider.future);
      if (user == null) return null;
      return ref.watch(aiRepositoryProvider).weeklyReview(weekStart);
    });

final aiSuggestionsProvider = FutureProvider.autoDispose
    .family<List<AiSuggestion>, SuggestionStatus>((ref, status) async {
      final user = await ref.watch(authUserProvider.future);
      if (user == null) return const [];
      return ref.watch(aiRepositoryProvider).suggestions(status);
    });

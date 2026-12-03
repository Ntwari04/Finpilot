import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/presentation/auth_providers.dart';
import '../domain/ai_suggestion.dart';

/// Supplied in `main()` (real Supabase) or by tests (fakes).
final aiRepositoryProvider = Provider<AiRepository>(
  (ref) => throw UnimplementedError('aiRepositoryProvider must be overridden'),
);

final aiSuggestionsProvider = FutureProvider.autoDispose
    .family<List<AiSuggestion>, SuggestionStatus>((ref, status) async {
      final user = await ref.watch(authUserProvider.future);
      if (user == null) return const [];
      return ref.watch(aiRepositoryProvider).suggestions(status);
    });

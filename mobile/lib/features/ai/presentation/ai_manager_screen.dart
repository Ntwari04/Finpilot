import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../app/router_redirect.dart';
import '../../../core/errors/data_failure.dart';
import '../../budgets/presentation/plan_tab.dart' show refreshBudgets;
import '../../profile/presentation/profile_providers.dart';
import '../../reports/presentation/reports_providers.dart';
import '../../transactions/domain/ledger.dart';
import '../../transactions/presentation/transactions_providers.dart';
import '../domain/ai_suggestion.dart';
import 'ai_providers.dart';
import '../../../shared/widgets/finance_art.dart';
import '../../../shared/widgets/states.dart';
import '../../../shared/widgets/surfaces.dart';
import '../../../shared/widgets/safe_padding.dart';

/// The AI Manager (UI-023) and its approval centre (UI-028).
/// It only suggests. Nothing changes until the person approves, and approving can only set an entry's category,
/// the same thing they can do by hand. It never moves money.
class AiManagerScreen extends ConsumerStatefulWidget {
  const AiManagerScreen({super.key});

  @override
  ConsumerState<AiManagerScreen> createState() => _AiManagerScreenState();
}

class _AiManagerScreenState extends ConsumerState<AiManagerScreen> {
  SuggestionStatus _status = SuggestionStatus.pending;
  bool _busy = false;

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  void _refresh() {
    for (final s in SuggestionStatus.values) {
      ref.invalidate(aiSuggestionsProvider(s));
    }
  }

  Future<void> _find() async {
    setState(() => _busy = true);
    try {
      final n = await ref.read(aiRepositoryProvider).findSuggestions();
      _refresh();
      _say(
        n == 0
            ? 'No new suggestions.'
            : n == 1
            ? 'Found 1 new suggestion.'
            : 'Found $n new suggestions.',
      );
    } on DataFailure catch (e) {
      _say(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _decide(
    AiSuggestion s, {
    required bool approve,
    String? categoryId,
  }) async {
    setState(() => _busy = true);
    try {
      final result = await ref
          .read(aiRepositoryProvider)
          .decide(suggestionId: s.id, approve: approve, categoryId: categoryId);
      _refresh();
      if (result == DecisionResult.approved) {
        invalidateLedger(ref);
        refreshBudgets(ref);
        ref.invalidate(monthReportProvider);
      }
      _say(switch (result) {
        DecisionResult.approved => 'Category updated.',
        DecisionResult.dismissed => 'Dismissed. Nothing was changed.',
        DecisionResult.expired =>
          'That entry has changed since, so nothing was changed.',
      });
    } on DataFailure catch (e) {
      _say(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _chooseAnother(AiSuggestion s) async {
    ref.invalidate(categoriesProvider);
    final List<Category> all;
    try {
      all = await ref.read(categoriesProvider.future);
    } catch (_) {
      _say(
        'Categories could not be loaded. Check your connection and try again.',
      );
      return;
    }
    if (!mounted) return;
    final wanted = s.entry.isIncome
        ? CategoryKind.income
        : CategoryKind.expense;
    final options = [
      for (final c in all)
        if (c.kind == wanted && c.id != s.suggestedCategoryId) c,
    ];
    final choice = await showDialog<Category>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Choose a category'),
        children: [
          for (final c in options)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(c),
              child: Text(c.name),
            ),
        ],
      ),
    );
    if (choice == null) return;
    await _decide(s, approve: true, categoryId: choice.id);
  }

  @override
  Widget build(BuildContext context) {
    final readOnly = ref.watch(readOnlyProvider);
    final list = ref.watch(aiSuggestionsProvider(_status));
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('AI Manager')),
      body: RefreshIndicator(
        onRefresh: () async {
          _refresh();
          try {
            await ref.read(aiSuggestionsProvider(_status).future);
          } catch (_) {
            // The error state is shown by the screen itself.
          }
        },
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(
            16,
            8,
            16,
            32,
          ).plusBottomInset(context),
          children: [
            Card(
              child: ListTile(
                leading: const IconBubble(Icons.event_note_outlined),
                title: const Text('Weekly review'),
                subtitle: const Text(
                  'What happened last week and what is coming up, with the records behind it.',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push(Routes.weeklyReview),
              ),
            ),
            const SizedBox(height: 8),
            GlowCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const IconBubble(Icons.auto_awesome_outlined),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Suggestions only',
                          style: theme.textTheme.titleLarge,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'The AI Manager never moves money and never changes an entry on its own. '
                    'It looks at how you put similar entries in categories before and suggests the same. '
                    'Nothing happens until you approve, and you can choose a different category.',
                  ),
                  const SizedBox(height: 12),
                  FilledButton.tonal(
                    onPressed: (_busy || readOnly) ? null : _find,
                    child: const Text('Look for suggestions'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            SegmentedButton<SuggestionStatus>(
              segments: const [
                ButtonSegment(
                  value: SuggestionStatus.pending,
                  label: Text('To review'),
                ),
                ButtonSegment(
                  value: SuggestionStatus.approved,
                  label: Text('Approved'),
                ),
                ButtonSegment(
                  value: SuggestionStatus.dismissed,
                  label: Text('Dismissed'),
                ),
              ],
              selected: {_status},
              onSelectionChanged: (v) => setState(() => _status = v.first),
            ),
            const SizedBox(height: 12),
            list.when(
              loading: () => const Center(
                child: CircularProgressIndicator(
                  semanticsLabel: 'Loading suggestions',
                ),
              ),
              error: (_, _) => Column(
                children: [
                  const Text('Suggestions could not be loaded.'),
                  TextButton(
                    onPressed: () => ref.invalidate(aiSuggestionsProvider),
                    child: const Text('Try again'),
                  ),
                ],
              ),
              data: (items) {
                if (items.isEmpty) {
                  return EmptyState(art: FinanceArtKind.shield, switch (_status) {
                    SuggestionStatus.pending =>
                      'Nothing to review. Tap "Look for suggestions" to check your entries.',
                    SuggestionStatus.approved => 'Nothing approved yet.',
                    _ => 'Nothing dismissed.',
                  });
                }
                return Column(
                  children: [
                    for (final s in items)
                      _SuggestionCard(
                        suggestion: s,
                        busy: _busy,
                        readOnly: readOnly,
                        onApprove: () => _decide(s, approve: true),
                        onChoose: () => _chooseAnother(s),
                        onDismiss: () => _decide(s, approve: false),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _SuggestionCard extends StatelessWidget {
  const _SuggestionCard({
    required this.suggestion,
    required this.busy,
    required this.readOnly,
    required this.onApprove,
    required this.onChoose,
    required this.onDismiss,
  });

  final AiSuggestion suggestion;
  final bool busy;
  final bool readOnly;
  final VoidCallback onApprove;
  final VoidCallback onChoose;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final s = suggestion;
    final theme = Theme.of(context);
    final e = s.entry;
    final title = (e.description ?? '').trim().isEmpty
        ? 'Entry'
        : e.description!.trim();
    final disabled = busy || readOnly;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(title, style: theme.textTheme.titleMedium),
                ),
                Text(e.amount.format()),
              ],
            ),
            Text(
              '${e.accountName}, ${DateFormat.MMMd().format(e.date)}',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            if (s.status == SuggestionStatus.pending) ...[
              Text(
                'Suggestion: ${s.suggestedCategoryName}',
                style: theme.textTheme.labelLarge,
              ),
              Text(s.confidenceText),
              const SizedBox(height: 4),
              Text(s.reason),
              Text(
                s.evidenceCount == 1
                    ? 'Based on 1 earlier entry.'
                    : 'Based on ${s.evidenceCount} earlier entries.',
                style: theme.textTheme.bodySmall,
              ),
              if (s.isStale) ...[
                const SizedBox(height: 8),
                Text(
                  'This entry has changed since, so this suggestion no longer applies.',
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ],
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  if (!s.isStale)
                    FilledButton(
                      onPressed: disabled ? null : onApprove,
                      child: Text('Put in ${s.suggestedCategoryName}'),
                    ),
                  if (!s.isStale)
                    OutlinedButton(
                      onPressed: disabled ? null : onChoose,
                      child: const Text('Choose another'),
                    ),
                  TextButton(
                    onPressed: disabled ? null : onDismiss,
                    child: const Text('Dismiss'),
                  ),
                ],
              ),
            ] else if (s.status == SuggestionStatus.approved)
              Text(
                'Put in ${s.appliedCategoryName ?? s.suggestedCategoryName}.',
              )
            else
              Text(
                s.status == SuggestionStatus.dismissed
                    ? 'You dismissed this. Nothing was changed.'
                    : 'No longer applies.',
              ),
          ],
        ),
      ),
    );
  }
}

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/presentation/auth_providers.dart';
import '../../budgets/domain/budget.dart' show firstOfMonth;
import '../domain/report.dart';

/// Supplied in `main()` (real Supabase) or by tests (fakes).
final reportsRepositoryProvider = Provider<ReportsRepository>(
  (ref) =>
      throw UnimplementedError('reportsRepositoryProvider must be overridden'),
);

/// The month shown on the Reports screen, always the first day of a month.
class ReportMonthNotifier extends Notifier<DateTime> {
  @override
  DateTime build() => firstOfMonth(DateTime.now());

  void previous() => state = DateTime(state.year, state.month - 1);
  void next() => state = DateTime(state.year, state.month + 1);
}

final reportMonthProvider = NotifierProvider<ReportMonthNotifier, DateTime>(
  ReportMonthNotifier.new,
);

const trendMonths = 6;

final monthReportProvider = FutureProvider.autoDispose
    .family<MonthReport?, DateTime>((ref, month) async {
      final user = await ref.watch(authUserProvider.future);
      if (user == null) return null;
      return ref.watch(reportsRepositoryProvider).month(month);
    });

final trendProvider = FutureProvider.autoDispose<List<TrendPoint>>((ref) async {
  final user = await ref.watch(authUserProvider.future);
  if (user == null) return const [];
  return ref.watch(reportsRepositoryProvider).trend(trendMonths);
});

/// Which line of which month: a null [categoryId] is the uncategorised line.
typedef ReportLineKey = ({DateTime month, ReportKind kind, String? categoryId});

final reportEntriesProvider = FutureProvider.autoDispose
    .family<ReportEntries, ReportLineKey>((ref, key) {
      return ref
          .watch(reportsRepositoryProvider)
          .entries(
            month: key.month,
            kind: key.kind,
            categoryId: key.categoryId,
          );
    });

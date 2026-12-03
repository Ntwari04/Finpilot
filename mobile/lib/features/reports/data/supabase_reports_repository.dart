import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../../../core/errors/data_failure.dart';
import '../domain/report.dart';

class SupabaseReportsRepository implements ReportsRepository {
  SupabaseReportsRepository(this._client);

  final sb.SupabaseClient _client;

  static String _date(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-01';

  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } catch (e) {
      throw mapDataError(e);
    }
  }

  @override
  Future<MonthReport> month(DateTime month) => _guard(() async {
    final result = await _client.rpc(
      'get_month_report',
      params: {'p_month': _date(month)},
    );
    return MonthReport.fromJson(Map<String, dynamic>.from(result as Map));
  });

  @override
  Future<List<TrendPoint>> trend(int months) => _guard(() async {
    final result = await _client.rpc(
      'get_monthly_trend',
      params: {'p_months': months},
    );
    return [
      for (final p in (result as List))
        TrendPoint.fromJson(Map<String, dynamic>.from(p as Map)),
    ];
  });

  @override
  Future<ReportEntries> entries({
    required DateTime month,
    required ReportKind kind,
    required String? categoryId,
  }) => _guard(() async {
    final result = await _client.rpc(
      'get_report_transactions',
      params: {
        'p_month': _date(month),
        'p_kind': kind.dbValue,
        'p_category_id': categoryId,
        'p_limit': reportEntryLimit,
        'p_offset': 0,
      },
    );
    return ReportEntries.fromJson(Map<String, dynamic>.from(result as Map));
  });
}

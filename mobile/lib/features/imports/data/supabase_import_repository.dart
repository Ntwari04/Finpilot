import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../../../core/errors/data_failure.dart';
import '../domain/csv_import.dart';
import '../domain/import_models.dart';

class SupabaseImportRepository implements ImportRepository {
  SupabaseImportRepository(this._client);

  final sb.SupabaseClient _client;

  static const _batchColumns =
      'id, file_name, total_rows, imported_count, duplicate_count, rejected_count, created_at';

  Future<ImportReport> _call({
    required String operationId,
    required String accountId,
    required String fileName,
    required String fileHash,
    required List<ImportRow> rows,
    required bool allowPartial,
    required bool dryRun,
  }) async {
    try {
      final result = await _client.rpc(
        'import_csv_batch',
        params: {
          'p_operation_id': operationId,
          'p_account_id': accountId,
          'p_file_name': fileName,
          'p_file_hash': fileHash,
          'p_rows': [for (final r in rows) r.toJson()],
          'p_allow_partial': allowPartial,
          'p_dry_run': dryRun,
        },
      );
      return ImportReport.fromJson(Map<String, dynamic>.from(result as Map));
    } catch (e) {
      throw mapDataError(e);
    }
  }

  // A dry run is never recorded, so its operation id is irrelevant; a throwaway one keeps the call valid.
  static const _dryRunOperationId = '00000000-0000-4000-8000-000000000000';

  @override
  Future<ImportReport> dryRun({
    required String accountId,
    required String fileName,
    required String fileHash,
    required List<ImportRow> rows,
  }) => _call(
    operationId: _dryRunOperationId,
    accountId: accountId,
    fileName: fileName,
    fileHash: fileHash,
    rows: rows,
    allowPartial: true,
    dryRun: true,
  );

  @override
  Future<ImportReport> commit({
    required String operationId,
    required String accountId,
    required String fileName,
    required String fileHash,
    required List<ImportRow> rows,
    required bool allowPartial,
  }) => _call(
    operationId: operationId,
    accountId: accountId,
    fileName: fileName,
    fileHash: fileHash,
    rows: rows,
    allowPartial: allowPartial,
    dryRun: false,
  );

  @override
  Future<List<ImportBatch>> history(String accountId) async {
    try {
      final rows = await _client
          .from('import_batches')
          .select(_batchColumns)
          .eq('account_id', accountId)
          .order('created_at', ascending: false)
          .limit(100);
      return rows.map(ImportBatch.fromRow).toList();
    } catch (e) {
      throw mapDataError(e);
    }
  }

  @override
  Future<ImportBatch?> previousImport({
    required String accountId,
    required String fileHash,
  }) async {
    try {
      final rows = await _client
          .from('import_batches')
          .select(_batchColumns)
          .eq('account_id', accountId)
          .eq('file_hash', fileHash)
          .order('created_at', ascending: false)
          .limit(1);
      return rows.isEmpty ? null : ImportBatch.fromRow(rows.first);
    } catch (e) {
      throw mapDataError(e);
    }
  }
}

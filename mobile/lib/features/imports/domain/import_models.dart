import 'csv_import.dart';

/// A row the server refused, with a stable reason code.
class RejectedRow {
  const RejectedRow({required this.row, required this.reason});

  final int row;
  final String reason;

  String get message => switch (reason) {
    'invalid_amount' => 'The amount is not valid.',
    'invalid_type' => 'The kind of transaction is not valid.',
    'invalid_date' => 'The date is not valid.',
    'description_too_long' => 'The description is too long.',
    'external_id_too_long' => 'The reference is too long.',
    _ => 'The row could not be read.',
  };
}

/// What an import did (or, for a dry run, would do).
class ImportReport {
  const ImportReport({
    required this.dryRun,
    required this.imported,
    required this.duplicates,
    required this.rejected,
    this.batchId,
  });

  final bool dryRun;

  /// Rows imported, or for a dry run the rows that would be.
  final int imported;

  /// Line numbers of rows skipped because the same transaction is already in the account.
  final List<int> duplicates;
  final List<RejectedRow> rejected;
  final String? batchId;

  factory ImportReport.fromJson(Map<String, dynamic> json) => ImportReport(
    dryRun: json['dry_run'] as bool? ?? false,
    imported: _asInt(json['imported']),
    duplicates: [
      for (final d in (json['duplicates'] as List? ?? const [])) _asInt(d),
    ],
    rejected: [
      for (final r in (json['rejected'] as List? ?? const []))
        RejectedRow(
          row: _asInt((r as Map)['row']),
          reason: (r['reason'] as String?) ?? '',
        ),
    ],
    batchId: json['batch_id'] as String?,
  );
}

/// One completed import, kept as history.
class ImportBatch {
  const ImportBatch({
    required this.id,
    required this.fileName,
    required this.totalRows,
    required this.importedCount,
    required this.duplicateCount,
    required this.rejectedCount,
    required this.createdAt,
  });

  final String id;
  final String fileName;
  final int totalRows;
  final int importedCount;
  final int duplicateCount;
  final int rejectedCount;
  final DateTime createdAt;

  factory ImportBatch.fromRow(Map<String, dynamic> row) => ImportBatch(
    id: row['id'] as String,
    fileName: (row['file_name'] as String?) ?? '',
    totalRows: _asInt(row['total_rows']),
    importedCount: _asInt(row['imported_count']),
    duplicateCount: _asInt(row['duplicate_count']),
    rejectedCount: _asInt(row['rejected_count']),
    createdAt: DateTime.parse(row['created_at'] as String).toLocal(),
  );
}

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? num.parse(value).toInt();
  return 0;
}

abstract class ImportRepository {
  /// What importing [rows] would do. Writes nothing. Rows the server rejects are reported, not raised.
  Future<ImportReport> dryRun({
    required String accountId,
    required String fileName,
    required String fileHash,
    required List<ImportRow> rows,
  });

  /// Imports [rows] in one step, or none. With [allowPartial] false a file containing rows the server rejects
  /// is refused outright; with it true the valid rows are imported and the rest reported. Retrying with the
  /// same [operationId] returns the original report instead of importing again.
  Future<ImportReport> commit({
    required String operationId,
    required String accountId,
    required String fileName,
    required String fileHash,
    required List<ImportRow> rows,
    required bool allowPartial,
  });

  /// Past imports into an account, newest first.
  Future<List<ImportBatch>> history(String accountId);

  /// The most recent import of a file with this hash into this account, if any.
  Future<ImportBatch?> previousImport({
    required String accountId,
    required String fileHash,
  });
}

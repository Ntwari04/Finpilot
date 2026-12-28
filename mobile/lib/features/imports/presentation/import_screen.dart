import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../../core/errors/data_failure.dart';
import '../../accounts/domain/account.dart';
import '../../accounts/presentation/accounts_providers.dart';
import '../../auth/presentation/auth_scaffold.dart';
import '../../profile/presentation/profile_providers.dart';
import '../../transactions/presentation/transactions_providers.dart';
import '../domain/csv_import.dart';
import '../domain/import_models.dart';
import '../../../shared/widgets/safe_padding.dart';
import 'import_providers.dart';

enum _Stage { pick, map, preview, done }

/// Imports a bank or mobile-money statement (CSV) into one account, in four steps: choose the file, say which
/// column is which, review exactly what would happen, confirm. Nothing is written until the person confirms.
/// Rows already in the account are skipped and listed, never imported twice; rows that cannot be read are
/// listed too and are only skipped if the person says so.
class ImportScreen extends ConsumerStatefulWidget {
  const ImportScreen({super.key, required this.accountId});

  final String accountId;

  @override
  ConsumerState<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends ConsumerState<ImportScreen> {
  _Stage _stage = _Stage.pick;

  // The file
  CsvDocument? _doc;
  String _fileName = '';
  String _fileHash = '';

  // The mapping (kept as separate fields so each dropdown can change on its own)
  bool _hasHeader = true;
  int _dateColumn = 0;
  CsvDateFormat _dateFormat = CsvDateFormat.dayMonthYear;
  AmountLayout _layout = AmountLayout.oneColumn;
  int? _amountColumn;
  int? _moneyInColumn;
  int? _moneyOutColumn;
  int? _descriptionColumn;
  int? _referenceColumn;

  // The review
  ParsedRows? _parsed;
  ImportReport? _dry;
  ImportBatch? _previous;
  bool _acceptSkips = false;

  /// One id per confirmation intent: replaced when a new review is shown, kept when a confirmation is
  /// retried after a dropped connection, so a retry can never import the file twice.
  String _operationId = const Uuid().v4();

  ImportReport? _result;
  bool _busy = false;
  String? _error;

  ColumnMapping get _mapping => ColumnMapping(
    hasHeader: _hasHeader,
    dateColumn: _dateColumn,
    dateFormat: _dateFormat,
    layout: _layout,
    amountColumn: _amountColumn,
    moneyInColumn: _moneyInColumn,
    moneyOutColumn: _moneyOutColumn,
    descriptionColumn: _descriptionColumn,
    referenceColumn: _referenceColumn,
  );

  Future<void> _pickFile() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final picked = await ref.read(csvFilePickerProvider).pick();
      if (picked == null) return; // cancelled
      final doc = parseCsvBytes(picked.bytes);
      final guess = guessMapping(doc);
      setState(() {
        _doc = doc;
        _fileName = picked.name;
        _fileHash = sha256Hex(picked.bytes);
        _hasHeader = guess.hasHeader;
        _dateColumn = guess.dateColumn;
        _dateFormat = guess.dateFormat;
        _layout = guess.layout;
        _amountColumn = guess.amountColumn;
        _moneyInColumn = guess.moneyInColumn;
        _moneyOutColumn = guess.moneyOutColumn;
        _descriptionColumn = guess.descriptionColumn;
        _referenceColumn = guess.referenceColumn;
        _stage = _Stage.map;
      });
    } on CsvFileException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'That file could not be opened. Try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _preview() async {
    final doc = _doc!;
    final problem = _mapping.validate(doc.columnCount);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final parsed = parseRows(doc, _mapping);
      ImportReport? dry;
      ImportBatch? previous;
      if (parsed.rows.isNotEmpty) {
        final repo = ref.read(importRepositoryProvider);
        dry = await repo.dryRun(
          accountId: widget.accountId,
          fileName: _fileName,
          fileHash: _fileHash,
          rows: parsed.rows,
        );
        try {
          previous = await repo.previousImport(
            accountId: widget.accountId,
            fileHash: _fileHash,
          );
        } on DataFailure {
          previous = null; // only a courtesy notice
        }
      }
      if (!mounted) return;
      setState(() {
        _parsed = parsed;
        _dry = dry;
        _previous = previous;
        _acceptSkips = false;
        _operationId = const Uuid().v4();
        _stage = _Stage.preview;
      });
    } on DataFailure catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  int get _skippedCount =>
      (_parsed?.issues.length ?? 0) + (_dry?.rejected.length ?? 0);

  Future<void> _confirm() async {
    final parsed = _parsed;
    final dry = _dry;
    if (_busy || parsed == null || dry == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final report = await ref
          .read(importRepositoryProvider)
          .commit(
            operationId: _operationId,
            accountId: widget.accountId,
            fileName: _fileName,
            fileHash: _fileHash,
            rows: parsed.rows,
            allowPartial: _skippedCount > 0,
          );
      invalidateLedger(ref);
      ref.invalidate(importHistoryProvider(widget.accountId));
      if (mounted) {
        setState(() {
          _result = report;
          _stage = _Stage.done;
        });
      }
    } on DataFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        if (e.code == DataFailureCode.idempotencyReused) {
          _operationId = const Uuid().v4();
        }
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final accounts = ref.watch(accountsProvider).asData?.value ?? const [];
    Account? account;
    for (final a in accounts) {
      if (a.id == widget.accountId) account = a;
    }
    final readOnly = ref.watch(readOnlyProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          account == null ? 'Import statement' : 'Import into ${account.name}',
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24).plusBottomInset(context),
          child: readOnly && _stage != _Stage.done
              ? const Text(
                  'Your account is read-only while deletion is pending, so statements cannot be imported.',
                )
              : switch (_stage) {
                  _Stage.pick => _buildPick(context),
                  _Stage.map => _buildMap(context),
                  _Stage.preview => _buildPreview(context, account),
                  _Stage.done => _buildDone(context),
                },
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------------------------------
  // Step 1: choose the file
  // -------------------------------------------------------------------------------------------------

  Widget _buildPick(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Import a statement from your bank or mobile-money provider. Export it as a CSV file first.',
          style: theme.textTheme.bodyLarge,
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('What the file needs', style: theme.textTheme.titleSmall),
                const SizedBox(height: 8),
                const Text(
                  'A header row, then one transaction per row with a date and an amount (or separate money in '
                  'and money out columns). A description and a bank reference are optional. Amounts are whole '
                  'francs. Up to 2,000 rows and 2 MB.',
                ),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    kCsvExample.trimRight(),
                    style: const TextStyle(fontFamily: 'monospace'),
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () async {
                      final messenger = ScaffoldMessenger.of(context);
                      await Clipboard.setData(
                        const ClipboardData(text: kCsvExample),
                      );
                      messenger.showSnackBar(
                        const SnackBar(content: Text('Example copied.')),
                      );
                    },
                    icon: const Icon(Icons.copy),
                    label: const Text('Copy example'),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 24),
        if (_error != null) FormErrorText(_error!),
        FilledButton.icon(
          onPressed: _busy ? null : _pickFile,
          icon: const Icon(Icons.upload_file),
          label: const Text('Choose CSV file'),
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------------------------------
  // Step 2: which column is which
  // -------------------------------------------------------------------------------------------------

  String _columnLabel(int c) {
    final doc = _doc!;
    final first = doc.rows.first;
    final headerText = c < first.length ? first[c] : '';
    final dataRow = doc.rows[_hasHeader && doc.rows.length > 1 ? 1 : 0];
    final sample = c < dataRow.length ? dataRow[c] : '';
    var text = _hasHeader && headerText.isNotEmpty
        ? headerText
        : (sample.isNotEmpty ? sample : headerText);
    if (text.length > 28) text = '${text.substring(0, 27)}…';
    return 'Column ${c + 1}: $text';
  }

  List<DropdownMenuItem<int>> _columnItems() => [
    for (var c = 0; c < _doc!.columnCount; c++)
      DropdownMenuItem(value: c, child: Text(_columnLabel(c))),
  ];

  List<DropdownMenuItem<int?>> _optionalItems() => [
    const DropdownMenuItem<int?>(value: null, child: Text('None')),
    for (var c = 0; c < _doc!.columnCount; c++)
      DropdownMenuItem<int?>(value: c, child: Text(_columnLabel(c))),
  ];

  Widget _buildMap(BuildContext context) {
    final doc = _doc!;
    final theme = Theme.of(context);
    final sample = doc.rows.take(3);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(_fileName, style: theme.textTheme.titleMedium),
        Text(
          '${doc.rows.length - (_hasHeader ? 1 : 0)} rows found',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('The first rows', style: theme.textTheme.labelLarge),
                const SizedBox(height: 4),
                for (final r in sample)
                  Text(
                    r.join('  |  '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontFamily: 'monospace'),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('The first row is a header'),
          value: _hasHeader,
          onChanged: (v) => setState(() => _hasHeader = v),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<int>(
          key: ValueKey('date-$_hasHeader'),
          initialValue: _dateColumn,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Date'),
          items: _columnItems(),
          onChanged: (v) => setState(() => _dateColumn = v ?? _dateColumn),
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<CsvDateFormat>(
          initialValue: _dateFormat,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Date format'),
          items: [
            for (final f in CsvDateFormat.values)
              DropdownMenuItem(value: f, child: Text(f.label)),
          ],
          onChanged: (v) => setState(() => _dateFormat = v ?? _dateFormat),
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<AmountLayout>(
          initialValue: _layout,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Amounts'),
          items: [
            for (final l in AmountLayout.values)
              DropdownMenuItem(value: l, child: Text(l.label)),
          ],
          onChanged: (v) => setState(() => _layout = v ?? _layout),
        ),
        const SizedBox(height: 16),
        if (_layout == AmountLayout.oneColumn)
          DropdownButtonFormField<int?>(
            key: ValueKey('amount-$_hasHeader'),
            initialValue: _amountColumn,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Amount column'),
            items: _optionalItems(),
            onChanged: (v) => setState(() => _amountColumn = v),
          )
        else ...[
          DropdownButtonFormField<int?>(
            key: ValueKey('in-$_hasHeader'),
            initialValue: _moneyInColumn,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Money in column'),
            items: _optionalItems(),
            onChanged: (v) => setState(() => _moneyInColumn = v),
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<int?>(
            key: ValueKey('out-$_hasHeader'),
            initialValue: _moneyOutColumn,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Money out column'),
            items: _optionalItems(),
            onChanged: (v) => setState(() => _moneyOutColumn = v),
          ),
        ],
        const SizedBox(height: 16),
        DropdownButtonFormField<int?>(
          key: ValueKey('desc-$_hasHeader'),
          initialValue: _descriptionColumn,
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: 'Description (optional)',
          ),
          items: _optionalItems(),
          onChanged: (v) => setState(() => _descriptionColumn = v),
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<int?>(
          key: ValueKey('ref-$_hasHeader'),
          initialValue: _referenceColumn,
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: 'Bank reference or ID (optional)',
            helperText: 'Helps recognise rows already imported',
          ),
          items: _optionalItems(),
          onChanged: (v) => setState(() => _referenceColumn = v),
        ),
        const SizedBox(height: 24),
        if (_error != null) FormErrorText(_error!),
        FilledButton(
          onPressed: _busy ? null : _preview,
          child: _busy
              ? const SizedBox(
                  height: 20,
                  width: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Review'),
        ),
        const SizedBox(height: 12),
        OutlinedButton(
          onPressed: _busy
              ? null
              : () => setState(() {
                  _stage = _Stage.pick;
                  _error = null;
                }),
          child: const Text('Choose a different file'),
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------------------------------
  // Step 3: review before anything is written
  // -------------------------------------------------------------------------------------------------

  Widget _buildPreview(BuildContext context, Account? account) {
    final theme = Theme.of(context);
    final parsed = _parsed!;
    final dry = _dry;
    final ready = dry?.imported ?? 0;
    final already = dry?.duplicates.length ?? 0;
    final skipped = _skippedCount;
    final totalRead = parsed.rows.length + parsed.issues.length;

    final problems = <(int, String)>[
      for (final i in parsed.issues) (i.row, i.message),
      if (dry != null)
        for (final r in dry.rejected) (r.row, r.message),
    ]..sort((a, b) => a.$1.compareTo(b.$1));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_previous != null)
          Card(
            color: theme.colorScheme.tertiaryContainer,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                'This exact file was imported before (${_previous!.importedCount} new, '
                '${_previous!.duplicateCount} already there). Rows that are already in the account are skipped.',
                style: TextStyle(color: theme.colorScheme.onTertiaryContainer),
              ),
            ),
          ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$totalRead ${totalRead == 1 ? 'row' : 'rows'} read from $_fileName',
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: 12),
                _CountRow('Ready to import', '$ready'),
                _CountRow('Already in this account (skipped)', '$already'),
                _CountRow('Cannot be imported', '$skipped'),
                if (ready > 0) ...[
                  const Divider(height: 24),
                  _CountRow('Money in', parsed.totalIn.format()),
                  _CountRow('Money out', parsed.totalOut.format()),
                ],
              ],
            ),
          ),
        ),
        if (problems.isNotEmpty) ...[
          const SizedBox(height: 12),
          Card(
            child: ExpansionTile(
              initiallyExpanded: true,
              title: Text('Rows that cannot be imported (${problems.length})'),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final p in problems.take(25))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text('Row ${p.$1}: ${p.$2}'),
                  ),
                if (problems.length > 25)
                  Text('…and ${problems.length - 25} more'),
              ],
            ),
          ),
        ],
        if (already > 0) ...[
          const SizedBox(height: 12),
          Card(
            child: ExpansionTile(
              title: Text('Rows already imported ($already)'),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Rows ${dry!.duplicates.take(40).join(', ')}${already > 40 ? ', …' : ''}',
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        if (parsed.rows.isEmpty)
          Text(
            'No rows could be read with these settings. Check the date format and the amount columns.',
            style: theme.textTheme.bodyMedium,
          )
        else if (ready == 0)
          Text(
            'There is nothing new to import: every readable row is already in this account.',
            style: theme.textTheme.bodyMedium,
          ),
        if (skipped > 0 && ready > 0)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _acceptSkips,
            onChanged: _busy
                ? null
                : (v) => setState(() => _acceptSkips = v ?? false),
            title: Text(
              'Import the $ready ready ${ready == 1 ? 'row' : 'rows'} and skip the $skipped that cannot be imported',
            ),
          ),
        const SizedBox(height: 16),
        if (_error != null) FormErrorText(_error!),
        if (ready > 0)
          FilledButton(
            onPressed: (_busy || (skipped > 0 && !_acceptSkips))
                ? null
                : _confirm,
            child: _busy
                ? const SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(
                    'Import $ready ${ready == 1 ? 'transaction' : 'transactions'}',
                  ),
          ),
        const SizedBox(height: 12),
        OutlinedButton(
          onPressed: _busy
              ? null
              : () => setState(() {
                  _stage = _Stage.map;
                  _error = null;
                }),
          child: const Text('Change the columns'),
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------------------------------
  // Step 4: done
  // -------------------------------------------------------------------------------------------------

  Widget _buildDone(BuildContext context) {
    final report = _result!;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Icon(
          Icons.check_circle_outline,
          size: 64,
          color: theme.colorScheme.primary,
          semanticLabel: '',
        ),
        const SizedBox(height: 16),
        Semantics(
          header: true,
          child: Text(
            report.imported == 0
                ? 'Nothing new to import'
                : 'Imported ${report.imported} ${report.imported == 1 ? 'transaction' : 'transactions'}',
            style: theme.textTheme.headlineSmall,
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          [
            if (report.duplicates.isNotEmpty)
              '${report.duplicates.length} already in the account (skipped)',
            if (report.rejected.isNotEmpty || _parsed!.issues.isNotEmpty)
              '${report.rejected.length + _parsed!.issues.length} could not be imported (skipped)',
          ].join('\n'),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        FilledButton(onPressed: () => context.pop(), child: const Text('Done')),
      ],
    );
  }
}

class _CountRow extends StatelessWidget {
  const _CountRow(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(child: Text(label)),
          Text(value),
        ],
      ),
    );
  }
}

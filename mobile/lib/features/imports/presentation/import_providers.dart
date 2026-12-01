import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/presentation/auth_providers.dart';
import '../domain/import_models.dart';

/// Supplied in `main()` (real Supabase) or by tests (fakes).
final importRepositoryProvider = Provider<ImportRepository>(
  (ref) =>
      throw UnimplementedError('importRepositoryProvider must be overridden'),
);

/// Past imports into one account, newest first. Invalidate after a new import.
final importHistoryProvider = FutureProvider.autoDispose
    .family<List<ImportBatch>, String>((ref, accountId) async {
      final user = await ref.watch(authUserProvider.future);
      if (user == null) return const [];
      return ref.watch(importRepositoryProvider).history(accountId);
    });

/// A file the person chose.
class PickedCsv {
  const PickedCsv({required this.name, required this.bytes});

  final String name;
  final Uint8List bytes;
}

/// Lets the person choose a CSV file. A seam so tests can supply a file without a system dialog.
abstract class CsvFilePicker {
  /// Returns the chosen file, or null if the person cancelled.
  Future<PickedCsv?> pick();
}

class DeviceCsvFilePicker implements CsvFilePicker {
  const DeviceCsvFilePicker();

  @override
  Future<PickedCsv?> pick() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['csv', 'txt'],
    );
    if (file == null) return null;
    return PickedCsv(name: file.name, bytes: await file.readAsBytes());
  }
}

final csvFilePickerProvider = Provider<CsvFilePicker>(
  (ref) => const DeviceCsvFilePicker(),
);

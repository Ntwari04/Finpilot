import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';

import 'outbox_item.dart';

/// What came back from disk.
class OutboxLoad {
  const OutboxLoad(this.items, {this.recovered = false});

  final List<OutboxItem> items;

  /// True if the saved data could not be read (damaged, tampered with, or its key is gone). It was set aside,
  /// not deleted, and the person should be told that some saved entries may be lost.
  final bool recovered;
}

/// Durable storage for entries waiting to be sent.
abstract class OutboxStore {
  Future<OutboxLoad> load();

  /// Replaces what is stored with [items]. Must be all-or-nothing: a crash leaves the old or the new data.
  Future<void> save(List<OutboxItem> items);

  /// Removes everything (sign-out, discarded queue).
  Future<void> clear();
}

class InMemoryOutboxStore implements OutboxStore {
  InMemoryOutboxStore([List<OutboxItem> initial = const []])
    : _items = List.of(initial);

  List<OutboxItem> _items;
  bool failSave = false;
  bool recoveredNext = false;
  int saves = 0;

  List<OutboxItem> get saved => List.unmodifiable(_items);

  @override
  Future<OutboxLoad> load() async {
    final recovered = recoveredNext;
    recoveredNext = false;
    return OutboxLoad(List.of(_items), recovered: recovered);
  }

  @override
  Future<void> save(List<OutboxItem> items) async {
    if (failSave) throw const FileSystemException('disk full');
    saves++;
    _items = List.of(items);
  }

  @override
  Future<void> clear() async => _items = [];
}

/// Holds the encryption key. In the app this is the platform keystore; tests use memory.
abstract class OutboxKeyStore {
  Future<List<int>?> read();
  Future<void> write(List<int> key);
  Future<void> delete();
}

class InMemoryOutboxKeyStore implements OutboxKeyStore {
  List<int>? key;

  @override
  Future<List<int>?> read() async => key;

  @override
  Future<void> write(List<int> key) async => this.key = List.of(key);

  @override
  Future<void> delete() async => key = null;
}

/// Entries are saved in one file, encrypted with AES-256-GCM (authenticated, so tampering is detected). The
/// key lives in the platform keystore, never beside the file. Writes go to a temporary file that then replaces
/// the real one, so a crash cannot leave a half-written file.
///
/// A file that cannot be read is renamed `outbox.corrupt.<time>` and reported (see [OutboxLoad.recovered])
/// instead of being treated as empty: silently dropping queued money entries would be worse than a warning.
class EncryptedFileOutboxStore implements OutboxStore {
  EncryptedFileOutboxStore({
    required this.directory,
    required this.keys,
    this.fileName = 'outbox.v1.enc',
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final Directory directory;
  final OutboxKeyStore keys;
  final String fileName;
  final DateTime Function() _now;

  static const _schemaVersion = 1;
  static const _nonceLength = 12;
  static const _macLength = 16;
  static final AesGcm _algorithm = AesGcm.with256bits(
    nonceLength: _nonceLength,
  );

  File get _file => File('${directory.path}${Platform.pathSeparator}$fileName');
  File get _temp =>
      File('${directory.path}${Platform.pathSeparator}$fileName.tmp');

  @override
  Future<OutboxLoad> load() async {
    final file = _file;
    if (!await file.exists()) return const OutboxLoad([]);
    try {
      final key = await keys.read();
      if (key == null) {
        throw const FormatException('The encryption key is missing.');
      }
      final bytes = await file.readAsBytes();
      final box = SecretBox.fromConcatenation(
        bytes,
        nonceLength: _nonceLength,
        macLength: _macLength,
      );
      final clear = await _algorithm.decrypt(box, secretKey: SecretKey(key));
      final decoded = jsonDecode(utf8.decode(clear));
      if (decoded is! Map ||
          decoded['v'] != _schemaVersion ||
          decoded['items'] is! List) {
        throw const FormatException('Unknown outbox format.');
      }
      final items = [
        for (final raw in decoded['items'] as List)
          OutboxItem.fromJson(Map<String, dynamic>.from(raw as Map)),
      ];
      return OutboxLoad(items);
    } catch (_) {
      await _setAside(file);
      return const OutboxLoad([], recovered: true);
    }
  }

  Future<void> _setAside(File file) async {
    try {
      final stamp = _now().toUtc().microsecondsSinceEpoch;
      await file.rename(
        '${directory.path}${Platform.pathSeparator}outbox.corrupt.$stamp',
      );
    } catch (_) {
      // If even renaming fails, leave it: it will be reported again rather than overwritten blindly.
    }
  }

  @override
  Future<void> save(List<OutboxItem> items) async {
    if (!await directory.exists()) await directory.create(recursive: true);
    var key = await keys.read();
    if (key == null) {
      key = await (await _algorithm.newSecretKey()).extractBytes();
      await keys.write(key);
    }
    final plain = utf8.encode(
      jsonEncode({
        'v': _schemaVersion,
        'items': [for (final i in items) i.toJson()],
      }),
    );
    final box = await _algorithm.encrypt(plain, secretKey: SecretKey(key));
    final temp = _temp;
    await temp.writeAsBytes(box.concatenation(), flush: true);
    await temp.rename(_file.path);
  }

  @override
  Future<void> clear() async {
    if (await _file.exists()) await _file.delete();
    if (await _temp.exists()) await _temp.delete();
    await keys.delete();
  }
}

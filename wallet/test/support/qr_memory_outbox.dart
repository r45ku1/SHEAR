// The outbox of a test: the bytes of each transaction in memory, with the faults a disk can have.
import 'dart:typed_data';

import 'package:shear_wallet/qr/qr_outbox.dart';

class MemoryOutbox implements QrOutbox {
  final Map<String, Uint8List> files = {};

  /// Every file ever written, in order, with its bytes.
  final List<({String id, Uint8List bytes})> written = [];

  /// A full disk: the write after the first [room] of them fails; null is a disk with room.
  int? room;

  /// Changes the first byte of every file, as a damaged disk does.
  void damage() => files.updateAll((_, bytes) => Uint8List.fromList(bytes)..[0] ^= 0xff);

  @override
  Future<String> write(String id, Uint8List bytes) async {
    if (room case final left?) {
      if (left <= 0) throw StateError('disk_full');
      room = left - 1;
    }
    files[id] = Uint8List.fromList(bytes);
    written.add((id: id, bytes: files[id]!));
    return qrOutboxHash(bytes);
  }

  @override
  Future<Uint8List?> read(String id, String hash) async {
    final bytes = files[id];
    return bytes == null || qrOutboxHash(bytes) != hash ? null : bytes;
  }

  /// Told of each file about to be deleted.
  void Function(String id)? onDelete;

  @override
  Future<void> delete(String id) async {
    onDelete?.call(id);
    files.remove(id);
  }

  @override
  Future<void> keepOnly(Set<String> ids) async => files.removeWhere((id, _) => !ids.contains(id));
}

// ShearHash of a block header, off the UI isolate.
//
// One hash takes about a tenth of a second on an idle machine and over a second beside a miner
// (the key holds the previous hash, so each header builds the RandomX cache again). Run where the
// screen is drawn, a range of headers freezes the window. Here each hash runs on another isolate,
// one at a time (the library takes one at a time anyway), and the caller waits for it.
import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import '../shear_v3_ffi.dart';

Future<void> _tail = Future<void>.value();

/// [shearV3Native] of `header` on another isolate: the digest, or null where that gives null
/// (wrong length, no library, a failed hash). Hashes asked for at once run one after the other.
Future<Uint8List?> qrHashOffUi(Uint8List header) => qrHashOffUiWith(shearV3Native, header);

/// As [qrHashOffUi] with the hash given: `hash` must be a top-level or static function, since it
/// crosses to the other isolate.
Future<Uint8List?> qrHashOffUiWith(Uint8List? Function(Uint8List header) hash, Uint8List header) {
  final copy = Uint8List.fromList(header);
  final before = _tail;
  final done = Completer<void>();
  _tail = done.future;
  return before.then((_) async {
    try {
      return await _onAnother(hash, copy);
    } finally {
      done.complete();
    }
  });
}

// Apart from the caller above, so that the function sent to the other isolate holds the hash and
// the header and nothing else of this one.
Future<Uint8List?> _onAnother(Uint8List? Function(Uint8List header) hash, Uint8List header) => Isolate.run(() => hash(header));

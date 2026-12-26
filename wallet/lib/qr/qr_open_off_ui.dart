// The keys of a wallet tried on the notes of a block, off the UI isolate. Every key is tried on
// every note (qr_private_codes.dart: slot 0 and the 8 private code slots), about a millisecond a
// try on a desktop and several on a phone, so a block with many notes would hold the screen for
// as long as that takes. The follow hands each block's notes to a short-lived isolate that holds
// only that job (QrWalletSync.openOff) and reads the block into the ledger with what it found.
import 'dart:isolate';

import 'qr_wallet_ledger.dart';

/// Only what was found comes back from the isolate: the job, with the keys in it, goes one way,
/// and the copy the isolate held ends with the isolate.
Future<QrBlockOpened> qrOpenNotesOffUi(QrOpenJob job) async => QrBlockOpened(job, await Isolate.run(() => qrOpenNotes(job).got, debugName: 'note-open'));

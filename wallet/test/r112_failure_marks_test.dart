import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart' show kErrSendUnavailable;
import 'package:shear_wallet/shear_identity.dart' show kErrShortSsa1;
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_public_confirm.dart' show kPublicNodeEverySendCopy;
import 'package:shear_wallet/shear_view_key.dart' show kErrViewOnly;

/// R112 follow-on: each private detail [shownFailure] hides on its own, and
/// the wallet's own reasons are shown as written.
void main() {
  test('a dest, a file path, an IP or a url alone is hidden', () {
    expect(shownFailure('refused for ssa1qs25ug3q50hacaff45a0ddzse2ck'), kFailPrivateDetail);
    expect(shownFailure('Bad state: cannot open /home/user/.shear/w.shewall'), kFailPrivateDetail);
    expect(shownFailure(r'cannot open C:\Users\user\w.shewall'), kFailPrivateDetail);
    expect(shownFailure('peer 192.0.2.7 refused'), kFailNodeSilent);
    expect(shownFailure('refused by https://node.example/x'), kFailNodeSilent);
    expect(shownFailure('refused by https://node.example/x', transport: 'the read did not answer'), 'the read did not answer');
    expect(shownFailure('FormatException: Unexpected character (at character 1)\n<html>'), kFailAnswerUnread);
    expect(
      shownFailure("FileSystemException: Cannot open file, path = 'x' (OS Error: denied, errno = 13)"),
      kFailFileAccess,
    );
  });

  test('the wallet reasons are shown as written', () {
    for (final copy in [
      kErrNoSealedNote,
      kErrHeaderSync,
      kErrPublicHttp,
      kErrSyncTip,
      kErrSendGeneric,
      kErrShortShe1,
      kErrShortSsa1,
      kErrPayIdentity,
      kErrPoolHtml,
      kErrLockAmount,
      kErrSendCancelled,
      kErrSendTimeout,
      kErrFeeShort,
      kErrSendUnavailable,
      kErrViewOnly,
      kPublicNodeEverySendCopy,
      'Bad state: fee_short',
      'pool returned an error page (http_502)',
      'block 12: the node did not send its body',
    ]) {
      expect(shownFailure(copy), copy);
      expect(shownFailure(StateError(copy)), 'Bad state: $copy');
    }
  });
}

// One Privacy VPN top-up from Spendable: where the money goes and how. Part of the vortice's
// code (wallet/tool/privacy_vpn_code.mjs hashes it with the link, the tab and the billing),
// so a change to the payee, the levy or the opening's check changes the vortice key.
import 'dart:typed_data';

import 'qr_pay_code.dart' show qrDecodePayCode;
import 'qr_privacy_vpn_billing.dart' show QrVpnOpening, kQrVpnPaymentOpen, kQrVpnRecordUnread, qrVpnOpeningOf;
import 'qr_send_panel.dart' show kQrSendLevy;
import 'qr_suite.dart' show QrError;
import 'qr_wallet_controller.dart' show QrWalletController;

/// Sends [amount] rho from Spendable to [payCode] with the default levy. [beforeHandIn] gets
/// the payee note's opening, read from the send as built and checked against its first
/// commitment, once it is proved and before it is handed to a node. What it answers is called once more
/// immediately before the bytes leave, with nothing waited for in between; if it throws, nothing is handed
/// in and nothing of the send is kept. While an earlier top-up may still land none is made, whatever became
/// of its receipt (the user can forget one after an hour).
Future<void> qrVpnPay({
  required QrWalletController controller,
  required Uint8List book,
  required Future<Uint8List> Function(Map<String, Object?> inputs) prove,
  required String payCode,
  required BigInt amount,
  required Future<void Function()?> Function(QrVpnOpening opening) beforeHandIn,
}) async {
  if (controller.paymentOpen) throw QrError(controller.recordUnread ? kQrVpnRecordUnread : kQrVpnPaymentOpen);
  final to = qrDecodePayCode(payCode);
  void Function()? last;
  await controller.send(
    to: to,
    amount: amount,
    fee: kQrSendLevy,
    book: book,
    prove: prove,
    beforeHandIn: (made) async => last = await beforeHandIn(qrVpnOpeningOf(made, to.addr)),
    last: () => last?.call(),
  );
}

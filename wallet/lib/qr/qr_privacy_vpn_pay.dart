// One Privacy VPN top-up from Spendable: where the money goes and how. Part of the vortice's
// code (wallet/tool/privacy_vpn_code.mjs hashes it with the link, the tab and the billing),
// so a change to the payee, the levy or the opening's check changes the vortice key.
import 'dart:typed_data';

import 'qr_pay_code.dart' show qrDecodePayCode;
import 'qr_privacy_vpn_billing.dart' show QrVpnOpening, qrVpnOpeningOf;
import 'qr_send_panel.dart' show kQrSendLevy;
import 'qr_wallet_controller.dart' show QrWalletController;

/// Sends [amount] rho from Spendable to [payCode] with the default levy. [beforeHandIn] gets
/// the payee note's opening, read from the send as built and checked against its first
/// commitment, once it is proved and before it is handed to a node.
Future<void> qrVpnPay({
  required QrWalletController controller,
  required Uint8List book,
  required Future<Uint8List> Function(Map<String, Object?> inputs) prove,
  required String payCode,
  required BigInt amount,
  required Future<void> Function(QrVpnOpening opening) beforeHandIn,
}) async {
  final to = qrDecodePayCode(payCode);
  await controller.send(
    to: to,
    amount: amount,
    fee: kQrSendLevy,
    book: book,
    prove: prove,
    beforeHandIn: (made) => beforeHandIn(qrVpnOpeningOf(made, to.addr)),
  );
}

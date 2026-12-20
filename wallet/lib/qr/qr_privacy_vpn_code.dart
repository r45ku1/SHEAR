// Made by wallet/tool/privacy_vpn_code.mjs from the vortice's code; do not edit by hand.
// test/qr_privacy_vpn_code_test.dart fails when it is not the hash of the files below.

/// The files that make the Privacy VPN vortice's code, in the order they are hashed.
const List<String> kQrPrivacyVpnFiles = [
  'wallet/lib/qr/qr_privacy_vpn.dart',
  'wallet/lib/qr/qr_privacy_vpn_panel.dart',
  'wallet/lib/qr/qr_privacy_vpn_billing.dart',
  'wallet/lib/qr/qr_privacy_vpn_pay.dart',
];

/// The SHA-384 hash of that code as this wallet ships it.
const String kQrPrivacyVpnCodeHash = '321aa71f02b4f36980b327417614f41d6b0cc7905e8acf55e13cd300e60fdcf823d327d202bc0f62e13e6f3299a87101';

/// The vortice key that adds the Privacy VPN to this build of the wallet.
const String kQrPrivacyVpnKey = 'vort1qy28x6r9v9ez6urjd9mxzcme94m8qm3dwccnyx48ruptfumfszejwstkzn6p66cvc7g9azk02hsne5cquc8ae7pr6vnayq4upa3wz0n0x2v6sugp04dvlx';

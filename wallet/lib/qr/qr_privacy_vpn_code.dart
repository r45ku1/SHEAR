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
const String kQrPrivacyVpnCodeHash = 'c4c1c13e0bf873ced61eff5fd26b92041b41e9367689dc1fb335681b03a3a6bb63fa296904c06922447e50e33786aa3d';

/// The vortice key that adds the Privacy VPN to this build of the wallet.
const String kQrPrivacyVpnKey = 'vort1qy28x6r9v9ez6urjd9mxzcme94m8qm3dwccufswp8c9lsu7w6c007h7jdwfqgx6paym8dzwur7en26qmqw36dwmrlg5kjpxqdy3ygljsuvmcd23aqyxuhn';

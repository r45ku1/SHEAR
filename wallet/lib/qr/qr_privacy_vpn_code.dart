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
const String kQrPrivacyVpnCodeHash = '07110811689bff288095e4f68aeebf3622e66d5cc9756793af48b34165ddb776b9cc4c799131fedb1d320acb0284c0ff';

/// The vortice key that adds the Privacy VPN to this build of the wallet.
const String kQrPrivacyVpnKey = 'vort1qy28x6r9v9ez6urjd9mxzcme94m8qm3dwccswyggz95fhlegsz27fa52a6lnvghxd4wvjat8jwh53v6pvhwmwa4ee3x8nyf3lmd36vs2evpgfs8l4sqvv3';

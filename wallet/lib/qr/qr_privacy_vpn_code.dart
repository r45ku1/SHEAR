// Made by wallet/tool/privacy_vpn_code.mjs from the vortice's code; do not edit by hand.
// test/qr_privacy_vpn_code_test.dart fails when it is not the hash of the files below.

/// The files that make the Privacy VPN vortice's code, in the order they are hashed.
const List<String> kQrPrivacyVpnFiles = [
  'wallet/lib/qr/qr_privacy_vpn.dart',
  'wallet/lib/qr/qr_privacy_vpn_panel.dart',
  'wallet/lib/qr/qr_privacy_vpn_billing.dart',
];

/// The SHA-384 hash of that code as this wallet ships it.
const String kQrPrivacyVpnCodeHash = 'df87af56c88d8b0b73245fac91ba5ddf847c282da32b85302a6ad861f566a8c80c04565b743067e7361f89249860dcf9';

/// The vortice key that adds the Privacy VPN to this build of the wallet.
const String kQrPrivacyVpnKey = 'vort1qy28x6r9v9ez6urjd9mxzcme94m8qm3dwccalpa02mygmzctwvj9lty3hfwalpru9qk6x2u9xq4x4krp74n23jqvq3t9kapsvlnnv8ufyjvxph8evqsxry';

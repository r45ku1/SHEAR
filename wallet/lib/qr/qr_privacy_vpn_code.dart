// Made by wallet/tool/privacy_vpn_code.mjs from the vortice's code; do not edit by hand.
// test/qr_privacy_vpn_code_test.dart fails when it is not the hash of the files below.

/// The files that make the Privacy VPN vortice's code, in the order they are hashed.
const List<String> kQrPrivacyVpnFiles = [
  'wallet/lib/qr/qr_privacy_vpn.dart',
  'wallet/lib/qr/qr_privacy_vpn_panel.dart',
];

/// The SHA-384 hash of that code as this wallet ships it.
const String kQrPrivacyVpnCodeHash = '774a662ab712d0ede7fcefbaa9a7bbcd29dc7250249523bb5006e444cb238301a3b9284e949896cb796f26637e59eee8';

/// The vortice key that adds the Privacy VPN to this build of the wallet.
const String kQrPrivacyVpnKey = 'vort1qy28x6r9v9ez6urjd9mxzcme94m8qm3dwcchwjnx92m3958dul7wlw4f57au62wuwfgzf9frhdgqdezyev3cxqdrhy5ya9ycjm9hjmexvdl9nmhg7qeeky';

// Made by wallet/tool/privacy_vpn_code.mjs from the vortice's code; do not edit by hand.
// test/qr_privacy_vpn_code_test.dart fails when it is not the hash of the files below.

/// The files that make the Privacy VPN vortice's code, in the order they are hashed.
const List<String> kQrPrivacyVpnFiles = [
  'wallet/lib/qr/qr_privacy_vpn.dart',
  'wallet/lib/qr/qr_privacy_vpn_panel.dart',
  'wallet/lib/qr/qr_privacy_vpn_billing.dart',
];

/// The SHA-384 hash of that code as this wallet ships it.
const String kQrPrivacyVpnCodeHash = '6e6e5b60938cd6f1d4be3f34f285a48173e8014ee66096be85f75b1e94d49f0f84b7a6deb1b376007e1a5419235add8d';

/// The vortice key that adds the Privacy VPN to this build of the wallet.
const String kQrPrivacyVpnKey = 'vort1qy28x6r9v9ez6urjd9mxzcme94m8qm3dwcckumjmvzfce4h36jlr7d8jskjgzulgq98wvcykh6zlwkc7jn2f7ruyk7ndavdnwcq8uxj5ry344hvdcjyyhn';

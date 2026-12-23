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
const String kQrPrivacyVpnCodeHash = 'e98f1f914a7964d0b636fe0a965d9f33f3d5ef09f124776193994f40a152404032d902cab402cdf5a220fb7351474447';

/// The vortice key that adds the Privacy VPN to this build of the wallet.
const String kQrPrivacyVpnKey = 'vort1qy28x6r9v9ez6urjd9mxzcme94m8qm3dwcc7nrclj998jexskcm0uz5ktk0n8u74auylzfrhvxfejn6q59fyqspjmypv4dqzeh66yg8mwdg5w3z8ud2huv';

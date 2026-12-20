// Made by wallet/tool/privacy_vpn_code.mjs from the vortice's code; do not edit by hand.
// test/qr_privacy_vpn_code_test.dart fails when it is not the hash of the files below.

/// The files that make the Privacy VPN vortice's code, in the order they are hashed.
const List<String> kQrPrivacyVpnFiles = [
  'wallet/lib/qr/qr_privacy_vpn.dart',
  'wallet/lib/qr/qr_privacy_vpn_panel.dart',
  'wallet/lib/qr/qr_privacy_vpn_billing.dart',
];

/// The SHA-384 hash of that code as this wallet ships it.
const String kQrPrivacyVpnCodeHash = 'acaadcca32957e32dc61e98ad6cdae7fa9644d500f892d99883216fa601b08ccb904aebfd349a3ad2628ed4e682cd2a5';

/// The vortice key that adds the Privacy VPN to this build of the wallet.
const String kQrPrivacyVpnKey = 'vort1qy28x6r9v9ez6urjd9mxzcme94m8qm3dwcc6e2kuegef2l3jm3s7nzkkekh8l2tyf4gqlzfdnxyry9h6vqds3n9eqjhtl56f5wkjv28dfe5ze549l98722';

// Every vortice this wallet ships, for the Vortex tab's "Add new vortice" (QUILL vort1 keys).
// The list sits here, not in qr_launchpad.dart, because that file is part of the launchpad's
// hashed code: adding a vortice must not change another vortice's hash or key.
import 'qr_launchpad.dart';
import 'qr_privacy_vpn.dart' show kQrPrivacyVpnName, kQrPrivacyVpnProgram;
import 'qr_privacy_vpn_code.dart';

const List<QrShippedVortice> kQrWalletVortices = [
  ...kQrShippedVortices,
  // The view of the separate Shear Privacy VPN app (the tunnel is never in the wallet).
  QrShippedVortice(program: kQrPrivacyVpnProgram, name: kQrPrivacyVpnName, codeHash: kQrPrivacyVpnCodeHash, mintsShe: false),
];

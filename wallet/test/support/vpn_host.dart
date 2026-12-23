// Owns a Privacy VPN driver in a widget test as the open wallet owns it in the app: the driver
// ends with this widget, after the panels under it.
import 'package:flutter/widgets.dart';
import 'package:shear_wallet/qr/qr_privacy_vpn_billing.dart';

class VpnHost extends StatefulWidget {
  const VpnHost({super.key, required this.driver, required this.child});
  final QrVpnDriver driver;
  final Widget child;

  @override
  State<VpnHost> createState() => _VpnHostState();
}

class _VpnHostState extends State<VpnHost> {
  @override
  void dispose() {
    widget.driver.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

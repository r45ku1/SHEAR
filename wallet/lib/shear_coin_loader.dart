// The loading step between the wallet's two screens, Balance and Flow (owner rulings C-1070,
// C-1071): a plain page in the Misty Harbour theme's own colours, dark or light. The header reads
// "< Loading...", with a very thin page-load bar under it. The Shear logo is small and centred
// with a soft glow, spinning on its upright axis like a coin (face on, then edge on). Under it
// are the percentage and a thin rounded bar that fills left to right in the logo colour over a
// muted track. With the system's reduce-motion setting on, the logo stands still.
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'shear_theme.dart';

/// How long one turn of the coin takes.
const Duration kShearCoinTurn = Duration(milliseconds: 1600);

class ShearCoinLoader extends StatefulWidget {
  const ShearCoinLoader({super.key, required this.progress, this.title = 'Loading...', this.onBack});

  /// How far the work is, 0 to 1; null while it cannot be told (the bars then run on their own).
  final double? progress;
  final String title;
  final VoidCallback? onBack;

  @override
  State<ShearCoinLoader> createState() => _ShearCoinLoaderState();
}

class _ShearCoinLoaderState extends State<ShearCoinLoader> with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(vsync: this, duration: kShearCoinTurn);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (still) {
      _spin.stop();
      _spin.value = 0;
    } else if (!_spin.isAnimating) {
      _spin.repeat();
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final logoColour = theme.colorScheme.primary;
    final track = (dark ? shearDarkMuted : shearMuted).withValues(alpha: 0.25);
    final ink = dark ? shearDarkInk : shearInk;
    final p = widget.progress?.clamp(0.0, 1.0);
    final width = MediaQuery.sizeOf(context).width;
    final logo = math.max(40.0, width * 0.10);
    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: theme.scaffoldBackgroundColor,
        foregroundColor: ink,
        elevation: 0,
        leading: IconButton(
          key: const ValueKey('shear-coin-loader-back'),
          icon: const Icon(Icons.arrow_back_ios_new, size: 18),
          tooltip: 'Back',
          onPressed: widget.onBack ?? () => Navigator.of(context).maybePop(),
        ),
        title: Text(widget.title, style: TextStyle(color: ink, fontSize: 16)),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1.5),
          child: LinearProgressIndicator(
            key: const ValueKey('shear-coin-loader-page-bar'),
            value: p,
            minHeight: 1.5,
            color: logoColour,
            backgroundColor: Colors.transparent,
          ),
        ),
      ),
      body: Center(
        child: Semantics(
          label: p == null ? widget.title : '${widget.title} ${(p * 100).round()} percent',
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedBuilder(
                animation: _spin,
                builder: (context, child) {
                  final angle = _spin.value * 2 * math.pi;
                  // The back of the coin shows the same face, not its mirror image.
                  final back = math.cos(angle) < 0;
                  return Transform(
                    alignment: Alignment.center,
                    transform: Matrix4.identity()
                      ..setEntry(3, 2, 0.0015)
                      ..rotateY(angle)
                      ..multiply(Matrix4.diagonal3Values(back ? -1.0 : 1.0, 1.0, 1.0)),
                    child: child,
                  );
                },
                child: Container(
                  key: const ValueKey('shear-coin-loader-logo'),
                  width: logo,
                  height: logo,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    boxShadow: [BoxShadow(color: logoColour.withValues(alpha: dark ? 0.45 : 0.30), blurRadius: logo * 0.45, spreadRadius: logo * 0.04)],
                  ),
                  child: ClipOval(child: Image.asset(kShearLogoAsset, fit: BoxFit.cover)),
                ),
              ),
              SizedBox(height: logo * 0.6),
              Text(
                p == null ? '' : '${(p * 100).round()}%',
                key: const ValueKey('shear-coin-loader-percent'),
                style: TextStyle(color: ink.withValues(alpha: 0.8), fontSize: 12, fontFeatures: const [FontFeature.tabularFigures()]),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: width * 0.5,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    key: const ValueKey('shear-coin-loader-bar'),
                    value: p,
                    minHeight: 3,
                    color: logoColour,
                    backgroundColor: track,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

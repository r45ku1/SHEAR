// Keeps an open wallet following the chain while it is minimised (Owner ruling C-1175).
//
// A desktop wallet keeps running by itself. A phone's system freezes an app that is not on
// screen, so on Android the open wallet holds a foreground service of its own (FollowService,
// plain Android, no added dependency) from the moment its follow starts until the app is closed.
// The service does no work: the wallet's own follow, in this same process, does it all.
import 'package:flutter/services.dart';

class FollowKeeper {
  FollowKeeper({required this.phone});

  static const MethodChannel channel = MethodChannel('shear/follow_keeper');

  /// A phone shell. Nothing is asked of a desktop.
  final bool phone;

  /// Whether the system has said it keeps the wallet running.
  bool get held => _held;
  bool _held = false;

  /// Ask the system to keep the wallet running. A system that does not answer or refuses leaves
  /// the wallet as it was: it follows while it is on screen, and reads at once when it is back.
  Future<void> hold() async {
    if (!phone || _held) return;
    try {
      await channel.invokeMethod<void>('hold');
      _held = true;
    } on PlatformException {
      // Not held.
    } on MissingPluginException {
      // Not held.
    }
  }

  Future<void> release() async {
    if (!phone || !_held) return;
    _held = false;
    try {
      await channel.invokeMethod<void>('release');
    } on PlatformException {
      // The service ends with the app in any case.
    } on MissingPluginException {
      // The same.
    }
  }
}

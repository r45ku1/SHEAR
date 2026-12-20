// The rest-frame shear1 as the wallet shows it (Owner ruling C-1169). It is read from the
// screen and never taken from it: the text cannot be highlighted, selected, copied or shared,
// here or under any selection area a screen may sit in, and there is no Copy or Share control
// for it. A holder who wants it elsewhere writes it down or types it.
import 'package:flutter/material.dart';

class RestFrameAddress extends StatelessWidget {
  const RestFrameAddress({super.key, required this.address});

  /// The shear1. It is painted, and nothing else is done with it.
  final String address;

  @override
  Widget build(BuildContext context) {
    // SelectionContainer.disabled: no selection area above this takes the text in, so a long
    // press or a drag over it selects nothing. A plain Text has no selection of its own.
    return SelectionContainer.disabled(child: Text(address, key: const Key('closure-shear1')));
  }
}

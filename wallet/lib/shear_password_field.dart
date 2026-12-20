// A password field with its show/hide toggle (the brief's rule: a toggle on every password field).
// The text starts hidden; the eye button shows it and hides it again. Every secret field in the
// wallet is this one (test/password_toggle_test.dart refuses a hidden field without a toggle).
import 'package:flutter/material.dart';

class ShearPasswordField extends StatefulWidget {
  const ShearPasswordField({
    super.key,
    required this.controller,
    required this.label,
    this.eyeKey,
    this.autofocus = false,
    this.onSubmitted,
    this.onChanged,
    this.errorText,
    this.enabled = true,
  });

  final TextEditingController controller;
  final String label;

  /// The toggle's key, for tests; the default is the field's key with "-eye".
  final Key? eyeKey;
  final bool autofocus;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;
  final String? errorText;
  final bool enabled;

  @override
  State<ShearPasswordField> createState() => _ShearPasswordFieldState();
}

class _ShearPasswordFieldState extends State<ShearPasswordField> {
  bool _shown = false;

  Key? get _eye {
    if (widget.eyeKey != null) return widget.eyeKey;
    final k = widget.key;
    return k is ValueKey<String> ? ValueKey<String>('${k.value}-eye') : null;
  }

  @override
  Widget build(BuildContext context) => TextField(
        controller: widget.controller,
        obscureText: !_shown,
        autofocus: widget.autofocus,
        enabled: widget.enabled,
        onSubmitted: widget.onSubmitted,
        onChanged: widget.onChanged,
        enableSuggestions: false,
        autocorrect: false,
        decoration: InputDecoration(
          labelText: widget.label,
          errorText: widget.errorText,
          suffixIcon: IconButton(
            key: _eye,
            tooltip: _shown ? 'Hide password' : 'Show password',
            icon: Icon(_shown ? Icons.visibility_off : Icons.visibility),
            onPressed: () => setState(() => _shown = !_shown),
          ),
        ),
      );
}

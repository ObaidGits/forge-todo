import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// A shared, accessible numeric PIN entry field used by the set/enter/change
/// PIN surfaces (`R-SEC-006`).
///
/// It is obscured by default, restricted to digits, capped at 12 characters
/// (the PIN policy maximum), and carries an accessible label. Validation of the
/// 4–12 digit rule lives in `pin_providers.dart` so the field only shapes input.
final class PinField extends StatelessWidget {
  const PinField({
    required this.controller,
    required this.label,
    this.autofocus = false,
    this.onSubmitted,
    super.key,
  });

  final TextEditingController controller;
  final String label;
  final bool autofocus;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: ForgeSizes.minimumInteractiveDimension,
      ),
      child: TextField(
        controller: controller,
        autofocus: autofocus,
        obscureText: true,
        keyboardType: TextInputType.number,
        textInputAction: TextInputAction.done,
        maxLength: 12,
        autofillHints: const <String>[],
        inputFormatters: <TextInputFormatter>[
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(12),
        ],
        decoration: InputDecoration(
          labelText: label,
          counterText: '',
          border: const OutlineInputBorder(),
        ),
        onSubmitted: onSubmitted,
      ),
    );
  }
}

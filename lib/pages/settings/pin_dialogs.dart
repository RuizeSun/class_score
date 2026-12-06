import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:provider/provider.dart';
import '../../providers/auth_provider.dart';
import '../../widgets/pin_pad.dart';
import 'settings_glass.dart';

/// Verify PIN when USB-key unlock requires PIN for sensitive actions.
/// Returns true if PIN is verified successfully.
Future<bool> verifyPinForUsbActions(BuildContext context) async {
  String pin = '';
  final auth = context.read<AuthProvider>();
  final result = await GlassDialog.show<bool>(
    context: context,
    title: '验证 PIN',
    barrierDismissible: true,
    content: StatefulBuilder(
      builder: (dialogContext, setLocalState) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('通过物理密钥解锁时，修改密钥设置需要验证 PIN。'),
          const SizedBox(height: 16),
          PinPad(
            currentPin: pin,
            onPinChanged: (v) => setLocalState(() => pin = v),
            // 输满即自动确认：关掉对话框交给下面的确认流程处理。
            onConfirm: () async {
              final ok = auth.verifyPin(pin);
              if (!dialogContext.mounted) return;
              Navigator.of(dialogContext, rootNavigator: true).pop(ok);
            },
          ),
        ],
      ),
    ),
    actions: [
      GlassDialogAction(
        label: '取消',
        onPressed: () => Navigator.of(context, rootNavigator: true).pop(false),
      ),
      GlassDialogAction(
        label: '确认',
        isPrimary: true,
        onPressed: () =>
            Navigator.of(context, rootNavigator: true).pop(auth.verifyPin(pin)),
      ),
    ],
  );
  if (result == true) return true;
  // Show error only on verification failure
  if (pin.isNotEmpty && context.mounted) {
    showSettingsMessage(
      context,
      message: 'PIN 验证失败',
      type: GlassToastType.error,
    );
  }
  return false;
}

/// Show a PIN input dialog and call [onConfirmed] with the entered PIN.
Future<void> showPinDialog(
  BuildContext context,
  Future<void> Function(String pin) onConfirmed,
) async {
  // The PIN value must persist across rebuilds of the dialog. Declaring it
  // inside the StatefulBuilder caused it to reset to an empty string on each
  // setState call, which prevented the circles from updating. We now keep the
  // variable in the outer scope of the dialog.
  String pin = '';
  await GlassDialog.show<void>(
    context: context,
    title: '请输入 PIN',
    barrierDismissible: true,
    content: StatefulBuilder(
      builder: (dialogContext, setLocalState) => PinPad(
        currentPin: pin,
        onPinChanged: (v) => setLocalState(() => pin = v),
        // Keep the original auto-confirm when PIN length reaches the limit.
        onConfirm: () async {
          Navigator.of(dialogContext, rootNavigator: true).pop();
          await onConfirmed(pin);
        },
      ),
    ),
    // Add explicit action buttons so users can confirm even if they
    // haven't filled the full length or prefer a manual confirm.
    actions: [
      GlassDialogAction(
        label: '取消',
        onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
      ),
      GlassDialogAction(
        label: '确认',
        isPrimary: true,
        onPressed: () {
          Navigator.of(context, rootNavigator: true).pop();
          onConfirmed(pin);
        },
      ),
    ],
  );
}

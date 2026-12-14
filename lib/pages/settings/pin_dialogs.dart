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

/// 修改解锁 PIN 的三步流程：验证当前 PIN → 输入新 PIN → 再次输入确认。
///
/// 每一步都由 6 位 PinPad 自动提交（与解锁页一致）。当前 PIN 不正确、新旧
/// 相同、两次不一致都会停在对话框里给出原因，不会关闭对话框。
Future<void> showChangePinDialog(BuildContext context) async {
  final auth = context.read<AuthProvider>();
  var step = 0; // 0 验证当前 / 1 新 PIN / 2 再次确认
  var oldPin = '';
  var newPin = '';
  var pin = '';
  String? error;
  var submitting = false;

  final changed = await GlassDialog.show<bool>(
    context: context,
    title: '修改解锁 PIN',
    barrierDismissible: true,
    content: StatefulBuilder(
      builder: (dialogContext, setLocalState) {
        Future<void> submit(String value) async {
          if (submitting) return;
          if (step == 0) {
            if (!auth.verifyPin(value)) {
              setLocalState(() {
                error = '当前 PIN 不正确，请重试';
                pin = '';
              });
              return;
            }
            setLocalState(() {
              oldPin = value;
              step = 1;
              pin = '';
              error = null;
            });
            return;
          }
          if (step == 1) {
            if (auth.verifyPin(value)) {
              setLocalState(() {
                error = '新 PIN 不能与当前 PIN 相同';
                pin = '';
              });
              return;
            }
            setLocalState(() {
              newPin = value;
              step = 2;
              pin = '';
              error = null;
            });
            return;
          }
          // step == 2：再次确认
          if (value != newPin) {
            setLocalState(() {
              error = '两次输入的新 PIN 不一致，请重新输入';
              step = 1;
              newPin = '';
              pin = '';
            });
            return;
          }
          submitting = true;
          final ok = await auth.changePin(oldPin, newPin);
          submitting = false;
          if (!dialogContext.mounted) return;
          if (ok) {
            Navigator.of(dialogContext, rootNavigator: true).pop(true);
          } else {
            setLocalState(() {
              error = '修改失败，请重试';
              pin = '';
            });
          }
        }

        final hint = switch (step) {
          0 => '请输入当前 PIN',
          1 => '请输入新的 6 位 PIN',
          _ => '请再次输入新 PIN',
        };
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 20,
              child: Center(
                child: Text(
                  hint,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            PinPad(
              currentPin: pin,
              onPinChanged: (v) => setLocalState(() {
                pin = v;
                error = null;
              }),
              onConfirm: () => submit(pin),
            ),
            const SizedBox(height: 8),
            // 错误提示固定占位：按需插入/移除会改变对话框高度，PinPad 会跟着跳。
            SizedBox(
              height: 18,
              child: error == null
                  ? null
                  : Center(
                      child: Text(
                        error!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.red, fontSize: 13),
                      ),
                    ),
            ),
          ],
        );
      },
    ),
    actions: [
      GlassDialogAction(
        label: '取消',
        onPressed: () => Navigator.of(context, rootNavigator: true).pop(false),
      ),
    ],
  );
  if (changed == true && context.mounted) {
    showSettingsMessage(context, message: '解锁 PIN 已修改');
  }
}

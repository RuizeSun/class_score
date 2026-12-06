import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:provider/provider.dart';
import '../../providers/auth_provider.dart';
import '../../widgets/glass_buttons.dart';
import '../../widgets/glass_controls.dart';
import '../../widgets/glass_inputs.dart';
import 'settings_common.dart';
import 'settings_glass.dart';

/// Show dialog to write a USB key.
void showWriteKeyDialog(BuildContext context) {
  String? selectedDrive;
  String label = '';
  // 驱动器枚举只发起一次。
  //
  // 以前 future 写在 FutureBuilder 的参数里，而它位于 StatefulBuilder 内部：
  // 每次 setDialogState（例如选下拉框、输入名称）都会重新枚举一遍驱动器，
  // 同时把「加载中」和「未检测到 U 盘」混为同一种显示。
  final drivesFuture = context.read<AuthProvider>().getAvailableUsbDrives();

  GlassDialog.show<void>(
    context: context,
    title: '写入密钥到 U 盘',
    barrierDismissible: true,
    content: StatefulBuilder(
      builder: (ctx, setLocalState) {
        return FutureBuilder<List<String>>(
          future: drivesFuture,
          builder: (ctx, snapshot) {
            final loading =
                snapshot.connectionState == ConnectionState.waiting;
            final drives = snapshot.data ?? const <String>[];
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (loading)
                  // 不定进度的转圈保留 Material：GlassProgressIndicator 的
                  // 不定态会 `repeat()`，测试里 pumpAndSettle 永不收敛。
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2.4),
                        ),
                        SizedBox(width: 10),
                        Text('正在检测 U 盘…'),
                      ],
                    ),
                  )
                else
                  GlassDropdownField<String>(
                    initialValue: selectedDrive,
                    decoration: const InputDecoration(labelText: '选择 U 盘驱动器'),
                    items: drives.isEmpty
                        ? [
                            const DropdownMenuItem(
                              value: null,
                              child: Text('未检测到 U 盘'),
                            ),
                          ]
                        : drives
                              .map(
                                (d) => DropdownMenuItem(
                                  value: d,
                                  child: Text(d),
                                ),
                              )
                              .toList(),
                    onChanged: (v) =>
                        setLocalState(() => selectedDrive = v),
                  ),
                const SizedBox(height: 12),
                GlassInput(
                  label: '密钥名称（可选）',
                  hint: '如：金士顿 U 盘',
                  onChanged: (v) => label = v,
                ),
              ],
            );
          },
        );
      },
    ),
    actions: [
      GlassDialogAction(
        label: '取消',
        onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
      ),
      GlassDialogAction(
        label: '写入',
        isPrimary: true,
        onPressed: () {
          final drive = selectedDrive;
          if (drive == null) return;
          final auth = context.read<AuthProvider>();
          // 先关对话框再写盘：写入可能要几秒，留在对话框里会让人以为卡住。
          Navigator.of(context, rootNavigator: true).pop();
          auth
              .writeKeyToUsb(drive, label: label.isEmpty ? null : label)
              .then((success) {
                if (!context.mounted) return;
                showSettingsMessage(
                  context,
                  message: success ? '密钥写入成功' : (auth.errorMessage ?? '写入失败'),
                  type: success ? GlassToastType.success : GlassToastType.error,
                );
              });
        },
      ),
    ],
  );
}

/// Show dialog to rename a USB key.
void showRenameKeyDialog(BuildContext context, int id, String currentLabel) {
  final controller = TextEditingController(text: currentLabel);
  GlassDialog.show<void>(
    context: context,
    title: '重命名密钥',
    barrierDismissible: true,
    content: GlassInput(
      controller: controller,
      label: '密钥名称',
      autofocus: true,
    ),
    actions: [
      GlassDialogAction(
        label: '取消',
        onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
      ),
      GlassDialogAction(
        label: '确定',
        isPrimary: true,
        onPressed: () {
          final newLabel = controller.text.trim();
          if (newLabel.isEmpty) return;
          context.read<AuthProvider>().renameUsbKey(id, newLabel);
          Navigator.of(context, rootNavigator: true).pop();
        },
      ),
    ],
  );
}

/// Show dialog to confirm deletion of a USB key.
Future<void> confirmDeleteKey(BuildContext context, int id) async {
  final confirmed = await confirmSettings(
    context,
    title: '确认删除',
    message: '确定删除此密钥记录吗？',
    confirmLabel: '删除',
    destructive: true,
  );
  if (!confirmed || !context.mounted) return;
  await context.read<AuthProvider>().deleteUsbKey(id);
}

/// 可嵌入 SettingsHubPage 的密钥管理视图（不包含 Scaffold/AppBar）。
class UsbKeyManagementView extends StatelessWidget {
  const UsbKeyManagementView({
    super.key,
    required this.onWriteKey,
    required this.onRenameKey,
    required this.onDeleteKey,
    this.onVerifyPinForUsbActions,
  });

  final VoidCallback onWriteKey;
  final void Function(int id, String currentLabel) onRenameKey;
  final void Function(int id) onDeleteKey;

  /// When provided, this callback is invoked when USB-key unlock requires PIN
  /// verification before performing sensitive actions (write, rename, delete).
  final Future<bool> Function()? onVerifyPinForUsbActions;

  /// Check if USB actions require PIN verification.
  /// Returns true if the user is unlocked via USB and needs to verify PIN.
  bool _needsPinVerification(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    return auth.isUnlocked && auth.isUnlockedByUsb && !auth.isUnlockedByManual;
  }

  @override
  Widget build(BuildContext context) {
    final keys = context.watch<AuthProvider>().usbKeys;
    final needsPin = _needsPinVerification(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsToolbar(
          children: [
            GlassActionButton.icon(
              onPressed: () async {
                if (needsPin && onVerifyPinForUsbActions != null) {
                  final verified = await onVerifyPinForUsbActions!();
                  if (!verified) return;
                }
                onWriteKey();
              },
              icon: const Icon(Icons.add),
              label: const Text('写入密钥'),
              variant: GlassActionVariant.prominent,
            ),
          ],
        ),
        Expanded(
          child: keys.isEmpty
              ? const SettingsEmptyState(
                  icon: Icons.usb,
                  message: '暂无已注册的 U 盘密钥',
                  hint: '点击上方"写入密钥"注册第一个密钥',
                )
              : ListView(
                  children: [
                    SettingsGroupCard(
                      children: [
                        for (final key in keys)
                          GlassListTile(
                            leading: const Icon(Icons.usb),
                            title: Text(key['label'] as String? ?? ''),
                            subtitle: Text(
                              '创建于 ${(key['created_at'] as String).replaceFirst('T', ' ').substring(0, 19)}',
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                GlassOnSolid(
                                  child: GlassIconAction(
                                    icon: const Icon(Icons.edit),
                                    tooltip: '重命名',
                                    size: 36,
                                    onPressed: () async {
                                      if (needsPin &&
                                          onVerifyPinForUsbActions != null) {
                                        final verified =
                                            await onVerifyPinForUsbActions!();
                                        if (!verified) return;
                                      }
                                      onRenameKey(
                                        key['id'] as int,
                                        key['label'] as String? ?? '',
                                      );
                                    },
                                  ),
                                ),
                                const SizedBox(width: 4),
                                GlassOnSolid(
                                  child: GlassIconAction(
                                    icon: const Icon(Icons.delete),
                                    tooltip: '删除密钥',
                                    size: 36,
                                    onPressed: () async {
                                      if (needsPin &&
                                          onVerifyPinForUsbActions != null) {
                                        final verified =
                                            await onVerifyPinForUsbActions!();
                                        if (!verified) return;
                                      }
                                      onDeleteKey(key['id'] as int);
                                    },
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
        ),
      ],
    );
  }
}

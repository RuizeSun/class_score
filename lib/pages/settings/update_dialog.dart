import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../services/update_service.dart';
import '../../services/update_log.dart';
import '../../widgets/glass_buttons.dart';
import '../../widgets/update_log_view.dart';
import 'settings_glass.dart';

/// 弹出「发现新版本」对话框。
///
/// 确认后下载 release.zip（带进度），完成后自动解压、退出并重启安装
/// （安装由独立 PowerShell 脚本完成，见 [UpdateService.installUpdate]）。
/// [update] 由调用方先通过 [UpdateService.checkForUpdate] 取得并确认有新版。
Future<void> showUpdateAvailableDialog(
  BuildContext context,
  UpdateCheckResult update,
) {
  // 用一块玻璃面板承载，而不是 Material 的 AlertDialog。
  return showGlassPanel<void>(
    context,
    barrierDismissible: false,
    maxWidth: 460,
    maxHeight: 640,
    builder: (_) => _UpdateDialog(update: update),
  );
}

/// 上一次「安装更新」没成功时的告知弹窗。
///
/// 更新脚本跑在**主进程退出之后**，失败时界面早已不在，用户唯一能观察到的就是
/// 「重启还是旧版本」。脚本现在把状态 / 原因 / 目标版本 / 日志路径写进
/// `data/update_result.txt`；这里原样呈现，让失败可理解、可追查，而不是静默回滚。
Future<void> showUpdateResultNotice(
  BuildContext context,
  UpdateResultNotice notice,
) {
  final reason = notice.reason.isEmpty ? '未知原因' : notice.reason;
  final lines = <String>[
    if (notice.target.isNotEmpty) '目标版本：v${notice.target}',
    '原因：$reason',
    if (notice.logPath.isNotEmpty) '日志：${notice.logPath}',
    '',
    '应用已回滚到原版本，数据未受影响。',
    '若反复失败，可手动下载 release.zip 解压覆盖到安装目录（保留 data 文件夹）。',
  ];
  return GlassDialog.show<void>(
    context: context,
    title: '上次自动更新未完成',
    content: SizedBox(
      width: 460,
      child: SelectableText(
        lines.join('\n'),
        style: const TextStyle(fontSize: 13),
      ),
    ),
    actions: [
      GlassDialogAction(
        label: '知道了',
        isPrimary: true,
        onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
      ),
    ],
  );
}

enum _UpdatePhase { confirm, downloading, installing, error }

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog({required this.update});

  final UpdateCheckResult update;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  _UpdatePhase _phase = _UpdatePhase.confirm;
  double? _progress; // 0-1；null = 总大小未知，走不定进度
  int _receivedBytes = 0;
  int? _totalBytes;
  String _stage = '正在准备安装…';
  String? _error;

  bool get _busy =>
      _phase == _UpdatePhase.downloading || _phase == _UpdatePhase.installing;

  Future<void> _startUpdate() async {
    setState(() {
      _phase = _UpdatePhase.downloading;
      _progress = null;
      _receivedBytes = 0;
      _totalBytes =
          widget.update.assetSizeBytes > 0 ? widget.update.assetSizeBytes : null;
    });
    try {
      // 冗余保险：动程序文件之前先给数据库留一份一致性快照
      await UpdateService.createPreUpdateBackup();
      final zip = await UpdateService.instance.downloadRelease(
        widget.update,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _receivedBytes = received;
            _totalBytes = total;
            _progress = (total == null || total <= 0) ? null : received / total;
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _phase = _UpdatePhase.installing;
        _stage = '正在准备安装…';
      });
      // 成功时该方法内部会拉起更新脚本并 exit(0)，不会走到这里
      await UpdateService.instance.installUpdate(
        zip,
        // 目标版本必须是新版本号；旧版本号会让脚本的 ProductVersion 校验必然失败。
        targetVersion: widget.update.latestVersion,
        onStage: (stage) {
          if (!mounted) return;
          setState(() => _stage = stage);
        },
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _phase = _UpdatePhase.error;
        _error = error.toString();
      });
    }
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return bytes.toString() + ' B';
    final kb = bytes / 1024;
    if (kb < 1024) return kb.toStringAsFixed(0) + ' KB';
    return (kb / 1024).toStringAsFixed(1) + ' MB';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final update = widget.update;
    final notes = update.releaseNotes.trim();

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
          child: Text(
            '发现新版本',
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.onSurface,
            ),
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
            Text(
              '当前版本：v' + update.currentVersion,
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 4),
            Text(
              '最新版本：v' + update.latestVersion + '（' + update.tagName + '）',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (update.sourceLabel.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '来源：' + update.sourceLabel,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
            if (notes.isNotEmpty) ...[
              const SizedBox(height: 16),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 260),
                child: SingleChildScrollView(
                  child: _buildNotes(theme, notes),
                ),
              ),
            ],
                const SizedBox(height: 16),
                _buildPhaseArea(theme),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              GlassOnSolid(
                child: GlassActionButton(
                  onPressed: _busy
                      ? null
                      : () => Navigator.of(context, rootNavigator: true).pop(),
                  child: const Text('暂不更新'),
                ),
              ),
              if (_phase == _UpdatePhase.confirm ||
                  _phase == _UpdatePhase.error) ...[
                const SizedBox(width: 8),
                GlassOnSolid(
                  child: GlassActionButton(
                    onPressed: _startUpdate,
                    variant: GlassActionVariant.prominent,
                    child: Text(_phase == _UpdatePhase.error ? '重试' : '立即更新'),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// 弹窗底部随阶段变化的一小块状态区。
  Widget _buildPhaseArea(ThemeData theme) {
    switch (_phase) {
      case _UpdatePhase.confirm:
        return Text(
          '更新将自动下载并安装，完成后应用会自动重启。',
          style: theme.textTheme.bodySmall
              ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        );
      case _UpdatePhase.downloading:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            GlassProgressIndicator.linear(
              value: _progress ?? 0,
              height: 5,
            ),
            const SizedBox(height: 8),
            Text(
              _progress == null
                  ? '已下载 ' + _formatBytes(_receivedBytes)
                  : '已下载 ' + _formatBytes(_receivedBytes) + ' / ' +
                      _formatBytes(_totalBytes ?? 0) +
                      '（' + (_progress! * 100).toStringAsFixed(0) + '%）',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        );
      case _UpdatePhase.installing:
        return Row(
          children: [
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                _stage,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
          ],
        );
      case _UpdatePhase.error:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '更新失败：' + (_error ?? ''),
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.error),
            ),
            const SizedBox(height: 8),
            Text(
              '可点「重试」重新下载安装；若多次失败，请手动下载 release.zip 解压覆盖到安装目录（保留 data 文件夹）。',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        );
    }
  }

  /// 发布说明优先按更新日志格式渲染（Gitee 清单 / GitHub Release 正文就是
  /// CHANGELOG 里的对应版本段）；解析不出分组时退回纯文本。
  Widget _buildNotes(ThemeData theme, String notes) {
    final groups = parseReleaseNotes(notes);
    if (groups.isNotEmpty) {
      return UpdateLogGroupsView(groups: groups, dense: true);
    }
    return SelectableText(notes, style: theme.textTheme.bodyMedium);
  }
}

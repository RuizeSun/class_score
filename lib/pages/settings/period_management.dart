import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:provider/provider.dart';
import '../../providers/score_provider.dart';
import '../../widgets/glass_buttons.dart';
import '../../widgets/loading_state.dart';
import 'settings_common.dart';
import 'settings_glass.dart';

class PeriodManagementView extends StatelessWidget {
  const PeriodManagementView({super.key});

  Future<void> _switchToNextPeriod(BuildContext context) async {
    final confirmed = await confirmSettings(
      context,
      title: '切换到下一周期',
      message: '即将切换到下一评分周期，当前周期的评分记录将保留，但下一周期的评分记录将被清空。\n\n确认切换吗？',
      confirmLabel: '确认切换',
    );

    if (confirmed) {
      if (!context.mounted) return;
      await runBusy(
        context,
        () => context.read<ScoreProvider>().switchToNextPeriod(),
        message: '正在切换周期…',
      );
      if (!context.mounted) return;
      showSettingsMessage(context, message: '已切换到下一评分周期');
    }
  }

  Future<void> _switchToPreviousPeriod(BuildContext context) async {
    final confirmed = await confirmSettings(
      context,
      title: '切换到上一周期',
      message: '即将切换到上一评分周期，可以查看上一周期的评分记录。\n\n确认切换吗？',
      confirmLabel: '确认切换',
    );

    if (confirmed) {
      if (!context.mounted) return;
      await runBusy(
        context,
        () => context.read<ScoreProvider>().switchToPreviousPeriod(),
        message: '正在切换周期…',
      );
      if (!context.mounted) return;
      showSettingsMessage(context, message: '已切换到上一评分周期');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scoreProvider = context.watch<ScoreProvider>();
    final currentPeriod = scoreProvider.currentPeriod;
    final canGoPrevious = currentPeriod > 1;
    final scheme = Theme.of(context).colorScheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // 切换到上一周期按钮
            GlassIconAction(
              onPressed: canGoPrevious
                  ? () => _switchToPreviousPeriod(context)
                  : null,
              icon: const Icon(Icons.arrow_back),
              tooltip: '切换到上一周期',
              size: 44,
              variant: GlassActionVariant.prominent,
            ),
            const SizedBox(width: 16),
            // 当前周期：玻璃胶囊（原来是 Material 的 primaryContainer 圆角块）
            GlassContainer.card(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
              surfaceStyle: GlassSurfaceStyle.solid,
              shape: const LiquidRoundedSuperellipse(borderRadius: 22),
              color: scheme.primary.withValues(alpha: 0.14),
              child: Text(
                '第 $currentPeriod 期',
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                  color: scheme.primary,
                ),
              ),
            ),
            const SizedBox(width: 16),
            // 切换到下一周期按钮
            GlassIconAction(
              onPressed: () => _switchToNextPeriod(context),
              icon: const Icon(Icons.arrow_forward),
              tooltip: '切换到下一周期',
              size: 44,
              variant: GlassActionVariant.prominent,
            ),
          ],
        ),
        const SizedBox(height: 24),
        Center(
          child: Text(
            '切换到下一周期后，新周期的评分记录将从 0 开始',
            style: TextStyle(
              color: scheme.onSurface.withValues(alpha: 0.55),
              fontSize: SettingsLayout.hintFontSize,
            ),
          ),
        ),
      ],
    );
  }
}

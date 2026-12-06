import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:provider/provider.dart';
import '../../providers/personalization_provider.dart';
import '../../widgets/glass_controls.dart';
import 'settings_common.dart';
import 'settings_glass.dart';

/// 个性化设置分项（无卡片，可嵌入 SettingsHubPage）。
class PersonalizationView extends StatelessWidget {
  const PersonalizationView({super.key});

  @override
  Widget build(BuildContext context) {
    final personalization = context.watch<PersonalizationProvider>();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ---- 主题色选择 ----
        const SettingsSectionTitle(
          title: '主题色',
          subtitle: '选择一个种子色，应用将根据 Material 3 设计风格自动生成配色方案',
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: PersonalizationProvider.availableColors.map((entry) {
            final color = entry['color'] as Color;
            final name = entry['name'] as String;
            final isSelected =
                color.toARGB32() == personalization.seedColor.toARGB32();
            return GestureDetector(
              onTap: () => personalization.setSeedColor(color),
              child: Tooltip(
                message: name,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: isSelected ? Colors.black87 : Colors.grey,
                      width: isSelected ? 3 : 1,
                    ),
                    boxShadow: isSelected
                        ? [
                            BoxShadow(
                              color: color.withValues(alpha: 0.4),
                              blurRadius: 8,
                              spreadRadius: 1,
                            ),
                          ]
                        : null,
                  ),
                  child: isSelected
                      ? const Icon(Icons.check, color: Colors.white, size: 20)
                      : null,
                ),
              ),
            );
          }).toList(),
        ),

        const SizedBox(height: SettingsLayout.sectionSpacing),

        // ---- 玻璃质感档位 ----
        const SettingsSectionTitle(
          title: '界面质感',
          subtitle: '玻璃效果的渲染档位；如果启动时转圈时间过长或界面卡顿，可降到均衡 / 高性能',
        ),
        // 低配机器（内存 ≤ 4GB）首次启动会自动落在「高性能」档，
        // 这里把原因说清楚，免得老师以为是自己设错了。
        if (personalization.isLowSpecDevice) ...[
          const SizedBox(height: 8),
          GlassContainer.card(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            surfaceStyle: GlassSurfaceStyle.solid,
            shape: const LiquidRoundedSuperellipse(borderRadius: 14),
            color: Theme.of(
              context,
            ).colorScheme.tertiary.withValues(alpha: 0.12),
            child: Row(
              children: [
                Icon(
                  Icons.speed_outlined,
                  size: 18,
                  color: Theme.of(context).colorScheme.onTertiaryContainer,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '检测到本机内存较小，已自动选用「高性能」档以保证帧率。'
                    '仍可手动改回更华丽的档位（会更吃显卡）。',
                    style: TextStyle(
                      fontSize: SettingsLayout.hintFontSize,
                      color: Theme.of(context).colorScheme.onTertiaryContainer,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 8),
        SettingsGroupCard(
          children: [
            for (final quality
                in PersonalizationProvider.availableGlassQualities)
              GlassRadioTile(
                selected: personalization.glassQuality == quality,
                onTap: () => personalization.setGlassQuality(quality),
                title: Text(
                  PersonalizationProvider.glassQualityLabels[quality]!,
                ),
                subtitle: Text(
                  PersonalizationProvider.glassQualityDescriptions[quality]!,
                ),
              ),
          ],
        ),

        // ---- 窗口行为开关 ----
        const SizedBox(height: SettingsLayout.sectionSpacing),
        const SettingsSectionTitle(
          title: '窗口行为',
          subtitle: '控制应用在锁定状态下的窗口操作行为',
        ),
        const SizedBox(height: 8),
        SettingsGroupCard(
          children: [
            GlassSwitchTile(
              secondary: const Icon(Icons.minimize),
              title: const Text('未解锁时允许最小化窗口'),
              subtitle: const Text('开启后，即使应用处于锁定状态也可以最小化窗口'),
              value: personalization.allowMinimizeWhenLocked,
              onChanged: (value) =>
                  personalization.setAllowMinimizeWhenLocked(value),
            ),
            GlassSwitchTile(
              secondary: const Icon(Icons.close),
              title: const Text('未解锁时允许关闭窗口'),
              subtitle: const Text('开启后，即使应用处于锁定状态也可以直接关闭窗口'),
              value: personalization.allowCloseWhenLocked,
              onChanged: (value) =>
                  personalization.setAllowCloseWhenLocked(value),
            ),
          ],
        ),

        // ---- 关闭行为 ----
        const SizedBox(height: SettingsLayout.sectionSpacing),
        const SettingsSectionTitle(
          title: '关闭行为',
          subtitle: '点击窗口右上角的关闭按钮时，是收进系统托盘还是直接退出程序',
        ),
        const SizedBox(height: 8),
        SettingsGroupCard(
          children: [
            GlassSwitchTile(
              secondary: const Icon(Icons.notifications_active_outlined),
              title: const Text('关闭窗口时最小化到托盘'),
              subtitle: const Text(
                '开启后（默认）关闭只是把窗口收进托盘，程序继续在后台运行：'
                '桌面课表与悬浮球保持显示，要彻底退出请点托盘图标的「退出程序」',
              ),
              value: personalization.closeToTray,
              onChanged: (value) => personalization.setCloseToTray(value),
            ),
          ],
        ),
      ],
    );
  }
}

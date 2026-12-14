import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../providers/personalization_provider.dart';
import '../../widgets/glass_controls.dart';
import 'color_picker_panel.dart';
import 'settings_common.dart';
import 'settings_glass.dart';

/// 个性化设置分项（无卡片，可嵌入 SettingsHubPage）。
class PersonalizationView extends StatelessWidget {
  const PersonalizationView({super.key});

  Future<void> _pickCustomColor(BuildContext context) async {
    final personalization = context.read<PersonalizationProvider>();
    final picked = await showSeedColorPicker(
      context,
      initial: personalization.seedColor,
    );
    if (picked == null) return;
    await personalization.setSeedColor(picked);
  }

  @override
  Widget build(BuildContext context) {
    final personalization = context.watch<PersonalizationProvider>();
    final qualities = PersonalizationProvider.availableGlassQualities;
    final presets = PersonalizationProvider.availableColors;
    final seed = personalization.seedColor;
    final isPreset = presets.any(
      (entry) => (entry['color'] as Color).toARGB32() == seed.toARGB32(),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ---- 主题色选择 ----
        // 标题就是全部说明：原副标题「选择一个种子色，应用将根据 Material 3
        // 设计风格自动生成配色方案」对使用者没有信息量，已按用户要求移除。
        const SettingsSectionTitle(title: '主题色'),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final entry in presets)
              _SeedColorSwatch(
                color: entry['color'] as Color,
                name: entry['name'] as String,
                selected:
                    (entry['color'] as Color).toARGB32() == seed.toARGB32(),
                onTap: () =>
                    personalization.setSeedColor(entry['color'] as Color),
              ),
            _CustomColorSwatch(
              color: seed,
              selected: !isPreset,
              onTap: () => _pickCustomColor(context),
            ),
          ],
        ),

        // ---- 玻璃质感档位 ----
        // 只有一个可选档位时（Windows 上只剩「均衡」）整块不显示：一行只有一个
        // 选项的单选列表既没有可选项，也白占屏幕。多档位平台（非 Windows）仍展示。
        if (qualities.length > 1) ...[
          const SizedBox(height: SettingsLayout.sectionSpacing),
          const SettingsSectionTitle(title: '界面质感'),
          const SizedBox(height: 8),
          SettingsGroupCard(
            children: [
              for (final quality in qualities)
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
        ],

        // ---- 窗口行为开关 ----
        const SizedBox(height: SettingsLayout.sectionSpacing),
        const SettingsSectionTitle(title: '窗口行为'),
        const SizedBox(height: 8),
        SettingsGroupCard(
          children: [
            GlassSwitchTile(
              secondary: const Icon(Icons.minimize),
              title: const Text('未解锁时允许最小化窗口'),
              value: personalization.allowMinimizeWhenLocked,
              onChanged: (value) =>
                  personalization.setAllowMinimizeWhenLocked(value),
            ),
            GlassSwitchTile(
              secondary: const Icon(Icons.close),
              title: const Text('未解锁时允许关闭窗口'),
              value: personalization.allowCloseWhenLocked,
              onChanged: (value) =>
                  personalization.setAllowCloseWhenLocked(value),
            ),
          ],
        ),

        // ---- 关闭行为 ----
        const SizedBox(height: SettingsLayout.sectionSpacing),
        const SettingsSectionTitle(title: '关闭行为'),
        const SizedBox(height: 8),
        SettingsGroupCard(
          children: [
            GlassSwitchTile(
              secondary: const Icon(Icons.notifications_active_outlined),
              title: const Text('关闭窗口时最小化到托盘'),
              value: personalization.closeToTray,
              onChanged: (value) => personalization.setCloseToTray(value),
            ),
          ],
        ),

        // 详细说明默认折叠：页面主体只留标题与控件（用户要求简洁）。
        const SettingsHelpCard(
          title: '说明',
          entries: [
            SettingsHelpEntry(
              label: '界面质感',
              text: '玻璃效果的渲染档位；如果启动时转圈时间过长或界面卡顿，可选用更轻量的档位。',
            ),
            SettingsHelpEntry(
              label: '窗口行为',
              text: '控制应用在锁定状态下的窗口操作行为：未解锁时是否允许最小化窗口 / 直接关闭窗口。',
            ),
            SettingsHelpEntry(
              label: '关闭行为',
              text: '点击窗口右上角的关闭按钮时，是收进系统托盘还是直接退出程序。'
                  '开启「关闭窗口时最小化到托盘」后（默认）关闭只是把窗口收进托盘，'
                  '程序继续在后台运行：桌面课表与悬浮球保持显示，'
                  '要彻底退出请点托盘图标的「退出程序」。',
            ),
          ],
        ),
      ],
    );
  }
}

/// 预置主题色圆点：选中时显示对勾、加粗描边与一圈同色光晕。
class _SeedColorSwatch extends StatelessWidget {
  const _SeedColorSwatch({
    required this.color,
    required this.name,
    required this.selected,
    required this.onTap,
  });

  final Color color;
  final String name;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: name,
      child: Tooltip(
        message: name,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(
                color: selected ? Colors.black87 : Colors.grey,
                width: selected ? 3 : 1,
              ),
              boxShadow: selected
                  ? [
                      BoxShadow(
                        color: color.withValues(alpha: 0.4),
                        blurRadius: 8,
                        spreadRadius: 1,
                      ),
                    ]
                  : null,
            ),
            child: selected
                ? const Icon(Icons.check, color: Colors.white, size: 20)
                : null,
          ),
        ),
      ),
    );
  }
}

/// 「调色盘」入口：彩虹色环 + 调色板图标，打开后可选任意自定义主题色。
class _CustomColorSwatch extends StatelessWidget {
  const _CustomColorSwatch({
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: '自定义主题色',
      child: Tooltip(
        message: '自定义主题色',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: selected ? Colors.black87 : Colors.grey,
                width: selected ? 3 : 1,
              ),
            ),
            child: ClipOval(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: SweepGradient(
                        colors: [
                          Color(0xFFFF3B30),
                          Color(0xFFFFCC00),
                          Color(0xFF34C759),
                          Color(0xFF32ADE6),
                          Color(0xFF5856D6),
                          Color(0xFFAF52DE),
                          Color(0xFFFF3B30),
                        ],
                      ),
                    ),
                  ),
                  // 选中自定义色时，中心叠一层当前颜色的小圆，直观看到选的是哪个。
                  if (selected)
                    Center(
                      child: Container(
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 2),
                        ),
                      ),
                    )
                  else
                    const Center(
                      child: Icon(
                        Icons.palette_outlined,
                        size: 20,
                        color: Colors.white,
                        shadows: [
                          Shadow(color: Color(0x66000000), blurRadius: 3),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

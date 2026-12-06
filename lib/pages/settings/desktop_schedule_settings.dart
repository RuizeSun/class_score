import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:provider/provider.dart';

import '../../models/desktop_bar_style.dart';
import '../../models/weather_snapshot.dart';
import '../../providers/desktop_schedule_provider.dart';
import '../../widgets/glass_buttons.dart';
import '../../widgets/glass_controls.dart';
import '../../widgets/glass_inputs.dart';
import '../../services/weather_service.dart';
import '../../widgets/desktop_schedule/desktop_schedule_common.dart';
import '../../widgets/desktop_schedule/desktop_schedule_widget.dart';
import 'settings_common.dart';
import 'settings_glass.dart';

/// 「桌面课表」设置分项：开关、外观、提示时机与天气。
///
/// 所有设置项都直接写回 [DesktopScheduleProvider]（由它落库并推送给浮窗），
/// 页面本身不持有状态，避免出现「设置页改了、浮窗没变」的两份真相。
class DesktopScheduleSettingsView extends StatelessWidget {
  const DesktopScheduleSettingsView({super.key});

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<DesktopScheduleProvider>();
    final scheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ---- 总开关 ----
        SettingsGroupCard(
          children: [
            GlassSwitchTile(
              secondary: const Icon(Icons.desktop_windows),
              title: const Text('在桌面上显示课表胶囊'),
              subtitle: const Text('开启后会在屏幕上方居中浮出一颗常驻的课表胶囊（不影响本窗口）'),
              value: provider.enabled,
              onChanged: provider.setEnabled,
            ),
          ],
        ),

        // ---- 桌面悬浮球 ----
        const SettingsSectionTitle(
          title: '桌面悬浮球',
          subtitle: '桌面常驻的小圆球入口；与上面的课表开关相互独立，课表关掉时球依然在',
        ),
        const SizedBox(height: 8),
        SettingsGroupCard(
          children: [
            GlassSwitchTile(
              secondary: const Icon(Icons.circle_outlined),
              title: const Text('在桌面显示悬浮球'),
              subtitle: const Text(
                '显示课表胶囊时球贴在胶囊右侧（与胶囊同色同高，两者作为整体居中于屏幕）；'
                '没有胶囊时停在屏幕右上角，可拖动调整；'
                '主窗口在屏幕上时球会淡出隐藏，最小化 / 收进托盘后淡入',
              ),
              value: provider.ballEnabled,
              onChanged: provider.setBallEnabled,
            ),
            if (provider.ballEnabled) ...[
              GlassListTile(
                leading: const Icon(Icons.school_outlined),
                title: const Text('悬浮球外观'),
                subtitle: const Text(
                  '与胶囊同色同高（球径 = 胶囊高度 × 整体缩放），中间是 Material '
                  '「毕业帽」图标；球的高度固定跟随胶囊，不单独设置大小',
                ),
              ),
              GlassListTile(
                leading: const Icon(Icons.open_with),
                title: const Text('悬浮球位置'),
                subtitle: Text(
                  provider.ballOffsetX == 0 && provider.ballOffsetY == 0
                      ? '屏幕右上角（默认）；直接拖动球即可调整，位置会自动记忆'
                      : '已拖动调整（偏移 ${provider.ballOffsetX.round()}，'
                            '${provider.ballOffsetY.round()}）；显示课表胶囊时球会贴回胶囊右侧',
                ),
                trailing: GlassOnSolid(
                  child: GlassActionButton(
                    onPressed: provider.resetBallOffset,
                    height: 32,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    fontSize: 13,
                    child: const Text('重置位置'),
                  ),
                ),
              ),
              const _SettingsHint(
                '单击悬浮球唤起主窗口，右键是「显示 / 隐藏 / 退出」菜单；'
                '球贴着课表胶囊时位置与大小都由胶囊决定，不响应拖动。',
              ),
            ],
          ],
        ),

        // ---- 外观（桌面态：无程序遮挡时）----
        const SettingsSectionTitle(
          title: '外观（桌面态）',
          subtitle: '无程序遮挡、只看得到桌面时的样式；胶囊水平居中悬浮，不会盖住桌面左侧的快捷方式',
        ),
        const SizedBox(height: 8),
        SettingsGroupCard(
          children: [
            ChoiceTile<DesktopBarPosition>(
              icon: Icons.vertical_align_top,
              title: '显示位置',
              subtitle: '水平居中；顶部 / 中央偏上 / 底部三选一',
              value: provider.position,
              options: DesktopBarPosition.values,
              labelOf: (value) => value.label,
              onChanged: provider.setPosition,
            ),
            ChoiceTile<DesktopBarLayer>(
              icon: Icons.layers,
              title: '窗口层级',
              subtitle: '桌面级：贴在桌面、被其它窗口遮挡；置顶显示：始终盖在所有窗口之上',
              value: provider.layer,
              options: DesktopBarLayer.values,
              labelOf: (value) => value.label,
              onChanged: provider.setLayer,
            ),
            GlassSwitchTile(
              secondary: const Icon(Icons.mouse),
              title: const Text('鼠标穿透'),
              subtitle: const Text('开启后胶囊本身不响应鼠标点击；胶囊之外始终不响应，桌面图标照常可用'),
              value: provider.clickThrough,
              onChanged: provider.setClickThrough,
            ),
            SliderTile(
              icon: Icons.opacity,
              title: '不透明度',
              value: provider.opacity,
              min: 0.3,
              max: 1.0,
              divisions: 14,
              label: '${(provider.opacity * 100).round()}%',
              onChanged: provider.setOpacity,
            ),
            SliderTile(
              icon: Icons.format_size,
              title: '整体缩放',
              value: provider.scale,
              min: 0.8,
              max: 1.6,
              divisions: 16,
              label: '${(provider.scale * 100).round()}%',
              onChanged: provider.setScale,
            ),
          ],
        ),

        // ---- 外观（前台态：有程序在前台时）----
        const SettingsSectionTitle(
          title: '外观（有程序在前台时）',
          subtitle: '开启后，检测到有程序窗口在前台（不含桌面与任务栏）时自动换用另一套位置、大小等样式；回到桌面再换回来',
        ),
        const SizedBox(height: 8),
        SettingsGroupCard(
          children: [
            GlassSwitchTile(
              secondary: const Icon(Icons.picture_in_picture_alt_outlined),
              title: const Text('有程序在前台时使用另一套外观'),
              subtitle: const Text('关闭时（默认）任何时刻都用上面的桌面态外观；开启后才按前台状态自动切换'),
              value: provider.foregroundEnabled,
              onChanged: provider.setForegroundEnabled,
            ),
            if (provider.foregroundEnabled) ...[
              ChoiceTile<DesktopBarPosition>(
                icon: Icons.vertical_align_top,
                title: '前台显示位置',
                subtitle: '有程序在前台时胶囊的落点，同样水平居中',
                value: provider.foregroundPosition,
                options: DesktopBarPosition.values,
                labelOf: (value) => value.label,
                onChanged: provider.setForegroundPosition,
              ),
              ChoiceTile<DesktopBarLayer>(
                icon: Icons.layers,
                title: '前台窗口层级',
                subtitle: '默认置顶显示，避免被程序窗口挡住；可改回桌面级',
                value: provider.foregroundLayer,
                options: DesktopBarLayer.values,
                labelOf: (value) => value.label,
                onChanged: provider.setForegroundLayer,
              ),
              GlassSwitchTile(
                secondary: const Icon(Icons.mouse),
                title: const Text('前台鼠标穿透'),
                subtitle: const Text('与桌面态的鼠标穿透相互独立'),
                value: provider.foregroundClickThrough,
                onChanged: provider.setForegroundClickThrough,
              ),
              SliderTile(
                icon: Icons.opacity,
                title: '前台不透明度',
                value: provider.foregroundOpacity,
                min: 0.3,
                max: 1.0,
                divisions: 14,
                label: '${(provider.foregroundOpacity * 100).round()}%',
                onChanged: provider.setForegroundOpacity,
              ),
              SliderTile(
                icon: Icons.format_size,
                title: '前台整体缩放',
                subtitle: '盖在程序上时通常调小一点，少挡内容',
                value: provider.foregroundScale,
                min: 0.8,
                max: 1.6,
                divisions: 16,
                label: '${(provider.foregroundScale * 100).round()}%',
                onChanged: provider.setForegroundScale,
              ),
            ],
          ],
        ),

        // ---- 提示时机 ----
        const SettingsSectionTitle(
          title: '提示时机',
          subtitle: '临近上课的提前提醒、横幅时长，以及倒计时与提醒语各自的显示时间',
        ),
        const SizedBox(height: 8),
        SettingsGroupCard(
          children: [
            NumberChoiceTile(
              icon: Icons.timer_outlined,
              title: '提前提醒时间',
              subtitle: '下节课开始前多久开始提醒（图二「即将上课」→ 倒计时）',
              value: provider.preClassAlertMinutes,
              options: const [1, 2, 3, 5, 8, 10],
              suffix: '分钟',
              onChanged: provider.setPreClassAlertMinutes,
            ),
            NumberChoiceTile(
              icon: Icons.campaign_outlined,
              title: '「即将上课 / 上课」横幅时长',
              subtitle: '蓝色横幅出现后停留多久再切换到下一状态',
              value: provider.noticeSeconds,
              options: const [1, 2, 3, 5],
              suffix: '秒',
              onChanged: provider.setNoticeSeconds,
            ),
            NumberChoiceTile(
              icon: Icons.hourglass_bottom,
              title: '倒计时显示时间',
              subtitle: '上课倒计时里「距上课还剩 …」明细（图三）每轮显示多久；0 = 不显示倒计时',
              value: provider.countdownSeconds,
              options: const [0, 2, 3, 4, 6, 8, 10, 15],
              suffix: '秒',
              zeroLabel: '不显示',
              onChanged: provider.setCountdownSeconds,
            ),
            NumberChoiceTile(
              icon: Icons.record_voice_over_outlined,
              title: '提醒语显示时间',
              subtitle: '「准备上课，请回到座位并保持安静…」提醒语（图四）每轮显示多久；0 = 不显示提醒语',
              value: provider.hintSeconds,
              options: const [0, 2, 3, 4, 6, 8, 10, 15],
              suffix: '秒',
              zeroLabel: '不显示',
              onChanged: provider.setHintSeconds,
            ),
            if (provider.countdownSeconds == 0 && provider.hintSeconds == 0)
              const _SettingsHint('两个时长都是「不显示」时，倒计时阶段只留背景进度条，不显示文字。'),
          ],
        ),

        // ---- 天气 ----
        const SettingsSectionTitle(
          title: '天气',
          subtitle: '数据来自 Open-Meteo（免费、无需 API Key），只按城市取当前气温',
        ),
        const SizedBox(height: 8),
        SettingsGroupCard(
          children: [
            GlassSwitchTile(
              secondary: const Icon(Icons.cloud_outlined),
              title: const Text('显示天气'),
              subtitle: const Text('关闭后胶囊左侧只显示课程'),
              value: provider.weatherEnabled,
              onChanged: provider.setWeatherEnabled,
            ),
            GlassListTile(
              leading: const Icon(Icons.location_on_outlined),
              title: const Text('所在城市'),
              subtitle: Text(
                provider.weatherCity.isEmpty
                    ? '未设置（不设置则不显示天气）'
                    : '${provider.weatherCity}'
                          '（${provider.weatherLatitude?.toStringAsFixed(2)}, '
                          '${provider.weatherLongitude?.toStringAsFixed(2)}）',
              ),
              trailing: Icon(
                Icons.search,
                size: 20,
                color: scheme.onSurface.withValues(alpha: 0.55),
              ),
              onTap: () => showWeatherCityDialog(context),
            ),
            NumberChoiceTile(
              icon: Icons.schedule,
              title: '天气刷新间隔',
              value: provider.weatherRefreshMinutes,
              options: const [5, 10, 15, 30, 60, 120],
              suffix: '分钟',
              onChanged: provider.setWeatherRefreshMinutes,
            ),
          ],
        ),

        // ---- 预览 ----
        const SettingsSectionTitle(
          title: '预览',
          subtitle: '下面按当前时间实时渲染胶囊内容（与浮窗用的是同一套组件）',
        ),
        const SizedBox(height: 12),
        const DesktopSchedulePreview(),
      ],
    );
  }
}

/// 设置项下方的一行小字说明（13pt 次级色，与 [SettingsGroupCard] 的
/// header/footer 同一套排版）。
class _SettingsHint extends StatelessWidget {
  const _SettingsHint(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Text(
        text,
        style: TextStyle(
          fontSize: SettingsLayout.hintFontSize,
          color: scheme.onSurface.withValues(alpha: 0.55),
        ),
      ),
    );
  }
}

/// 统一的「图标 + 标题 + 当前值」选择行，点开弹一个单选项列表。
///
/// 弹出的列表是 [GlassMenu]（从这一行变形展开的玻璃面板），不是 Material 的
/// `SimpleDialog`——后者是一张 Material 卡片 + 一组 `SimpleDialogOption`，
/// 在整片玻璃里完全是另一套语言。
class ChoiceTile<T> extends StatelessWidget {
  const ChoiceTile({
    super.key,
    required this.icon,
    required this.title,
    required this.value,
    required this.options,
    required this.labelOf,
    required this.onChanged,
    this.subtitle,
    this.menuWidth = 220,
    this.menuHeight,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final T value;
  final List<T> options;
  final String Function(T value) labelOf;
  final ValueChanged<T> onChanged;
  final double menuWidth;
  final double? menuHeight;

  @override
  Widget build(BuildContext context) {
    return SettingsChoiceRow<T>(
      icon: icon,
      title: title,
      subtitle: subtitle,
      value: value,
      options: options,
      labelOf: labelOf,
      menuWidth: menuWidth,
      menuHeight: menuHeight,
      onChanged: onChanged,
    );
  }
}

/// 数值型选择行（提前提醒分钟数、横幅时长等，取值集合是离散的）。
class NumberChoiceTile extends StatelessWidget {
  const NumberChoiceTile({
    super.key,
    required this.icon,
    required this.title,
    required this.value,
    required this.options,
    required this.suffix,
    required this.onChanged,
    this.subtitle,
    this.zeroLabel,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final int value;
  final List<int> options;
  final String suffix;
  final ValueChanged<int> onChanged;

  /// 值为 0 时显示的文字（例如「不显示」）；为空则按「0 + 单位」显示。
  final String? zeroLabel;

  String _labelOf(int option) =>
      option == 0 && zeroLabel != null ? zeroLabel! : '$option$suffix';

  @override
  Widget build(BuildContext context) {
    return ChoiceTile<int>(
      icon: icon,
      title: title,
      subtitle: subtitle,
      value: value,
      options: options,
      labelOf: _labelOf,
      menuWidth: 180,
      onChanged: onChanged,
    );
  }
}

/// 滑块行（不透明度 / 缩放）。
///
/// 用 [GlassSlider]（玻璃轨道 + 玻璃拇指），不是 Material 的 `Slider`——后者的
/// 轨道是一条 4px 的 Material 主色条，拇指带 Material 的水波纹与焦点光圈。
class SliderTile extends StatelessWidget {
  const SliderTile({
    super.key,
    required this.icon,
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.label,
    required this.onChanged,
    this.subtitle,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String label;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                icon,
                size: 22,
                color: scheme.onSurface.withValues(alpha: 0.72),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: scheme.onSurface,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurface.withValues(alpha: 0.65),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              SizedBox(
                width: 48,
                child: Text(
                  label,
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: scheme.primary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          GlassSlider(
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            label: label,
            useOwnLayer: true,
            activeColor: scheme.primary.withValues(alpha: 0.85),
            inactiveColor: scheme.onSurface.withValues(alpha: 0.12),
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

/// 桌面课表预览：把浮窗要显示的内容直接画在设置页里。
///
/// 用的是与浮窗完全相同的 [DesktopScheduleLive]，因此「设置改了什么」可以立刻
/// 在这里看到，不必真的开一次浮窗。外面套一层仿桌面底板并把胶囊水平居中，
/// 用来呈现胶囊的形状与「居中悬浮」的观感（窄窗口下胶囊会自动收缩，不会溢出）。
class DesktopSchedulePreview extends StatelessWidget {
  const DesktopSchedulePreview({super.key});

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<DesktopScheduleProvider>();

    return GlassContainer.card(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 28),
      surfaceStyle: GlassSurfaceStyle.solid,
      child: Center(
        child: DesktopScheduleLive(
          width: DesktopBarMetrics.capsuleWidth * provider.scale,
        ),
      ),
    );
  }
}

/// 城市搜索对话框：输入城市名 → 选候选 → 写回设置并立即拉一次天气。
///
/// 之所以不让用户手填经纬度：填错一位就可能取到另一个城市的天气，而
/// Open-Meteo 的地理编码接口免费且支持中文，直接给候选列表更不容易出错。
Future<void> showWeatherCityDialog(BuildContext context) async {
  final provider = context.read<DesktopScheduleProvider>();
  final controller = TextEditingController(text: provider.weatherCity);

  List<GeocodeResult> results = const [];
  bool searching = false;
  String? error;

  await showGlassPanel<void>(
    context,
    maxWidth: 460,
    maxHeight: 560,
    builder: (panelContext) => StatefulBuilder(
      builder: (ctx, setPanelState) {
        Future<void> search() async {
          setPanelState(() {
            searching = true;
            error = null;
          });
          final found = await WeatherService.instance.searchCity(
            controller.text,
          );
          if (!ctx.mounted) return;
          setPanelState(() {
            searching = false;
            results = found;
            if (found.isEmpty) {
              error = '没有找到该城市，试试更完整的名称（例如「杭州」）';
            }
          });
        }

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
              child: Text(
                '设置天气城市',
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: GlassInput(
                            controller: controller,
                            autofocus: true,
                            label: '城市名称',
                            hint: '例如：北京',
                            onSubmitted: (_) => search(),
                          ),
                        ),
                        const SizedBox(width: 8),
                        GlassOnSolid(
                          child: GlassActionButton(
                            onPressed: searching ? null : search,
                            variant: GlassActionVariant.prominent,
                            child: const Text('搜索'),
                          ),
                        ),
                      ],
                    ),
                    if (searching) ...[
                      const SizedBox(height: 12),
                      // 不定进度的转圈保留 Material（GlassProgressIndicator 的
                      // 不定态会 `repeat()`，pumpAndSettle 永不收敛）。
                      const LinearProgressIndicator(),
                    ],
                    if (error != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(ctx).colorScheme.error,
                          fontSize: 13,
                        ),
                      ),
                    ],
                    if (results.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 240),
                        child: ListView(
                          shrinkWrap: true,
                          children: [
                            for (final result in results)
                              GlassListTile(
                                title: Text(result.label),
                                subtitle: Text(
                                  '${result.latitude.toStringAsFixed(2)}, '
                                  '${result.longitude.toStringAsFixed(2)}',
                                ),
                                onTap: () async {
                                  await provider.setWeatherLocation(
                                    city: result.name,
                                    latitude: result.latitude,
                                    longitude: result.longitude,
                                  );
                                  if (ctx.mounted) {
                                    Navigator.of(
                                      ctx,
                                      rootNavigator: true,
                                    ).pop();
                                  }
                                },
                              ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: Align(
                alignment: Alignment.centerRight,
                child: GlassOnSolid(
                  child: GlassActionButton(
                    onPressed: () =>
                        Navigator.of(ctx, rootNavigator: true).pop(),
                    child: const Text('取消'),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    ),
  );

  controller.dispose();
}

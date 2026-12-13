import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:provider/provider.dart';

import '../../providers/personalization_provider.dart';
import '../../services/sync/sync_service.dart';
import 'sync_status_button.dart';
import 'status_bar_layout.dart';

/// 主页顶部状态栏（胶囊条）。
///
/// 单独抽成组件的两个原因：
/// 1. 胶囊是一块圆角容器，按钮的「悬停高亮 / 水波纹」却是按钮自身的
///    Material 绘制的一层叠层（不受祖先装饰影响）：按钮贴在胶囊右端时，
///    叠层的方角会落在胶囊的半圆轮廓之外。这里让按钮外观直接取
///    [StadiumBorder]（胶囊形），叠层便与胶囊右端的半圆重合；同时在胶囊上
///    设置 [Clip.antiAlias]，作为布局再变化时的兜底裁剪。
/// 2. 抽出来后可以脱离 HomePage 的窗口初始化逻辑（window_manager 等）
///    单独做布局测试。
class HomeStatusBar extends StatelessWidget {
  const HomeStatusBar({
    super.key,
    required this.isUnlocked,
    required this.currentCourseName,
    required this.onUnlock,
    required this.onShowUsbKey,
    required this.onLock,
    this.showSyncButton,
    this.bare = false,
  });

  /// 是否已解锁：决定胶囊配色与右侧按钮组。
  final bool isUnlocked;

  /// 当前课程名；为空时显示「无」。
  final String? currentCourseName;

  /// 点击「解锁」：打开解锁浮层。
  final VoidCallback onUnlock;

  /// 点击「密钥」：打开 USB 密钥页面。
  final VoidCallback onShowUsbKey;

  /// 点击「上锁」：立即重新上锁。
  final VoidCallback onLock;

  /// 是否显示同步按钮。
  ///
  /// 默认由 [SyncService.configured] 决定——用户还没配好对象存储时，
  /// 状态栏不该多出一个不知道干什么的图标。测试里可直接传值。
  final bool? showSyncButton;

  /// 只画内容、不画胶囊外壳。
  ///
  /// 给「导航 + 状态栏合并成一条底部栏」那个方案用：外壳（玻璃、投影、
  /// 裁剪、四周留白）由宿主那条大胶囊提供，这里只交出内部这一排内容，
  /// 否则会套出「胶囊里的胶囊」。
  final bool bare;

  /// 右侧文字按钮的统一外观。
  ///
  /// 状态栏胶囊本身已经是液态玻璃，按钮不再叠一层玻璃背景：只用
  /// [StadiumBorder] 让悬停高亮 / 水波纹保持胶囊形，并与胶囊右端半圆重合。
  static ButtonStyle _actionStyle(Color color) => TextButton.styleFrom(
    foregroundColor: color,
    padding: const EdgeInsets.symmetric(horizontal: 12),
    shape: const StadiumBorder(),
  );

  @override
  Widget build(BuildContext context) {
    final glassQuality = context.watch<PersonalizationProvider>().glassQuality;
    // 图标显隐跟着「配置好了没有」走；参数优先（测试可强制指定）。
    //
    // 这里刻意**不**通过 Provider 取 SyncService：状态栏是纯展示组件，
    // 任何宿主（包括布局测试）都不该为了它去准备一个 Provider。
    // SyncService 本身是单例 ChangeNotifier，直接监听即可。
    final forcedSyncVisibility = showSyncButton;
    final accent = isUnlocked ? Colors.green.shade700 : Colors.red.shade600;
    final tint = isUnlocked
        ? Colors.green.withValues(alpha: 0.12)
        : Colors.red.withValues(alpha: 0.12);

    final content = _buildContent(
      context,
      accent: accent,
      tint: tint,
      forcedSyncVisibility: forcedSyncVisibility,
    );

    // 合并方案：外壳由宿主（HomeBottomBar 那条大胶囊）提供，这里只交内容，
    // 且要**紧凑**——底部栏里没有整行的宽度可以浪费，课程名不该撑开一整段
    // 空白把「解锁」顶到最右边去。
    if (bare) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isUnlocked ? Icons.lock_open : Icons.lock,
            size: 15,
            color: accent,
          ),
          const SizedBox(width: 4),
          Text(
            isUnlocked ? '已解锁' : '已锁定',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: accent,
            ),
          ),
          const SizedBox(width: 10),
          Container(
            width: 1,
            height: 14,
            color: Colors.grey.withValues(alpha: 0.3),
          ),
          const SizedBox(width: 10),
          Icon(Icons.school, size: 15, color: Colors.blue.shade700),
          const SizedBox(width: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 180),
            child: Text(
              '课程：${currentCourseName ?? '无'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: Colors.blue.shade700,
              ),
            ),
          ),
          // 同步按钮：只有**配置过**才出现。
          ListenableBuilder(
            listenable: SyncService.instance,
            builder: (context, _) {
              final visible =
                  forcedSyncVisibility ?? SyncService.instance.configured;
              if (!visible) return const SizedBox.shrink();
              return const Padding(
                padding: EdgeInsets.only(left: 6),
                child: SyncStatusButton(),
              );
            },
          ),
          const SizedBox(width: 8),
          if (!isUnlocked)
            TextButton.icon(
              onPressed: onUnlock,
              icon: const Icon(Icons.lock_open, size: 14),
              label: const Text('解锁', style: TextStyle(fontSize: 12)),
              style: _actionStyle(Colors.red),
            )
          else ...[
            TextButton.icon(
              onPressed: onShowUsbKey,
              icon: const Icon(Icons.usb, size: 14),
              label: const Text('密钥', style: TextStyle(fontSize: 12)),
              style: _actionStyle(Colors.indigo),
            ),
            TextButton.icon(
              onPressed: onLock,
              icon: const Icon(Icons.lock, size: 14),
              label: const Text('上锁', style: TextStyle(fontSize: 12)),
              style: _actionStyle(Colors.orange),
            ),
          ],
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.all(StatusBarMetrics.inset),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(StatusBarMetrics.radius),
          boxShadow: [
            BoxShadow(
              color: (isUnlocked ? Colors.green : Colors.red).withValues(
                alpha: 0.12,
              ),
              blurRadius: 12,
              spreadRadius: 0,
            ),
          ],
        ),
        child: GlassContainer(
          width: double.infinity,
          height: StatusBarMetrics.height,
          shape: LiquidRoundedSuperellipse(
            borderRadius: StatusBarMetrics.radius,
          ),
          useOwnLayer: true,
          quality: glassQuality,
          glowIntensity: 0.5,
          settings: LiquidGlassSettings(
            glassColor: tint,
            thickness: 18,
            blur: 12,
            frost: 6,
            frostOpacity: 0.35,
            chromaticAberration: 0.05,
            rimShade: 0.5,
            rimLight: 1.0,
            fresnelStrength: 1.2,
            ambientStrength: 0.18,
            ambientRim: 0.4,
            glowIntensity: 1.0,
            shadowElevation: 0,
            shadow: const [],
          ),
          // 兜底裁剪：按钮的悬停高亮 / 水波纹由按钮自身的 Material 绘制，
          // 形状虽已是胶囊（见 [_actionStyle] 的 [StadiumBorder]），这里仍把
          // 子组件整体裁进胶囊轮廓——万一以后按钮更宽 / 更高或贴边方式改变，
          // 叠层也不会从圆角处溢出。
          child: ClipPath(
            clipper: const ShapeBorderClipper(shape: StadiumBorder()),
            clipBehavior: Clip.antiAlias,
            child: content,
          ),
        ),
      ),
    );
  }

  /// 胶囊里那一排内容（锁状态、课程、同步、操作按钮）。
  ///
  /// 抽出来是为了让「只画内容」的 [bare] 模式能复用同一份，不必把这一排
  /// 写两遍——两遍就会慢慢走样。
  Widget _buildContent(
    BuildContext context, {
    required Color accent,
    required Color tint,
    required bool? forcedSyncVisibility,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
                Padding(
                  padding: const EdgeInsets.only(left: 16),
                  child: Row(
                    children: [
                      Icon(
                        isUnlocked ? Icons.lock_open : Icons.lock,
                        size: 16,
                        color: accent,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        isUnlocked ? '已解锁' : '已锁定',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: accent,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Center(
                        child: Container(
                          width: 1,
                          height: 16,
                          color: Colors.grey.withValues(alpha: 0.3),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Icon(Icons.school, size: 16, color: Colors.blue.shade700),
                      const SizedBox(width: 4),
                    ],
                  ),
                ),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '课程：${currentCourseName ?? '无'}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: Colors.blue.shade700,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                // 同步按钮：只有**配置过**才出现（没配置时这里不该有个点了
                // 没反应的按钮）。图标本身不带文字，点开才展开详情面板。
                ListenableBuilder(
                  listenable: SyncService.instance,
                  builder: (context, _) {
                    final visible =
                        forcedSyncVisibility ??
                        SyncService.instance.configured;
                    if (!visible) return const SizedBox.shrink();
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SyncStatusButton(),
                        const SizedBox(width: 4),
                      ],
                    );
                  },
                ),
                if (!isUnlocked)
                  TextButton.icon(
                    onPressed: onUnlock,
                    icon: const Icon(Icons.lock_open, size: 14),
                    label: const Text('解锁', style: TextStyle(fontSize: 12)),
                    style: _actionStyle(Colors.red),
                  )
                else ...[
                  TextButton.icon(
                    onPressed: onShowUsbKey,
                    icon: const Icon(Icons.usb, size: 14),
                    label: const Text('密钥', style: TextStyle(fontSize: 12)),
                    style: _actionStyle(Colors.indigo),
                  ),
                  TextButton.icon(
                    onPressed: onLock,
                    icon: const Icon(Icons.lock, size: 14),
                    label: const Text('上锁', style: TextStyle(fontSize: 12)),
                    style: _actionStyle(Colors.orange),
                  ),
                ],
      ],
    );
  }
}

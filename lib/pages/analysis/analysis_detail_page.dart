import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../theme/app_theme.dart';
import '../../widgets/glass_buttons.dart';
import 'analysis_page.dart';

/// 图表分析独立页面。
///
/// 由「查询 → 统计报表」跳转进入：
/// - 指定 [targetId]：展示单个学生/小组的图表分析（隐藏目标切换控件）；
/// - [targetId] 为空：等同原「图表分析」Tab 的班级视图（保留学生/小组切换与筛选控件）。
class AnalysisDetailPage extends StatelessWidget {
  const AnalysisDetailPage({
    super.key,
    this.targetType = 'student',
    this.targetId,
    this.title = '图表分析',
  });

  /// 目标类型：'student' | 'group'
  final String targetType;

  /// 目标 ID；为 null 表示「全部」
  final int? targetId;

  /// 页面标题
  final String title;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: appPageBackground(scheme),
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            // 玻璃顶栏：与设置页窄屏页头同一套轻玻璃胶囊，替代原来的
            // Material primaryContainer AppBar（那块紫蓝色与全站玻璃语言不搭）。
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
              child: GlassContainer(
                padding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 5,
                ),
                shape: const LiquidRoundedSuperellipse(borderRadius: 18),
                useOwnLayer: true,
                quality: GlassQuality.standard,
                settings: denseGlassButtonSettings,
                child: DefaultTextStyle(
                  style: Theme.of(context).textTheme.bodyMedium!,
                  child: Row(
                    children: [
                      GlassIconAction(
                        icon: const Icon(Icons.arrow_back_rounded, size: 20),
                        tooltip: '返回',
                        size: 36,
                        foregroundColor: scheme.onSurface,
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                  ),
                ),
              ),
            ),
            // 单一目标（详情）时隐藏目标切换控件，全部视图保留筛选能力
            Expanded(
              child: AnalysisView(
                initialTargetType: targetType,
                initialTargetId: targetId,
                showTargetSelector: targetId == null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

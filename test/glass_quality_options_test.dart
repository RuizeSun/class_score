import 'dart:io';

import 'package:class_score/database/database_helper.dart';
import 'package:class_score/providers/personalization_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' show GlassQuality;
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 「高性能」（GlassQuality.minimal）已下线：设置页不再出现这一档，
/// 历史库里存过 minimal 的用户自动回到均衡档。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('class_score_quality');
    DatabaseHelper.dbDirOverride = p.join(root.path, 'data');
    await DatabaseHelper.instance.database;
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeDatabase();
    DatabaseHelper.dbDirOverride = null;
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('设置页只提供 均衡 / 高质感（Windows 上只有均衡）', () {
    final available = PersonalizationProvider.availableGlassQualities;
    expect(available, isNot(contains(GlassQuality.minimal)));
    expect(available, contains(GlassQuality.standard));
    if (Platform.isWindows) {
      expect(available, [GlassQuality.standard]);
    } else {
      expect(available, [GlassQuality.premium, GlassQuality.standard]);
    }
  });

  test('标签与描述对每个可选档位都有中文文案，且不含已下线档位', () {
    for (final quality in PersonalizationProvider.availableGlassQualities) {
      expect(PersonalizationProvider.glassQualityLabels[quality], isNotNull);
      expect(
        PersonalizationProvider.glassQualityDescriptions[quality],
        isNotNull,
      );
    }
    expect(
      PersonalizationProvider.glassQualityLabels.keys,
      isNot(contains(GlassQuality.minimal)),
    );
    expect(
      PersonalizationProvider.glassQualityDescriptions.keys,
      isNot(contains(GlassQuality.minimal)),
    );
    expect(
      PersonalizationProvider.glassQualityLabels.values.join('|'),
      isNot(contains('高性能')),
    );
  });

  test('历史设置 minimal 启动时自动降级为均衡，不写错档位', () async {
    await DatabaseHelper.instance.setSetting('glass_quality', 'minimal');
    final provider = PersonalizationProvider();
    await provider.init();
    expect(provider.glassQuality, GlassQuality.standard);
    // 存储值也顺带回写为已支持的档位，避免下次启动重复降级。
    final stored = await DatabaseHelper.instance.getSetting('glass_quality');
    expect(stored, GlassQuality.standard.name);
  });

  test('运行时传入 minimal 也会落到均衡，不会写回已下线的档位', () async {
    final provider = PersonalizationProvider();
    await provider.init();
    await provider.setGlassQuality(GlassQuality.minimal);
    expect(provider.glassQuality, GlassQuality.standard);
    // 当前已是均衡档时 setGlassQuality 会提前返回、不写库；关键是不能落成 minimal。
    final stored = await DatabaseHelper.instance.getSetting('glass_quality');
    expect(stored, isNot('minimal'));
  });

  test('均衡档可正常切换并持久化', () async {
    if (Platform.isWindows) return;
    final provider = PersonalizationProvider();
    await provider.init();
    await provider.setGlassQuality(GlassQuality.premium);
    expect(provider.glassQuality, GlassQuality.premium);
    expect(
      await DatabaseHelper.instance.getSetting('glass_quality'),
      GlassQuality.premium.name,
    );
    await provider.setGlassQuality(GlassQuality.standard);
    expect(provider.glassQuality, GlassQuality.standard);
    expect(
      await DatabaseHelper.instance.getSetting('glass_quality'),
      GlassQuality.standard.name,
    );
  });
}
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../database/database_helper.dart';
import '../models/desktop_ball_style.dart';
import '../models/desktop_bar_style.dart';
import '../models/desktop_schedule_state.dart';
import '../models/schedule_adjustment.dart';
import '../models/weather_snapshot.dart';
import '../services/schedule_timeline_service.dart';
import '../services/weather_service.dart';
import '../widgets/desktop_schedule/desktop_schedule_common.dart';

/// 桌面课表（桌面条）的状态中枢。
///
/// 职责有三块，刻意集中在一个 Provider 里：
/// 1. **时间驱动**：每秒 tick 一次，用 `ScheduleTimelineService` 求解当前阶段；
/// 2. **天气**：按「刷新间隔」抽查，失败时回退到数据库里的最近一次结果；
/// 3. **配置**：所有 `desktop_*` 设置项都在这里读写，UI（设置页 / 预览）
///    与窗口层都只从这里取，避免设置值散落各处。
///
/// 为什么不复用 `AuthProvider` 的 10 秒轮询：那是给解锁状态用的，粒度到分钟；
/// 桌面条要显示「距上课还剩 53 秒」，必须有秒级推进。
class DesktopScheduleProvider extends ChangeNotifier {
  // ---- 持久化 key（app_settings 表）----
  static const String _keyEnabled = 'desktop_schedule_enabled';
  static const String _keyPosition = 'desktop_schedule_position';
  static const String _keyLayer = 'desktop_schedule_layer';
  static const String _keyClickThrough = 'desktop_schedule_click_through';
  static const String _keyOpacity = 'desktop_schedule_opacity';
  static const String _keyScale = 'desktop_schedule_scale';
  static const String _keyBallEnabled = 'desktop_ball_enabled';
  static const String _keyBallOffsetX = 'desktop_ball_offset_x';
  static const String _keyBallOffsetY = 'desktop_ball_offset_y';
  static const String _keyForegroundEnabled =
      'desktop_schedule_foreground_enabled';
  static const String _keyForegroundPosition =
      'desktop_schedule_foreground_position';
  static const String _keyForegroundLayer =
      'desktop_schedule_foreground_layer';
  static const String _keyForegroundClickThrough =
      'desktop_schedule_foreground_click_through';
  static const String _keyForegroundOpacity =
      'desktop_schedule_foreground_opacity';
  static const String _keyForegroundScale =
      'desktop_schedule_foreground_scale';
  static const String _keyPreClassAlert = 'desktop_schedule_pre_alert_minutes';
  static const String _keyNoticeDuration = 'desktop_schedule_notice_seconds';
  static const String _keyCountdownSeconds =
      'desktop_schedule_countdown_seconds';
  static const String _keyHintSeconds = 'desktop_schedule_hint_seconds';

  /// 旧版单一「交替间隔」键：仅用于升级后第一次读取时作为回退值。
  static const String _keyLegacyAlternate =
      'desktop_schedule_alternate_seconds';
  static const String _keyWeatherEnabled = 'desktop_weather_enabled';
  static const String _keyWeatherCity = 'desktop_weather_city';
  static const String _keyWeatherLatitude = 'desktop_weather_latitude';
  static const String _keyWeatherLongitude = 'desktop_weather_longitude';
  static const String _keyWeatherRefresh = 'desktop_weather_refresh_minutes';
  static const String _keyWeatherCache = 'desktop_weather_cache';

  /// 秒级推进：倒计时需要每秒刷新，进度条也跟着走。
  static const Duration tickInterval = Duration(seconds: 1);

  /// 天气缓存超过这个时长就不再展示（避免显示昨天的温度）。
  static const Duration weatherStaleAfter = Duration(hours: 6);

  /// 配置项取值范围（设置页与解析兜底共用，避免出现非法值）。
  static const int minPreClassAlertMinutes = 1;
  static const int maxPreClassAlertMinutes = 10;
  static const int minNoticeSeconds = 1;
  static const int maxNoticeSeconds = 10;
  static const int minCountdownSeconds = 0;
  static const int maxCountdownSeconds = 30;
  static const int minHintSeconds = 0;
  static const int maxHintSeconds = 30;

  /// 两个时长的默认值：4 秒 / 4 秒，观感与旧版「每 4 秒交替一次」一致。
  static const int defaultCountdownSeconds = 4;
  static const int defaultHintSeconds = 4;
  static const int minWeatherRefreshMinutes = 5;
  static const int maxWeatherRefreshMinutes = 180;

  bool _isInitialized = false;
  bool get isInitialized => _isInitialized;

  // ---- 配置 ----
  bool _enabled = false;
  bool get enabled => _enabled;

  DesktopBarPosition _position = DesktopBarPosition.top;
  DesktopBarPosition get position => _position;

  DesktopBarLayer _layer = DesktopBarLayer.desktop;
  DesktopBarLayer get layer => _layer;

  bool _clickThrough = true;
  bool get clickThrough => _clickThrough;

  double _opacity = 0.92;
  double get opacity => _opacity;

  double _scale = 1.0;
  double get scale => _scale;

  // ---- 桌面悬浮球 ----
  //
  // 球与「课表开关」相互独立：课表胶囊在屏上时球贴在它右侧（组合整体居中），
  // 否则停在屏幕右上角。位置只来自拖动（设置页不提供偏移滑块）；大小与配色
  // 都不需要设置——球恒等于「胶囊高 × 整体缩放」，颜色直接取胶囊底色。
  bool _ballEnabled = true;
  bool get ballEnabled => _ballEnabled;

  double _ballOffsetX = 0;
  double get ballOffsetX => _ballOffsetX;

  double _ballOffsetY = 0;
  double get ballOffsetY => _ballOffsetY;

  /// 无课表时球到工作区右上角的留白（与胶囊的顶部留白共用一套值）。
  double get ballMargin => DesktopBarMetrics.screenMargin;

  /// 当前缩放下的胶囊高度（逻辑像素）= 球的直径：原生在贴胶囊时直接读胶囊窗口
  /// 的真实高度，无课表时用这个值推算，保证两种落点的球一样大。
  double get scaledCapsuleHeight => DesktopBarMetrics.height * scale;

  // ---- 前台态（有程序在前台时的第二套外观）----
  //
  // 默认关闭：老用户行为完全不变。开启后浮窗按原生探测到的前台状态在
  // [desktopAppearance] 与 [foregroundAppearance] 之间自动切换。
  bool _foregroundEnabled = false;
  bool get foregroundEnabled => _foregroundEnabled;

  DesktopBarPosition _foregroundPosition = DesktopBarPosition.top;
  DesktopBarPosition get foregroundPosition => _foregroundPosition;

  DesktopBarLayer _foregroundLayer = DesktopBarLayer.topMost;
  DesktopBarLayer get foregroundLayer => _foregroundLayer;

  bool _foregroundClickThrough = true;
  bool get foregroundClickThrough => _foregroundClickThrough;

  double _foregroundOpacity = 0.92;
  double get foregroundOpacity => _foregroundOpacity;

  double _foregroundScale = 1.0;
  double get foregroundScale => _foregroundScale;

  int _preClassAlertMinutes = 3;
  int get preClassAlertMinutes => _preClassAlertMinutes;

  int _noticeSeconds = 2;
  int get noticeSeconds => _noticeSeconds;

  int _countdownSeconds = defaultCountdownSeconds;

  /// 上课倒计时里「距上课还剩 …」明细（图三）的显示时长（秒）；0 = 不显示。
  int get countdownSeconds => _countdownSeconds;

  int _hintSeconds = defaultHintSeconds;

  /// 上课倒计时里「准备上课」提醒语（图四）的显示时长（秒）；0 = 不显示。
  int get hintSeconds => _hintSeconds;

  bool _weatherEnabled = true;
  bool get weatherEnabled => _weatherEnabled;

  String _weatherCity = '';
  String get weatherCity => _weatherCity;

  double? _weatherLatitude;
  double? get weatherLatitude => _weatherLatitude;

  double? _weatherLongitude;
  double? get weatherLongitude => _weatherLongitude;

  int _weatherRefreshMinutes = 15;
  int get weatherRefreshMinutes => _weatherRefreshMinutes;

  bool get hasWeatherLocation =>
      _weatherLatitude != null && _weatherLongitude != null;

  // ---- 运行时状态 ----
  DesktopScheduleState _state = DesktopScheduleState(
    phase: DesktopSchedulePhase.restDay,
    slots: const [],
    now: DateTime.now(),
  );
  DesktopScheduleState get state => _state;

  WeatherSnapshot? _weather;
  WeatherSnapshot? get weather => _weather;

  List<Map<String, dynamic>> _courseSchedules = const [];
  List<Map<String, dynamic>> _scheduleAdjustments = const [];

  Timer? _ticker;
  Timer? _weatherTimer;
  bool _weatherLoading = false;

  /// 当前显示的天气文案（无数据时为 null，桌面条隐藏该块）。
  String? get weatherLabel {
    final weather = _weather;
    if (!_weatherEnabled || weather == null) return null;
    if (DateTime.now().difference(weather.updatedAt) > weatherStaleAfter) {
      return null;
    }
    return weather.temperatureLabel;
  }

  WeatherKind? get weatherKind => weatherLabel == null ? null : _weather?.kind;

  /// 上课倒计时（图三 / 图四）此刻该显示哪种内容。
  ///
  /// 相位用「距提醒窗口开始经过的秒数」推导而不是内部计数器：状态自身就是时间的
  /// 函数，重启 / 时间被改动后相位依然连续，也方便单测直接断言；具体规则见
  /// [desktopCountdownView]。非倒计时阶段没有这一层内容，返回
  /// [DesktopCountdownView.none]（此时由 [DesktopSchedulePhase] 决定整条画什么）。
  DesktopCountdownView get countdownView {
    if (_state.phase != DesktopSchedulePhase.preCountdown) {
      return DesktopCountdownView.none;
    }
    final start = _state.phaseStart;
    if (start == null) return DesktopCountdownView.none;
    return desktopCountdownView(
      elapsed: _state.now.difference(start),
      countdownSeconds: _countdownSeconds,
      hintSeconds: _hintSeconds,
    );
  }

  /// 读取设置、恢复天气缓存并启动计时器；重复调用无副作用。
  Future<void> init() async {
    if (_isInitialized) return;

    // 所有 `desktop_*` 设置项一次性读回。
    //
    // 以前是 ~20 次串行 getSetting：启动时每条都要等一轮数据库往返，
    // 桌面条与主页都要等这些 await 结束才出得来。这里一次 IN 查询取全，
    // 业务逻辑（各键的默认值与解析规则）完全不变。
    final raw = await DatabaseHelper.instance.getSettings(const [
      _keyEnabled,
      _keyPosition,
      _keyLayer,
      _keyClickThrough,
      _keyOpacity,
      _keyScale,
      _keyBallEnabled,
      _keyBallOffsetX,
      _keyBallOffsetY,
      _keyForegroundEnabled,
      _keyForegroundPosition,
      _keyForegroundLayer,
      _keyForegroundClickThrough,
      _keyForegroundOpacity,
      _keyForegroundScale,
      _keyPreClassAlert,
      _keyNoticeDuration,
      _keyCountdownSeconds,
      _keyHintSeconds,
      _keyLegacyAlternate,
      _keyWeatherEnabled,
      _keyWeatherCity,
      _keyWeatherLatitude,
      _keyWeatherLongitude,
      _keyWeatherRefresh,
      _keyWeatherCache,
    ]);

    bool readBool(String key, {required bool fallback}) {
      final value = raw[key];
      if (value == null) return fallback;
      return value == 'true';
    }

    _enabled = readBool(_keyEnabled, fallback: false);
    _position = _parsePosition(raw[_keyPosition]);
    _layer = _parseLayer(raw[_keyLayer]);
    _clickThrough = readBool(_keyClickThrough, fallback: true);
    _opacity = _parseDouble(raw[_keyOpacity], 0.92).clamp(0.3, 1.0);
    _scale = _parseDouble(raw[_keyScale], 1.0).clamp(0.8, 1.6);
    _ballEnabled = readBool(_keyBallEnabled, fallback: true);
    _ballOffsetX = clampBallOffset(_parseDouble(raw[_keyBallOffsetX], 0));
    _ballOffsetY = clampBallOffset(_parseDouble(raw[_keyBallOffsetY], 0));
    _foregroundEnabled = readBool(_keyForegroundEnabled, fallback: false);
    _foregroundPosition = _parsePosition(
      raw[_keyForegroundPosition],
      fallback: DesktopBarPosition.top,
    );
    // 前台态默认置顶：程序盖在桌面上时，桌面级的胶囊会被完全挡住，
    // 功能看起来就像坏了。
    _foregroundLayer = _parseLayer(
      raw[_keyForegroundLayer],
      fallback: DesktopBarLayer.topMost,
    );
    _foregroundClickThrough = readBool(
      _keyForegroundClickThrough,
      fallback: true,
    );
    _foregroundOpacity = _parseDouble(
      raw[_keyForegroundOpacity],
      0.92,
    ).clamp(0.3, 1.0);
    _foregroundScale = _parseDouble(raw[_keyForegroundScale], 1.0).clamp(
      0.8,
      1.6,
    );
    _preClassAlertMinutes = _parseInt(
      raw[_keyPreClassAlert],
      _preClassAlertMinutes,
    ).clamp(minPreClassAlertMinutes, maxPreClassAlertMinutes);
    _noticeSeconds = _parseInt(
      raw[_keyNoticeDuration],
      _noticeSeconds,
    ).clamp(minNoticeSeconds, maxNoticeSeconds);
    // 旧版只有一个「交替间隔」：升级后第一次读取时把它当作两个时长的初值，
    // 只要用户改过任意一个，新键就已写入，后续不再受它影响。
    final legacyAlternate = _parseInt(
      raw[_keyLegacyAlternate],
      defaultCountdownSeconds,
    );
    _countdownSeconds = _parseInt(
      raw[_keyCountdownSeconds],
      legacyAlternate,
    ).clamp(minCountdownSeconds, maxCountdownSeconds);
    _hintSeconds = _parseInt(
      raw[_keyHintSeconds],
      legacyAlternate,
    ).clamp(minHintSeconds, maxHintSeconds);
    _weatherEnabled = readBool(_keyWeatherEnabled, fallback: true);
    _weatherCity = raw[_keyWeatherCity] ?? '';
    _weatherLatitude = _parseNullableDouble(raw[_keyWeatherLatitude]);
    _weatherLongitude = _parseNullableDouble(raw[_keyWeatherLongitude]);
    _weatherRefreshMinutes = _parseInt(
      raw[_keyWeatherRefresh],
      _weatherRefreshMinutes,
    ).clamp(minWeatherRefreshMinutes, maxWeatherRefreshMinutes);
    _weather = _parseWeatherCache(raw[_keyWeatherCache]);

    _isInitialized = true;
    _restartTicker();
    _recompute(force: true);
    // 天气不阻塞启动：首次取数最长会等一个网络超时，若同步等待，桌面条要好几秒
    // 才出现；先显示课表，天气到了再补上。
    unawaited(refreshWeather());
    _weatherTimer?.cancel();
    _weatherTimer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => refreshWeather(),
    );
  }

  /// 设置被清空 / 整库替换后重新读取全部桌面课表设置。
  ///
  /// 只有「缺省时回退到当前值」的几项需要手动复位，其余键在 [init] 里缺省
  /// 都会回到默认值。
  Future<void> reloadFromDatabase() async {
    _preClassAlertMinutes = 3;
    _noticeSeconds = 2;
    _weatherRefreshMinutes = 15;
    _isInitialized = false;
    await init();
  }

  /// 课表数据变化时由外部（AuthProvider 的监听）推入。
  void updateSchedules(
    List<Map<String, dynamic>> courseSchedules,
    List<Map<String, dynamic>> scheduleAdjustments, {
    DateTime? now,
  }) {
    _courseSchedules = courseSchedules;
    _scheduleAdjustments = scheduleAdjustments;
    // 显式失效时间线缓存：外部可能传入同一个列表实例（原地修改后重推），
    // 只靠 identical 判断会漏掉这种「内容变了、对象没变」的情况。
    _cachedSlots = null;
    _recompute(now: now, force: true);
  }

  /// 让测试直接驱动一次「秒级 tick」（不启动真实定时器、不读数据库）。
  @visibleForTesting
  void tickForTest(DateTime now) => _recompute(now: now);

  /// 最近一次已通知监听者的渲染指纹（见 [_renderSignature]）。
  String? _lastRenderSignature;

  /// 当天时间线的缓存（见 [_timelineFor]）。
  List<ScheduleSlot>? _cachedSlots;
  List<Map<String, dynamic>>? _cachedSlotsSource;
  List<Map<String, dynamic>>? _cachedSlotsAdjustments;
  DateTime? _cachedSlotsDay;
  int? _cachedSlotsWeekday;

  /// 取当天课表时间线；课表 / 调休 / 日期 / 生效星期都没变时复用上次结果。
  ///
  /// `buildTimeline` 每次都要遍历全部课程、逐条解析时间字符串并排序。桌面条
  /// 每秒 tick 一次，这份结果在一整天里其实只跟「课表数据 + 生效星期」有关，
  /// 没有任何理由每秒重算一遍。
  List<ScheduleSlot> _timelineFor(DateTime moment) {
    final weekday = ScheduleAdjustment.effectiveWeekdayFor(
      _scheduleAdjustments,
      moment,
    );
    final day = DateTime(moment.year, moment.month, moment.day);
    final cached = _cachedSlots;
    if (cached != null &&
        identical(_cachedSlotsSource, _courseSchedules) &&
        identical(_cachedSlotsAdjustments, _scheduleAdjustments) &&
        _cachedSlotsDay == day &&
        _cachedSlotsWeekday == weekday) {
      return cached;
    }

    final slots = ScheduleTimelineService.buildTimeline(
      _courseSchedules,
      effectiveWeekday: weekday,
      day: day,
    );
    _cachedSlots = slots;
    _cachedSlotsSource = _courseSchedules;
    _cachedSlotsAdjustments = _scheduleAdjustments;
    _cachedSlotsDay = day;
    _cachedSlotsWeekday = weekday;
    return slots;
  }

  /// 以 [now]（默认当前时间）重新求解状态。
  ///
  /// 状态本身必须每秒重算（倒计时文案与进度条都按秒推进），但**显示内容**变化的
  /// 频率低得多：状态块的「-Nmin」是分钟粒度，进度条 1% 的步进肉眼就够
  /// （40 分钟的课每 24 秒才动一格）。因此这里用渲染指纹去重，内容没变就不再
  /// [notifyListeners]——主窗口的 `_syncDesktopBar` 是本 Provider 的监听者，
  /// 每拍都要查窗口状态、探浮窗是否存在并跨引擎推一次内容（见 main.dart），
  /// 去重后这些每秒开销在没内容变化时全部消失。
  ///
  /// [force] 用于配置变更 / 课表变化 / 初始化：这些场景必须让监听者收到一次通知。
  void _recompute({DateTime? now, bool force = false}) {
    final moment = now ?? DateTime.now();
    final next = ScheduleTimelineService.resolve(
      courseSchedules: _courseSchedules,
      adjustments: _scheduleAdjustments,
      now: moment,
      preClassAlert: Duration(minutes: _preClassAlertMinutes),
      noticeDuration: Duration(seconds: _noticeSeconds),
      // 复用当天时间线：课表没变时不再逐秒重排 / 重解析课程时间。
      prebuiltSlots: _timelineFor(moment),
    );
    _state = next;

    final signature = _renderSignature(next);
    if (!force && signature == _lastRenderSignature) return;
    _lastRenderSignature = signature;
    notifyListeners();
  }

  /// 渲染指纹：把所有会改变桌面条 / 预览外观的字段拼成一个字符串。
  ///
  /// 覆盖三类内容：阶段（决定整条画什么）、时间派生文案（状态块「-Nmin」、
  /// 倒计时「N 秒」）、以及课程列表与进度条区间。天气不进指纹——它有自己的
  /// 刷新通知（见 [refreshWeather]）。
  String _renderSignature(DesktopScheduleState state) {
    final isCountdown = state.phase == DesktopSchedulePhase.preCountdown;
    // 进度精度：倒计时阶段要逐秒（图三写着「还剩 53 秒」）；其余阶段按 1% 量化
    // 即可——长阶段的进度条每格只动一两个像素，逐秒重画看不出区别。
    final secondSensitive = isCountdown && _countdownSeconds > 0;
    final tick = secondSensitive
        ? state.remaining.inSeconds
        : (state.progress * 100).round();

    return [
      state.phase.name,
      tick,
      // 状态块里的剩余时间（图一「-2min」/ 图六「-40min」）：只有常态条会渲染，
      // 别的阶段不进指纹——否则提示横幅 / 倒计时阶段的余秒变化会被误判成内容变了。
      _chipLabel(state),
      // 倒计时明细文案（图三「距上课还剩 2 分 58 秒」）：同理只在倒计时阶段生效。
      isCountdown
          ? ScheduleTimelineService.formatCountdown(state.remaining)
          : '',
      // 图三 / 图四的交替周期
      _countdownSeconds,
      _hintSeconds,
      // 课程列表、当前 / 下一节课的课程名与时间
      state.slots
          .map(
            (slot) =>
                '${slot.courseName}${ScheduleSlot.formatTime(slot.start)}-'
                '${ScheduleSlot.formatTime(slot.end)}',
          )
          .join(','),
      // 进度条区间（同一阶段内恒定，阶段切换时立刻变化）
      state.phaseStart?.toIso8601String() ?? '',
      state.phaseEnd?.toIso8601String() ?? '',
    ].join('|');
  }

  /// 常态条状态块的剩余时间文案；当前阶段不画状态块时为空串。
  String _chipLabel(DesktopScheduleState state) {
    final showsChip =
        state.phase == DesktopSchedulePhase.inClass ||
        state.phase == DesktopSchedulePhase.breakTime;
    return showsChip
        ? ScheduleTimelineService.formatChipRemaining(state.remaining)
        : '';
  }

  // ---- 配置写入：全部落库，设置页只调这些方法 ----

  Future<void> setEnabled(bool value) async {
    if (_enabled == value) return;
    _enabled = value;
    await _save(_keyEnabled, value.toString());
    notifyListeners();
    if (value) await refreshWeather(force: true);
  }

  Future<void> setPosition(DesktopBarPosition value) async {
    if (_position == value) return;
    _position = value;
    await _save(_keyPosition, value.name);
    notifyListeners();
  }

  Future<void> setLayer(DesktopBarLayer value) async {
    if (_layer == value) return;
    _layer = value;
    await _save(_keyLayer, value.name);
    notifyListeners();
  }

  Future<void> setClickThrough(bool value) async {
    if (_clickThrough == value) return;
    _clickThrough = value;
    await _save(_keyClickThrough, value.toString());
    notifyListeners();
  }

  Future<void> setOpacity(double value) async {
    final clamped = value.clamp(0.3, 1.0);
    if (_opacity == clamped) return;
    _opacity = clamped;
    await _save(_keyOpacity, clamped.toString());
    notifyListeners();
  }

  Future<void> setScale(double value) async {
    final clamped = value.clamp(0.8, 1.6);
    if (_scale == clamped) return;
    _scale = clamped;
    await _save(_keyScale, clamped.toString());
    notifyListeners();
  }

  // ---- 桌面悬浮球配置写入 ----

  Future<void> setBallEnabled(bool value) async {
    if (_ballEnabled == value) return;
    _ballEnabled = value;
    await _save(_keyBallEnabled, value.toString());
    notifyListeners();
  }

  /// 记录一次拖动结果：原生松手时回传的偏移（相对右上角默认位置）。
  Future<void> setBallOffset(double x, double y) async {
    final clampedX = clampBallOffset(x);
    final clampedY = clampBallOffset(y);
    if (clampedX == _ballOffsetX && clampedY == _ballOffsetY) return;
    _ballOffsetX = clampedX;
    _ballOffsetY = clampedY;
    await _save(_keyBallOffsetX, clampedX.toString());
    await _save(_keyBallOffsetY, clampedY.toString());
    notifyListeners();
  }

  /// 把球放回屏幕右上角的默认位置。
  Future<void> resetBallOffset() => setBallOffset(0, 0);

  // ---- 前台态配置写入 ----

  Future<void> setForegroundEnabled(bool value) async {
    if (_foregroundEnabled == value) return;
    _foregroundEnabled = value;
    await _save(_keyForegroundEnabled, value.toString());
    notifyListeners();
  }

  Future<void> setForegroundPosition(DesktopBarPosition value) async {
    if (_foregroundPosition == value) return;
    _foregroundPosition = value;
    await _save(_keyForegroundPosition, value.name);
    notifyListeners();
  }

  Future<void> setForegroundLayer(DesktopBarLayer value) async {
    if (_foregroundLayer == value) return;
    _foregroundLayer = value;
    await _save(_keyForegroundLayer, value.name);
    notifyListeners();
  }

  Future<void> setForegroundClickThrough(bool value) async {
    if (_foregroundClickThrough == value) return;
    _foregroundClickThrough = value;
    await _save(_keyForegroundClickThrough, value.toString());
    notifyListeners();
  }

  Future<void> setForegroundOpacity(double value) async {
    final clamped = value.clamp(0.3, 1.0);
    if (_foregroundOpacity == clamped) return;
    _foregroundOpacity = clamped;
    await _save(_keyForegroundOpacity, clamped.toString());
    notifyListeners();
  }

  Future<void> setForegroundScale(double value) async {
    final clamped = value.clamp(0.8, 1.6);
    if (_foregroundScale == clamped) return;
    _foregroundScale = clamped;
    await _save(_keyForegroundScale, clamped.toString());
    notifyListeners();
  }

  /// 提前提醒时间（分钟）：越早进入「即将上课 → 倒计时」流程。
  Future<void> setPreClassAlertMinutes(int value) async {
    final clamped = value.clamp(minPreClassAlertMinutes, maxPreClassAlertMinutes);
    if (_preClassAlertMinutes == clamped) return;
    _preClassAlertMinutes = clamped;
    await _save(_keyPreClassAlert, clamped.toString());
    _recompute(force: true);
  }

  /// 图二 / 图五横幅的显示时长（秒）。
  Future<void> setNoticeSeconds(int value) async {
    final clamped = value.clamp(minNoticeSeconds, maxNoticeSeconds);
    if (_noticeSeconds == clamped) return;
    _noticeSeconds = clamped;
    await _save(_keyNoticeDuration, clamped.toString());
    _recompute(force: true);
  }

  /// 倒计时明细（图三）的显示时长（秒）；0 = 不显示倒计时。
  Future<void> setCountdownSeconds(int value) async {
    final clamped = value.clamp(minCountdownSeconds, maxCountdownSeconds);
    if (_countdownSeconds == clamped) return;
    _countdownSeconds = clamped;
    await _save(_keyCountdownSeconds, clamped.toString());
    notifyListeners();
  }

  /// 「准备上课」提醒语（图四）的显示时长（秒）；0 = 不显示提醒语。
  Future<void> setHintSeconds(int value) async {
    final clamped = value.clamp(minHintSeconds, maxHintSeconds);
    if (_hintSeconds == clamped) return;
    _hintSeconds = clamped;
    await _save(_keyHintSeconds, clamped.toString());
    notifyListeners();
  }

  Future<void> setWeatherEnabled(bool value) async {
    if (_weatherEnabled == value) return;
    _weatherEnabled = value;
    await _save(_keyWeatherEnabled, value.toString());
    notifyListeners();
    if (value) await refreshWeather(force: true);
  }

  /// 设置天气位置（城市名 + 经纬度），设置页选好城市后调用。
  Future<void> setWeatherLocation({
    required String city,
    required double latitude,
    required double longitude,
  }) async {
    _weatherCity = city;
    _weatherLatitude = latitude;
    _weatherLongitude = longitude;
    await _save(_keyWeatherCity, city);
    await _save(_keyWeatherLatitude, latitude.toString());
    await _save(_keyWeatherLongitude, longitude.toString());
    notifyListeners();
    await refreshWeather(force: true);
  }

  Future<void> setWeatherRefreshMinutes(int value) async {
    final clamped = value.clamp(
      minWeatherRefreshMinutes,
      maxWeatherRefreshMinutes,
    );
    if (_weatherRefreshMinutes == clamped) return;
    _weatherRefreshMinutes = clamped;
    await _save(_keyWeatherRefresh, clamped.toString());
    notifyListeners();
  }
  // ---- 天气 ----

  /// 取一次天气；未到刷新间隔（且非强制）时直接跳过。
  ///
  /// 失败时保留上一次结果（[weatherLabel] 会按 [weatherStaleAfter] 判定是否
  /// 还能用），因此断网不会让桌面条出现空档或报错。
  Future<void> refreshWeather({bool force = false}) async {
    if (!_weatherEnabled || !hasWeatherLocation || _weatherLoading) return;

    final cached = _weather;
    if (!force && cached != null) {
      final age = DateTime.now().difference(cached.updatedAt);
      if (age < Duration(minutes: _weatherRefreshMinutes)) return;
    }

    _weatherLoading = true;
    try {
      final snapshot = await WeatherService.instance.fetchCurrent(
        latitude: _weatherLatitude!,
        longitude: _weatherLongitude!,
        locationName: _weatherCity,
      );
      if (snapshot != null) {
        _weather = snapshot;
        try {
          await _save(_keyWeatherCache, jsonEncode(snapshot.toJson()));
        } catch (error) {
          // 缓存写库失败不该让天气功能报错：下一次刷新会再试一次。
          debugPrint('天气缓存写入失败：$error');
        }
      }
    } finally {
      _weatherLoading = false;
      notifyListeners();
    }
  }

  /// 推送给桌面浮窗的数据快照。
  ///
  /// 浮窗运行在独立的 Flutter engine（独立 isolate）里，不让它直接读数据库；
  /// 主窗口把「已算好的状态 + 外观参数」整体推过去，两边渲染同一份数据。
  /// 外观参数也放在这里，浮窗发现变化时再调原生通道设置窗口样式。
  ///
  /// [ballVisible] 由主窗口按「球此刻是否真的在屏幕上」传入：球隐藏时让位归零，
  /// 胶囊回到真正的水平居中（见 [desktopBallReserve]）。
  Map<String, dynamic> toBarPayload({bool ballVisible = true}) {
    final label = weatherLabel;
    final reserve = desktopBallReserve(
      ballEnabled: _ballEnabled,
      ballVisible: ballVisible,
    );
    return {
      'state': _state.toJson(),
      'weather_label': label,
      'weather_kind': label == null ? null : _weather!.kind.name,
      'weather_description': label == null ? null : _weather!.description,
      'countdown_view': countdownView.name,
      // 桌面态（无程序遮挡）：键名沿用旧字段，浮窗解析向后兼容。
      'scale': _scale,
      'opacity': _opacity,
      'position': _position.name,
      'layer': _layer.name,
      'click_through': _clickThrough,
      // 前台态（有程序在前台）：开关 + 第二套外观，由浮窗按原生探测到的
      // 前台状态与开关一起选出实际生效值（pickDesktopBarAppearance）。
      'foreground_enabled': _foregroundEnabled,
      'foreground_scale': _foregroundScale,
      'foreground_opacity': _foregroundOpacity,
      'foreground_position': _foregroundPosition.name,
      'foreground_layer': _foregroundLayer.name,
      'foreground_click_through': _foregroundClickThrough,
      // 悬浮球占位（只有球开着才让位，关掉即回到老布局）：原生按
      // gap + 胶囊高 × ratio 算出让位宽度并把胶囊左移半个让位，使
      // 「胶囊 + 悬浮球」整体居中。ratio 恒为 1（球与胶囊等高），这两个值与
      // 推给球的是同一套，两边算出的整数必然一致。
      'ball_gap': reserve.gap,
      'ball_ratio': reserve.ratio,
    };
  }

  // ---- 内部工具 ----

  Future<void> _save(String key, String value) =>
      DatabaseHelper.instance.setSetting(key, value);

  static int _parseInt(String? value, int fallback) =>
      int.tryParse(value ?? '') ?? fallback;

  static double _parseDouble(String? value, double fallback) =>
      double.tryParse(value ?? '') ?? fallback;

  static double? _parseNullableDouble(String? value) =>
      double.tryParse(value ?? '');

  static DesktopBarPosition _parsePosition(
    String? value, {
    DesktopBarPosition fallback = DesktopBarPosition.top,
  }) =>
      DesktopBarPosition.values.firstWhere(
        (item) => item.name == value,
        orElse: () => fallback,
      );

  static DesktopBarLayer _parseLayer(
    String? value, {
    DesktopBarLayer fallback = DesktopBarLayer.desktop,
  }) =>
      DesktopBarLayer.values.firstWhere(
        (item) => item.name == value,
        orElse: () => fallback,
      );

  static WeatherSnapshot? _parseWeatherCache(String? value) {
    if (value == null || value.isEmpty) return null;
    try {
      return WeatherSnapshot.fromJson(
        jsonDecode(value) as Map<String, dynamic>,
      );
    } catch (_) {
      return null;
    }
  }

  void _restartTicker() {
    _ticker?.cancel();
    _ticker = Timer.periodic(
      tickInterval,
      (_) => _recompute(),
    );
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _weatherTimer?.cancel();
    super.dispose();
  }
}

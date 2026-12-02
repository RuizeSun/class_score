import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' show LiquidOval;

import 'glass_buttons.dart';

/// 圆形数字键的直径（宽高相同，保证按键是正圆）。
const double _keyDiameter = 60;

/// 同一行相邻按键之间的水平间距（每个键左右各留一半，行的首尾同样留一半）。
const double _keyGap = 12;

/// 键位布局：3 列 × 4 行（前三行为 1~9，第四行为「清空 / 0 / ⌫」）。
const int _keyColumns = 3;
const int _keyRows = 4;

/// 3×4 的圆形数字键盘。
///
/// [PinPad] 与 [LongPinPad] 只在「顶部提示」和「确认按钮」上不同，键盘本身
/// 完全一致；抽出来共用一份，避免两份重复的 _keyLabel / _buildKey 各自漂移
/// （改键位或改外观时只改到一处）。
class _NumpadKeys extends StatefulWidget {
  const _NumpadKeys({
    required this.currentPin,
    required this.onPinChanged,
    required this.maxLength,
    this.onConfirm,
    this.glassKeys = false,
  });

  /// 已输入的 PIN。
  final String currentPin;

  /// 输入变化回调：数字追加、退格、清空都通过它回传。
  final ValueChanged<String> onPinChanged;

  /// 允许输入的最大位数；达到该长度时自动调用 [onConfirm]。
  final int maxLength;

  /// 输入满 [maxLength] 位后的自动确认回调，为 null 时只做长度限制。
  final VoidCallback? onConfirm;

  /// 是否为深色玻璃面板使用半透明按键外观。
  final bool glassKeys;

  @override
  State<_NumpadKeys> createState() => _NumpadKeysState();
}

class _NumpadKeysState extends State<_NumpadKeys> {
  /// 数字键盘也是键盘可输入的。
  ///
  /// 六个圆钮靠鼠标点，在触控板/自动化脚本下很容易漏点（点三下只登记一下），
  /// 而且长 PIN（最多 100 位）纯靠点会点到手酸。这里挂一个不可见的焦点节点，
  /// 让 0-9 / Backspace / Delete / Enter 与点按钮走**同一套** _handleKey，
  /// 行为（位数上限、满位自动确认、清空）完全一致，不给键盘开小灶。
  final FocusNode _keyboardFocus = FocusNode(debugLabel: 'pin-numpad');

  @override
  void initState() {
    super.initState();
    // 进页面即可直接敲键盘：数字键盘出现的地方没有别的输入框会用键盘，
    // 所以这里直接抢焦点（否则要先点一下某个圆钮才「活」）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _keyboardFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _keyboardFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _keyboardFocus,
      onKeyEvent: _onKeyEvent,
      child: Listener(
        // 用 Listener 而不是 GestureDetector：只旁听指针、不影响按钮自己的点击，
        // 点过键盘任意一处之后焦点回到这里，接着就能继续用键盘输入。
        onPointerDown: (_) => _keyboardFocus.requestFocus(),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (int row = 0; row < _keyRows; row++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (int col = 0; col < _keyColumns; col++)
                      _buildKey(_keyLabel(row, col)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 物理键盘 → 与点按钮相同的一次按键。
  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    // 只认按下：否则同一次敲击会因 KeyUp 再记一位（连敲三位变成六位）。
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.backspace ||
        key == LogicalKeyboardKey.delete) {
      _handleKey('⌫');
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final confirm = widget.onConfirm;
      if (confirm != null && widget.currentPin.length >= 6) {
        HapticFeedback.lightImpact();
        confirm();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.escape) return KeyEventResult.ignored;

    final label = _digitOf(key, event);
    if (label != null) {
      _handleKey(label);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// 按键 → '0'~'9'。
  ///
  /// 优先用 [event.character]（布局/输入法给出的实际字符），但数字小键盘位
  /// 在某些布局与合成事件里拿不到 character，只有 keyLabel（例如 numpad7 的
  /// keyLabel 是 "Numpad 7"），所以再按逻辑键号兜一层，最后才看 keyLabel。
  /// 三条路都只在确实落在 0-9 时返回，不认识的键一律不处理。
  String? _digitOf(LogicalKeyboardKey key, KeyEvent event) {
    final character = event.character;
    if (character != null && character.length == 1) {
      final code = character.codeUnitAt(0);
      if (code >= 0x30 && code <= 0x39) return character;
      // 小键盘按下但拿不到字符时退回键号，别在这里直接放弃。
    }
    final numpad = _numpadDigits[key];
    if (numpad != null) return numpad;
    final label = key.keyLabel;
    if (label.length == 1) {
      final code = label.codeUnitAt(0);
      if (code >= 0x30 && code <= 0x39) return label;
    }
    return null;
  }

  /// 数字小键盘 0-9 的逻辑键 → 字符。
  ///
  /// 不能写成 `const` map：LogicalKeyboardKey 重载了 `==`/`hashCode`，
  /// 常量 map 的键必须用原始相等性。
  static final Map<LogicalKeyboardKey, String> _numpadDigits = {
    LogicalKeyboardKey.numpad0: '0',
    LogicalKeyboardKey.numpad1: '1',
    LogicalKeyboardKey.numpad2: '2',
    LogicalKeyboardKey.numpad3: '3',
    LogicalKeyboardKey.numpad4: '4',
    LogicalKeyboardKey.numpad5: '5',
    LogicalKeyboardKey.numpad6: '6',
    LogicalKeyboardKey.numpad7: '7',
    LogicalKeyboardKey.numpad8: '8',
    LogicalKeyboardKey.numpad9: '9',
  };

  /// 每个键位的标签：前三行是 1~9，最后一行是「清空 / 0 / ⌫」。
  String _keyLabel(int row, int col) {
    if (row == _keyRows - 1) {
      if (col == 0) return '清空';
      if (col == 1) return '0';
      return '⌫';
    }
    return '${row * _keyColumns + col + 1}';
  }

  void _handleKey(String label) {
    HapticFeedback.lightImpact();
    final currentPin = widget.currentPin;
    if (label == '⌫') {
      if (currentPin.isNotEmpty) {
        widget.onPinChanged(currentPin.substring(0, currentPin.length - 1));
      }
    } else if (label == '清空') {
      widget.onPinChanged('');
    } else {
      if (currentPin.length < widget.maxLength) {
        final newPin = currentPin + label;
        widget.onPinChanged(newPin);
        // 输入满位数后自动确认
        if (newPin.length == widget.maxLength && widget.onConfirm != null) {
          widget.onConfirm!();
        }
      }
    }
  }

  Widget _buildKey(String label) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: _keyGap / 2),
      child: SizedBox(
        width: _keyDiameter,
        height: _keyDiameter,
        child: GlassActionButton(
          height: _keyDiameter,
          padding: EdgeInsets.zero,
          shape: const LiquidOval(),
          foregroundColor: Colors.black87,
          tintColor: widget.glassKeys
              ? Colors.white.withValues(alpha: 0.42)
              : Colors.grey.withValues(alpha: 0.16),
          onPressed: () => _handleKey(label),
          // 「清空」是两个字，用数字键的字号放进圆内会溢出，单独缩小。
          child: Text(
            label,
            style: TextStyle(
              fontSize: label.length > 1 ? 15 : 22,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      ),
    );
  }
}

class LongPinPad extends StatelessWidget {
  final int maxLength;
  final String currentPin;
  final ValueChanged<String> onPinChanged;
  final VoidCallback? onConfirm;
  final bool glassKeys;

  const LongPinPad({
    super.key,
    this.maxLength = 100,
    required this.currentPin,
    required this.onPinChanged,
    this.onConfirm,
    this.glassKeys = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Length indicator
        Text(
          '${currentPin.length} / $maxLength',
          style: TextStyle(
            fontSize: 14,
            color: glassKeys ? Colors.black54 : Colors.grey.shade600,
          ),
        ),
        const SizedBox(height: 16),
        // Number pad
        _NumpadKeys(
          currentPin: currentPin,
          onPinChanged: onPinChanged,
          maxLength: maxLength,
          onConfirm: onConfirm,
          glassKeys: glassKeys,
        ),
        const SizedBox(height: 8),
        // Confirm button
        SizedBox(
          width: 200,
          height: 44,
          child: GlassActionButton(
            height: 44,
            padding: EdgeInsets.zero,
            variant: GlassActionVariant.prominent,
            tintColor: Colors.indigo.withValues(alpha: 0.62),
            foregroundColor: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.bold,
            onPressed: currentPin.length >= 6 && onConfirm != null
                ? onConfirm
                : null,
            child: const Text('确认'),
          ),
        ),
      ],
    );
  }
}

class PinPad extends StatelessWidget {
  final int pinLength;
  final String currentPin;
  final ValueChanged<String> onPinChanged;
  final VoidCallback? onConfirm;
  final bool glassKeys;

  const PinPad({
    super.key,
    this.pinLength = 6,
    required this.currentPin,
    required this.onPinChanged,
    this.onConfirm,
    this.glassKeys = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Pin indicator dots
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(pinLength, (i) {
            final filled = i < currentPin.length;
            return Container(
              margin: const EdgeInsets.symmetric(horizontal: 6),
              width: 16,
              height: 16,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: filled ? Colors.indigo : Colors.grey.shade300,
                border: Border.all(
                  color: glassKeys
                      ? Colors.white.withValues(alpha: 0.8)
                      : Colors.grey.shade400,
                ),
              ),
            );
          }),
        ),
        const SizedBox(height: 24),
        // Number pad
        _NumpadKeys(
          currentPin: currentPin,
          onPinChanged: onPinChanged,
          maxLength: pinLength,
          onConfirm: onConfirm,
          glassKeys: glassKeys,
        ),
      ],
    );
  }
}

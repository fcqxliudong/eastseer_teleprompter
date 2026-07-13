import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 蓝牙/音量键等硬件按键翻页（Android/iOS 原生拦截音量键，Flutter 监听方向键）。
class HardwareScrollService {
  HardwareScrollService._();
  static final HardwareScrollService instance = HardwareScrollService._();

  static const _controlChannel =
      MethodChannel('com.eastseer.teleprompter/hardware_scroll_control');
  static const _invokeChannel =
      MethodChannel('com.eastseer.teleprompter/hardware_scroll_invoke');

  void Function(String direction)? onPageScroll;
  bool _enabled = false;
  DateTime _lastEvent = DateTime.fromMillisecondsSinceEpoch(0);
  static const Duration _debounce = Duration(milliseconds: 280);

  bool _handleKeyEvent(KeyEvent event) {
    if (!_enabled || event is! KeyDownEvent) return false;

    final key = event.logicalKey;
    String? direction;
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.pageUp) {
      direction = 'up';
    } else if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.pageDown) {
      direction = 'down';
    } else if (key == LogicalKeyboardKey.audioVolumeUp) {
      direction = 'up';
    } else if (key == LogicalKeyboardKey.audioVolumeDown) {
      direction = 'down';
    }

    if (direction == null) return false;
    _emit(direction);
    return true;
  }

  void _emit(String direction) {
    final now = DateTime.now();
    if (now.difference(_lastEvent) < _debounce) return;
    _lastEvent = now;
    debugPrint('[硬件翻页] $direction');
    onPageScroll?.call(direction);
  }

  Future<void> setEnabled(bool enabled) async {
    if (_enabled == enabled) return;

    final nativeIntercept = Platform.isAndroid || Platform.isIOS;

    if (enabled) {
      if (nativeIntercept) {
        _invokeChannel.setMethodCallHandler((call) async {
          if (call.method == 'pageScroll' && call.arguments is String) {
            final dir = call.arguments as String;
            if (dir == 'up' || dir == 'down') {
              _emit(dir);
            }
          }
          return null;
        });
        await _controlChannel.invokeMethod<void>('setEnabled', {'enabled': true});
        debugPrint('[硬件翻页] 原生音量键拦截已开启');
      }
      HardwareKeyboard.instance.addHandler(_handleKeyEvent);
      _enabled = true;
    } else {
      _enabled = false;
      HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
      if (nativeIntercept) {
        _invokeChannel.setMethodCallHandler(null);
        try {
          await _controlChannel.invokeMethod<void>(
            'setEnabled',
            {'enabled': false},
          );
        } catch (_) {}
      }
    }
  }
}

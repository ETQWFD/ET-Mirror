import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android 原生能力桥：
/// - 前台服务（常驻通知“已开始实时监控”，通知栏“停止监控”按钮走二次确认）
/// - 电池优化白名单、自启动白名单的 Intent 跳转
///
/// 桌面端所有方法均为空实现。
class NativeService {
  NativeService._();

  static final NativeService instance = NativeService._();

  static const MethodChannel _channel = MethodChannel('etmirror/native');

  bool _handlerReady = false;

  /// 用户在通知栏点了“关闭”并在二次确认框中确认后触发。
  VoidCallback? onStoppedByNotification;

  bool get isAndroid => !kIsWeb && Platform.isAndroid;

  void init() {
    if (!isAndroid || _handlerReady) return;
    _handlerReady = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'serviceStopped') {
        onStoppedByNotification?.call();
      }
      return null;
    });
  }

  Future<void> startService() async {
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod<void>('startService');
    } catch (_) {}
  }

  Future<void> stopService() async {
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod<void>('stopService');
    } catch (_) {}
  }

  Future<bool> isIgnoringBatteryOptimizations() async {
    if (!isAndroid) return true;
    try {
      final ok = await _channel.invokeMethod<bool>('isIgnoringBatteryOptimizations');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 跳转系统的“忽略电池优化”授权页。
  Future<void> requestIgnoreBatteryOptimizations() async {
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod<void>('requestIgnoreBatteryOptimizations');
    } catch (_) {}
  }

  /// 跳转厂商自启动管理页（识别不到厂商时落到应用详情页）。
  Future<void> openAutoStartSettings() async {
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod<void>('openAutoStartSettings');
    } catch (_) {}
  }
}

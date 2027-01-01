import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../app/theme.dart';

/// 桌面端外壳：窗口初始化、角色图标、托盘常驻、任务栏状态与关闭二次确认。
///
/// - 窗口标题与托盘 tooltip 会带上角色状态（如“实时监控中”），
///   在任务栏悬停/托盘提示里可以直接看到当前运行状态；
/// - 窗口关闭按钮与托盘菜单“退出”都会弹出二次确认对话框；
/// - 确认框里选“最小化到托盘”则隐藏到托盘，托盘图标常驻并继续工作。
class DesktopShell with TrayListener, WindowListener {
  DesktopShell({
    required this.title,
    required this.navigatorKey,
    this.role = 'server',
  });

  final String title;
  final GlobalKey<NavigatorState> navigatorKey;

  /// server：任务栏/托盘使用“手机发送信号”图标；client：使用“信号接收”图标。
  final String role;

  bool _started = false;
  bool _confirming = false;
  bool _quitting = false;
  String? _status;

  String get _iconAsset => 'assets/icon_512_$role.png';
  String get _trayAsset => 'assets/tray_$role.png';

  String get _displayTitle {
    final s = _status;
    if (s == null || s.isEmpty) return title;
    return '$title · $s';
  }

  /// 更新任务栏标题与托盘 tooltip 上的实时状态。
  Future<void> setStatus(String? status) async {
    if (status == _status) return;
    _status = status;
    try {
      await windowManager.setTitle(_displayTitle);
    } catch (_) {}
    try {
      await trayManager.setToolTip(_displayTitle);
    } catch (_) {}
  }

  Future<void> init({
    Size size = const Size(1040, 720),
    Size minSize = const Size(780, 560),
  }) async {
    if (Platform.isAndroid || _started) return;
    _started = true;
    await windowManager.ensureInitialized();
    final options = WindowOptions(
      size: size,
      minimumSize: minSize,
      center: true,
      backgroundColor: EtColors.bg,
      title: title,
      titleBarStyle: TitleBarStyle.normal,
      // 始终保留任务栏按钮：主窗口不会被隐藏到后台，用户可在任务栏看到运行状态
      skipTaskbar: false,
    );
    try {
      await windowManager.setIcon(_iconAsset);
    } catch (_) {}
    await windowManager.waitUntilReadyToShow(options, () async {
      await windowManager.show();
      await windowManager.focus();
      await windowManager.setTitle(_displayTitle);
    });
    // 拦截窗口关闭按钮，改为走二次确认
    await windowManager.setPreventClose(true);
    windowManager.addListener(this);
    trayManager.addListener(this);
    try {
      await trayManager.setIcon(_trayAsset);
      await trayManager.setToolTip(_displayTitle);
      await trayManager.setContextMenu(Menu(items: [
        MenuItem(key: 'show', label: '显示主界面'),
        MenuItem.separator(),
        MenuItem(key: 'quit', label: '退出'),
      ]));
    } catch (_) {
      // 没有托盘宿主的桌面环境（缺少 StatusNotifier 服务）下忽略托盘错误
    }
  }

  Future<void> _showWindow() async {
    await windowManager.show();
    await windowManager.focus();
  }

  Future<void> _popupMenu() async {
    try {
      await trayManager.popUpContextMenu();
    } catch (_) {}
  }

  @override
  void onTrayIconMouseDown() {
    unawaited(_showWindow());
  }

  @override
  void onTrayIconRightMouseDown() {
    unawaited(_popupMenu());
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    if (menuItem.key == 'show') {
      unawaited(_showWindow());
    } else if (menuItem.key == 'quit') {
      unawaited(_confirmQuit());
    }
  }

  @override
  void onWindowClose() {
    // 点击窗口关闭按钮：不直接退出，弹出二次确认
    unawaited(_confirmQuit());
  }

  Future<void> _confirmQuit() async {
    if (_confirming || _quitting) return;
    final ctx = navigatorKey.currentContext;
    if (ctx == null) return;
    _confirming = true;
    try {
      final choice = await showDialog<String>(
        context: ctx,
        builder: (dialogContext) => AlertDialog(
          title: const Text('确认退出'),
          content: Text(
            role == 'server'
                ? '最小化到托盘后会在后台继续实时监控与投屏；退出将停止实时监控并断开全部客户端。'
                : '最小化到托盘后仍保持连接；退出将断开当前投屏。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, 'tray'),
              child: const Text('最小化到托盘'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, 'cancel'),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, 'quit'),
              child: const Text('退出'),
            ),
          ],
        ),
      );
      if (choice == 'tray') {
        // 最小化到托盘而非退出
        await windowManager.hide();
      } else if (choice == 'quit') {
        await _quit();
      }
    } finally {
      _confirming = false;
    }
  }

  Future<void> _quit() async {
    if (_quitting) return;
    _quitting = true;
    try {
      await trayManager.destroy();
    } catch (_) {}
    try {
      await windowManager.destroy();
    } catch (_) {}
    exit(0);
  }
}

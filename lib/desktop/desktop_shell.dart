import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../app/theme.dart';

/// 桌面端外壳：窗口初始化、托盘常驻、关闭二次确认。
///
/// - 窗口关闭按钮与托盘菜单“退出”都会弹出二次确认对话框；
/// - 确认框里选“最小化”则隐藏到托盘，托盘图标常驻。
class DesktopShell with TrayListener, WindowListener {
  DesktopShell({required this.title, required this.navigatorKey});

  final String title;
  final GlobalKey<NavigatorState> navigatorKey;

  bool _started = false;
  bool _confirming = false;
  bool _quitting = false;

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
    );
    await windowManager.waitUntilReadyToShow(options, () async {
      await windowManager.show();
      await windowManager.focus();
      await windowManager.setTitle(title);
    });
    // 拦截窗口关闭按钮，改为走二次确认
    await windowManager.setPreventClose(true);
    windowManager.addListener(this);
    trayManager.addListener(this);
    try {
      await trayManager.setIcon('assets/tray.png');
      await trayManager.setToolTip(title);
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
          content: const Text('退出后正在进行的投屏会中断。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, 'tray'),
              child: const Text('最小化'),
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

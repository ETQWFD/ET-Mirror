import 'dart:io' show Platform;
import 'dart:ui' as ui;

import 'package:flutter_webrtc/flutter_webrtc.dart' show SourceType;
import 'package:screen_retriever/screen_retriever.dart';

/// 桌面端（Windows / Linux）屏幕捕获的约束构造与桌面源选择。
///
/// flutter_webrtc 在 Windows 上的 getDisplayMedia 不会自动刷新桌面源列表：
/// 如果之前没有调用过 desktopCapturer.getSources，内部 FindSource("0") 会返回
/// 空指针并抛出 `Unable to getDisplayMedia: source not found!`，表现为电脑端
/// “无法申请录屏 / 无法开始监控 / 客户端提示服务端录屏失败”。
///
/// 这里把修复逻辑抽成纯函数，便于单元测试：
/// 1. 先枚举 `[SourceType.Screen]` 桌面源（刷新插件内部 source 列表）；
/// 2. 选中第一块可用屏幕（主屏/全部显示器合成源）；
/// 3. 把源 ID 以 `deviceId.exact` 显式传给 getDisplayMedia；
/// 4. 即使枚举不到源也允许再不指定 deviceId 尝试一次，覆盖旧版/特殊环境。
class DesktopCapturePlan {
  const DesktopCapturePlan({this.sourceId});

  /// 传给 getDisplayMedia 的 `deviceId.exact`；为空表示使用插件默认源。
  final String? sourceId;

  bool get hasExplicitSource => sourceId != null && sourceId!.isNotEmpty;
}

/// 从 `desktopCapturer.getSources()` 返回的源里选出要捕获的屏幕。
/// 优先第一个非空 id；列表为空返回 null。
String? pickDesktopScreenSourceId(Iterable<String> sourceIds) {
  for (final raw in sourceIds) {
    final id = raw.trim();
    if (id.isNotEmpty) return id;
  }
  return null;
}

/// 构造 getDisplayMedia 的 video 约束。
///
/// - `frameRate=30` 与 `cursor=always`（桌面端合成鼠标指针）；
/// - 已知屏幕源时附带 `deviceId.exact`，避免 Windows 上 source not found；
/// - 未取到屏幕源时不带 deviceId，交给插件默认源（Linux 会自动回退首屏）。
Map<String, dynamic> buildDesktopCaptureVideoConstraints(String? sourceId) {
  final video = <String, dynamic>{
    'mandatory': <String, dynamic>{'frameRate': 30},
    'cursor': 'always',
  };
  final id = sourceId?.trim();
  if (id != null && id.isNotEmpty) {
    video['deviceId'] = <String, dynamic>{'exact': id};
  }
  return video;
}

/// 枚举桌面屏幕源的类型列表（放在这里集中管理，避免各处写错大小写）。
const List<SourceType> desktopScreenSourceTypes = <SourceType>[
  SourceType.Screen,
];


/// 查询本次屏幕捕获的源画面物理分辨率（宽, 高）。
///
/// 仅靠 WebRTC 的 outbound-rtp 统计在连接初期会读到编码器带宽爬坡阶段的
/// 降采样尺寸（例如 1280×800 的屏幕前期只报 640×400），据此算出的画质档位
/// 降采样倍数会偏小，导致选择 480P 后实际仍以原分辨率发送。这里直接读取
/// 主显示器物理尺寸（Windows 为逻辑尺寸 × DPI 缩放，Linux 为 X11 像素），
/// Android 读取当前 FlutterView 的物理像素尺寸；读取失败返回 null，由调用方
/// 回退到 outbound-rtp 探测。
Future<({int width, int height})?> resolveCaptureSourceSize() async {
  try {
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      final display = await screenRetriever.getPrimaryDisplay();
      final scale = (display.scaleFactor ?? 1).toDouble();
      final factor = (Platform.isWindows || Platform.isMacOS) ? scale : 1.0;
      final w = (display.size.width * factor).round();
      final h = (display.size.height * factor).round();
      if (w > 0 && h > 0) return (width: w, height: h);
    }
  } catch (_) {
    // 插件不可用或当前无显示器（如无头测试环境）时回退到统计探测
  }
  try {
    final views = ui.PlatformDispatcher.instance.views;
    if (views.isNotEmpty) {
      final size = views.first.physicalSize;
      final w = size.width.round();
      final h = size.height.round();
      if (w > 0 && h > 0) return (width: w, height: h);
    }
  } catch (_) {}
  return null;
}

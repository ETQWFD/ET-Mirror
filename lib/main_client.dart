import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'client/client_ui.dart';
import 'core/webrtc_tuning.dart';

/// ET Mirror 客户端入口（观看端）。
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 必须在首个 PeerConnection / 视频渲染器之前设置零缓冲与 WARP 建连加速
  await ensureLowLatencyWebRtc();
  runApp(const ProviderScope(child: ClientApp()));
}

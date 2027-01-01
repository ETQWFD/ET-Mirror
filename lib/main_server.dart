import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/webrtc_tuning.dart';
import 'server/server_ui.dart';

/// ET Mirror 服务端入口（画面源）。
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 必须在首个 PeerConnection 之前设置零缓冲与 WARP 建连加速
  await ensureLowLatencyWebRtc();
  runApp(const ProviderScope(child: ServerApp()));
}

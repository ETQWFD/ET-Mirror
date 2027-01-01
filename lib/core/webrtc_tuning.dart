import 'dart:async';

import 'package:flutter_webrtc/flutter_webrtc.dart';

Future<void>? _tuning;

/// 在创建第一个 PeerConnection / 初始化视频渲染器之前启用低延迟 WebRTC 参数：
/// - `zeroPlayoutDelay`：收到的视频帧解码后立即播放，不再等待抖动缓冲目标延迟；
/// - `enableWARP`：把 DTLS 握手搭在 ICE 绑定上，缩短建连往返（约 6 RTT → 2 RTT），
///   同时开启 DSCP 标记。
///
/// 这两个都是进程级 field trial，必须在任何 PeerConnection 创建之前设置，
/// 因此入口 main() 与 prepare() 都会先等待它完成。失败时不影响原有功能。
Future<void> ensureLowLatencyWebRtc() {
  return _tuning ??= _initTuning();
}

Future<void> _initTuning() async {
  try {
    await WebRTC.initialize(options: {
      'zeroPlayoutDelay': true,
      'enableWARP': true,
    });
  } catch (_) {
    // 个别平台/旧版原生库可能不识别选项，保持默认参数继续运行
  }
}

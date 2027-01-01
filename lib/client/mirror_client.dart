import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../core/protocol.dart';

enum ClientPhase { idle, connecting, pairing, negotiating, streaming, failed }

/// 播放统计（来自 WebRTC getStats）。
class VideoStats {
  const VideoStats({this.rttMs, this.fps, this.width, this.height});

  final double? rttMs;
  final double? fps;
  final int? width;
  final int? height;
}

/// 客户端核心：连接服务端信令，完成 answer / ICE 交换并渲染远端画面。
class MirrorClient {
  final RTCVideoRenderer renderer = RTCVideoRenderer();
  bool _rendererReady = false;

  WebSocket? _ws;
  RTCPeerConnection? _pc;
  bool _remoteReady = false;
  final List<IcePayload> _pendingIce = [];

  ClientPhase phase = ClientPhase.idle;
  String? errorMessage;

  /// 状态变化回调：phase 与错误文案。
  void Function(ClientPhase phase, String? message)? onStateChanged;

  /// 会话序号：每次 connect / disconnect 自增，用来丢弃上一会话的异步回调。
  int _session = 0;

  void _setPhase(ClientPhase next, String? message) {
    phase = next;
    errorMessage = message;
    onStateChanged?.call(next, message);
  }

  /// 连接并配对。[info] 来自局域网扫描或扫码结果。
  Future<void> connect(
    ServerInfo info,
    String code, {
    String deviceName = 'ET 客户端',
  }) async {
    await disconnect(silent: true);
    final session = ++_session;
    _setPhase(ClientPhase.connecting, null);
    try {
      if (!_rendererReady) {
        await renderer.initialize();
        _rendererReady = true;
      }
      final ws = await WebSocket.connect('ws://${info.ip}:${info.wsPort}')
          .timeout(const Duration(seconds: 5));
      if (session != _session) {
        await ws.close();
        return;
      }
      _ws = ws;
      _setPhase(ClientPhase.pairing, null);
      // 发送配对请求：配对码由服务端校验，device 用于服务端确认框展示来源
      ws.add(jsonEncode({
        'op': Ops.pair,
        'code': code,
        'device': deviceName,
      }));
      ws.listen(
        (raw) => _onRaw(session, raw),
        onDone: () => _onSocketDone(session),
        onError: (_) => _onSocketDone(session),
        cancelOnError: true,
      );
    } on SocketException {
      if (session == _session) _fail('无法连接服务端', hard: true);
    } on TimeoutException {
      if (session == _session) _fail('连接超时', hard: true);
    } catch (_) {
      if (session == _session) _fail('连接失败', hard: true);
    }
  }

  Future<void> _onRaw(int session, dynamic raw) async {
    if (session != _session) return;
    if (raw is! String) return;
    final Map<String, dynamic> m;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      m = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return;
    }
    switch (m['op']) {
      case Ops.pairDenied:
        _fail(pairReasonText('${m['reason']}'), hard: true);
        break;
      case Ops.pairOk:
        _setPhase(ClientPhase.negotiating, null);
        await _createPeer(session);
        break;
      case Ops.offer:
        await _onOffer(session, '${m['sdp']}');
        break;
      case Ops.ice:
        final ice = IcePayload.fromJson(m);
        if (ice == null) return;
        if (_remoteReady && _pc != null) {
          await _addIce(ice);
        } else {
          _pendingIce.add(ice);
        }
        break;
      default:
        break;
    }
  }

  Future<void> _createPeer(int session) async {
    if (_pc != null) return;
    final pc = await createPeerConnection({
      // 局域网直连：不配置 STUN/TURN，只使用 host candidate
      'iceServers': <dynamic>[],
      'sdpSemantics': 'unified-plan',
    });
    if (session != _session) {
      await pc.close();
      return;
    }
    _pc = pc;

    // 收到远端视频轨道后交给渲染器
    pc.onTrack = (event) {
      if (session != _session) return;
      if (event.streams.isNotEmpty) {
        renderer.srcObject = event.streams.first;
      }
    };
    pc.onIceCandidate = (candidate) {
      if (session != _session) return;
      final c = candidate.candidate;
      if (c == null || c.isEmpty) return;
      _ws?.add(jsonEncode({
        'op': Ops.ice,
        'candidate': c,
        'sdpMid': candidate.sdpMid,
        'sdpMLineIndex': candidate.sdpMLineIndex,
      }));
    };
    pc.onConnectionState = (state) {
      if (session != _session) return;
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        _setPhase(ClientPhase.streaming, null);
      } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
          state ==
              RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
        _fail('连接已中断', hard: true);
      }
    };
  }

  Future<void> _onOffer(int session, String sdp) async {
    if (_pc == null) await _createPeer(session);
    final pc = _pc;
    if (pc == null || session != _session) return;
    try {
      await pc.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
      _remoteReady = true;
      for (final ice in _pendingIce) {
        await _addIce(ice);
      }
      _pendingIce.clear();
      final answer = await pc.createAnswer();
      await pc.setLocalDescription(answer);
      _ws?.add(jsonEncode({'op': Ops.answer, 'sdp': answer.sdp}));
    } catch (_) {
      if (session == _session) _fail('协商失败', hard: true);
    }
  }

  Future<void> _addIce(IcePayload ice) async {
    try {
      await _pc?.addCandidate(
        RTCIceCandidate(ice.candidate, ice.sdpMid, ice.sdpMLineIndex),
      );
    } catch (_) {}
  }

  void _onSocketDone(int session) {
    if (session != _session) return;
    if (phase == ClientPhase.failed) return;
    _fail(
      phase == ClientPhase.streaming ? '连接已断开' : '服务端已关闭连接',
      hard: true,
    );
  }

  void _fail(String message, {bool hard = false}) {
    _setPhase(ClientPhase.failed, message);
    if (hard) {
      unawaited(_release());
    }
  }

  Future<void> _release() async {
    _remoteReady = false;
    _pendingIce.clear();
    final pc = _pc;
    _pc = null;
    if (pc != null) {
      try {
        await pc.close();
      } catch (_) {}
    }
    final ws = _ws;
    _ws = null;
    if (ws != null) {
      try {
        await ws.close();
      } catch (_) {}
    }
    if (_rendererReady) {
      try {
        renderer.srcObject = null;
      } catch (_) {}
    }
  }

  /// 主动断开（用户点击断开或返回）。
  Future<void> disconnect({bool silent = false}) async {
    _session++;
    await _release();
    if (!silent) _setPhase(ClientPhase.idle, null);
  }

  /// 读取播放统计：往返时延、帧率、分辨率。
  Future<VideoStats?> pollStats() async {
    final pc = _pc;
    if (pc == null) return null;
    try {
      final reports = await pc.getStats();
      double? rttMs;
      double? fps;
      int? width;
      int? height;
      for (final r in reports) {
        final v = r.values;
        if (r.type == 'inbound-rtp') {
          final kind = v['kind'] ?? v['mediaType'];
          if (kind == 'video') {
            final f = v['framesPerSecond'];
            if (f is num && f > 0) fps = f.toDouble();
            final w = v['frameWidth'];
            final h = v['frameHeight'];
            if (w is num) width = w.toInt();
            if (h is num) height = h.toInt();
          }
        } else if (r.type == 'candidate-pair') {
          final state = v['state'];
          final rt = v['currentRoundTripTime'];
          final nominated = v['nominated'];
          if (state == 'succeeded' && rt is num) {
            final ms = rt.toDouble() * 1000;
            if (nominated == true || rttMs == null || ms < rttMs) {
              rttMs = ms;
            }
          }
        }
      }
      return VideoStats(rttMs: rttMs, fps: fps, width: width, height: height);
    } catch (_) {
      return null;
    }
  }

  Future<void> dispose() async {
    _session++;
    await _release();
    if (_rendererReady) {
      try {
        await renderer.dispose();
      } catch (_) {}
      _rendererReady = false;
    }
  }
}

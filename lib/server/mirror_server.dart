import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../core/discovery.dart';
import '../core/protocol.dart';
import '../core/signaling.dart';

enum ServerPhase { standby, starting, sharing }

/// 一个已通过配对的观看端会话。
class PeerSession {
  PeerSession({required this.conn});

  final SignalingConnection conn;
  RTCPeerConnection? pc;

  /// 远端 answer 尚未设置前先到的 ICE 候选，等远端描述就绪后再补加。
  final List<IcePayload> pendingIce = [];
  bool remoteReady = false;
  bool connected = false;

  String get device => conn.device;
}

/// 服务端核心：UDP 发现 + WebSocket 信令 + WebRTC 推流。
///
/// 媒体源在本端，因此由服务端 createOffer，客户端只回 answer。
class MirrorServer {
  MirrorServer({
    required this.id,
    required this.roomName,
    this.wsPort = EtPorts.signaling,
  });

  final String id;
  String roomName;
  final int wsPort;

  /// 当前配对码，启动或手动刷新时随机生成。
  String pairCode = generatePairCode();
  ServerPhase phase = ServerPhase.standby;
  String? lastError;

  SignalingServer? _signaling;
  DiscoveryResponder? _discovery;
  MediaStream? _screenStream;
  final Map<String, PeerSession> _peers = {};

  /// 外部注入：收到配对请求时弹确认框，返回 true 才放行。
  Future<bool> Function(String device, String code)? onConfirmPair;

  /// 状态变化通知。
  void Function()? onChanged;

  /// 提示信息（例如 macOS 需要去系统设置授权屏幕录制）。
  void Function(String message)? onNotice;

  /// 开始屏幕捕获前的钩子（Android 端用于启动前台服务）。
  Future<void> Function()? onBeforeCapture;

  /// 停止屏幕捕获后的钩子（Android 端用于关闭前台服务）。
  Future<void> Function()? onAfterCaptureStopped;

  int get connectedCount => _peers.values.where((p) => p.connected).length;
  int get pairedCount => _peers.length;
  List<String> get viewerNames =>
      _peers.values.map((p) => p.device).toList(growable: false);
  bool get isSharing => phase == ServerPhase.sharing;

  void _notify() => onChanged?.call();

  Future<void> start() async {
    // 1. 启动 UDP 发现监听
    final discovery = DiscoveryResponder(
      id: id,
      name: () => roomName,
      wsPort: wsPort,
    );
    try {
      await discovery.start();
    } catch (_) {
      lastError = 'UDP 端口 ${EtPorts.discovery} 被占用';
    }
    _discovery = discovery;

    // 2. 启动 WebSocket 信令服务
    final signaling = SignalingServer()
      ..onPair = _handlePair
      ..onAnswer = _handleAnswer
      ..onIce = _handleIce
      ..onDisconnected = _handleDisconnected;
    try {
      await signaling.start(wsPort);
    } catch (_) {
      lastError = '信令端口 $wsPort 被占用';
    }
    _signaling = signaling;
    _notify();
  }

  void refreshCode() {
    pairCode = generatePairCode();
    _notify();
  }

  void updateRoomName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    roomName = trimmed;
    _notify();
  }

  Future<void> _handlePair(
      SignalingConnection conn, String code, String device) async {
    // 配对码不对直接拒绝，不打扰服务端用户
    if (code != pairCode) {
      conn.sendOp(Ops.pairDenied, {'reason': 'code_mismatch'});
      return;
    }
    // 配对码正确：交给 UI 弹确认框，用户确认后才放行
    final approved = await (onConfirmPair?.call(device, code) ?? Future.value(false));
    if (!approved || conn.closed) {
      conn.sendOp(Ops.pairDenied, {'reason': 'user_denied'});
      return;
    }
    conn.sendOp(Ops.pairOk);
    await _startSession(conn);
  }

  Future<void> _startSession(SignalingConnection conn) async {
    final session = PeerSession(conn: conn);
    _peers[conn.id] = session;
    try {
      final stream = await _ensureScreenStream();
      if (stream == null) {
        _peers.remove(conn.id);
        conn.sendOp(Ops.pairDenied, {'reason': 'capture_failed'});
        _notify();
        return;
      }
      final pc = await createPeerConnection({
        // 局域网直连：禁用 STUN/TURN，只走 host candidate，避免公网探测带来的额外延迟
        'iceServers': <dynamic>[],
        'sdpSemantics': 'unified-plan',
      });
      session.pc = pc;
      _bindPeerEvents(session, pc);
      for (final track in stream.getTracks()) {
        await pc.addTrack(track, stream);
      }
      final offer = await pc.createOffer({
        'offerToReceiveAudio': false,
        'offerToReceiveVideo': false,
      });
      await pc.setLocalDescription(offer);
      conn.sendOp(Ops.offer, {'sdp': offer.sdp});
      _notify();
    } catch (e) {
      lastError = '启动推流失败：$e';
      _peers.remove(conn.id);
      try {
        await session.pc?.close();
      } catch (_) {}
      conn.sendOp(Ops.pairDenied, {'reason': 'capture_failed'});
      _notify();
    }
  }

  /// 获取屏幕流：桌面端走 getDisplayMedia（捕获主屏），
  /// Android 端由 flutter_webrtc 调起 MediaProjection 录屏授权。
  Future<MediaStream?> _ensureScreenStream() async {
    if (_screenStream != null && phase == ServerPhase.sharing) {
      return _screenStream;
    }
    phase = ServerPhase.starting;
    lastError = null;
    _notify();
    try {
      await onBeforeCapture?.call();
      final stream = await navigator.mediaDevices.getDisplayMedia({
        'video': {
          'mandatory': {'frameRate': 30},
        },
        'audio': false,
      });
      if (stream.getVideoTracks().isEmpty) {
        phase = ServerPhase.standby;
        lastError = '未获取到屏幕画面';
        await onAfterCaptureStopped?.call();
        _notify();
        return null;
      }
      _screenStream = stream;
      phase = ServerPhase.sharing;
      _notify();
      return stream;
    } catch (e) {
      phase = ServerPhase.standby;
      lastError = '无法捕获屏幕';
      await onAfterCaptureStopped?.call();
      onNotice?.call(
        Platform.isMacOS
            ? '请到 系统设置 的 隐私与安全性 中开启 屏幕录制 权限'
            : '屏幕捕获未授权或失败',
      );
      _notify();
      return null;
    }
  }

  Future<void> _handleAnswer(SignalingConnection conn, String sdp) async {
    final session = _peers[conn.id];
    final pc = session?.pc;
    if (session == null || pc == null) return;
    try {
      await pc.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
      session.remoteReady = true;
      await _drainIce(session);
      _notify();
    } catch (_) {
      // 协商失败时等待连接状态回调统一清理
    }
  }

  Future<void> _handleIce(SignalingConnection conn, IcePayload ice) async {
    final session = _peers[conn.id];
    if (session == null) return;
    if (!session.remoteReady || session.pc == null) {
      session.pendingIce.add(ice);
      return;
    }
    await _addIce(session, ice);
  }

  Future<void> _drainIce(PeerSession session) async {
    if (session.pendingIce.isEmpty) return;
    final pending = List<IcePayload>.from(session.pendingIce);
    session.pendingIce.clear();
    for (final ice in pending) {
      await _addIce(session, ice);
    }
  }

  Future<void> _addIce(PeerSession session, IcePayload ice) async {
    try {
      await session.pc?.addCandidate(
        RTCIceCandidate(ice.candidate, ice.sdpMid, ice.sdpMLineIndex),
      );
    } catch (_) {}
  }

  void _bindPeerEvents(PeerSession session, RTCPeerConnection pc) {
    // 本地 ICE 候选逐条经 WebSocket 发给客户端
    pc.onIceCandidate = (candidate) {
      final c = candidate.candidate;
      if (c == null || c.isEmpty) return;
      session.conn.sendOp(Ops.ice, {
        'candidate': c,
        'sdpMid': candidate.sdpMid,
        'sdpMLineIndex': candidate.sdpMLineIndex,
      });
    };
    pc.onConnectionState = (state) {
      session.connected =
          state == RTCPeerConnectionState.RTCPeerConnectionStateConnected;
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
          state == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
        _removePeer(session.conn.id);
      } else {
        _notify();
      }
    };
  }

  Future<void> _handleDisconnected(SignalingConnection conn) async {
    await _removePeer(conn.id);
  }

  Future<void> _removePeer(String connId) async {
    final session = _peers.remove(connId);
    if (session == null) return;
    try {
      await session.pc?.close();
    } catch (_) {}
    await session.conn.close();
    if (_peers.isEmpty && phase == ServerPhase.sharing) {
      // 所有观看端都已断开：自动结束共享，回到待机
      await _stopCapture();
      phase = ServerPhase.standby;
    }
    _notify();
  }

  /// 停止共享：断开全部客户端、释放屏幕轨道，回到待机界面。
  Future<void> stopSharing() async {
    final peers = _peers.values.toList();
    _peers.clear();
    for (final p in peers) {
      try {
        await p.pc?.close();
      } catch (_) {}
      await p.conn.close();
    }
    await _stopCapture();
    phase = ServerPhase.standby;
    _notify();
  }

  Future<void> _stopCapture() async {
    final stream = _screenStream;
    _screenStream = null;
    if (stream != null) {
      for (final track in stream.getTracks()) {
        try {
          await track.stop();
        } catch (_) {}
      }
      try {
        await stream.dispose();
      } catch (_) {}
    }
    await onAfterCaptureStopped?.call();
  }

  Future<void> dispose() async {
    await stopSharing();
    await _signaling?.stop();
    _signaling = null;
    await _discovery?.stop();
    _discovery = null;
  }
}

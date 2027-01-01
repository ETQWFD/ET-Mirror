import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../core/discovery.dart';
import '../core/protocol.dart';
import '../core/relay_config.dart';
import '../core/relay_host.dart';
import '../core/signaling.dart';
import '../core/webrtc_tuning.dart';
import 'desktop_capture.dart';

enum ServerPhase { standby, starting, sharing }

/// 一个已通过配对的观看端会话。
class PeerSession {
  PeerSession({required this.conn, required this.relayConfig});

  final SignalingConnection conn;
  final RelayConfig relayConfig;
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
///
/// 启动后会保持“实时监控”状态：即使当前没有观看端，也会持续捕获屏幕，
/// 有新客户端配对时直接复用已就绪的捕获流，首帧无需再等待录屏授权/初始化。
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

  /// 连接中继器配置：默认未配置，只允许局域网直连。
  RelayConfig relayConfig = RelayConfig.empty;
  String relayDeviceId = '';
  RelayHostClient? _relayHost;

  SignalingServer? _signaling;
  DiscoveryResponder? _discovery;
  MediaStream? _screenStream;
  Future<MediaStream?>? _captureInFlight;
  int _captureEpoch = 0;
  final Map<String, PeerSession> _peers = {};

  /// 外部注入：收到配对请求时弹确认框，返回 true 才放行。
  Future<bool> Function(String device, String code, String remoteIp)?
  onConfirmPair;

  /// 状态变化通知。
  void Function()? onChanged;

  /// 提示信息（例如 macOS 需要去系统设置授权屏幕录制）。
  void Function(String message)? onNotice;

  /// 开始屏幕捕获前的钩子（Android 端用于先申请录屏授权、再启动前台服务）。
  /// 返回 false 表示用户拒绝授权或前置条件不满足，本次不启动捕获。
  Future<bool> Function()? onBeforeCapture;

  /// 停止屏幕捕获后的钩子（Android 端用于关闭前台服务）。
  Future<void> Function()? onAfterCaptureStopped;

  int get connectedCount => _peers.values.where((p) => p.connected).length;
  int get pairedCount => _peers.length;
  List<String> get viewerNames =>
      _peers.values.map((p) => p.device).toList(growable: false);
  bool get isSharing => phase == ServerPhase.sharing;
  RelayHostPhase get relayPhase => _relayHost?.phase ?? RelayHostPhase.disabled;
  String? get relayError => _relayHost?.error;

  void _notify() => onChanged?.call();

  /// 应用中继配置：未配置时断开中继（仅局域网）；配置后注册到中继服务器。
  Future<void> configureRelay({
    required RelayConfig config,
    required String deviceId,
    String? deviceName,
  }) async {
    relayConfig = config;
    if (deviceId.isNotEmpty) relayDeviceId = deviceId;
    _relayHost ??= RelayHostClient(
      onRawMessage: _handleRelayRaw,
      onConnectionClosed: _handleDisconnected,
      onStatusChanged: _notify,
    );
    await _relayHost!.configure(
      config: config,
      deviceId: relayDeviceId,
      deviceName: deviceName ?? roomName,
    );
    _notify();
  }

  Future<void> _handleRelayRaw(SignalingConnection conn, dynamic raw) {
    return dispatchSignalingRaw(
      conn,
      raw,
      onPair: _handlePair,
      onAnswer: _handleAnswer,
      onIce: _handleIce,
    );
  }

  Future<void> start() async {
    // 兜底：若入口 main() 尚未调用，确保在首个 PeerConnection 前设置好低延迟参数
    await ensureLowLatencyWebRtc();
    // 1. 先启动 WebSocket 信令监听：确保客户端“发现即可连接”，
    //    避免 UDP 发现先应答、信令端口尚未 bind 导致的连接被拒绝/超时窗口。
    final signaling = SignalingServer()
      ..onPair = _handlePair
      ..onAnswer = _handleAnswer
      ..onIce = _handleIce
      ..onDisconnected = _handleDisconnected;
    try {
      await signaling.start(wsPort);
    } catch (_) {
      lastError = '信令端口 $wsPort 被占用';
      _notify();
      return;
    }
    _signaling = signaling;

    // 2. 信令就绪后再启动 UDP 发现监听。
    final discovery = DiscoveryResponder(
      id: id,
      name: () => roomName,
      wsPort: wsPort,
    );
    try {
      await discovery.start();
      _discovery = discovery;
    } catch (_) {
      lastError ??= 'UDP 端口 ${EtPorts.discovery} 被占用';
    }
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
    _relayHost?.updateDeviceName(trimmed);
    _notify();
  }

  /// 开始/恢复实时监控：启动屏幕捕获并保持共享流。
  ///
  /// 服务端启动后自动调用；即使没有客户端连接也会持续捕获，客户端配对成功后
  /// 可直接复用该流推流，实现“启动即开始实时监控/同步投屏”。
  Future<bool> startMonitoring() async {
    if (phase == ServerPhase.sharing && _screenStream != null) return true;
    final stream = await _ensureScreenStream();
    return stream != null;
  }

  Future<void> _handlePair(
    SignalingConnection conn,
    String code,
    String device,
  ) async {
    // 配对码不对直接拒绝，不打扰服务端用户
    if (code != pairCode) {
      conn.sendOp(Ops.pairDenied, {'reason': 'code_mismatch'});
      return;
    }
    // 扫码配对：二维码本身已携带配对码，客户端扫码后自动配对，无需服务端再次确认；
    // 局域网搜索到的设备仍必须输入配对码并由服务端用户点击“确认”才放行。
    final fromQr = conn.pairVia == Ops.pairViaQr;
    if (!fromQr) {
      final approved =
          await (onConfirmPair?.call(device, code, conn.remoteIp) ??
              Future.value(false));
      if (conn.closed) return;
      if (!approved) {
        conn.sendOp(Ops.pairDenied, {'reason': 'user_denied'});
        return;
      }
    }
    conn.sendOp(Ops.pairOk, {if (fromQr) 'via': Ops.pairViaQr});
    await _startSession(conn);
  }

  Future<void> _startSession(SignalingConnection conn) async {
    final session = PeerSession(conn: conn, relayConfig: relayConfig);
    _peers[conn.id] = session;
    try {
      // 自动监控已启动时直接复用现有流；若启动时未授权，这里会再次尝试。
      final stream = await _ensureScreenStream();
      if (stream == null) {
        _peers.remove(conn.id);
        conn.sendOp(Ops.pairDenied, {'reason': 'capture_failed'});
        _notify();
        return;
      }
      // 未配置中继时 iceServers 为空（仅局域网 host candidate，零公网探测延迟）；
      // 配置后按 STUN/TURN、IPv6 与 P2P/强制中继开关下发 ICE 策略。
      final pc = await createPeerConnection(
        session.relayConfig.iceConfiguration(),
      );
      session.pc = pc;
      _bindPeerEvents(session, pc);
      await _attachStream(pc, stream);
      final offer = await pc.createOffer({
        'offerToReceiveAudio': false,
        'offerToReceiveVideo': false,
      });
      await pc.setLocalDescription(offer);
      conn.sendOp(Ops.offer, {'sdp': offer.sdp});
      // 发送端编码参数放在 offer 发出后异步应用，不再阻塞首轮协商
      unawaited(_applySenderTuning(pc));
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

  /// 把屏幕轨道加到 PeerConnection，并显式配置发送端编码参数：
  /// - 帧率上限 30fps、码率上限 2Mbps、最低 128kbps：局域网投屏足够清晰，
  ///   同时避免 6Mbps 峰值把 Wi-Fi/手机热点上行缓冲塞满造成越传越慢；
  /// - 降级策略 maintain-framerate：网络抖动时优先保持帧率（实时性），
  ///   必要时降低分辨率而不是把画面卡住。
  Future<void> _attachStream(RTCPeerConnection pc, MediaStream stream) async {
    var added = false;
    final videos = stream.getVideoTracks();
    if (videos.isNotEmpty) {
      try {
        await pc.addTransceiver(
          track: videos.first,
          init: RTCRtpTransceiverInit(
            direction: TransceiverDirection.SendOnly,
            streams: <MediaStream>[stream],
            sendEncodings: <RTCRtpEncoding>[
              RTCRtpEncoding(
                maxFramerate: 30,
                maxBitrate: _maxVideoBitrate,
                minBitrate: _minVideoBitrate,
                priority: RTCPriorityType.high,
                networkPriority: RTCPriorityType.high,
              ),
            ],
          ),
        );
        added = true;
      } catch (_) {
        added = false;
      }
    }
    if (!added) {
      for (final track in stream.getTracks()) {
        await pc.addTrack(track, stream);
      }
    }
  }

  static const int _maxVideoBitrate = 2 * 1024 * 1024;
  static const int _minVideoBitrate = 128 * 1024;

  /// 在 offer 发出后补设降级策略与编码参数（不阻塞建连；个别平台不支持则忽略）。
  Future<void> _applySenderTuning(RTCPeerConnection pc) async {
    try {
      for (final sender in await pc.getSenders()) {
        final params = sender.parameters;
        final encodings = params.encodings;
        if (encodings == null || encodings.isEmpty) continue;
        final e = encodings.first;
        e.maxFramerate ??= 30;
        e.maxBitrate ??= _maxVideoBitrate;
        e.minBitrate ??= _minVideoBitrate;
        e.priority = RTCPriorityType.high;
        params.degradationPreference =
            RTCDegradationPreference.MAINTAIN_FRAMERATE;
        await sender.setParameters(params);
      }
    } catch (_) {
      // 某些平台/编码器不支持动态 setParameters，忽略并沿用默认自适应。
    }
  }

  /// 获取屏幕流：桌面端走 getDisplayMedia（捕获主屏），
  /// Android 端由 flutter_webrtc 调起 MediaProjection 录屏授权。
  Future<MediaStream?> _ensureScreenStream() {
    if (_screenStream != null && phase == ServerPhase.sharing) {
      return Future<MediaStream?>.value(_screenStream);
    }
    final inFlight = _captureInFlight;
    if (inFlight != null) return inFlight;
    final future = _doEnsureScreenStream();
    _captureInFlight = future;
    future.whenComplete(() {
      if (identical(_captureInFlight, future)) _captureInFlight = null;
    });
    return future;
  }

  Future<MediaStream?> _doEnsureScreenStream() async {
    final epoch = ++_captureEpoch;
    phase = ServerPhase.starting;
    lastError = null;
    _notify();
    try {
      final hook = onBeforeCapture;
      if (hook != null) {
        final ok = await hook();
        if (epoch != _captureEpoch) return null;
        if (!ok) {
          phase = ServerPhase.standby;
          _notify();
          return null;
        }
      }
      // Windows / Linux 桌面端：先刷新桌面屏幕源列表再请求捕获。
      // Windows 版 flutter_webrtc 不会自动枚举桌面源，直接 getDisplayMedia 会报
      // “source not found!” 导致电脑端无法申请录屏/无法进入实时监控。
      String? desktopSourceId;
      if (Platform.isWindows || Platform.isLinux) {
        desktopSourceId = await _resolveDesktopScreenSource();
        if (epoch != _captureEpoch) return null;
      }
      MediaStream stream;
      try {
        stream = await _requestDisplayStream(desktopSourceId);
      } catch (firstError) {
        if (!(Platform.isWindows || Platform.isLinux)) rethrow;
        // 首次启动偶发桌面源尚未就绪/显示器切换：刷新源列表后再重试一次。
        debugPrint('ET Mirror: 首次请求桌面捕获失败，准备重试: $firstError');
        await Future<void>.delayed(const Duration(milliseconds: 400));
        if (epoch != _captureEpoch) return null;
        desktopSourceId = await _resolveDesktopScreenSource();
        if (epoch != _captureEpoch) return null;
        stream = await _requestDisplayStream(desktopSourceId);
      }
      if (epoch != _captureEpoch) {
        await _disposeStream(stream);
        return null;
      }
      if (stream.getVideoTracks().isEmpty) {
        await _disposeStream(stream);
        phase = ServerPhase.standby;
        lastError = '未获取到屏幕画面';
        await onAfterCaptureStopped?.call();
        _notify();
        return null;
      }
      final videoTrack = stream.getVideoTracks().first;
      try {
        videoTrack.enabled = true;
      } catch (_) {}
      // 用户在系统录屏状态栏里点“停止共享”时同步回待机状态。
      videoTrack.onEnded = () {
        if (identical(_screenStream, stream)) {
          _screenStream = null;
          phase = ServerPhase.standby;
          lastError = '屏幕捕获已结束';
          unawaited(_disposeStream(stream));
          unawaited(onAfterCaptureStopped?.call());
          _notify();
        }
      };
      _screenStream = stream;
      phase = ServerPhase.sharing;
      _notify();
      return stream;
    } catch (e) {
      if (epoch != _captureEpoch) return null;
      debugPrint('ET Mirror: 屏幕捕获失败: $e');
      phase = ServerPhase.standby;
      lastError = Platform.isWindows
          ? '无法申请屏幕录制（请确认已登录 Windows 桌面、屏幕处于点亮状态后重试）'
          : (Platform.isMacOS ? '无法捕获屏幕（未授权屏幕录制）' : '无法捕获屏幕');
      await onAfterCaptureStopped?.call();
      onNotice?.call(
        Platform.isMacOS
            ? '请到 系统设置 的 隐私与安全性 中开启 屏幕录制 权限'
            : (Platform.isWindows
                  ? '电脑端申请录屏失败：请保持已登录桌面，然后点击“开始监控”重试'
                  : '屏幕捕获未授权或失败，请点击“开始监控”重新授权'),
      );
      _notify();
      return null;
    }
  }

  /// 枚举桌面屏幕源；Windows 上这一步同时为 flutter_webrtc 填充内部 source 列表，
  /// 否则后续 getDisplayMedia 会直接报 source not found。
  Future<String?> _resolveDesktopScreenSource() async {
    for (var attempt = 0; attempt < 4; attempt++) {
      try {
        final sources = await desktopCapturer.getSources(
          types: desktopScreenSourceTypes,
          thumbnailSize: ThumbnailSize(1, 1),
        );
        final id = pickDesktopScreenSourceId(sources.map((s) => s.id));
        if (id != null) return id;
      } catch (e) {
        debugPrint('ET Mirror: 枚举桌面屏幕源失败(${attempt + 1}/4): $e');
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    return null;
  }

  Future<MediaStream> _requestDisplayStream(String? sourceId) {
    return navigator.mediaDevices.getDisplayMedia({
      'video': buildDesktopCaptureVideoConstraints(sourceId),
      'audio': false,
    });
  }

  Future<void> _handleAnswer(SignalingConnection conn, String sdp) async {
    final session = _peers[conn.id];
    final pc = session?.pc;
    if (session == null || pc == null) return;
    try {
      await pc.setRemoteDescription(
        RTCSessionDescription(
          sanitizeRemoteSdp(sdp, session.relayConfig),
          'answer',
        ),
      );
      session.remoteReady = true;
      // 补加先到的 ICE 候选放到后台，不阻塞信令循环
      unawaited(_drainIce(session));
      _notify();
    } catch (_) {
      // 协商失败时等待连接状态回调统一清理
    }
  }

  Future<void> _handleIce(SignalingConnection conn, IcePayload ice) async {
    final session = _peers[conn.id];
    if (session == null) return;
    if (!allowIceCandidate(ice.candidate, session.relayConfig)) return;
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
      if (!allowIceCandidate(c, session.relayConfig)) return;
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
    // 所有观看端断开后仍保持实时监控/捕获流，等待下一个客户端直接接入；
    // 只有用户主动点击“停止监控”才会结束捕获。
    _notify();
  }

  /// 停止共享：断开全部客户端、释放屏幕轨道，回到待机界面。
  Future<void> stopSharing() async {
    _captureEpoch++;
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
      await _disposeStream(stream);
    }
    await onAfterCaptureStopped?.call();
  }

  Future<void> _disposeStream(MediaStream stream) async {
    for (final track in stream.getTracks()) {
      try {
        track.onEnded = null;
      } catch (_) {}
      try {
        await track.stop();
      } catch (_) {}
    }
    try {
      await stream.dispose();
    } catch (_) {}
  }

  Future<void> dispose() async {
    await _relayHost?.stop();
    _relayHost = null;
    await stopSharing();
    await _signaling?.stop();
    _signaling = null;
    await _discovery?.stop();
    _discovery = null;
  }
}

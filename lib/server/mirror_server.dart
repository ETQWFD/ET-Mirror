import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../core/discovery.dart';
import '../core/protocol.dart';
import '../core/relay_config.dart';
import '../core/relay_host.dart';
import '../core/signaling.dart';
import '../core/video_quality.dart';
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

  /// 观看端希望使用的画质档位（每个客户端独立）。
  VideoQualityPreset desiredQuality = VideoQualityPreset.auto;

  /// 当前 PeerConnection 实际创建时使用的档位与降采样倍数。
  String? builtQualityId;
  double builtScale = 1.0;

  /// 每次重建 PeerConnection 后等待其连通的信号，用于串行化多次画质切换。
  Completer<void>? connectWait;
  bool rebuildRunning = false;

  /// 是否已经开始探测源画面分辨率。
  bool probingResolution = false;
  bool resolutionProbed = false;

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

  /// 桌面系统音频回环不可用时的回退音频流（例如 Android 采集麦克风声音）。
  MediaStream? _audioStream;
  Future<MediaStream?>? _captureInFlight;
  int _captureEpoch = 0;
  final Map<String, PeerSession> _peers = {};
  final Map<String, VideoQualityPreset> _pendingQuality = {};
  /// 已成功配对过的受信任客户端 ID（兼容旧版持久化）。
  final Set<String> _trustedClients = <String>{};

  /// 客户端 ID -> 配对令牌：一次配对成功、永久有效，之后免输配对码直连。
  final Map<String, String> _trustedTokens = <String, String>{};
  int? _captureWidth;
  int? _captureHeight;

  /// 受信任客户端集合变化时回调（用于持久化到本地设置）。
  void Function(Set<String> trusted)? onTrustedClientsChanged;

  /// 受信任设备令牌变化时回调（用于持久化到本地设置）。
  void Function(Map<String, String> tokens)? onTrustedTokensChanged;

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

  /// 从本地设置恢复受信任客户端列表。
  void setTrustedClients(Iterable<String> ids) {
    _trustedClients
      ..clear()
      ..addAll(ids.map(normalizeClientId).where((e) => e.isNotEmpty));
  }

  List<String> get trustedClients => _trustedClients.toList()..sort();

  /// 从本地设置恢复持久配对令牌映射。
  void setTrustedTokens(Map<String, String> tokens) {
    _trustedTokens.clear();
    tokens.forEach((cid, token) {
      final c = normalizeClientId(cid);
      final t = normalizePairToken(token);
      if (c.isNotEmpty && t.isNotEmpty) _trustedTokens[c] = t;
    });
  }

  Map<String, String> get trustedTokens => Map<String, String>.unmodifiable(_trustedTokens);

  bool _rememberTrustedClient(String clientId) {
    final cid = normalizeClientId(clientId);
    if (cid.isEmpty) return false;
    final added = _trustedClients.add(cid);
    if (added) onTrustedClientsChanged?.call(Set<String>.unmodifiable(_trustedClients));
    return added;
  }

  /// 为已配对设备签发（或复用）持久配对令牌；令牌变化时持久化。
  String _ensurePairToken(String clientId, {required bool rotate}) {
    final cid = normalizeClientId(clientId);
    if (cid.isEmpty) return '';
    final existing = _trustedTokens[cid];
    if (!rotate && existing != null && existing.isNotEmpty) return existing;
    final token = generatePairToken();
    _trustedTokens[cid] = token;
    onTrustedTokensChanged?.call(Map<String, String>.unmodifiable(_trustedTokens));
    return token;
  }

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
      onQuality: _handleQuality,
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
      ..onQuality = _handleQuality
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
    final fromQr = conn.pairVia == Ops.pairViaQr;
    final cid = normalizeClientId(conn.clientId);
    final token = normalizePairToken(conn.pairToken);
    // 1. 持久配对令牌有效：同一设备一次配对永久免输入配对码、免人工确认。
    final tokenOk = isTrustedPairToken(
      clientId: cid,
      token: token,
      trustedTokens: _trustedTokens,
    );
    // 2. 配对码正确：任意设备（扫码 / 局域网搜索 / 手动地址）都立即放行，
    //    不再弹服务端确认框。
    final codeOk = code.isNotEmpty && code == pairCode;
    if (!tokenOk && !codeOk) {
      conn.sendOp(Ops.pairDenied, {
        'reason': 'code_mismatch',
        if (token.isNotEmpty) 'token_invalid': true,
      });
      return;
    }
    final wasTrusted = tokenOk || (cid.isNotEmpty && _trustedClients.contains(cid));
    _rememberTrustedClient(cid);
    // 仅带配对码连接时签发新令牌（若旧令牌失效也会轮换）；令牌直连则复用。
    final issued = _ensurePairToken(cid, rotate: codeOk && !tokenOk);
    debugPrint(
      'ET Mirror: 配对通过 device=$device via=$fromQr cid=${cid.isEmpty ? '-' : cid} '
      '${tokenOk ? 'token' : 'code'}${issued.isEmpty ? '' : ' tokenIssued'}',
    );
    conn.sendOp(Ops.pairOk, {
      if (fromQr) 'via': Ops.pairViaQr,
      if (wasTrusted) 'trusted': true,
      if (issued.isNotEmpty) 'token': issued,
    });
    await _startSession(conn);
  }

  Future<void> _startSession(SignalingConnection conn) async {
    final session = PeerSession(conn: conn, relayConfig: relayConfig);
    // 优先采用配对请求里携带的期望画质，首次建连就直接按该档位编码，
    // 不再先按“自动”建立连接后再重建一次（减少一次协商，连接更快、不卡顿）。
    if (conn.requestedQuality.isNotEmpty) {
      session.desiredQuality = VideoQualityPreset.fromId(conn.requestedQuality);
    }
    final pendingQuality = _pendingQuality.remove(conn.id);
    if (pendingQuality != null) session.desiredQuality = pendingQuality;
    _peers[conn.id] = session;
    try {
      final ok = await _buildPeerForQuality(
        session,
        session.desiredQuality,
        waitForConnected: false,
      );
      if (!ok && !conn.closed) {
        _peers.remove(conn.id);
        conn.sendOp(Ops.pairDenied, {'reason': 'capture_failed'});
        _notify();
      }
    } catch (e) {
      debugPrint('ET Mirror: 启动推流失败: $e');
      _peers.remove(conn.id);
      try {
        await session.pc?.close();
      } catch (_) {}
      session.pc = null;
      conn.sendOp(Ops.pairDenied, {'reason': 'capture_failed'});
      _notify();
    }
  }

  /// 把屏幕轨道加到 PeerConnection，并按画质档位设置初始编码参数。
  ///
  /// 说明：桌面端 flutter_webrtc 1.8 的 RTCRtpSender.setParameters 在部分
  /// 平台会直接返回 false（连原生参数原样回写都失败），无法动态修改
  /// scaleResolutionDownBy/maxBitrate。因此画质切换改为按目标档位用
  /// addTransceiver 的 sendEncodings 重建 PeerConnection 并重新协商，
  /// 该路径在 Windows / Linux / Android 均稳定生效。屏幕捕获流会被复用，
  /// 不会弹出新的录屏授权，也不会中断其他观看端。
  Future<void> _attachStream(
    RTCPeerConnection pc,
    MediaStream stream,
    VideoQualityPreset quality,
  ) async {
    final scale = quality.scaleForHeight(_captureHeight);
    var videoAdded = false;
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
                maxFramerate: quality.maxFps,
                maxBitrate: quality.maxBitrate,
                minBitrate: quality.minBitrate,
                scaleResolutionDownBy: scale,
                priority: RTCPriorityType.high,
                networkPriority: RTCPriorityType.high,
              ),
            ],
          ),
        );
        videoAdded = true;
      } catch (e) {
        debugPrint('ET Mirror: addTransceiver(sendEncodings) 失败: $e');
        videoAdded = false;
      }
    }
    if (!videoAdded) {
      for (final track in stream.getTracks()) {
        await pc.addTrack(track, stream);
      }
    }
    // 添加实时音频发送轨：优先使用屏幕流自带的系统音频，其次使用回退音频流。
    final audioOwner = stream.getAudioTracks().isNotEmpty
        ? stream
        : (_audioStream?.getAudioTracks().isNotEmpty ?? false ? _audioStream! : null);
    if (audioOwner != null) {
      final audioTrack = audioOwner.getAudioTracks().first;
      var audioAdded = false;
      try {
        await pc.addTransceiver(
          track: audioTrack,
          init: RTCRtpTransceiverInit(
            direction: TransceiverDirection.SendOnly,
            streams: <MediaStream>[audioOwner],
            sendEncodings: <RTCRtpEncoding>[
              RTCRtpEncoding(
                maxBitrate: 128000,
                minBitrate: 24000,
                priority: RTCPriorityType.high,
                networkPriority: RTCPriorityType.high,
              ),
            ],
          ),
        );
        audioAdded = true;
      } catch (e) {
        debugPrint('ET Mirror: addTransceiver(audio) 失败，改用 addTrack: $e');
      }
      // 视频走回退分支时已把 screenStream 的全部轨道 addTrack，此时只有独立的
      // 回退音频流还需要补加，避免同一音频轨被重复添加。
      final alreadyAdded = !videoAdded && identical(audioOwner, stream);
      if (!audioAdded && !alreadyAdded) {
        try {
          await pc.addTrack(audioTrack, audioOwner);
        } catch (e) {
          debugPrint('ET Mirror: addTrack(audio) 失败: $e');
        }
      }
    }
  }

  /// 按目标画质档位（重新）建立 PeerConnection 并发出新的 offer。
  ///
  /// [waitForConnected] 为 true 时等待新建连接连通（或超时），用于在连续
  /// 切换画质时串行化重建，避免同一客户端同时收到多个 offer。
  Future<bool> _buildPeerForQuality(
    PeerSession session,
    VideoQualityPreset quality, {
    required bool waitForConnected,
  }) async {
    // 自动监控已启动时直接复用现有流；若启动时未授权，这里会再次尝试。
    final stream = await _ensureScreenStream();
    if (stream == null) return false;
    if (session.conn.closed || !_peers.containsKey(session.conn.id)) return false;

    final old = session.pc;
    session.pc = null;
    session.remoteReady = false;
    session.connected = false;
    session.pendingIce.clear();
    session.connectWait = null;
    if (old != null) {
      try {
        await old.close();
      } catch (_) {}
    }
    if (session.conn.closed || !_peers.containsKey(session.conn.id)) return false;

    final pc = await createPeerConnection(session.relayConfig.iceConfiguration());
    if (session.conn.closed || !_peers.containsKey(session.conn.id)) {
      try {
        await pc.close();
      } catch (_) {}
      return false;
    }
    session.pc = pc;
    final wait = Completer<void>();
    session.connectWait = wait;
    _bindPeerEvents(session, pc);
    await _attachStream(pc, stream, quality);
    final offer = await pc.createOffer({
      'offerToReceiveAudio': false,
      'offerToReceiveVideo': false,
    });
    await pc.setLocalDescription(offer);
    session.builtQualityId = quality.id;
    session.builtScale = quality.scaleForHeight(_captureHeight);
    // 每次重建后清空探测状态，等新连接连通后再按新会话探测一次。
    session.resolutionProbed = false;
    session.conn.sendOp(Ops.offer, {'sdp': offer.sdp});
    debugPrint(
      'ET Mirror: quality ${session.device} -> ${quality.id} '
      '(renegotiated, scale=${session.builtScale.toStringAsFixed(2)}, '
      'source=${_captureWidth ?? '?'}x${_captureHeight ?? '?'})',
    );
    if (waitForConnected) {
      try {
        await wait.future.timeout(const Duration(seconds: 6));
      } catch (_) {
        // 未在超时内连通时继续后续流程；连接失败由状态回调清理。
      }
    }
    return true;
  }

  /// 观看端请求切换画质：记录目标档位并按需重建该会话的发送连接。
  Future<void> _handleQuality(SignalingConnection conn, String qualityId) async {
    final quality = VideoQualityPreset.fromId(qualityId);
    final session = _peers[conn.id];
    if (session == null) {
      // 客户端可能在 pair_ok 后立刻下发画质，此时会话仍在建立；先暂存。
      _pendingQuality[conn.id] = quality;
      return;
    }
    session.desiredQuality = quality;
    if (session.pc != null &&
        session.builtQualityId == quality.id &&
        (session.builtScale - quality.scaleForHeight(_captureHeight)).abs() <
            0.01 &&
        !session.rebuildRunning) {
      _sendQualityOk(session, quality, applied: true);
      return;
    }
    await _runRebuildLoop(session);
  }

  void _sendQualityOk(
    PeerSession session,
    VideoQualityPreset quality, {
    required bool applied,
  }) {
    session.conn.sendOp(Ops.qualityOk, {
      'quality': quality.id,
      'applied': applied,
      'scale': quality.scaleForHeight(_captureHeight),
      if (_captureWidth != null) 'sourceWidth': _captureWidth,
      if (_captureHeight != null) 'sourceHeight': _captureHeight,
    });
  }

  /// 串行处理同一会话的画质切换；切换期间连续点击时只保留最新目标档位。
  Future<void> _runRebuildLoop(PeerSession session) async {
    if (session.rebuildRunning) return;
    session.rebuildRunning = true;
    try {
      while (true) {
        if (session.conn.closed || !_peers.containsKey(session.conn.id)) return;
        final target = session.desiredQuality;
        final targetScale = target.scaleForHeight(_captureHeight);
        final alreadyMatches = session.pc != null &&
            session.builtQualityId == target.id &&
            (session.builtScale - targetScale).abs() < 0.01;
        if (alreadyMatches) break;
        final ok = await _buildPeerForQuality(
          session,
          target,
          waitForConnected: true,
        );
        if (session.conn.closed || !_peers.containsKey(session.conn.id)) return;
        _sendQualityOk(session, target, applied: ok);
        if (!ok) break;
        if (session.desiredQuality.id == target.id) break;
      }
    } catch (e) {
      debugPrint('ET Mirror: 切换画质失败: $e');
      if (!session.conn.closed) {
        _sendQualityOk(session, session.desiredQuality, applied: false);
      }
    } finally {
      session.rebuildRunning = false;
    }
  }

  /// 回退探测源画面分辨率：当平台无法读取显示器尺寸时，从发送端
  /// outbound-rtp 统计里持续取最大值（编码器带宽爬坡时前期帧尺寸偏小，
  /// 必须在未降采样阶段多次采样取峰值，才能还原真实源尺寸）。
  Future<void> _scheduleProbeCaptureResolution(PeerSession session) async {
    if (_captureHeight != null) {
      session.resolutionProbed = true;
      return;
    }
    if (session.probingResolution) return;
    session.probingResolution = true;
    var bestH = 0;
    try {
      for (var attempt = 0; attempt < 16; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        if (session.pc == null || !_peers.containsKey(session.conn.id)) break;
        int? width;
        int? height;
        try {
          final reports = await session.pc?.getStats();
          if (reports != null) {
            for (final r in reports) {
              if (r.type != 'outbound-rtp') continue;
              final v = r.values;
              final kind = v['kind'] ?? v['mediaType'];
              if (kind != null && kind != 'video') continue;
              final w = v['frameWidth'];
              final h = v['frameHeight'];
              if (w is num && h is num && w > 0 && h > 0) {
                width = w.toInt();
                height = h.toInt();
                break;
              }
            }
          }
        } catch (_) {}
        if (width != null && height != null && height > bestH) {
          bestH = height;
          _captureWidth = width;
          _captureHeight = height;
          debugPrint('ET Mirror: 源画面分辨率探测更新 $width x $height');
          // 新发现的真实分辨率影响降采样倍数时，为在线观看端按目标档位重建。
          for (final peer in _peers.values.toList()) {
            if (peer.pc == null) continue;
            final want = peer.desiredQuality.scaleForHeight(_captureHeight);
            if ((peer.builtScale - want).abs() > 0.01) {
              unawaited(_runRebuildLoop(peer));
            }
          }
        }
      }
      session.resolutionProbed = true;
    } finally {
      session.probingResolution = false;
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
      // 尽量在开始对外服务前就拿到音频轨（失败不阻塞画面投屏）。
      await _ensureAudioFallback(stream);
      if (epoch != _captureEpoch) {
        await _disposeStream(stream);
        return null;
      }
      // 先取轨道自带的宽高（部分平台提供），没有则读取真实显示器分辨率。
      try {
        final settings = videoTrack.getSettings();
        final w = settings['width'];
        final h = settings['height'];
        if (w is num && h is num && w > 0 && h > 0) {
          _captureWidth = w.toInt();
          _captureHeight = h.toInt();
        }
      } catch (_) {}
      if (_captureHeight == null) {
        final displaySize = await resolveCaptureSourceSize();
        if (displaySize != null) {
          _captureWidth = displaySize.width;
          _captureHeight = displaySize.height;
          debugPrint(
            'ET Mirror: 屏幕源分辨率 ${displaySize.width}x${displaySize.height}',
          );
        }
      }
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
    // 桌面端（Windows 应用回环 / Linux PulseAudio monitor）在 audio:true 时
    // 会随屏幕流返回系统播放声音轨道；Android 会忽略音频参数，下面再做回退。
    return navigator.mediaDevices.getDisplayMedia({
      'video': buildDesktopCaptureVideoConstraints(sourceId),
      'audio': true,
    });
  }

  /// 在屏幕流没有自带音频轨时（Android / 音频回环不可用）采集麦克风声音兜底，
  /// 保证客户端始终能实时听到服务端现场声音。
  Future<void> _ensureAudioFallback(MediaStream screenStream) async {
    if (screenStream.getAudioTracks().isNotEmpty) {
      debugPrint('ET Mirror: 已捕获系统实时声音（屏幕流回环音频）');
      return;
    }
    final old = _audioStream;
    if (old != null && old.getAudioTracks().isNotEmpty) return;
    try {
      final mic = await navigator.mediaDevices.getUserMedia({
        'audio': {
          'echoCancellation': false,
          'noiseSuppression': false,
          'autoGainControl': false,
        },
        'video': false,
      });
      if (mic.getAudioTracks().isEmpty) {
        await _disposeStream(mic);
        debugPrint('ET Mirror: 未获取到可用音频轨，客户端将无声');
        return;
      }
      _audioStream = mic;
      debugPrint('ET Mirror: 已捕获实时声音（麦克风回退音频）');
    } catch (e) {
      debugPrint('ET Mirror: 采集实时音频失败: $e');
    }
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
      // 切换画质时旧连接会被关闭，忽略旧连接迟到的候选。
      if (!identical(session.pc, pc)) return;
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
      if (!identical(session.pc, pc)) return;
      session.connected =
          state == RTCPeerConnectionState.RTCPeerConnectionStateConnected;
      if (session.connected) {
        final wait = session.connectWait;
        if (wait != null && !wait.isCompleted) wait.complete();
        if (!session.resolutionProbed && !session.probingResolution) {
          unawaited(_scheduleProbeCaptureResolution(session));
        }
      }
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
    _pendingQuality.remove(connId);
    final session = _peers.remove(connId);
    if (session == null) return;
    final pc = session.pc;
    session.pc = null;
    final wait = session.connectWait;
    if (wait != null && !wait.isCompleted) wait.complete();
    try {
      await pc?.close();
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
    _pendingQuality.clear();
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
    _captureWidth = null;
    _captureHeight = null;
    final stream = _screenStream;
    _screenStream = null;
    if (stream != null) {
      await _disposeStream(stream);
    }
    final audio = _audioStream;
    _audioStream = null;
    if (audio != null) {
      await _disposeStream(audio);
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

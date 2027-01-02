import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../core/protocol.dart';
import '../core/relay_config.dart';
import '../core/video_quality.dart';
import '../core/webrtc_tuning.dart';

enum ClientPhase { idle, connecting, pairing, negotiating, streaming, failed }

/// 播放统计（来自 WebRTC getStats）。
class VideoStats {
  const VideoStats({
    this.rttMs,
    this.fps,
    this.width,
    this.height,
    this.path,
    this.audioActive = false,
  });

  final double? rttMs;
  final double? fps;
  final int? width;
  final int? height;

  /// 已选通的链路类型：直连 / P2P 打洞 / 中继转发。
  final String? path;

  /// 是否已持续收到远端音频包。
  final bool audioActive;
}

class _RelayConnectException implements Exception {
  _RelayConnectException(this.message);
  final String message;
}

/// 客户端核心：连接服务端信令，完成 answer / ICE 交换并渲染远端画面。
class MirrorClient {
  final RTCVideoRenderer renderer = RTCVideoRenderer();
  bool _rendererReady = false;
  Future<void>? _rendererInit;

  WebSocket? _ws;
  RTCPeerConnection? _pc;
  RelayConfig _activeRelayConfig = RelayConfig.empty;
  Future<void>? _creatingPeer;
  bool _remoteReady = false;
  final List<IcePayload> _pendingIce = [];

  ClientPhase phase = ClientPhase.idle;
  String? errorMessage;

  /// 远端实时声音轨道与本地播放控制（静音 / 音量）。
  MediaStreamTrack? _remoteAudioTrack;
  bool _audioMuted = false;
  double _audioVolume = 1.0;
  bool _audioLogged = false;

  /// 配对成功回传的持久令牌与令牌失效通知。
  void Function(String token)? _onPairToken;
  void Function()? _onPairTokenRejected;

  bool get audioMuted => _audioMuted;
  double get audioVolume => _audioVolume;
  bool get hasRemoteAudio => _remoteAudioTrack != null;

  /// 当前观看端希望使用的画质 ID；连接/切换期间保持，重连后自动重新下发。
  String _qualityId = VideoQualityPreset.auto.id;

  /// 状态变化回调：phase 与错误文案。
  void Function(ClientPhase phase, String? message)? onStateChanged;

  /// 会话序号：每次 connect / disconnect 自增，用来丢弃上一会话的异步回调。
  int _session = 0;

  void _setPhase(ClientPhase next, String? message) {
    phase = next;
    errorMessage = message;
    onStateChanged?.call(next, message);
  }

  /// 预初始化原生 WebRTC 渲染器：应用启动后在后台提前完成，
  /// 用户点击设备时可以立刻发起 WebSocket 连接，不再被渲染器初始化拖慢。
  Future<void> prepare() async {
    if (_rendererReady) return;
    final existing = _rendererInit;
    if (existing != null) {
      try {
        await existing;
        return;
      } catch (_) {
        _rendererInit = null;
        rethrow;
      }
    }
    final future = _initRenderer();
    _rendererInit = future;
    try {
      await future;
    } catch (_) {
      _rendererInit = null;
      rethrow;
    }
  }

  Future<void> _initRenderer() async {
    // 必须早于任何渲染器/PeerConnection 初始化：启用零缓冲播放与 WARP 建连
    await ensureLowLatencyWebRtc();
    await renderer.initialize();
    _rendererReady = true;
  }

  /// 建立到服务端的 WebSocket 连接；服务端刚启动或网络短暂抖动导致的
  /// “连接被拒绝”会自动重试一次，避免用户手动返回重来。
  Future<WebSocket> _openSocket(
    ServerInfo info,
    RelayConfig relayConfig,
  ) async {
    if (info.remote) {
      if (!relayConfig.isConfigured) {
        throw _RelayConnectException('尚未配置连接中继器，请先到设置中填写中继服务器与 Key');
      }
      Future<WebSocket> once() => WebSocket.connect(
        relayConfig.clientWsUri().toString(),
        headers: {'x-et-key': relayConfig.key},
      ).timeout(const Duration(seconds: 6));
      try {
        return await once();
      } on SocketException {
        await Future<void>.delayed(const Duration(milliseconds: 350));
        return await once();
      } on WebSocketException catch (e) {
        final text = '$e';
        if (text.contains('401')) {
          throw _RelayConnectException('中继 Key 不正确（401），请确认与服务端填写一致');
        }
        if (text.contains('404')) {
          throw _RelayConnectException('中继地址错误（404），请检查 ID / 中继服务器');
        }
        throw _RelayConnectException('中继服务器拒绝连接：${e.message}');
      } on HandshakeException {
        throw _RelayConnectException('中继服务器 TLS 握手失败，请检查 ws/wss 地址');
      } on ArgumentError {
        throw _RelayConnectException('中继配置格式不正确，请检查 Key 或服务器地址');
      }
    }
    Future<WebSocket> once() =>
        WebSocket.connect('ws://${info.ip}:${info.wsPort}')
            .timeout(const Duration(seconds: 6));
    try {
      return await once();
    } on SocketException {
      await Future<void>.delayed(const Duration(milliseconds: 350));
      return await once();
    }
  }

  /// 连接并配对。[info] 来自局域网扫描或扫码结果。
  Future<void> connect(
    ServerInfo info,
    String code, {
    String deviceName = 'ET 客户端',
    RelayConfig relayConfig = RelayConfig.empty,
    bool viaQr = false,
    String clientId = '',
    String pairToken = '',
    void Function(String token)? onPairToken,
    void Function()? onPairTokenRejected,
  }) async {
    await disconnect(silent: true);
    _onPairToken = onPairToken;
    _onPairTokenRejected = onPairTokenRejected;
    _audioLogged = false;
    final session = ++_session;
    _setPhase(ClientPhase.connecting, null);
    final endpoint = info.remote
        ? '远程设备 ${info.id}'
        : '${info.ip}:${info.wsPort}';
    _activeRelayConfig = info.remote ? relayConfig : RelayConfig.empty;
    try {
      // 渲染器后台预热，WebSocket 建连不被它拖慢；onTrack 前会再等待其就绪
      unawaited(prepare().then<void>((_) {}, onError: (_) {}));
      final ws = await _openSocket(
        info,
        _activeRelayConfig,
      ).timeout(const Duration(seconds: 8));
      if (session != _session) {
        await ws.close();
        return;
      }
      _ws = ws;
      _setPhase(ClientPhase.pairing, null);
      if (info.remote) {
        // 告知中继服务器把本连接转发到目标服务端（远程 ID）
        ws.add(jsonEncode({'op': 'connect', 'target': info.id}));
      }
      // 发送配对请求：正确配对码立即放行；已授权设备可直接携带持久令牌
      // 免输配对码连接（一次授权永久有效）。device 仅用于展示来源设备。
      ws.add(
        jsonEncode({
          'op': Ops.pair,
          'code': code,
          if (pairToken.isNotEmpty) 'token': pairToken,
          'device': deviceName,
          'via': viaQr ? Ops.pairViaQr : Ops.pairViaLan,
          if (clientId.isNotEmpty) 'cid': clientId,
          // 首次建连即按当前画质档位编码，避免连上后再重建连接造成卡顿。
          'quality': _qualityId,
        }),
      );
      ws.listen(
        (raw) => _onRaw(session, raw),
        onDone: () => _onSocketDone(session),
        onError: (_) => _onSocketDone(session),
        cancelOnError: true,
      );
    } on _RelayConnectException catch (e) {
      if (session == _session) _fail(e.message, hard: true);
    } on SocketException {
      if (session == _session) {
        _fail(
          info.remote
              ? '无法连接中继服务器（$endpoint）\n请检查网络，以及设置中的中继服务器地址是否正确'
              : '无法连接服务端（$endpoint）\n请确认服务端已启动、处于同一局域网，并在服务端放行防火墙端口',
          hard: true,
        );
      }
    } on TimeoutException {
      if (session == _session) {
        _fail(
          info.remote
              ? '连接中继服务器超时（$endpoint）\n请检查中继服务器是否已启动、网络是否可达'
              : '连接超时（$endpoint）\n请确认服务端已启动，并在服务端 Windows 防火墙放行 TCP ${info.wsPort} 端口',
          hard: true,
        );
      }
    } catch (_) {
      if (session == _session) {
        _fail(
          info.remote ? '中继连接失败（$endpoint）' : '连接失败（$endpoint）',
          hard: true,
        );
      }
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
    // 中继服务器的控制消息（真实信令都在 data 内由中继原样透传）
    final relay = m['relay'];
    if (relay != null) {
      if (relay == 'host_offline' || relay == 'host_closed') {
        _fail(
          m['reason'] == 'replaced'
              ? '远程服务端已被同一 ID 的另一台设备顶替'
              : (phase == ClientPhase.streaming
                    ? '服务端已结束共享'
                    : '远程服务端不在线，请确认服务端已启动并连接了相同的中继器'),
          hard: true,
        );
      } else if (relay == 'error') {
        final msg = '${m['message'] ?? ''}';
        if (msg == 'host_offline') {
          _fail('远程服务端不在线，请确认服务端已启动并连接了相同的中继器', hard: true);
        } else if (msg.contains('Key') || msg.contains('key')) {
          _fail('中继 Key 不正确，请确认与服务端填写一致', hard: true);
        } else {
          _fail('中继服务器拒绝连接：${msg.isEmpty ? '未知错误' : msg}', hard: true);
        }
      }
      return;
    }
    switch (m['op']) {
      case Ops.pairDenied:
        final tokenInvalid = m['token_invalid'] == true;
        if (tokenInvalid) _onPairTokenRejected?.call();
        _fail(
          tokenInvalid
              ? '配对授权已失效，请重新输入配对码连接'
              : pairReasonText('${m['reason']}'),
          hard: true,
        );
        break;
      case Ops.pairOk:
        final token = normalizePairToken(m['token']);
        if (token.isNotEmpty) _onPairToken?.call(token);
        _setPhase(ClientPhase.negotiating, null);
        await _createPeer(session);
        break;
      case Ops.offer:
        await _onOffer(session, '${m['sdp']}');
        break;
      case Ops.ice:
        final ice = IcePayload.fromJson(m);
        if (ice == null) return;
        if (!allowIceCandidate(ice.candidate, _activeRelayConfig)) return;
        if (_remoteReady && _pc != null) {
          await _addIce(ice);
        } else {
          _pendingIce.add(ice);
        }
        break;
      case Ops.qualityOk:
        debugPrint(
          'ET Mirror 客户端: 画质 ${m['quality']} '
          'applied=${m['applied']} scale=${m['scale']}',
        );
        break;
      default:
        break;
    }
  }

  Future<void> _createPeer(int session) async {
    if (_pc != null) return;
    // pair_ok 与 offer 可能紧挨着到达，合并并发创建，避免建出两条 PeerConnection
    final pending = _creatingPeer;
    if (pending != null) {
      await pending;
      return;
    }
    final future = _doCreatePeer(session);
    _creatingPeer = future;
    try {
      await future;
    } finally {
      if (identical(_creatingPeer, future)) _creatingPeer = null;
    }
  }

  Future<void> _doCreatePeer(int session) async {
    // 渲染器初始化与 PeerConnection 创建并行，尽快进入 answer 协商
    Future<void>? prepareFuture = prepare();
    // 未配置中继时为局域网直连（空 iceServers）；远程时按中继配置下发 STUN/TURN 策略
    final pcFuture = createPeerConnection(
      _activeRelayConfig.iceConfiguration(),
    );
    try {
      await prepareFuture;
    } catch (_) {
      prepareFuture = null;
    }
    RTCPeerConnection? pc;
    try {
      pc = await pcFuture;
    } catch (_) {
      if (session == _session) {
        // 不能在这里直接 await _release（会等待本 Future 自身），先置失败再异步清理
        _setPhase(ClientPhase.failed, '无法初始化投屏引擎');
        unawaited(_release());
      }
      return;
    }
    if (session != _session) {
      await pc.close();
      return;
    }
    _pc = pc;

    // 收到远端轨道：音频交给本地播放控制并自动播放，视频交给渲染器。
    pc.onTrack = (event) async {
      if (session != _session || !identical(_pc, pc)) return;
      if (event.track.kind == 'audio') {
        unawaited(_attachRemoteAudio(event.track));
        return;
      }
      if (event.streams.isEmpty) return;
      if (prepareFuture == null) {
        try {
          await prepare();
        } catch (_) {
          return;
        }
      }
      if (session != _session || !identical(_pc, pc)) return;
      try {
        renderer.srcObject = event.streams.first;
      } catch (_) {}
    };
    pc.onIceCandidate = (candidate) {
      // 切换画质会重建 PeerConnection，忽略旧连接迟到的候选。
      if (session != _session || !identical(_pc, pc)) return;
      final c = candidate.candidate;
      if (c == null || c.isEmpty) return;
      if (!allowIceCandidate(c, _activeRelayConfig)) return;
      _ws?.add(
        jsonEncode({
          'op': Ops.ice,
          'candidate': c,
          'sdpMid': candidate.sdpMid,
          'sdpMLineIndex': candidate.sdpMLineIndex,
        }),
      );
    };
    pc.onConnectionState = (state) {
      if (session != _session || !identical(_pc, pc)) return;
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        _setPhase(ClientPhase.streaming, null);
        // 连接建立后立刻下发当前画质档位；服务端按会话独立确认档位。
        _sendQuality();
      } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
          state == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
        _fail('连接已中断', hard: true);
      }
    };
  }

  Future<void> _attachRemoteAudio(MediaStreamTrack track) async {
    _remoteAudioTrack = track;
    _audioLogged = false;
    debugPrint('ET Mirror 客户端: 收到远端实时音频轨，开始播放声音');
    if (Platform.isAndroid) {
      // 手机端强制走扬声器播放远端声音（插耳机时系统会自动切换）
      try {
        await Helper.setSpeakerphoneOn(true);
      } catch (_) {}
    }
    await _applyAudioSettings();
  }

  Future<void> _applyAudioSettings() async {
    final track = _remoteAudioTrack;
    if (track == null) return;
    try {
      track.enabled = !_audioMuted;
    } catch (_) {}
    final volume = _audioMuted ? 0.0 : _audioVolume.clamp(0.0, 1.0);
    try {
      await Helper.setVolume(volume, track);
    } catch (_) {
      // 部分桌面平台未实现 setVolume：静音仍由 track.enabled 生效
    }
  }

  /// 静音 / 取消静音远端实时声音。
  Future<void> setAudioMuted(bool muted) async {
    _audioMuted = muted;
    await _applyAudioSettings();
  }

  /// 设置远端实时声音音量（0.0 - 1.0）。
  Future<void> setAudioVolume(double volume) async {
    _audioVolume = volume.clamp(0.0, 1.0);
    // 拖动音量条时自动解除静音，避免用户以为没有声音
    if (_audioVolume > 0) _audioMuted = false;
    await _applyAudioSettings();
  }

  Future<void> _onOffer(int session, String sdp) async {
    if (session != _session) return;
    // 服务端切换画质时会复用同一信令连接发来新的 offer（重建收发连接）。
    // 这里需要先关闭旧 PeerConnection，再创建一个全新的连接回答新 offer；
    // 旧连接的关闭不会触发“连接已中断”，因为回调都校验了 _pc 身份。
    final old = _pc;
    if (old != null) {
      _pc = null;
      _remoteAudioTrack = null;
      _remoteReady = false;
      _pendingIce.clear();
      try {
        renderer.srcObject = null;
      } catch (_) {}
      try {
        await old.close();
      } catch (_) {}
      if (session != _session) return;
    }
    if (_pc == null) await _createPeer(session);
    final pc = _pc;
    if (pc == null || session != _session) return;
    try {
      await pc.setRemoteDescription(
        RTCSessionDescription(
          sanitizeRemoteSdp(sdp, _activeRelayConfig),
          'offer',
        ),
      );
      _remoteReady = true;
      // 先回 answer、再后台补加先到的 ICE，减少一轮协商等待
      final answer = await pc.createAnswer();
      await pc.setLocalDescription(answer);
      _ws?.add(jsonEncode({'op': Ops.answer, 'sdp': answer.sdp}));
      unawaited(_drainPendingIce());
    } catch (_) {
      if (session == _session) _fail('协商失败', hard: true);
    }
  }

  Future<void> _drainPendingIce() async {
    if (_pendingIce.isEmpty) return;
    final pending = List<IcePayload>.from(_pendingIce);
    _pendingIce.clear();
    for (final ice in pending) {
      await _addIce(ice);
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
    _fail(phase == ClientPhase.streaming ? '连接已断开' : '服务端已关闭连接', hard: true);
  }

  void _fail(String message, {bool hard = false}) {
    _setPhase(ClientPhase.failed, message);
    if (hard) {
      unawaited(_release());
    }
  }

  Future<void> _release() async {
    _remoteReady = false;
    _remoteAudioTrack = null;
    _audioLogged = false;
    _onPairToken = null;
    _onPairTokenRejected = null;
    _activeRelayConfig = RelayConfig.empty;
    _pendingIce.clear();
    final creating = _creatingPeer;
    _creatingPeer = null;
    if (creating != null) {
      try {
        await creating;
      } catch (_) {}
    }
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

  /// 切换画质：保存档位并在已建立 PeerConnection 时立刻通知服务端。
  void setQuality(String id) {
    final preset = VideoQualityPreset.fromId(id);
    _qualityId = preset.id;
    _sendQuality();
  }

  void _sendQuality() {
    final ws = _ws;
    if (ws == null || _pc == null) return;
    try {
      ws.add(jsonEncode({'op': Ops.quality, 'quality': _qualityId}));
    } catch (_) {
      // 连接已断时由 onDone 统一处理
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
      var audioActive = false;
      String? bestPairId;
      String? selectedCandidateId;
      final candidateTypes = <String, String>{};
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
          } else if (kind == 'audio') {
            final packets = v['packetsReceived'];
            final bytes = v['bytesReceived'];
            if ((packets is num && packets > 0) ||
                (bytes is num && bytes > 0)) {
              audioActive = true;
            }
          }
        } else if (r.type == 'candidate-pair') {
          final state = v['state'];
          final rt = v['currentRoundTripTime'];
          final nominated = v['nominated'];
          if (state == 'succeeded' && rt is num) {
            final ms = rt.toDouble() * 1000;
            if (nominated == true || rttMs == null || ms < rttMs) {
              rttMs = ms;
              bestPairId = r.id;
              final localId = v['localCandidateId'];
              if (localId is String) selectedCandidateId = localId;
            }
          }
        } else if (r.type == 'local-candidate' ||
            r.type == 'remote-candidate') {
          final ct = v['candidateType'];
          if (ct is String) candidateTypes[r.id] = ct;
        }
      }
      String? path;
      if (bestPairId != null && selectedCandidateId != null) {
        final type = candidateTypes[selectedCandidateId];
        if (type == 'relay') {
          path = '中继转发';
        } else if (type == 'srflx' || type == 'prflx') {
          path = 'P2P打洞';
        } else if (type == 'host') {
          path = '直连';
        }
      }
      if (audioActive && !_audioLogged) {
        _audioLogged = true;
        debugPrint('ET Mirror 客户端: 已收到远端实时音频数据包（有声播放正常）');
      }
      return VideoStats(
        rttMs: rttMs,
        fps: fps,
        width: width,
        height: height,
        path: path,
        audioActive: audioActive,
      );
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

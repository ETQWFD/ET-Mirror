import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpClient, Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../core/discovery.dart';
import '../core/local_info.dart';
import '../core/protocol.dart';
import '../core/relay_config.dart';
import '../core/video_quality.dart';
import 'mirror_client.dart';

const Object _unset = Object();

class ClientState {
  const ClientState({
    required this.servers,
    required this.phase,
    this.roomName,
    this.error,
    this.stats,
    this.remoteServers = const <ServerInfo>[],
    this.relayConfig = RelayConfig.empty,
    this.relayError,
    this.quality = VideoQualityPreset.auto,
    this.audioMuted = false,
    this.audioVolume = 1.0,
  });

  /// 当前局域网内发现到的服务端列表。
  final List<ServerInfo> servers;

  /// 当前连接阶段。
  final ClientPhase phase;

  /// 正在连接 / 已连接的房间名。
  final String? roomName;

  /// 连接失败原因。
  final String? error;

  /// 播放统计（连接成功后每秒刷新）。
  final VideoStats? stats;

  /// 通过中继服务器发现的远程服务端（需先配置连接中继器）。
  final List<ServerInfo> remoteServers;

  /// 当前保存的中继配置（默认未配置，仅局域网）。
  final RelayConfig relayConfig;

  /// 轮询中继设备目录失败时的提示。
  final String? relayError;

  /// 当前观看画质档位（默认自动）。
  final VideoQualityPreset quality;

  /// 远端实时声音静音状态与音量（0.0 - 1.0）。
  final bool audioMuted;
  final double audioVolume;

  bool get streaming => phase == ClientPhase.streaming;
  bool get busy =>
      phase == ClientPhase.connecting ||
      phase == ClientPhase.pairing ||
      phase == ClientPhase.negotiating;

  ClientState copyWith({
    List<ServerInfo>? servers,
    ClientPhase? phase,
    Object? roomName = _unset,
    Object? error = _unset,
    Object? stats = _unset,
    List<ServerInfo>? remoteServers,
    RelayConfig? relayConfig,
    Object? relayError = _unset,
    VideoQualityPreset? quality,
    bool? audioMuted,
    double? audioVolume,
  }) {
    return ClientState(
      servers: servers ?? this.servers,
      phase: phase ?? this.phase,
      roomName: identical(roomName, _unset)
          ? this.roomName
          : roomName as String?,
      error: identical(error, _unset) ? this.error : error as String?,
      stats: identical(stats, _unset) ? this.stats : stats as VideoStats?,
      remoteServers: remoteServers ?? this.remoteServers,
      relayConfig: relayConfig ?? this.relayConfig,
      relayError: identical(relayError, _unset)
          ? this.relayError
          : relayError as String?,
      quality: quality ?? this.quality,
      audioMuted: audioMuted ?? this.audioMuted,
      audioVolume: audioVolume ?? this.audioVolume,
    );
  }
}

final clientControllerProvider =
    NotifierProvider<ClientController, ClientState>(ClientController.new);

class ClientController extends Notifier<ClientState> {
  final DiscoveryScanner _scanner = DiscoveryScanner();
  final MirrorClient _client = MirrorClient();
  Timer? _statsTimer;
  Timer? _remoteTimer;
  SharedPreferences? _prefs;
  RelayConfig _relayConfig = RelayConfig.empty;
  String _clientId = '';

  /// 服务端 ID -> 持久配对令牌：一次配对成功永久免输入配对码直连。
  final Map<String, String> _trustedServerTokens = <String, String>{};
  bool _pollingRemote = false;
  bool _booted = false;
  bool _scanPaused = false;
  bool _startingScan = false;
  bool _scanPending = false;

  /// 播放渲染器，UI 通过 RTCVideoView 绑定。
  RTCVideoRenderer get renderer => _client.renderer;

  @override
  ClientState build() {
    ref.onDispose(() {
      _statsTimer?.cancel();
      _remoteTimer?.cancel();
      _scanner.stop();
      _client.dispose();
    });
    Future.microtask(_bootstrap);
    return const ClientState(servers: <ServerInfo>[], phase: ClientPhase.idle);
  }

  Future<void> _bootstrap() async {
    if (_booted) return;
    _booted = true;
    _client.onStateChanged = _onClientState;
    _scanner.onChanged = _onServersChanged;
    try {
      _prefs = await SharedPreferences.getInstance();
    } catch (_) {
      _prefs = null;
    }
    _relayConfig = RelayConfig.load(_prefs);
    var cid = normalizeClientId(_prefs?.getString('client_device_id'));
    if (cid.isEmpty) {
      cid = const Uuid().v4();
      unawaited(
        _prefs?.setString('client_device_id', cid).then((_) {}, onError: (_) {}),
      );
    }
    _clientId = cid;
    _trustedServerTokens.clear();
    try {
      final raw = _prefs?.getString(clientServerTokensPrefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (k is String && v is String) {
              final t = normalizePairToken(v);
              if (k.isNotEmpty && t.isNotEmpty) _trustedServerTokens[k] = t;
            }
          });
        }
      }
    } catch (_) {}
    final savedQuality = _prefs?.getString(_qualityPrefsKey);
    state = state.copyWith(
      relayConfig: _relayConfig,
      quality: VideoQualityPreset.fromId(savedQuality),
    );
    if (_relayConfig.isConfigured) {
      _startRemotePolling();
    }
    // 后台预热原生 WebRTC 渲染器，同时启动局域网扫描，二者互不阻塞。
    unawaited(_client.prepare().then<void>((_) {}, onError: (_) {}));
    await _startScanner();
  }

  // ---------- 中继服务器配置与远程设备发现 ----------

  void _startRemotePolling() {
    _remoteTimer?.cancel();
    if (!_relayConfig.isConfigured) {
      state = state.copyWith(
        remoteServers: const <ServerInfo>[],
        relayError: null,
      );
      return;
    }
    _remoteTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      unawaited(_pollRemoteDevices());
    });
    unawaited(_pollRemoteDevices());
  }

  /// 保存中继配置：立即持久化，配置有效时立刻拉取远程设备并持续轮询；
  /// 清除配置后立刻停止轮询并回到“仅局域网”模式。
  Future<void> updateRelayConfig(RelayConfig config) async {
    _relayConfig = config.isConfigured ? config : RelayConfig.empty;
    await _relayConfig.save(_prefs);
    state = state.copyWith(
      relayConfig: _relayConfig,
      relayError: null,
      remoteServers: _relayConfig.isConfigured
          ? state.remoteServers
          : const <ServerInfo>[],
    );
    _startRemotePolling();
  }

  Future<void> _pollRemoteDevices() async {
    final cfg = _relayConfig;
    if (!cfg.isConfigured || _pollingRemote) return;
    if (state.streaming || state.busy) return;
    _pollingRemote = true;
    HttpClient? http;
    try {
      final base = cfg.apiBaseUri();
      final basePath = base.path.endsWith('/')
          ? base.path.substring(0, base.path.length - 1)
          : base.path;
      final uri = base.replace(path: '$basePath/api/devices');
      http = HttpClient()..connectionTimeout = const Duration(seconds: 4);
      final req = await http.getUrl(uri).timeout(const Duration(seconds: 6));
      req.headers.set('x-et-key', cfg.key);
      final resp = await req.close().timeout(const Duration(seconds: 6));
      final body = await resp
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode == 401 || resp.statusCode == 403) {
        throw _RelayPollError('中继 Key 不正确，请检查设置');
      }
      if (resp.statusCode != 200) {
        throw _RelayPollError('中继服务器返回 HTTP ${resp.statusCode}');
      }
      final decoded = jsonDecode(body);
      final list = decoded is Map ? decoded['devices'] : null;
      final servers = <ServerInfo>[];
      if (list is List) {
        for (final item in list) {
          if (item is! Map) continue;
          final id = '${item['id'] ?? ''}'.trim();
          if (id.isEmpty) continue;
          final name = '${item['name'] ?? ''}'.trim();
          servers.add(
            ServerInfo(
              id: id,
              name: name.isEmpty ? 'ET Mirror 服务端' : name,
              ip: '',
              wsPort: cfg.relayWsUri().port,
              remote: true,
            ),
          );
        }
      }
      if (cfg.encode() != _relayConfig.encode()) return;
      state = state.copyWith(remoteServers: servers, relayError: null);
    } on _RelayPollError catch (e) {
      state = state.copyWith(
        remoteServers: const <ServerInfo>[],
        relayError: e.message,
      );
    } catch (_) {
      state = state.copyWith(
        remoteServers: const <ServerInfo>[],
        relayError:
            '无法连接中继服务器（${cfg.idServer.trim().isEmpty ? cfg.relayServer : cfg.idServer}）',
      );
    } finally {
      http?.close(force: true);
      _pollingRemote = false;
    }
  }

  Future<void> _startScanner() async {
    if (_scanner.isRunning || _startingScan) return;
    _startingScan = true;
    _scanPending = false;
    try {
      await _scanner.start();
    } catch (_) {
      // UDP 绑定失败时仍可扫码或手动输入连接
    } finally {
      _startingScan = false;
    }
    _onServersChanged();
    // 启动过程中被暂停又立刻恢复（例如快速重试连接）时补启动一次
    if (_scanPending && !_scanPaused) {
      unawaited(_startScanner());
    }
  }

  /// 连接/投屏期间暂停每秒广播与网卡刷新，避免和视频流抢网络与主线程。
  void _pauseScanner() {
    if (_scanPaused) return;
    _scanPaused = true;
    _scanPending = false;
    unawaited(_scanner.stop());
    state = state.copyWith(servers: const <ServerInfo>[]);
  }

  void _resumeScanner() {
    if (!_scanPaused) return;
    _scanPaused = false;
    _scanPending = true;
    unawaited(_startScanner());
  }

  void _onServersChanged() {
    state = state.copyWith(servers: _scanner.servers);
  }

  bool _sameStats(VideoStats? a, VideoStats? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    return a.width == b.width &&
        a.height == b.height &&
        a.fps?.round() == b.fps?.round() &&
        a.rttMs?.round() == b.rttMs?.round() &&
        a.path == b.path &&
        a.audioActive == b.audioActive;
  }

  void _onClientState(ClientPhase phase, String? message) {
    state = state.copyWith(
      phase: phase,
      error: phase == ClientPhase.failed ? message : null,
    );
    if (phase == ClientPhase.streaming) {
      _startStats();
    } else {
      _stopStats();
      state = state.copyWith(stats: null);
    }
    if (phase == ClientPhase.connecting ||
        phase == ClientPhase.pairing ||
        phase == ClientPhase.negotiating ||
        phase == ClientPhase.streaming) {
      _pauseScanner();
    } else if (phase == ClientPhase.failed || phase == ClientPhase.idle) {
      _resumeScanner();
      if (_relayConfig.isConfigured) unawaited(_pollRemoteDevices());
    }
  }

  void _startStats() {
    _statsTimer?.cancel();
    _statsTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      final s = await _client.pollStats();
      if (state.phase == ClientPhase.streaming && !_sameStats(state.stats, s)) {
        state = state.copyWith(stats: s);
      }
    });
  }

  void _stopStats() {
    _statsTimer?.cancel();
    _statsTimer = null;
  }

  /// 重新扫描局域网。
  Future<void> refresh() async {
    if (state.streaming || state.busy) return;
    _scanPaused = false;
    await _scanner.stop();
    state = state.copyWith(servers: const <ServerInfo>[]);
    await _startScanner();
    if (_relayConfig.isConfigured) unawaited(_pollRemoteDevices());
  }

  static const String _qualityPrefsKey = 'client_video_quality_v1';

  /// 切换当前观看画质：立即生效（播放中）并持久化为下次默认档位。
  Future<void> setQuality(VideoQualityPreset preset) async {
    if (state.quality.id == preset.id) return;
    state = state.copyWith(quality: preset);
    _client.setQuality(preset.id);
    try {
      await _prefs?.setString(_qualityPrefsKey, preset.id);
    } catch (_) {}
  }

  String _serverTokenKey(ServerInfo info) => info.id;

  /// 该服务端是否已保存有效配对授权（一次授权永久有效）。
  bool hasTrustedServer(ServerInfo info) {
    final token = _trustedServerTokens[_serverTokenKey(info)];
    return token != null && token.isNotEmpty;
  }

  Future<void> _persistServerTokens() async {
    try {
      await _prefs?.setString(
        clientServerTokensPrefsKey,
        jsonEncode(_trustedServerTokens),
      );
    } catch (_) {}
  }

  void _saveServerToken(String key, String token) {
    final t = normalizePairToken(token);
    if (key.isEmpty || t.isEmpty) return;
    if (_trustedServerTokens[key] == t) return;
    _trustedServerTokens[key] = t;
    unawaited(_persistServerTokens());
  }

  void _clearServerToken(String key) {
    if (_trustedServerTokens.remove(key) == null) return;
    unawaited(_persistServerTokens());
  }

  /// 连接指定房间并配对。
  ///
  /// [useSavedToken] 为 true 时不需配对码，直接携带已保存的持久配对令牌连接；
  /// 令牌失效会自动清除并提示重新输入配对码。
  Future<void> connect(
    ServerInfo info,
    String code, {
    bool viaQr = false,
    bool useSavedToken = false,
  }) async {
    final fallback = Platform.isAndroid ? '安卓客户端' : 'ET 客户端';
    final device = LocalInfo.deviceName(fallback: fallback);
    if (_clientId.isEmpty) _clientId = const Uuid().v4();
    state = state.copyWith(roomName: info.name, error: null, stats: null);
    // 让即将建立的会话从握手完成起就使用当前选择的画质档位（默认自动）。
    _client.setQuality(state.quality.id);
    final key = _serverTokenKey(info);
    final savedToken = useSavedToken ? (_trustedServerTokens[key] ?? '') : '';
    await _client.connect(
      info,
      useSavedToken ? '' : code,
      deviceName: device,
      relayConfig: _relayConfig,
      viaQr: viaQr,
      clientId: _clientId,
      pairToken: savedToken,
      onPairToken: (token) => _saveServerToken(key, token),
      onPairTokenRejected: () => _clearServerToken(key),
    );
  }

  /// 静音 / 取消静音远端实时声音。
  Future<void> setAudioMuted(bool muted) async {
    if (state.audioMuted == muted) return;
    state = state.copyWith(audioMuted: muted);
    await _client.setAudioMuted(muted);
  }

  /// 拖动音量条：0.0 - 1.0，同时自动解除静音。
  Future<void> setAudioVolume(double volume) async {
    final v = volume.clamp(0.0, 1.0);
    state = state.copyWith(audioVolume: v, audioMuted: false);
    await _client.setAudioVolume(v);
  }

  /// 扫码结果直连：自动填入配对码并发起配对。
  Future<void> connectByQr(PairQr qr) async {
    ServerInfo? found;
    for (final s in state.servers) {
      if (s.id == qr.id) {
        found = s;
        break;
      }
    }
    final info =
        found ??
        ServerInfo(id: qr.id, name: '扫码设备', ip: qr.ip, wsPort: qr.port);
    // 二维码已携带配对码：直接连接并标记 via=qr，服务端收到后自动放行、无需人工确认。
    await connect(info, qr.code, viaQr: true);
  }

  /// 断开当前连接，回到设备列表。
  Future<void> disconnect() async {
    await _client.disconnect();
    state = state.copyWith(
      roomName: null,
      error: null,
      stats: null,
      phase: ClientPhase.idle,
    );
    _resumeScanner();
    if (_relayConfig.isConfigured && !_scanPaused) {
      unawaited(_pollRemoteDevices());
    }
  }

  /// 清理失败提示。
  void clearError() {
    if (state.phase == ClientPhase.failed) {
      state = state.copyWith(phase: ClientPhase.idle, error: null);
    }
  }
}

class _RelayPollError implements Exception {
  _RelayPollError(this.message);
  final String message;
}

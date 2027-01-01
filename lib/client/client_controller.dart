import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../core/discovery.dart';
import '../core/local_info.dart';
import '../core/protocol.dart';
import 'mirror_client.dart';

const Object _unset = Object();

class ClientState {
  const ClientState({
    required this.servers,
    required this.phase,
    this.roomName,
    this.error,
    this.stats,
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
  }) {
    return ClientState(
      servers: servers ?? this.servers,
      phase: phase ?? this.phase,
      roomName: identical(roomName, _unset) ? this.roomName : roomName as String?,
      error: identical(error, _unset) ? this.error : error as String?,
      stats: identical(stats, _unset) ? this.stats : stats as VideoStats?,
    );
  }
}

final clientControllerProvider =
    NotifierProvider<ClientController, ClientState>(ClientController.new);

class ClientController extends Notifier<ClientState> {
  final DiscoveryScanner _scanner = DiscoveryScanner();
  final MirrorClient _client = MirrorClient();
  Timer? _statsTimer;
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
    // 后台预热原生 WebRTC 渲染器，同时启动局域网扫描，二者互不阻塞。
    unawaited(_client.prepare().then<void>((_) {}, onError: (_) {}));
    await _startScanner();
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
        a.rttMs?.round() == b.rttMs?.round();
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
  }

  /// 连接指定房间并配对。
  Future<void> connect(ServerInfo info, String code) async {
    final fallback = Platform.isAndroid ? '安卓客户端' : 'ET 客户端';
    final device = LocalInfo.deviceName(fallback: fallback);
    state = state.copyWith(roomName: info.name, error: null, stats: null);
    await _client.connect(info, code, deviceName: device);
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
    final info = found ??
        ServerInfo(
          id: qr.id,
          name: '扫码设备',
          ip: qr.ip,
          wsPort: qr.port,
        );
    await connect(info, qr.code);
  }

  /// 断开当前连接，回到设备列表。
  Future<void> disconnect() async {
    await _client.disconnect();
    _resumeScanner();
    state = state.copyWith(
      roomName: null,
      error: null,
      stats: null,
      phase: ClientPhase.idle,
    );
  }

  /// 清理失败提示。
  void clearError() {
    if (state.phase == ClientPhase.failed) {
      state = state.copyWith(phase: ClientPhase.idle, error: null);
    }
  }
}

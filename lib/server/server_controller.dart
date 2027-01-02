import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show Helper;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../core/local_info.dart';
import '../core/protocol.dart';
import '../core/relay_config.dart';
import '../core/relay_host.dart';
import 'mirror_server.dart';
import 'native_service.dart';
import 'windows_firewall.dart';

/// 等待服务端用户确认的配对请求。
class PairPrompt {
  PairPrompt({required this.device, required this.code, required this.ip});

  final String device;
  final String code;
  final String ip;
  final Completer<bool> completer = Completer<bool>();
}

const Object _unset = Object();

class ServerState {
  const ServerState({
    required this.id,
    required this.roomName,
    required this.pairCode,
    required this.localIp,
    required this.wsPort,
    required this.phase,
    required this.connectedCount,
    required this.pairedCount,
    required this.viewers,
    this.error,
    this.notice,
    this.prompt,
    this.firewallBlocked = false,
    this.relayConfig = RelayConfig.empty,
    this.relayPhase = RelayHostPhase.disabled,
    this.relayError,
    this.relayDeviceId = '',
  });

  factory ServerState.initial() => const ServerState(
    id: '',
    roomName: 'ETOS Mirror',
    pairCode: '----',
    localIp: '0.0.0.0',
    wsPort: EtPorts.signaling,
    phase: ServerPhase.standby,
    connectedCount: 0,
    pairedCount: 0,
    viewers: <String>[],
  );

  final String id;
  final String roomName;
  final String pairCode;
  final String localIp;
  final int wsPort;
  final ServerPhase phase;
  final int connectedCount;
  final int pairedCount;
  final List<String> viewers;
  final String? error;
  final String? notice;
  final PairPrompt? prompt;

  /// Windows 防火墙缺少入站放行规则（或添加失败），客户端会被拦截导致连接超时。
  final bool firewallBlocked;

  /// 连接中继器配置及当前中继连接状态。
  final RelayConfig relayConfig;
  final RelayHostPhase relayPhase;
  final String? relayError;
  final String relayDeviceId;

  bool get isSharing => phase == ServerPhase.sharing;
  bool get isStarting => phase == ServerPhase.starting;
  bool get ready => id.isNotEmpty && localIp != '0.0.0.0';

  ServerState copyWith({
    String? id,
    String? roomName,
    String? pairCode,
    String? localIp,
    int? wsPort,
    ServerPhase? phase,
    int? connectedCount,
    int? pairedCount,
    List<String>? viewers,
    Object? error = _unset,
    Object? notice = _unset,
    Object? prompt = _unset,
    bool? firewallBlocked,
    RelayConfig? relayConfig,
    RelayHostPhase? relayPhase,
    Object? relayError = _unset,
    String? relayDeviceId,
  }) {
    return ServerState(
      id: id ?? this.id,
      roomName: roomName ?? this.roomName,
      pairCode: pairCode ?? this.pairCode,
      localIp: localIp ?? this.localIp,
      wsPort: wsPort ?? this.wsPort,
      phase: phase ?? this.phase,
      connectedCount: connectedCount ?? this.connectedCount,
      pairedCount: pairedCount ?? this.pairedCount,
      viewers: viewers ?? this.viewers,
      error: identical(error, _unset) ? this.error : error as String?,
      notice: identical(notice, _unset) ? this.notice : notice as String?,
      prompt: identical(prompt, _unset) ? this.prompt : prompt as PairPrompt?,
      firewallBlocked: firewallBlocked ?? this.firewallBlocked,
      relayConfig: relayConfig ?? this.relayConfig,
      relayPhase: relayPhase ?? this.relayPhase,
      relayError: identical(relayError, _unset)
          ? this.relayError
          : relayError as String?,
      relayDeviceId: relayDeviceId ?? this.relayDeviceId,
    );
  }
}

final serverControllerProvider =
    NotifierProvider<ServerController, ServerState>(ServerController.new);

class ServerController extends Notifier<ServerState> {
  MirrorServer? _server;
  SharedPreferences? _prefs;
  String _relayDeviceId = '';
  bool _booted = false;
  bool _disposed = false;

  /// 局域网配对确认队列：多台客户端同时请求时不互相覆盖，逐台弹框确认。
  final List<PairPrompt> _promptQueue = <PairPrompt>[];

  @override
  ServerState build() {
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _denyAllPrompts();
      _server?.dispose();
      _server = null;
    });
    // 异步初始化：启动 WebSocket 信令与 UDP 发现
    Future.microtask(_bootstrap);
    return ServerState.initial();
  }

  Future<void> _bootstrap() async {
    if (_booted) return;
    _booted = true;

    NativeService.instance.init();
    NativeService.instance.onStoppedByNotification = () {
      // 用户在通知栏点“停止监控”并在二次确认框确认：结束监控并回到待机
      unawaited(stopSharing());
    };

    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (_) {
      prefs = null;
    }
    _prefs = prefs;
    var id = prefs?.getString('server_id') ?? '';
    if (id.isEmpty) {
      id = const Uuid().v4();
      unawaited(
        prefs?.setString('server_id', id).then((_) {}, onError: (_) {}),
      );
    }
    final roomName = prefs?.getString('room_name') ?? 'ETOS Mirror';
    var relayId = prefs?.getString('relay_device_id') ?? '';
    if (!RegExp(r'^\d{9}$').hasMatch(relayId)) {
      final rnd = Random.secure();
      relayId =
          '${1 + rnd.nextInt(9)}${List.generate(8, (_) => rnd.nextInt(10)).join()}';
      unawaited(
        prefs
            ?.setString('relay_device_id', relayId)
            .then((_) {}, onError: (_) {}),
      );
    }
    _relayDeviceId = relayId;
    final relayConfig = RelayConfig.load(prefs);
    final trustedClients = prefs?.getStringList(trustedClientsPrefsKey) ?? const <String>[];
    final trustedTokens = <String, String>{};
    try {
      final raw = prefs?.getString(trustedTokensPrefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (k is String && v is String) trustedTokens[k] = v;
          });
        }
      }
    } catch (_) {}

    final server = MirrorServer(id: id, roomName: roomName);
    server.setTrustedClients(trustedClients);
    server.setTrustedTokens(trustedTokens);
    server.onTrustedClientsChanged = (ids) {
      unawaited(
        prefs
            ?.setStringList(trustedClientsPrefsKey, ids.toList())
            .then((_) {}, onError: (_) {}),
      );
    };
    server.onTrustedTokensChanged = (tokens) {
      unawaited(
        prefs
            ?.setString(trustedTokensPrefsKey, jsonEncode(tokens))
            .then((_) {}, onError: (_) {}),
      );
    };
    _server = server;
    server.onChanged = _sync;
    server.onNotice = (msg) {
      if (!_disposed) state = state.copyWith(notice: msg);
    };
    server.onBeforeCapture = () async {
      if (!kIsWeb && Platform.isAndroid) {
        // Android 14+ 要求：先拿到 MediaProjection 授权，再启动 mediaProjection
        // 类型前台服务，最后才调用 getDisplayMedia（flutter_webrtc 会复用刚才的授权）。
        var granted = false;
        try {
          granted = await Helper.requestCapturePermission(fullScreenOnly: true);
        } catch (_) {
          granted = false;
        }
        if (!granted) {
          if (!_disposed) {
            state = state.copyWith(notice: '未授权屏幕录制，实时监控未启动；点击“开始监控”可重新授权');
          }
          return false;
        }
      }
      await NativeService.instance.startService();
      return true;
    };
    server.onAfterCaptureStopped = () async {
      await NativeService.instance.stopService();
    };

    // 网络地址查询与服务端监听并行，减少启动等待。
    final ipFuture = LocalInfo.primaryIp();
    await server.start();
    final ip = await ipFuture;
    if (_disposed) return;
    state = state.copyWith(
      id: id,
      roomName: roomName,
      localIp: ip,
      pairCode: server.pairCode,
      relayConfig: relayConfig,
      relayDeviceId: relayId,
      relayPhase: server.relayPhase,
      relayError: server.relayError,
    );
    _sync();

    // 非阻塞注册到中继服务器；未配置时保持仅局域网模式。
    unawaited(
      server.configureRelay(
        config: relayConfig,
        deviceId: relayId,
        deviceName: roomName,
      ),
    );

    // 启动后自动进入“实时监控”：无需等待客户端连接即开始捕获屏幕。
    Future<void>.delayed(const Duration(milliseconds: 350), () {
      if (_disposed || _server == null) return;
      unawaited(startMonitoring());
    });

    if (Platform.isWindows) {
      Future<void>.delayed(const Duration(milliseconds: 1200), () {
        if (_disposed) return;
        unawaited(_checkWindowsFirewall(promptOnce: true));
      });
    }
  }

  void _sync() {
    final server = _server;
    if (server == null || _disposed) return;
    state = state.copyWith(
      pairCode: server.pairCode,
      phase: server.phase,
      connectedCount: server.connectedCount,
      pairedCount: server.pairedCount,
      viewers: server.viewerNames,
      error: server.lastError,
      relayConfig: server.relayConfig,
      relayPhase: server.relayPhase,
      relayError: server.relayError,
      relayDeviceId: server.relayDeviceId.isEmpty
          ? state.relayDeviceId
          : server.relayDeviceId,
    );
  }

  Future<bool> confirmPair(String device, String code, String remoteIp) {
    if (_disposed) return Future<bool>.value(false);
    final prompt = PairPrompt(
      device: device,
      code: code,
      ip: remoteIp.trim().isEmpty ? state.localIp : remoteIp.trim(),
    );
    _promptQueue.add(prompt);
    // 当前没有正在展示的确认框时才更新 state.prompt；否则排队等待，
    // 等上一个确认完成后自动展示下一个，保证多台局域网设备同时配对不丢请求。
    if (state.prompt == null) {
      state = state.copyWith(prompt: prompt);
    }
    return prompt.completer.future;
  }

  void _completePrompt(PairPrompt prompt, bool approve) {
    if (!prompt.completer.isCompleted) {
      prompt.completer.complete(approve);
    }
  }

  void _denyAllPrompts() {
    final pending = List<PairPrompt>.from(_promptQueue);
    _promptQueue.clear();
    for (final p in pending) {
      _completePrompt(p, false);
    }
  }

  /// 用户在确认框上做出选择：放行/拒绝当前请求，并继续展示队列中的下一台设备。
  void resolvePrompt(bool approve) {
    if (_promptQueue.isEmpty) {
      if (state.prompt != null) state = state.copyWith(prompt: null);
      return;
    }
    final prompt = _promptQueue.removeAt(0);
    _completePrompt(prompt, approve);
    state = state.copyWith(
      prompt: _promptQueue.isEmpty ? null : _promptQueue.first,
    );
  }

  /// 刷新 4 位配对码，二维码随之更新。
  void refreshCode() {
    _server?.refreshCode();
    _sync();
  }

  /// 修改房间名：立即生效并持久化，客户端下次扫描即可看到新名字。
  Future<void> updateRoomName(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    _server?.updateRoomName(trimmed);
    state = state.copyWith(roomName: trimmed);
    await _prefs?.setString('room_name', trimmed);
  }

  /// 保存连接中继器配置并立即生效：配置后自动注册到中继服务器，
  /// 远程客户端即可在“远程设备”列表中看到本机；清除配置则仅保留局域网。
  Future<void> updateRelayConfig(RelayConfig config) async {
    final normalized = config.isConfigured ? config : RelayConfig.empty;
    await normalized.save(_prefs);
    final server = _server;
    if (server != null) {
      await server.configureRelay(
        config: normalized,
        deviceId: _relayDeviceId,
        deviceName: state.roomName,
      );
    }
    state = state.copyWith(
      relayConfig: normalized,
      relayPhase: server?.relayPhase ?? state.relayPhase,
      relayError: server?.relayError ?? state.relayError,
    );
    _sync();
  }

  /// 开始实时监控（启动屏幕捕获并持续共享，可被客户端直接复用）。
  Future<void> startMonitoring() async {
    final server = _server;
    if (server == null) return;
    await server.startMonitoring();
    _sync();
  }

  /// 停止共享：断开全部客户端、结束屏幕捕获并回到待机界面。
  Future<void> stopSharing() async {
    _denyAllPrompts();
    state = state.copyWith(prompt: null);
    await _server?.stopSharing();
    _sync();
  }

  void clearNotice() {
    state = state.copyWith(notice: null);
  }

  // ---------- Windows 防火墙 ----------

  Future<void> _checkWindowsFirewall({bool promptOnce = false}) async {
    if (!WindowsFirewall.isSupported) return;
    var allOk = await WindowsFirewall.rulesPresent();
    if (!allOk) {
      // 有管理员权限时静默添加；否则尝试一次 UAC 提权（仅首次启动自动弹）。
      allOk = await WindowsFirewall.tryAddRules();
    }
    final tcpOk = allOk || await WindowsFirewall.tcpRulePresent();
    if (!_disposed) state = state.copyWith(firewallBlocked: !tcpOk);
    if (tcpOk) return;
    final asked = _prefs?.getBool('win_firewall_prompted') ?? false;
    if (promptOnce && !asked) {
      unawaited(
        _prefs
            ?.setBool('win_firewall_prompted', true)
            .then((_) {}, onError: (_) {}),
      );
      await fixWindowsFirewall();
    }
  }

  /// 用户点击“一键放行”：通过 UAC 提权添加 Windows 防火墙入站规则。
  Future<void> fixWindowsFirewall() async {
    if (!WindowsFirewall.isSupported) return;
    state = state.copyWith(
      notice: '正在请求管理员权限放行 Windows 防火墙端口 ${WindowsFirewall.tcpPort}…',
    );
    final ok = await WindowsFirewall.requestElevatedFix();
    if (_disposed) return;
    if (ok) {
      state = state.copyWith(
        firewallBlocked: false,
        notice: '已放行 Windows 防火墙 TCP ${WindowsFirewall.tcpPort}，客户端可以正常连接',
      );
    } else {
      state = state.copyWith(
        firewallBlocked: true,
        notice: '未完成防火墙放行：请在弹出的系统提示中点击“是”，或以管理员身份运行服务端',
      );
    }
  }

  /// Android 端：当前是否已忽略电池优化。
  Future<bool> checkBatteryWhitelist() =>
      NativeService.instance.isIgnoringBatteryOptimizations();

  Future<void> requestBatteryWhitelist() =>
      NativeService.instance.requestIgnoreBatteryOptimizations();

  Future<void> openAutoStartSettings() =>
      NativeService.instance.openAutoStartSettings();

  bool get isAndroid => !kIsWeb && Platform.isAndroid;
}

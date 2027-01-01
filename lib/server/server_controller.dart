import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../core/local_info.dart';
import '../core/protocol.dart';
import 'mirror_server.dart';
import 'native_service.dart';

/// 等待服务端用户确认的配对请求。
class PairPrompt {
  PairPrompt({
    required this.device,
    required this.code,
    required this.ip,
  });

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

  bool get isSharing => phase == ServerPhase.sharing;
  bool get isStarting => phase == ServerPhase.starting;
  bool get ready => id.isNotEmpty;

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
    );
  }
}

final serverControllerProvider =
    NotifierProvider<ServerController, ServerState>(ServerController.new);

class ServerController extends Notifier<ServerState> {
  MirrorServer? _server;
  SharedPreferences? _prefs;
  bool _booted = false;

  @override
  ServerState build() {
    ref.onDispose(() {
      _server?.dispose();
      _server = null;
    });
    // 异步初始化：启动 UDP 发现与 WebSocket 信令
    Future.microtask(_bootstrap);
    return ServerState.initial();
  }

  Future<void> _bootstrap() async {
    if (_booted) return;
    _booted = true;

    NativeService.instance.init();
    NativeService.instance.onStoppedByNotification = () {
      // 用户在通知栏“关闭”并在二次确认框确认：结束共享并回到待机
      unawaited(stopSharing());
    };

    final prefs = await SharedPreferences.getInstance();
    _prefs = prefs;
    var id = prefs.getString('server_id') ?? '';
    if (id.isEmpty) {
      id = const Uuid().v4();
      await prefs.setString('server_id', id);
    }
    final roomName = prefs.getString('room_name') ?? 'ETOS Mirror';
    final ip = await LocalInfo.primaryIp();
    final server = MirrorServer(id: id, roomName: roomName);
    _server = server;
    server.onChanged = _sync;
    server.onConfirmPair = _confirmPair;
    server.onNotice = (msg) => state = state.copyWith(notice: msg);
    server.onBeforeCapture = () async {
      await NativeService.instance.startService();
    };
    server.onAfterCaptureStopped = () async {
      await NativeService.instance.stopService();
    };

    state = state.copyWith(
      id: id,
      roomName: roomName,
      localIp: ip,
      pairCode: server.pairCode,
    );
    await server.start();
    _sync();
  }

  void _sync() {
    final server = _server;
    if (server == null) return;
    state = state.copyWith(
      pairCode: server.pairCode,
      phase: server.phase,
      connectedCount: server.connectedCount,
      pairedCount: server.pairedCount,
      viewers: server.viewerNames,
      error: server.lastError,
    );
  }

  Future<bool> _confirmPair(String device, String code) {
    final prompt = PairPrompt(
      device: device,
      code: code,
      ip: state.localIp,
    );
    state = state.copyWith(prompt: prompt);
    return prompt.completer.future;
  }

  /// 用户在确认框上做出选择。
  void resolvePrompt(bool approve) {
    final prompt = state.prompt;
    if (prompt == null) return;
    state = state.copyWith(prompt: null);
    if (!prompt.completer.isCompleted) {
      prompt.completer.complete(approve);
    }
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

  /// 停止共享：断开全部客户端并回到待机界面。
  Future<void> stopSharing() async {
    final prompt = state.prompt;
    if (prompt != null) {
      state = state.copyWith(prompt: null);
      if (!prompt.completer.isCompleted) prompt.completer.complete(false);
    }
    await _server?.stopSharing();
    _sync();
  }

  void clearNotice() {
    state = state.copyWith(notice: null);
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

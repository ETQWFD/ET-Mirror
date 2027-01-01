import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'relay_config.dart';
import 'signaling.dart';

enum RelayHostPhase { disabled, connecting, online, error }

/// 服务端（画面源）到自部署中继服务器的常驻 WebSocket 客户端。
///
/// 注册成功后，远程客户端通过中继发来的每条逻辑连接都会被包装成一个
/// [SignalingConnection.virtual]，再交给 [MirrorServer] 原有的配对/协商流程，
/// 因而中继观看与局域网观看复用同一套 4 位配对码确认与 WebRTC 推流逻辑。
class RelayHostClient {
  RelayHostClient({
    required this.onRawMessage,
    required this.onConnectionClosed,
    this.onStatusChanged,
  });

  final Future<void> Function(SignalingConnection conn, dynamic raw) onRawMessage;
  final Future<void> Function(SignalingConnection conn) onConnectionClosed;
  final void Function()? onStatusChanged;

  RelayConfig _config = RelayConfig.empty;
  String _deviceId = '';
  String _deviceName = 'ET Mirror 服务端';
  String _appliedSignature = '';

  WebSocket? _ws;
  Timer? _retry;
  bool _stopped = true;
  int _generation = 0;
  int _connSeq = 0;
  int _retryAttempt = 0;
  final Map<String, SignalingConnection> _clients = {};

  RelayHostPhase phase = RelayHostPhase.disabled;
  String? error;

  bool get isConfigured => _config.isConfigured;
  RelayConfig get config => _config;

  void _setPhase(RelayHostPhase next, {String? message}) {
    if (phase == next && error == message) return;
    phase = next;
    error = message;
    onStatusChanged?.call();
  }

  /// 应用配置并（重新）连接。配置未变化且连接正常时不会重复重连。
  Future<void> configure({
    required RelayConfig config,
    required String deviceId,
    required String deviceName,
  }) async {
    final sig = '${config.encode()}|$deviceId|$deviceName';
    if (sig == _appliedSignature && !_stopped) return;
    _appliedSignature = sig;
    _config = config;
    _deviceId = deviceId;
    _deviceName = deviceName;
    await _restart();
  }

  /// 仅刷新设备名（用户改房间名），连接正常时不打断远程会话。
  void updateDeviceName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed == _deviceName) return;
    _deviceName = trimmed;
    _appliedSignature = '${_config.encode()}|$_deviceId|$_deviceName';
    _send({'relay': 'rename', 'name': _deviceName});
  }

  Future<void> _restart() async {
    _generation++;
    _retry?.cancel();
    _retry = null;
    _stopped = false;
    _retryAttempt = 0;
    await _closeSocket();
    await _closeAllClients();

    if (!_config.isConfigured) {
      phase = RelayHostPhase.disabled;
      error = null;
      onStatusChanged?.call();
      return;
    }
    if (_deviceId.trim().isEmpty) {
      _setPhase(RelayHostPhase.error, message: '缺少远程设备 ID');
      return;
    }
    unawaited(_connect(_generation));
  }

  Future<void> stop() async {
    _stopped = true;
    _generation++;
    _retry?.cancel();
    _retry = null;
    _appliedSignature = '';
    await _closeSocket();
    await _closeAllClients();
    phase = RelayHostPhase.disabled;
    error = null;
    onStatusChanged?.call();
  }

  Future<void> _connect(int gen) async {
    if (_stopped || gen != _generation) return;
    _setPhase(RelayHostPhase.connecting, message: null);
    final base = _config.relayWsUri();
    final url = base.replace(queryParameters: {
      ...base.queryParameters,
      'role': 'host',
      'id': _deviceId,
      'name': _deviceName,
    });
    try {
      final ws = await WebSocket.connect(
        url.toString(),
        headers: {'x-et-key': _config.key},
      ).timeout(const Duration(seconds: 8));
      if (_stopped || gen != _generation) {
        await ws.close();
        return;
      }
      _ws = ws;
      _retryAttempt = 0;
      ws.pingInterval = const Duration(seconds: 15);
      _setPhase(RelayHostPhase.online, message: null);
      ws.listen(
        (raw) => _onMessage(gen, raw),
        onDone: () => _onSocketClosed(gen),
        onError: (_) => _onSocketClosed(gen),
        cancelOnError: true,
      );
    } catch (e) {
      if (_stopped || gen != _generation) return;
      _ws = null;
      _setPhase(RelayHostPhase.error, message: _friendlyError(e));
      _scheduleRetry(gen);
    }
  }

  String _friendlyError(Object e) {
    final text = '$e';
    if (e is TimeoutException) return '连接中继服务器超时';
    if (e is WebSocketException) {
      if (text.contains('401')) return '中继 Key 不正确（401），请确认与服务端一致';
      if (text.contains('404')) return '中继地址错误（404），请检查 ID / 中继服务器';
      return '中继服务器拒绝连接：${text.replaceFirst('WebSocketException: ', '')}';
    }
    if (e is SocketException) {
      return '无法连接中继服务器：${e.message}';
    }
    if (e is HandshakeException) return '中继服务器 TLS 握手失败';
    if (e is ArgumentError) return '中继配置格式不正确';
    return '连接中继服务器失败：$e';
  }

  void _scheduleRetry(int gen) {
    if (_stopped || gen != _generation) return;
    _retryAttempt = (_retryAttempt + 1).clamp(1, 5);
    final seconds = switch (_retryAttempt) {
      1 => 1,
      2 => 2,
      3 => 4,
      _ => 8,
    };
    _retry?.cancel();
    _retry = Timer(Duration(seconds: seconds), () {
      if (_stopped || gen != _generation) return;
      unawaited(_connect(gen));
    });
  }

  Future<void> _onSocketClosed(int gen) async {
    if (gen != _generation) return;
    _ws = null;
    await _closeAllClients();
    if (_stopped) return;
    if (phase != RelayHostPhase.error) {
      _setPhase(RelayHostPhase.connecting, message: '中继连接已断开，正在重连…');
    }
    _scheduleRetry(gen);
  }

  Future<void> _closeSocket() async {
    final ws = _ws;
    _ws = null;
    if (ws != null) {
      try {
        await ws.close();
      } catch (_) {}
    }
  }

  Future<void> _closeAllClients() async {
    final list = _clients.values.toList();
    _clients.clear();
    for (final conn in list) {
      conn.closed = true;
      try {
        await onConnectionClosed(conn);
      } catch (_) {}
    }
  }

  void _send(Map<String, dynamic> message) {
    final ws = _ws;
    if (ws == null) return;
    try {
      ws.add(jsonEncode(message));
    } catch (_) {
      // 发送失败时由 onDone 触发重连
    }
  }

  void _onMessage(int gen, dynamic raw) {
    if (gen != _generation || raw is! String) return;
    final Map<String, dynamic> m;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      m = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return;
    }
    switch (m['relay']) {
      case 'open':
        _handleOpen('${m['cid'] ?? ''}', '${m['ip'] ?? ''}');
        break;
      case 'close':
        _handleRemoteClose('${m['cid'] ?? ''}');
        break;
      case 'msg':
        _handleData('${m['cid'] ?? ''}', m['data']);
        break;
      case 'error':
        final message = '${m['message'] ?? '中继服务器返回错误'}';
        _setPhase(RelayHostPhase.error, message: '中继服务器：$message');
        break;
      default:
        break;
    }
  }

  void _handleOpen(String cid, String ip) {
    if (cid.isEmpty) return;
    final old = _clients.remove(cid);
    if (old != null) {
      old.closed = true;
      unawaited(onConnectionClosed(old));
    }
    final seq = _connSeq++;
    final connId = 'relay-$_generation-$seq-$cid';
    late final SignalingConnection conn;
    conn = SignalingConnection.virtual(
      id: connId,
      remoteIp: ip.isEmpty ? '中继客户端' : ip,
      onSend: (message) {
        _send({'relay': 'msg', 'cid': cid, 'data': message});
      },
      onClose: () async {
        _clients.remove(cid);
        _send({'relay': 'close', 'cid': cid});
      },
    );
    _clients[cid] = conn;
  }

  Future<void> _handleData(String cid, dynamic data) async {
    final conn = _clients[cid];
    if (conn == null || conn.closed) return;
    if (data is! Map) return;
    await onRawMessage(conn, jsonEncode(Map<String, dynamic>.from(data)));
  }

  Future<void> _handleRemoteClose(String cid) async {
    final conn = _clients.remove(cid);
    if (conn == null) return;
    conn.closed = true;
    try {
      await onConnectionClosed(conn);
    } catch (_) {}
  }
}

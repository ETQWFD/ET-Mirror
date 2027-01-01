import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'protocol.dart';

/// 一条 WebSocket 信令连接。
class SignalingConnection {
  SignalingConnection({
    required this.id,
    required this.socket,
    required this.remoteIp,
  });

  final String id;
  final WebSocket socket;
  final String remoteIp;

  /// 客户端自报的设备名，在 pair 消息中携带。
  String device = '';

  /// 是否已经通过配对确认。
  bool paired = false;
  bool closed = false;

  void send(Map<String, dynamic> message) {
    if (closed) return;
    try {
      socket.add(jsonEncode(message));
    } catch (_) {
      closed = true;
    }
  }

  void sendOp(String op, [Map<String, dynamic>? fields]) {
    send({'op': op, ...?fields});
  }

  Future<void> close() async {
    if (closed) return;
    closed = true;
    try {
      await socket.close();
    } catch (_) {
      // 对端可能已经断开
    }
  }
}

typedef PairHandler = Future<void> Function(
    SignalingConnection conn, String code, String device);
typedef SdpHandler = Future<void> Function(SignalingConnection conn, String sdp);
typedef IceHandler = Future<void> Function(SignalingConnection conn, IcePayload ice);
typedef DisconnectHandler = Future<void> Function(SignalingConnection conn);

/// WebSocket 信令服务端（端口 45679，JSON 文本帧）。
///
/// 只负责帧编解码与连接管理，配对校验、WebRTC 协商交给上层 [MirrorServer]。
class SignalingServer {
  HttpServer? _http;
  final Map<String, SignalingConnection> _connections = {};
  int _seq = 0;

  PairHandler? onPair;
  SdpHandler? onAnswer;
  IceHandler? onIce;
  DisconnectHandler? onDisconnected;

  int get port => EtPorts.signaling;
  bool get isRunning => _http != null;
  Iterable<SignalingConnection> get connections => _connections.values;

  Future<void> start([int port = EtPorts.signaling]) async {
    if (_http != null) return;
    final server = await HttpServer.bind(InternetAddress.anyIPv4, port);
    _http = server;
    server.listen(_handleRequest, onError: (_) {});
  }

  Future<void> _handleRequest(HttpRequest req) async {
    if (!WebSocketTransformer.isUpgradeRequest(req)) {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }
    final WebSocket ws;
    try {
      ws = await WebSocketTransformer.upgrade(req);
    } catch (_) {
      return;
    }
    final conn = SignalingConnection(
      id: 'c${_seq++}',
      socket: ws,
      remoteIp: req.connectionInfo?.remoteAddress.address ?? '',
    );
    _connections[conn.id] = conn;
    // 10 秒 ping 一次，及时发现被网络中断的对端
    ws.pingInterval = const Duration(seconds: 10);
    ws.listen(
      (raw) => _handleRaw(conn, raw),
      onDone: () => _handleClosed(conn),
      onError: (_) => _handleClosed(conn),
      cancelOnError: true,
    );
  }

  Future<void> _handleRaw(SignalingConnection conn, dynamic raw) async {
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
      case Ops.pair:
        final code = '${m['code'] ?? ''}'.trim();
        final device = '${m['device'] ?? ''}'.trim();
        conn.device = device.isEmpty ? '未知设备' : device;
        await onPair?.call(conn, code, conn.device);
        break;
      case Ops.answer:
        final sdp = m['sdp'];
        if (sdp is String && sdp.isNotEmpty) {
          await onAnswer?.call(conn, sdp);
        }
        break;
      case Ops.ice:
        final ice = IcePayload.fromJson(m);
        if (ice != null) {
          await onIce?.call(conn, ice);
        }
        break;
      default:
        // 未知操作字按协议忽略
        break;
    }
  }

  Future<void> _handleClosed(SignalingConnection conn) async {
    if (!_connections.containsKey(conn.id)) return;
    conn.closed = true;
    _connections.remove(conn.id);
    await onDisconnected?.call(conn);
  }

  Future<void> stop() async {
    final list = _connections.values.toList();
    _connections.clear();
    for (final c in list) {
      await c.close();
    }
    await _http?.close(force: true);
    _http = null;
  }
}

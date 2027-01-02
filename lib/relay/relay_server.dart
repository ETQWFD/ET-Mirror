import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../core/app_info.dart';

/// 自部署 ET Mirror 中继服务器（ID 服务器 + WebSocket 中继 + 设备目录 API）。
///
/// - WebSocket `ws://<host>:45680/ws?role=host&id=<远程ID>&name=<设备名>`：
///   服务端（画面源）常驻注册，等待客户端连接。
/// - WebSocket `ws://<host>:45680/ws?role=client`：客户端发送
///   `{"op":"connect","target":"<远程ID>"}` 后，与目标服务端透明转发信令 JSON。
/// - HTTP `GET /health`：健康检查；`GET /api/devices`（需 x-et-key）：在线设备列表。
/// - 配置 `tlsCertPath` + `tlsKeyPath` 后直接以 HTTPS/WSS 对外提供服务，
///   无需再架设 Nginx/Caddy 反向代理。
///
/// 鉴权：所有 WebSocket 与 `/api/*` 请求需携带 `x-et-key` 请求头（或 `?key=`）。
/// STUN/TURN 由同机部署的 coturn 提供（见 packaging/relay/deploy_relay.sh），
/// 中继服务器使用同一份预共享密钥签发 TURN 临时凭证。
class RelayServer {
  RelayServer({
    required this.key,
    this.port = 45680,
    this.bindAddress,
    this.log,
    this.tlsCertPath,
    this.tlsKeyPath,
    this.stunPort = 3478,
  });

  final String key;
  final int port;
  final String? bindAddress;
  final void Function(String message)? log;

  /// 内置 STUN 监听端口：默认 3478（与 TURN 共用端口时若被 coturn 占用会自动跳过）；
  /// 设为 0 可关闭内置 STUN；设为 -1 由系统分配临时端口（测试用）。
  final int stunPort;
  RawDatagramSocket? _stun;

  /// 可选：PEM 证书链与私钥路径；两者必须同时提供。
  final String? tlsCertPath;
  final String? tlsKeyPath;

  bool get isTls => (tlsCertPath?.trim().isNotEmpty ?? false);

  HttpServer? _http;
  int _seq = 0;
  final Map<String, _HostConn> _hosts = {};
  final Map<String, _ClientConn> _clients = {};

  bool get isRunning => _http != null;
  int get portInUse => _http?.port ?? port;
  bool get stunRunning => _stun != null;
  int get stunPortInUse => _stun?.port ?? 0;
  int get onlineDeviceCount => _hosts.length;
  int get activeSessionCount => _clients.length;

  Future<void> start() async {
    if (_http != null) return;
    final cert = tlsCertPath?.trim() ?? '';
    final tlsKey = tlsKeyPath?.trim() ?? '';
    if (cert.isNotEmpty != tlsKey.isNotEmpty) {
      throw ArgumentError('TLS 证书与私钥必须同时配置');
    }
    final tls = cert.isNotEmpty;
    SecurityContext? context;
    if (tls) {
      context = SecurityContext()
        ..useCertificateChain(cert)
        ..usePrivateKey(tlsKey);
    }
    final addr = bindAddress;
    final scheme = tls ? 'https' : 'http';
    HttpServer server;
    if (addr != null && addr.isNotEmpty) {
      final address = InternetAddress(addr);
      server = tls
          ? await HttpServer.bindSecure(address, port, context!)
          : await HttpServer.bind(address, port);
    } else {
      // 双栈监听：IPv4 与 IPv6 公网均可直连中继（系统不支持 IPv6 时退回 IPv4）
      try {
        server = tls
            ? await HttpServer.bindSecure(InternetAddress.anyIPv6, port, context!,
                v6Only: false)
            : await HttpServer.bind(InternetAddress.anyIPv6, port, v6Only: false);
      } catch (_) {
        server = tls
            ? await HttpServer.bindSecure(InternetAddress.anyIPv4, port, context!)
            : await HttpServer.bind(InternetAddress.anyIPv4, port);
      }
    }
    _http = server;
    server.listen(_handleRequest, onError: (Object e) {
      log?.call('HTTP 监听错误: $e');
    });
    log?.call(
      'ET Relay 已启动: $scheme://${addr ?? '0.0.0.0'}:${server.port} '
      '（双栈 IPv4/IPv6${tls ? '，TLS 已启用' : ''}）',
    );
    await _startStun();
  }

  /// 启动内置 STUN 应答器：没有安装 coturn 时，客户端/服务端仍可通过
  /// `stun:<本机>:3478` 拿到公网映射候选并完成 UDP 打洞直连。
  Future<void> _startStun() async {
    if (stunPort == 0) return;
    try {
      final bind = (bindAddress != null && bindAddress!.trim().isNotEmpty)
          ? InternetAddress(bindAddress!.trim())
          : InternetAddress.anyIPv4;
      final sock = await RawDatagramSocket.bind(
        bind,
        stunPort < 0 ? 0 : stunPort,
      );
      _stun = sock;
      sock.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = sock.receive();
        if (dg != null) _handleStunRequest(sock, dg);
      });
      log?.call('内置 STUN 已启动: udp://${bind.address}:${sock.port}');
    } catch (e) {
      log?.call('内置 STUN 未启动（UDP $stunPort 可能已被 coturn 占用）: $e');
    }
  }

  /// 处理 RFC 5389 Binding Request，返回 XOR-MAPPED-ADDRESS。
  void _handleStunRequest(RawDatagramSocket sock, Datagram dg) {
    final data = dg.data;
    if (data.length < 20) return;
    // Message Type = Binding Request (0x0001)，Magic Cookie = 0x2112A442
    if (data[0] != 0x00 || data[1] != 0x01) return;
    if (data[4] != 0x21 ||
        data[5] != 0x12 ||
        data[6] != 0xA4 ||
        data[7] != 0x42) {
      return;
    }
    final addr = dg.address;
    if (addr.type != InternetAddressType.IPv4) return;
    final raw = addr.rawAddress;
    if (raw.length != 4) return;
    final out = Uint8List(32);
    out[0] = 0x01;
    out[1] = 0x01; // Binding Success Response
    out[2] = 0x00;
    out[3] = 0x0C; // Attribute length = 12
    out[4] = 0x21;
    out[5] = 0x12;
    out[6] = 0xA4;
    out[7] = 0x42;
    for (var i = 0; i < 12; i++) {
      out[8 + i] = data[8 + i];
    }
    out[20] = 0x00;
    out[21] = 0x20; // XOR-MAPPED-ADDRESS
    out[22] = 0x00;
    out[23] = 0x08;
    out[24] = 0x00;
    out[25] = 0x01; // IPv4
    out[26] = ((dg.port >> 8) & 0xff) ^ 0x21;
    out[27] = (dg.port & 0xff) ^ 0x12;
    out[28] = raw[0] ^ 0x21;
    out[29] = raw[1] ^ 0x12;
    out[30] = raw[2] ^ 0xA4;
    out[31] = raw[3] ^ 0x42;
    try {
      sock.send(out, addr, dg.port);
    } catch (_) {}
  }

  Future<void> stop() async {
    for (final host in _hosts.values.toList()) {
      await _dropHost(host, 'host_offline');
    }
    _hosts.clear();
    for (final client in _clients.values.toList()) {
      _clients.remove(client.cid);
      await client.close();
    }
    await _http?.close(force: true);
    _http = null;
    try {
      _stun?.close();
    } catch (_) {}
    _stun = null;
  }

  bool _checkKey(String? provided) {
    if (key.isEmpty) return false;
    final a = utf8.encode(provided ?? '');
    final b = utf8.encode(key);
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  String? _requestKey(HttpRequest req) {
    final header = req.headers.value('x-et-key');
    if (header != null && header.isNotEmpty) return header;
    final q = req.uri.queryParameters['key'];
    if (q != null && q.isNotEmpty) return q;
    return null;
  }

  String _remoteIp(HttpRequest req) {
    final forwarded = req.headers.value('x-forwarded-for');
    if (forwarded != null && forwarded.trim().isNotEmpty) {
      return forwarded.split(',').first.trim();
    }
    return req.connectionInfo?.remoteAddress.address ?? '';
  }

  void _cors(HttpResponse res) {
    res.headers.set('access-control-allow-origin', '*');
    res.headers.set('access-control-allow-methods', 'GET, OPTIONS');
    res.headers.set('access-control-allow-headers', 'content-type, x-et-key');
  }

  Future<void> _json(HttpResponse res, int status, Object body) async {
    _cors(res);
    res.statusCode = status;
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(body));
    await res.close();
  }

  Future<void> _handleRequest(HttpRequest req) async {
    _cors(req.response);
    if (req.method == 'OPTIONS') {
      req.response.statusCode = HttpStatus.noContent;
      await req.response.close();
      return;
    }
    if (WebSocketTransformer.isUpgradeRequest(req)) {
      if (!_checkKey(_requestKey(req))) {
        await _json(req.response, HttpStatus.unauthorized,
            {'ok': false, 'error': 'unauthorized', 'message': '中继 Key 不正确'});
        return;
      }
      if (req.uri.path != '/ws' && req.uri.path != '/relay') {
        await _json(req.response, HttpStatus.notFound, {'ok': false, 'error': 'not_found'});
        return;
      }
      await _handleWs(req);
      return;
    }

    final path = req.uri.path;
    if (req.method == 'GET' && (path == '/' || path == '/health' || path == '/api/info')) {
      await _json(req.response, HttpStatus.ok, {
        'ok': true,
        'service': 'et-relay',
        'name': 'ET Relay',
        'version': AppInfo.version,
        'protocol': 1,
        'tls': isTls,
        'stunPort': _stun?.port ?? 3478,
        'stunActive': _stun != null,
        'turnPort': 3478,
        'devices': _hosts.length,
        'sessions': _clients.length,
      });
      return;
    }
    if (req.method == 'GET' && path == '/api/devices') {
      if (!_checkKey(_requestKey(req))) {
        await _json(req.response, HttpStatus.unauthorized,
            {'ok': false, 'error': 'unauthorized', 'message': '中继 Key 不正确'});
        return;
      }
      final devices = _hosts.values.map((h) => h.toJson()).toList()
        ..sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
      await _json(req.response, HttpStatus.ok, {
        'ok': true,
        'devices': devices,
      });
      return;
    }
    await _json(req.response, HttpStatus.notFound, {'ok': false, 'error': 'not_found'});
  }

  Future<void> _handleWs(HttpRequest req) async {
    final role = req.uri.queryParameters['role'] ?? '';
    if (role != 'host' && role != 'client') {
      await _json(req.response, HttpStatus.badRequest,
          {'ok': false, 'error': 'bad_role', 'message': 'role 必须是 host 或 client'});
      return;
    }
    final WebSocket ws;
    try {
      ws = await WebSocketTransformer.upgrade(req);
    } catch (e) {
      log?.call('WebSocket 升级失败: $e');
      return;
    }
    ws.pingInterval = const Duration(seconds: 15);
    if (role == 'host') {
      await _setupHost(ws, req);
    } else {
      _setupClient(ws, req);
    }
  }

  void _sendJson(WebSocket ws, Map<String, dynamic> message) {
    try {
      ws.add(jsonEncode(message));
    } catch (_) {
      // 对端已断开，由 onDone 清理
    }
  }

  Future<void> _setupHost(WebSocket ws, HttpRequest req) async {
    final id = (req.uri.queryParameters['id'] ?? '').trim();
    if (id.isEmpty || id.length > 64) {
      _sendJson(ws, {'relay': 'error', 'message': '缺少设备 ID 或 ID 不合法'});
      await ws.close(4000, 'bad id');
      return;
    }
    final name = (req.uri.queryParameters['name'] ?? '').trim();
    final host = _HostConn(
      id: id,
      name: name.isEmpty ? 'ET Mirror 服务端' : name,
      ws: ws,
      remoteIp: _remoteIp(req),
      since: DateTime.now(),
    );
    final previous = _hosts[id];
    _hosts[id] = host;
    log?.call('服务端上线: $id (${host.name}) 来自 ${host.remoteIp}');
    if (previous != null && !identical(previous, host)) {
      await _dropHost(previous, 'replaced');
    }

    ws.listen(
      (raw) => _onHostMessage(host, raw),
      onDone: () async {
        if (identical(_hosts[id], host)) {
          _hosts.remove(id);
          log?.call('服务端离线: $id');
        }
        await _dropHost(host, 'host_offline');
      },
      onError: (_) async {
        if (identical(_hosts[id], host)) {
          _hosts.remove(id);
          log?.call('服务端连接错误: $id');
        }
        await _dropHost(host, 'host_offline');
      },
      cancelOnError: true,
    );
  }

  void _onHostMessage(_HostConn host, dynamic raw) {
    if (raw is! String) return;
    Map<String, dynamic> m;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      m = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return;
    }
    final relay = m['relay'];
    final cid = '${m['cid'] ?? ''}';
    if (relay == 'msg') {
      final client = _clients[cid];
      if (client == null || client.hostId != host.id) {
        _sendJson(host.ws, {'relay': 'close', 'cid': cid});
        return;
      }
      final data = m['data'];
      if (data is Map) {
        _sendJson(client.ws, Map<String, dynamic>.from(data));
      }
    } else if (relay == 'close') {
      final client = _clients.remove(cid);
      if (client != null) {
        host.clientCids.remove(cid);
        client.cid = null;
        client.hostId = null;
        _sendJson(client.ws, {'relay': 'host_closed'});
        client.close();
      }
    } else if (relay == 'rename') {
      final name = '${m['name'] ?? ''}'.trim();
      if (name.isNotEmpty) host.name = name;
    }
  }

  void _setupClient(WebSocket ws, HttpRequest req) {
    final client = _ClientConn(ws: ws, remoteIp: _remoteIp(req));
    ws.listen(
      (raw) => _onClientMessage(client, raw),
      onDone: () => _cleanupClient(client),
      onError: (_) => _cleanupClient(client),
      cancelOnError: true,
    );
  }

  void _onClientMessage(_ClientConn client, dynamic raw) {
    if (raw is! String) return;
    Map<String, dynamic> m;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      m = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return;
    }
    if (m['op'] == 'connect' || m['relay'] == 'connect') {
      final target = '${m['target'] ?? ''}'.trim();
      if (target.isEmpty) {
        _sendJson(client.ws, {'relay': 'error', 'message': '缺少目标设备 ID'});
        return;
      }
      final host = _hosts[target];
      if (host == null) {
        _sendJson(client.ws, {'relay': 'error', 'message': 'host_offline'});
        return;
      }
      if (client.cid != null) {
        // 一个连接只允许会话到一台服务端
        if (client.hostId == target) {
          _sendJson(client.ws, {'relay': 'connected', 'target': target, 'cid': client.cid});
        } else {
          _sendJson(client.ws, {'relay': 'error', 'message': '已连接其他设备，请重新创建连接'});
        }
        return;
      }
      final cid = 'c${_seq++}';
      client.cid = cid;
      client.hostId = target;
      host.clientCids.add(cid);
      _clients[cid] = client;
      _sendJson(client.ws, {'relay': 'connected', 'target': target, 'cid': cid});
      _sendJson(host.ws, {'relay': 'open', 'cid': cid, 'ip': client.remoteIp});
      log?.call('客户端 ${client.remoteIp} -> 服务端 $target ($cid)');
      return;
    }

    if (client.cid == null || client.hostId == null) {
      _sendJson(client.ws, {'relay': 'error', 'message': '请先发送 connect 指定目标设备'});
      return;
    }
    final host = _hosts[client.hostId!];
    if (host == null) {
      _sendJson(client.ws, {'relay': 'error', 'message': 'host_offline'});
      return;
    }
    _sendJson(host.ws, {'relay': 'msg', 'cid': client.cid, 'data': m});
  }

  void _cleanupClient(_ClientConn client) {
    final cid = client.cid;
    client.cid = null;
    if (cid == null) return;
    _clients.remove(cid);
    final hostId = client.hostId;
    client.hostId = null;
    if (hostId == null) return;
    final host = _hosts[hostId];
    if (host != null) {
      host.clientCids.remove(cid);
      _sendJson(host.ws, {'relay': 'close', 'cid': cid});
      log?.call('客户端会话结束 ($cid)');
    }
  }

  Future<void> _dropHost(_HostConn host, String reason) async {
    // 先通知并断开挂在该服务端下的全部客户端会话
    for (final cid in host.clientCids.toList()) {
      final client = _clients.remove(cid);
      if (client == null) continue;
      client.cid = null;
      client.hostId = null;
      _sendJson(client.ws, {'relay': 'host_offline', 'reason': reason});
      await client.close();
    }
    host.clientCids.clear();
    if (identical(_hosts[host.id], host)) {
      _hosts.remove(host.id);
    }
    await host.close();
  }
}

class _ClientConn {
  _ClientConn({required this.ws, required this.remoteIp});

  final WebSocket ws;
  final String remoteIp;
  String? cid;
  String? hostId;
  bool _closed = false;

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await ws.close();
    } catch (_) {}
  }
}

class _HostConn {
  _HostConn({
    required this.id,
    required this.name,
    required this.ws,
    required this.remoteIp,
    required this.since,
  });

  final String id;
  String name;
  final WebSocket ws;
  final String remoteIp;
  final DateTime since;
  final Set<String> clientCids = {};
  bool _closed = false;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'online': true,
        'clients': clientCids.length,
        'since': since.toUtc().toIso8601String(),
      };

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await ws.close(4001, 'closed');
    } catch (_) {}
  }
}

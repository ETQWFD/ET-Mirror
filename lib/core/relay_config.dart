import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 中继服务器 / P2P 配置（服务端与客户端共用一套，持久化在本地）。
///
/// 默认 [isConfigured] 为 false：不配置中继时只走局域网直连，不启用任何
/// 公网 STUN/TURN，也不会连接外部服务。
class RelayConfig {
  const RelayConfig({
    this.idServer = '',
    this.relayServer = '',
    this.apiServer = '',
    this.key = '',
    this.udpHolePunching = true,
    this.ipv6P2p = true,
    this.webrtcP2p = true,
  });

  static const RelayConfig empty = RelayConfig();

  /// ID 服务器：提供设备目录与中继信令（可填 `host`、`host:端口` 或 `http(s)://...`）。
  final String idServer;

  /// 中继服务器：WebSocket 中继入口（可填 `host`、`host:端口` 或 `ws(s)://...`）。
  final String relayServer;

  /// API 服务器：设备目录与健康检查接口（留空时从 ID 服务器推导）。
  final String apiServer;

  /// 预共享密钥，服务端、客户端与自部署中继服务器必须一致。
  final String key;

  /// 启用 UDP 打洞：向 ICE 策略加入 STUN 服务器，协助发现公网映射。
  final bool udpHolePunching;

  /// 启用 IPv6 P2P 连接：关闭后丢弃 IPv6 ICE 候选，只保留 IPv4/中继。
  final bool ipv6P2p;

  /// 启用 WebRTC P2P 连接：关闭后强制走 TURN 中继（iceTransportPolicy=relay）。
  final bool webrtcP2p;

  /// 中继服务器默认 WebSocket 端口与 STUN/TURN 默认端口。
  static const int defaultRelayPort = 45680;
  static const int defaultTurnPort = 3478;

  /// 本地持久化键。
  static const String prefsKey = 'relay_config_v1';

  bool get isConfigured {
    final host = idServer.trim().isNotEmpty || relayServer.trim().isNotEmpty;
    return host && key.trim().isNotEmpty;
  }

  RelayConfig copyWith({
    String? idServer,
    String? relayServer,
    String? apiServer,
    String? key,
    bool? udpHolePunching,
    bool? ipv6P2p,
    bool? webrtcP2p,
  }) {
    return RelayConfig(
      idServer: idServer ?? this.idServer,
      relayServer: relayServer ?? this.relayServer,
      apiServer: apiServer ?? this.apiServer,
      key: key ?? this.key,
      udpHolePunching: udpHolePunching ?? this.udpHolePunching,
      ipv6P2p: ipv6P2p ?? this.ipv6P2p,
      webrtcP2p: webrtcP2p ?? this.webrtcP2p,
    );
  }

  Map<String, dynamic> toJson() => {
        'idServer': idServer,
        'relayServer': relayServer,
        'apiServer': apiServer,
        'key': key,
        'udpHolePunching': udpHolePunching,
        'ipv6P2p': ipv6P2p,
        'webrtcP2p': webrtcP2p,
      };

  factory RelayConfig.fromJson(Map<String, dynamic> j) {
    bool flag(String k, bool fallback) => j[k] is bool ? j[k] as bool : fallback;
    return RelayConfig(
      idServer: '${j['idServer'] ?? ''}'.trim(),
      relayServer: '${j['relayServer'] ?? ''}'.trim(),
      apiServer: '${j['apiServer'] ?? ''}'.trim(),
      key: '${j['key'] ?? ''}'.trim(),
      udpHolePunching: flag('udpHolePunching', true),
      ipv6P2p: flag('ipv6P2p', true),
      webrtcP2p: flag('webrtcP2p', true),
    );
  }

  String encode() => jsonEncode(toJson());

  static RelayConfig decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return RelayConfig.empty;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return RelayConfig.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {
      // 配置损坏时退回默认的仅局域网模式
    }
    return RelayConfig.empty;
  }

  static RelayConfig load(SharedPreferences? prefs) =>
      decode(prefs?.getString(prefsKey));

  Future<void> save(SharedPreferences? prefs) async {
    if (prefs == null) return;
    if (isConfigured) {
      await prefs.setString(prefsKey, encode());
    } else {
      await prefs.remove(prefsKey);
    }
  }

  /// 取第一个服务器的 host[:port]，去掉协议与路径，支持逗号分隔的备用地址。
  static String _firstServer(String raw, {required int defaultPort}) {
    var text = raw.trim();
    if (text.isEmpty) return '';
    text = text.split(',').first.trim();
    if (text.isEmpty) return '';
    final hasScheme = text.contains('://');
    final uri = Uri.tryParse(hasScheme ? text : 'et://$text');
    if (uri == null || uri.host.isEmpty) {
      // 无法解析时按字符串粗略清理，保证 IPv6 字面量也能用
      return text.replaceFirst(RegExp(r'^[a-zA-Z]+://'), '').split('/').first;
    }
    final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
    return uri.hasPort ? '$host:${uri.port}' : '$host:$defaultPort';
  }

  static String _hostOnly(String raw) {
    final hp = _firstServer(raw, defaultPort: defaultRelayPort);
    if (hp.isEmpty) return '';
    final idx = hp.lastIndexOf(':');
    if (hp.startsWith('[')) {
      final end = hp.indexOf(']');
      if (end > 0) return hp.substring(1, end);
    }
    return idx > 0 ? hp.substring(0, idx) : hp;
  }

  /// 有效的中继信令 WebSocket 地址。
  Uri relayWsUri() {
    final raw = relayServer.trim().isNotEmpty ? relayServer.trim() : idServer.trim();
    if (raw.isEmpty) return Uri.parse('ws://127.0.0.1:$defaultRelayPort/ws');
    var text = raw.split(',').first.trim();
    if (!text.contains('://')) text = 'ws://$text';
    var uri = Uri.parse(text);
    var scheme = uri.scheme.toLowerCase();
    if (scheme == 'https') scheme = 'wss';
    if (scheme == 'http') scheme = 'ws';
    if (scheme != 'wss') scheme = 'ws';
    if (!uri.hasPort) uri = uri.replace(port: defaultRelayPort);
    if (uri.path.isEmpty || uri.path == '/') uri = uri.replace(path: '/ws');
    return uri.replace(scheme: scheme);
  }

  /// 客户端连接中继服务器使用的 WebSocket 地址（附带 role=client）。
  Uri clientWsUri() {
    final base = relayWsUri();
    return base.replace(queryParameters: {
      ...base.queryParameters,
      'role': 'client',
    });
  }

  /// 有效的 API 基础地址（不带末尾斜杠）。
  Uri apiBaseUri() {
    var raw = apiServer.trim();
    if (raw.isEmpty) {
      final source = idServer.trim().isNotEmpty ? idServer.trim() : relayServer.trim();
      final hp = _firstServer(source, defaultPort: defaultRelayPort);
      raw = hp.isEmpty ? 'http://127.0.0.1:$defaultRelayPort' : 'http://$hp';
    } else {
      raw = raw.split(',').first.trim();
      if (!raw.contains('://')) raw = 'http://$raw';
    }
    if (raw.endsWith('/')) raw = raw.substring(0, raw.length - 1);
    return Uri.parse(raw);
  }

  /// 用于 STUN/TURN 的主机名或 IP（不带端口）。
  String get iceHost {
    final a = _hostOnly(idServer);
    if (a.isNotEmpty) return a;
    return _hostOnly(relayServer);
  }

  /// STUN/TURN 的主机部分（IPv6 自动加方括号）。
  String _iceHostForUri() {
    final h = iceHost;
    if (h.isEmpty) return '';
    return h.contains(':') ? '[$h]' : h;
  }

  /// 生成 coturn `use-auth-secret` 临时凭证。
  static String turnUsername({DateTime? now}) {
    final expiry = (now ?? DateTime.now()).toUtc().millisecondsSinceEpoch ~/ 1000 + 6 * 3600;
    return '$expiry:etmirror';
  }

  static String turnCredential(String secret, String username) {
    final digest = Hmac(sha1, utf8.encode(secret)).convert(utf8.encode(username));
    return base64.encode(digest.bytes);
  }

  /// 传给 flutter_webrtc `createPeerConnection` 的 ICE 配置。
  Map<String, dynamic> iceConfiguration({DateTime? now}) {
    if (!isConfigured) {
      return const {'iceServers': <Map<String, dynamic>>[]};
    }
    final host = _iceHostForUri();
    final urls = <String>[];
    if (udpHolePunching) {
      urls.add('stun:$host:$defaultTurnPort');
    }
    if (webrtcP2p) {
      urls.add('turn:$host:$defaultTurnPort?transport=udp');
      urls.add('turn:$host:$defaultTurnPort?transport=tcp');
    } else {
      // 强制中继时仍提供 UDP/TCP 两种 TURN 传输
      urls.add('turn:$host:$defaultTurnPort?transport=udp');
      urls.add('turn:$host:$defaultTurnPort?transport=tcp');
    }
    final user = turnUsername(now: now);
    final credential = turnCredential(key.trim(), user);
    final servers = <Map<String, dynamic>>[
      {
        'urls': urls,
        'username': user,
        'credential': credential,
      }
    ];
    return {
      'iceServers': servers,
      'iceTransportPolicy': webrtcP2p ? 'all' : 'relay',
      'sdpSemantics': 'unified-plan',
    };
  }
}

/// ICE 候选是否为 IPv6 地址（host / srflx / relay 都一样按地址判断）。
bool isIpv6IceCandidate(String candidate) {
  var text = candidate.trim();
  if (text.startsWith('a=')) text = text.substring(2);
  if (!text.startsWith('candidate:')) return false;
  final parts = text.split(RegExp(r'\s+'));
  if (parts.length < 5) return false;
  final address = parts[4];
  if (address.isEmpty) return false;
  return address.contains(':');
}

/// 根据配置决定是否允许发送/采用某条 ICE 候选。
bool allowIceCandidate(String candidate, RelayConfig? cfg) {
  if (cfg == null || !cfg.isConfigured) return true;
  if (cfg.ipv6P2p) return true;
  return !isIpv6IceCandidate(candidate);
}

/// 关闭 IPv6 P2P 时从远端 SDP 中去掉 IPv6 候选行。
String sanitizeRemoteSdp(String sdp, RelayConfig? cfg) {
  if (cfg == null || !cfg.isConfigured || cfg.ipv6P2p) return sdp;
  final kept = <String>[];
  for (final line in sdp.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.startsWith('a=candidate:') && isIpv6IceCandidate(trimmed)) {
      continue;
    }
    kept.add(line);
  }
  return kept.join('\n');
}

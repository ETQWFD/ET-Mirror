import 'dart:math';

/// 协议固定端口。
///
/// UDP 45678 用于局域网发现广播；WebSocket 45679 用于信令交换。
class EtPorts {
  static const int discovery = 45678;
  static const int signaling = 45679;
}

/// 信令 / 发现消息的操作字。
///
/// 发现阶段：
///   C -> 广播 `ET_DISCOVER`
///   S -> 单播 `{"t":"ET_ANNOUNCE","id":"<uuid>","name":"<房间名>","wsPort":45679}`
/// 信令阶段（WebSocket JSON 文本帧）：
///   C -> S `{"op":"pair","code":"1234","device":"<设备名>","via":"qr"|"lan","cid":"<客户端ID>","quality":"auto|4k|1080p|720p|480p"}`
///     - `via:"qr"`：扫码配对，二维码自带配对码，服务端自动放行、不弹确认框
///     - `via:"lan"`（或缺省）：局域网搜索配对；首次连接必须校验配对码并由服务端
///       用户确认，成功配对过的受信任设备（同一 `cid`）下次输入正确配对码即自动放行
///     - `cid`：客户端持久化的匿名设备标识，用于记住已信任设备并免去重复确认
///     - `quality`：客户端期望画质，服务端首次建立连接即按该档位编码，避免连上后再重协商
///   S -> C `{"op":"pair_denied","reason":"..."}` / `{"op":"pair_ok"}`
///   S -> C `{"op":"offer","sdp":"..."}`
///   C -> S `{"op":"answer","sdp":"..."}`
///   双向  `{"op":"ice","candidate":"...","sdpMid":"...","sdpMLineIndex":0}`
///   C -> S `{"op":"quality","quality":"auto"|"4k"|"1080p"|"720p"|"480p"}`
///   S -> C `{"op":"quality_ok","quality":"...","applied":true}`

class Ops {
  static const String discover = 'ET_DISCOVER';
  static const String announce = 'ET_ANNOUNCE';
  static const String pair = 'pair';
  static const String pairViaQr = 'qr';
  static const String pairViaLan = 'lan';
  static const String pairOk = 'pair_ok';
  static const String pairDenied = 'pair_denied';
  static const String offer = 'offer';
  static const String answer = 'answer';
  static const String ice = 'ice';
  static const String quality = 'quality';
  static const String qualityOk = 'quality_ok';
}

/// 二维码内容：`etmirror://pair?id=<uuid>&ip=<ip>&port=45679&code=<4位数字>`
class PairQr {
  const PairQr({
    required this.id,
    required this.ip,
    required this.port,
    required this.code,
  });

  final String id;
  final String ip;
  final int port;
  final String code;

  String toUriString() => 'etmirror://pair?id=$id&ip=$ip&port=$port&code=$code';

  /// 解析扫码结果，格式不符返回 null。
  static PairQr? tryParse(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    final uri = Uri.tryParse(text);
    if (uri == null || uri.scheme != 'etmirror' || uri.host != 'pair') {
      return null;
    }
    final q = uri.queryParameters;
    final id = q['id'];
    final ip = q['ip'];
    final code = q['code'];
    if (id == null || id.isEmpty) return null;
    if (ip == null || ip.isEmpty) return null;
    if (code == null || code.length != 4) return null;
    final port = int.tryParse(q['port'] ?? '') ?? EtPorts.signaling;
    return PairQr(id: id, ip: ip, port: port, code: code);
  }
}

/// 局域网内发现到的服务端（画面源）。
class ServerInfo {
  ServerInfo({
    required this.id,
    required this.name,
    required this.ip,
    required this.wsPort,
    this.remote = false,
    DateTime? lastSeen,
  }) : lastSeen = lastSeen ?? DateTime.now();

  final String id;
  final String name;

  /// 局域网直连地址；中继发现的远程设备为空字符串。
  final String ip;
  final int wsPort;

  /// 是否通过中继服务器发现（需要走中继信令，不直接连接 ip:wsPort）。
  final bool remote;
  final DateTime lastSeen;

  /// 设备列表下方展示的地址说明。
  String get addressLabel => remote ? '远程设备 · 中继 ID $id' : '$ip:$wsPort';

  factory ServerInfo.fromJson(Map<String, dynamic> j, String ip) => ServerInfo(
    id: '${j['id']}',
    name: '${j['name'] ?? ''}',
    ip: ip,
    wsPort: (j['wsPort'] as num?)?.toInt() ?? EtPorts.signaling,
  );

  Map<String, dynamic> toAnnounceJson() => {
    't': Ops.announce,
    'id': id,
    'name': name,
    'wsPort': wsPort,
  };

  @override
  bool operator ==(Object other) =>
      other is ServerInfo &&
      other.id == id &&
      other.name == name &&
      other.ip == ip &&
      other.wsPort == wsPort &&
      other.remote == remote;

  @override
  int get hashCode => Object.hash(id, name, ip, wsPort, remote);
}

/// WebSocket ICE 消息负载。
class IcePayload {
  const IcePayload({required this.candidate, this.sdpMid, this.sdpMLineIndex});

  final String candidate;
  final String? sdpMid;
  final int? sdpMLineIndex;

  static IcePayload? fromJson(Map<String, dynamic> m) {
    final candidate = m['candidate'];
    if (candidate is! String || candidate.isEmpty) return null;
    final mid = m['sdpMid'];
    final idx = m['sdpMLineIndex'];
    return IcePayload(
      candidate: candidate,
      sdpMid: mid is String ? mid : null,
      sdpMLineIndex: idx is num ? idx.toInt() : null,
    );
  }

  Map<String, dynamic> toJson() => {
    'op': Ops.ice,
    'candidate': candidate,
    'sdpMid': sdpMid,
    'sdpMLineIndex': sdpMLineIndex,
  };
}

/// 服务端本地持久化“已信任客户端 ID”的 SharedPreferences 键。
const String trustedClientsPrefsKey = 'trusted_clients_v1';

/// 规整客户端设备标识：仅允许 8-64 位字母/数字/`-`/`_`，无效返回空串。
String normalizeClientId(Object? raw) {
  final id = '${raw ?? ''}'.trim();
  if (id.length < 8 || id.length > 64) return '';
  if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id)) return '';
  return id;
}

/// 配对是否无需服务端再弹窗确认：扫码配对，或已信任设备再次使用正确配对码。
bool shouldAutoApprovePair({
  required bool fromQr,
  required String clientId,
  required Set<String> trustedClientIds,
}) {
  if (fromQr) return true;
  final cid = normalizeClientId(clientId);
  return cid.isNotEmpty && trustedClientIds.contains(cid);
}

/// 生成随机 4 位配对码（1000 - 9999）。
String generatePairCode() => (1000 + Random.secure().nextInt(9000)).toString();

/// 服务端拒绝 / 连接失败原因的中文文案。
String pairReasonText(String? reason) {
  switch (reason) {
    case 'code_mismatch':
      return '配对码错误';
    case 'user_denied':
      return '服务端已拒绝';
    case 'capture_failed':
      return '服务端录屏失败，请在服务端点击“开始监控”重新获取屏幕画面';
    case 'timeout':
      return '连接超时';
    case 'refused':
      return '连接被拒绝';
    case 'closed':
      return '连接已断开';
    case 'bad_qr':
      return '二维码无效';
    default:
      return reason == null || reason.isEmpty ? '连接失败' : '连接失败：$reason';
  }
}

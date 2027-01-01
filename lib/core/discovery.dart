import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'local_info.dart';
import 'protocol.dart';

/// 计算局域网广播目标：
/// 1. 受限广播地址 255.255.255.255；
/// 2. 本机每块网卡所在 /24 子网的广播地址（部分路由器会拦截 255.255.255.255）；
/// 3. 本机回环 127.0.0.1（同一台机器同时跑服务端与客户端时可用）。
Future<List<InternetAddress>> broadcastTargets() async {
  final targets = <String>{'255.255.255.255', '127.0.0.1'};
  try {
    final ifaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    for (final iface in ifaces) {
      // 跳过 VMware / VirtualBox / WSL / Docker 等虚拟网卡的广播，减少无效探测
      if (LocalInfo.isVirtualInterfaceName(iface.name)) continue;
      for (final addr in iface.addresses) {
        final ip = addr.address;
        if (addr.isLoopback) continue;
        final idx = ip.lastIndexOf('.');
        if (idx <= 0) continue;
        targets.add('${ip.substring(0, idx)}.255');
      }
    }
  } catch (_) {
    // 网卡枚举失败时仍保留 255.255.255.255 与回环两个目标
  }
  return targets.map(InternetAddress.new).toList();
}

/// 服务端：监听 UDP 45678 广播，收到 `ET_DISCOVER` 后单播回应 `ET_ANNOUNCE`。
///
/// 广播回包只携带房间 id、房间名与信令端口，不携带配对码；
/// 配对码只在 WebSocket 配对阶段校验。
class DiscoveryResponder {
  DiscoveryResponder({
    required this.id,
    required this.name,
    required this.wsPort,
  });

  final String id;

  /// 动态读取房间名，设置页修改后无需重启监听即可生效。
  final String Function() name;
  final int wsPort;

  RawDatagramSocket? _socket;
  bool _running = false;

  bool get isRunning => _running;

  Future<void> start() async {
    if (_running) return;
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      EtPorts.discovery,
      reuseAddress: true,
      reusePort: !Platform.isWindows,
    );
    socket.broadcastEnabled = true;
    _socket = socket;
    _running = true;
    socket.listen(
      (event) {
        if (event != RawSocketEvent.read) return;
        final dg = socket.receive();
        if (dg == null) return;
        final msg = utf8.decode(dg.data, allowMalformed: true).trim();
        if (msg != Ops.discover) return;
        final reply = jsonEncode({
          't': Ops.announce,
          'id': id,
          'name': name(),
          'wsPort': wsPort,
        });
        try {
          socket.send(utf8.encode(reply), dg.address, dg.port);
        } catch (_) {
          // 单个回包失败（对端已关闭）不影响监听
        }
      },
      onError: (_) {},
    );
  }

  Future<void> stop() async {
    _running = false;
    _socket?.close();
    _socket = null;
  }
}

/// 客户端：每秒向广播地址发送 `ET_DISCOVER`，并持续收集 `ET_ANNOUNCE`。
///
/// 超过 [expireAfter] 未再收到某个服务端的回包，就从列表中移除。
class DiscoveryScanner {
  DiscoveryScanner({this.expireAfter = const Duration(seconds: 6)});

  final Duration expireAfter;

  /// 列表发生变化时触发。
  void Function()? onChanged;

  RawDatagramSocket? _socket;
  Timer? _probeTimer;
  Timer? _expireTimer;
  final Map<String, ServerInfo> _servers = {};
  bool _running = false;

  bool get isRunning => _running;

  List<ServerInfo> get servers {
    final list = _servers.values.toList();
    list.sort((a, b) {
      final byName = a.name.compareTo(b.name);
      return byName != 0 ? byName : a.ip.compareTo(b.ip);
    });
    return list;
  }

  Future<void> start() async {
    if (_running) return;
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    socket.broadcastEnabled = true;
    _socket = socket;
    _running = true;
    socket.listen(
      (event) {
        if (event != RawSocketEvent.read) return;
        final dg = socket.receive();
        if (dg == null) return;
        _handlePacket(dg);
      },
      onError: (_) {},
    );
    // 首轮探测异步发出：不阻塞 UI 首帧/扫描启动；局域网回包会通过监听器实时刷新
    unawaited(_probe());
    _probeTimer = Timer.periodic(const Duration(seconds: 1), (_) => _probe());
    _expireTimer = Timer.periodic(const Duration(seconds: 1), (_) => _expire());
  }

  Future<void> _probe() async {
    final socket = _socket;
    if (socket == null) return;
    final probe = utf8.encode(Ops.discover);
    for (final addr in await broadcastTargets()) {
      try {
        socket.send(probe, addr, EtPorts.discovery);
      } catch (_) {
        // 某些网卡不允许广播，跳过即可
      }
    }
  }

  void _handlePacket(Datagram dg) {
    try {
      final decoded = jsonDecode(utf8.decode(dg.data));
      if (decoded is! Map) return;
      final j = Map<String, dynamic>.from(decoded);
      if (j['t'] != Ops.announce) return;
      final info = ServerInfo.fromJson(j, dg.address.address);
      if (info.id.isEmpty) return;
      final old = _servers[info.id];
      _servers[info.id] = info;
      if (old == null ||
          old.name != info.name ||
          old.ip != info.ip ||
          old.wsPort != info.wsPort) {
        onChanged?.call();
      }
    } catch (_) {
      // 非 JSON 或字段缺失的包一律忽略
    }
  }

  void _expire() {
    final now = DateTime.now();
    final before = _servers.length;
    _servers.removeWhere((_, s) => now.difference(s.lastSeen) > expireAfter);
    if (_servers.length != before) onChanged?.call();
  }

  Future<void> stop() async {
    _running = false;
    _probeTimer?.cancel();
    _probeTimer = null;
    _expireTimer?.cancel();
    _expireTimer = null;
    _socket?.close();
    _socket = null;
    _servers.clear();
  }
}

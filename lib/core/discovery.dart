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

/// 客户端：启动后立即多轮爆发探测（0/150/400/800ms），之后每秒探测一次。
///
/// 广播目标（网卡枚举）每 15 秒才刷新一次，避免每秒枚举网卡占用主线程；
/// 超过 [expireAfter] 未再收到某个服务端的回包，就从列表中移除。
class DiscoveryScanner {
  DiscoveryScanner({this.expireAfter = const Duration(seconds: 6)});

  final Duration expireAfter;

  /// 列表发生变化时触发。
  void Function()? onChanged;

  RawDatagramSocket? _socket;
  Timer? _probeTimer;
  Timer? _expireTimer;
  Timer? _targetsTimer;
  final List<Timer> _burstTimers = [];
  final Map<String, ServerInfo> _servers = {};
  bool _running = false;
  Future<void>? _starting;
  List<InternetAddress>? _targets;
  bool _refreshingTargets = false;
  int _startEpoch = 0;

  bool get isRunning => _running;

  List<ServerInfo> get servers {
    final list = _servers.values.toList();
    list.sort((a, b) {
      final byName = a.name.compareTo(b.name);
      return byName != 0 ? byName : a.ip.compareTo(b.ip);
    });
    return list;
  }

  Future<void> start() {
    if (_running) return Future<void>.value();
    final pending = _starting;
    if (pending != null) return pending;
    final future = _start();
    _starting = future;
    return future.whenComplete(() {
      if (identical(_starting, future)) _starting = null;
    });
  }

  Future<void> _start() async {
    final epoch = ++_startEpoch;
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    if (epoch != _startEpoch) {
      socket.close();
      return;
    }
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
    // 仅在启动时枚举一次网卡，首轮探测在拷贝完成后立刻发出
    try {
      _targets = await broadcastTargets();
    } catch (_) {
      _targets = [
        InternetAddress('255.255.255.255'),
        InternetAddress('127.0.0.1'),
      ];
    }
    if (!_running || _socket != socket || epoch != _startEpoch) return;
    _sendProbe(_targets!);
    // 局域网 UDP 偶发丢包：开局短时间多打几轮，设备几乎瞬间出现
    for (final ms in const [150, 400, 800]) {
      _burstTimers.add(Timer(Duration(milliseconds: ms), () {
        if (_running) _sendProbe(_targets);
      }));
    }
    _probeTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_running) unawaited(_probe());
    });
    _expireTimer = Timer.periodic(const Duration(seconds: 1), (_) => _expire());
    // 网络切换（Wi-Fi 重连/热点变化）后 15 秒内刷新广播目标
    _targetsTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_running) unawaited(_refreshTargets());
    });
  }

  void _sendProbe(List<InternetAddress>? targets) {
    final socket = _socket;
    if (socket == null || targets == null) return;
    final probe = utf8.encode(Ops.discover);
    for (final addr in targets) {
      try {
        socket.send(probe, addr, EtPorts.discovery);
      } catch (_) {
        // 某些网卡不允许广播，跳过即可
      }
    }
  }

  Future<void> _probe() async {
    final targets = _targets;
    if (targets != null) {
      _sendProbe(targets);
      return;
    }
    await _refreshTargets();
  }

  Future<void> _refreshTargets() async {
    if (_refreshingTargets) return;
    _refreshingTargets = true;
    try {
      final fresh = await broadcastTargets();
      if (!_running) return;
      _targets = fresh;
      _sendProbe(fresh);
    } finally {
      _refreshingTargets = false;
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
    _startEpoch++;
    _probeTimer?.cancel();
    _probeTimer = null;
    _expireTimer?.cancel();
    _expireTimer = null;
    _targetsTimer?.cancel();
    _targetsTimer = null;
    for (final t in _burstTimers) {
      t.cancel();
    }
    _burstTimers.clear();
    _socket?.close();
    _socket = null;
    _targets = null;
    _servers.clear();
  }
}

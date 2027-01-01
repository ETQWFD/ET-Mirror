import 'dart:io';

/// 本机网络与设备信息。
class LocalInfo {
  /// 常见虚拟网卡 / VPN / 隧道网卡名称特征：这些地址不应该作为局域网投屏地址
  /// 写进二维码或广播给客户端（例如 Windows 上 VMware / VirtualBox / WSL /
  /// Hyper-V / Docker 的虚拟网卡经常也分配 192.168.x.x 私网地址，若被优先选中，
  /// 手机客户端就会连到一个不可达的地址并最终“连接超时”）。
  static final RegExp _virtualIface = RegExp(
    r'vmware|virtualbox|vbox|hyper-?v|vEthernet|\bwsl\b|docker|loopback|'
    r'tailscale|zerotier|hamachi|bluetooth|tap-?windows|openvpn|wireguard|'
    r'^utun|^tun\d|^tap\d|^dummy|^virbr|^docker|^br-|^veth|^pan\d|'
    r'vmnet|parallels|npcap|teredo|isatap|6to4',
    caseSensitive: false,
  );

  static bool isVirtualInterfaceName(String name) =>
      _virtualIface.hasMatch(name.trim());

  static int _score(String ifaceName, String ip) {
    var score = 0;
    if (isVirtualInterfaceName(ifaceName)) {
      score -= 100;
    } else {
      score += 5;
    }
    final lower = ifaceName.toLowerCase();
    if (RegExp(r'wi-?fi|wlan|wireless|无线').hasMatch(lower)) score += 6;
    if (RegExp(r'^en\d|ethernet|以太网|^eth\d|^wlp|^enp|^eno').hasMatch(lower)) {
      score += 4;
    }
    if (ip.startsWith('192.168.')) {
      score += 3;
    } else if (ip.startsWith('10.')) {
      score += 2;
    } else if (ip.startsWith('172.')) {
      score += 1;
    }
    return score;
  }

  /// 取本机局域网 IPv4 地址：优先真实物理网卡（Wi-Fi / 有线）上的
  /// 192.168 / 10 / 172.16-31 私网地址，跳过回环、169.254 链路本地地址，
  /// 并降低 VMware / VirtualBox / WSL / Docker 等虚拟网卡与 VPN 的优先级。
  static Future<String> primaryIp() async {
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      String? bestIp;
      int bestScore = -1 << 30;
      String? anyIp;
      for (final iface in ifaces) {
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (addr.isLoopback || ip.startsWith('169.254.')) continue;
          anyIp ??= ip;
          final score = _score(iface.name, ip);
          if (score > bestScore) {
            bestScore = score;
            bestIp = ip;
          }
        }
      }
      return bestIp ?? anyIp ?? '127.0.0.1';
    } catch (_) {
      return '127.0.0.1';
    }
  }

  /// 列出本机所有候选局域网 IPv4 地址（按优先级排序，供诊断/多网卡场景使用）。
  static Future<List<String>> candidateIps() async {
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final entries = <({String ip, int score})>[];
      for (final iface in ifaces) {
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (addr.isLoopback || ip.startsWith('169.254.')) continue;
          entries.add((ip: ip, score: _score(iface.name, ip)));
        }
      }
      entries.sort((a, b) => b.score.compareTo(a.score));
      return entries.map((e) => e.ip).toList(growable: false);
    } catch (_) {
      return const <String>[];
    }
  }

  /// 用于配对请求中展示的来源设备名。
  static String deviceName({String fallback = 'ET 设备'}) {
    var host = Platform.localHostname.trim();
    if (host.isEmpty || host == 'localhost') return fallback;
    // 个别系统的主机名很长（如容器/沙箱），限制展示长度避免撑破确认框
    if (host.length > 32) host = '${host.substring(0, 32)}…';
    return host;
  }
}

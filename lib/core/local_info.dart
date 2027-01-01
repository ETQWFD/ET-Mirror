import 'dart:io';

/// 本机网络与设备信息。
class LocalInfo {
  /// 取本机局域网 IPv4 地址：优先 192.168 / 10 / 172.16-31 私网段，
  /// 跳过回环与 169.254 链路本地地址。
  static Future<String> primaryIp() async {
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      String? fallback;
      for (final iface in ifaces) {
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (addr.isLoopback || ip.startsWith('169.254.')) continue;
          if (ip.startsWith('192.168.') || ip.startsWith('10.')) return ip;
          final parts = ip.split('.');
          if (parts.length == 4 && parts[0] == '172') {
            final second = int.tryParse(parts[1]) ?? 0;
            if (second >= 16 && second <= 31) return ip;
          }
          fallback ??= ip;
        }
      }
      return fallback ?? '127.0.0.1';
    } catch (_) {
      return '127.0.0.1';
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

import 'package:et_mirror/core/local_info.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('LocalInfo 虚拟网卡识别', () {
    test('识别常见虚拟网卡 / VPN 名称', () {
      for (final name in [
        'VMware Network Adapter VMnet1',
        'VMware Network Adapter VMnet8',
        'VirtualBox Host-Only Network',
        'vEthernet (WSL)',
        'vEthernet (Default Switch)',
        'Docker Bridge',
        'Tailscale',
        'utun3',
        'tun0',
        'Loopback Pseudo-Interface 1',
      ]) {
        expect(LocalInfo.isVirtualInterfaceName(name), isTrue, reason: name);
      }
    });

    test('不误判真实局域网网卡', () {
      for (final name in [
        'Wi-Fi',
        'WLAN',
        'Ethernet',
        '以太网',
        'en0',
        'eth0',
        'wlp2s0',
        'enp3s0',
      ]) {
        expect(LocalInfo.isVirtualInterfaceName(name), isFalse, reason: name);
      }
    });
  });
}

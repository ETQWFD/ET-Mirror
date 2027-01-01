import 'package:et_mirror/core/relay_config.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('RelayConfig 地址与默认值', () {
    test('默认未配置，仅局域网，不产生任何 STUN/TURN', () {
      const cfg = RelayConfig.empty;
      expect(cfg.isConfigured, isFalse);
      expect(cfg.iceConfiguration()['iceServers'], isEmpty);
      expect(cfg.iceConfiguration().containsKey('iceTransportPolicy'), isFalse);
    });

    test('主机名/端口/协议三种写法都能解析', () {
      const a = RelayConfig(
        idServer: 'relay.example.com',
        relayServer: 'relay.example.com',
        key: 'secret-key-123',
      );
      expect(a.isConfigured, isTrue);
      expect(a.relayWsUri().toString(), 'ws://relay.example.com:45680/ws');
      expect(a.clientWsUri().toString(), 'ws://relay.example.com:45680/ws?role=client');
      expect(a.apiBaseUri().toString(), 'http://relay.example.com:45680');
      expect(a.iceHost, 'relay.example.com');

      const b = RelayConfig(
        idServer: 'https://id.example.com',
        relayServer: 'wss://relay.example.com:8443/ws',
        apiServer: 'https://api.example.com/',
        key: 'secret-key-123',
      );
      expect(b.relayWsUri().toString(), 'wss://relay.example.com:8443/ws');
      expect(b.apiBaseUri().toString(), 'https://api.example.com');
      expect(b.iceHost, 'id.example.com');
    });

    test('纯 IP 与端口、IPv6 地址均可解析', () {
      const v4 = RelayConfig(relayServer: '203.0.113.10:45680', key: 'secret-key-123');
      expect(v4.relayWsUri().toString(), 'ws://203.0.113.10:45680/ws');
      expect(v4.apiBaseUri().toString(), 'http://203.0.113.10:45680');

      const v6 = RelayConfig(relayServer: '[2001:db8::1]:45680', key: 'secret-key-123');
      expect(v6.relayWsUri().host, '2001:db8::1');
      expect(v6.iceHost, '2001:db8::1');
      final cfg = v6.iceConfiguration(now: DateTime.utc(2027, 1, 1));
      final urls = (cfg['iceServers'] as List).first['urls'] as List;
      expect(urls, contains('stun:[2001:db8::1]:3478'));
      expect(urls, contains('turn:[2001:db8::1]:3478?transport=udp'));
    });
  });

  group('RelayConfig ICE 策略', () {
    const cfg = RelayConfig(
      idServer: 'relay.example.com',
      relayServer: 'relay.example.com',
      key: 'test-secret',
    );

    test('TURN 凭证符合 coturn use-auth-secret（HMAC-SHA1 + Base64）', () {
      expect(
        RelayConfig.turnCredential('north', '1583770560:alice'),
        'n52cDX40Yd8JGlANT4GjwqsxIlw=',
      );
    });

    test('默认 P2P 优先：STUN + TURN(UDP/TCP)，策略 all', () {
      final ice = cfg.iceConfiguration(now: DateTime.utc(2027, 1, 1));
      expect(ice['iceTransportPolicy'], 'all');
      final server = (ice['iceServers'] as List).first as Map;
      expect(server['urls'], [
        'stun:relay.example.com:3478',
        'turn:relay.example.com:3478?transport=udp',
        'turn:relay.example.com:3478?transport=tcp',
      ]);
      expect(server['username'], '${DateTime.utc(2027, 1, 1).millisecondsSinceEpoch ~/ 1000 + 21600}:etmirror');
      expect(server['credential'], isNotEmpty);
    });

    test('关闭 UDP 打洞后不再下发 STUN，但保留 TURN 兜底', () {
      final ice = cfg.copyWith(udpHolePunching: false)
          .iceConfiguration(now: DateTime.utc(2027, 1, 1));
      final urls = (ice['iceServers'] as List).first['urls'] as List;
      expect(urls.where((u) => '$u'.startsWith('stun:')), isEmpty);
      expect(urls.where((u) => '$u'.startsWith('turn:')), hasLength(2));
      expect(ice['iceTransportPolicy'], 'all');
    });

    test('关闭 WebRTC P2P 后强制走 TURN relay', () {
      final ice = cfg.copyWith(webrtcP2p: false)
          .iceConfiguration(now: DateTime.utc(2027, 1, 1));
      expect(ice['iceTransportPolicy'], 'relay');
      final urls = (ice['iceServers'] as List).first['urls'] as List;
      expect(urls.where((u) => '$u'.startsWith('turn:')), hasLength(2));
    });

    test('关闭 IPv6 P2P 后过滤 IPv6 候选与 SDP 中的 IPv6 行', () {
      const v4 = 'candidate:1 1 udp 2122260223 192.168.1.5 54321 typ host';
      const v6 = 'candidate:2 1 udp 2122260223 2001:db8::5 54321 typ host';
      expect(isIpv6IceCandidate(v4), isFalse);
      expect(isIpv6IceCandidate(v6), isTrue);
      expect(allowIceCandidate(v6, cfg), isTrue);
      final noV6 = cfg.copyWith(ipv6P2p: false);
      expect(allowIceCandidate(v4, noV6), isTrue);
      expect(allowIceCandidate(v6, noV6), isFalse);

      final sdp = 'v=0\r\na=candidate:1 1 udp 1 192.168.1.5 5000 typ host\r\na=candidate:2 1 udp 1 2001:db8::5 5000 typ host\r\n';
      final cleaned = sanitizeRemoteSdp(sdp, noV6);
      expect(cleaned, contains('192.168.1.5'));
      expect(cleaned, isNot(contains('2001:db8::5')));
      expect(sanitizeRemoteSdp(sdp, cfg), sdp);
    });

    test('JSON 编解码保留全部开关并容忍损坏数据', () {
      final custom = cfg.copyWith(
        apiServer: 'https://api.example.com',
        udpHolePunching: false,
        ipv6P2p: false,
        webrtcP2p: false,
      );
      final decoded = RelayConfig.decode(custom.encode());
      expect(decoded.idServer, custom.idServer);
      expect(decoded.apiServer, custom.apiServer);
      expect(decoded.key, custom.key);
      expect(decoded.udpHolePunching, isFalse);
      expect(decoded.ipv6P2p, isFalse);
      expect(decoded.webrtcP2p, isFalse);
      expect(RelayConfig.decode('not-json').isConfigured, isFalse);
      expect(RelayConfig.decode(null).isConfigured, isFalse);
    });

    test('缺少 Key 时视为未配置', () {
      const cfg = RelayConfig(idServer: 'relay.example.com', relayServer: 'relay.example.com');
      expect(cfg.isConfigured, isFalse);
    });
  });
}

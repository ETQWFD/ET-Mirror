import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:et_mirror/core/relay_config.dart';
import 'package:et_mirror/core/relay_host.dart';
import 'package:et_mirror/core/signaling.dart';
import 'package:et_mirror/relay/relay_server.dart';
import 'package:flutter_test/flutter_test.dart';

const _key = 'test-relay-key-123';

Future<Map<String, dynamic>> _nextJson(StreamIterator<dynamic> it) async {
  final ok = await it.moveNext().timeout(const Duration(seconds: 4));
  expect(ok, isTrue, reason: '连接提前关闭，未收到预期消息');
  final decoded = jsonDecode('${it.current}');
  return Map<String, dynamic>.from(decoded as Map);
}

Future<void> _waitUntil(bool Function() cond,
    {Duration timeout = const Duration(seconds: 4)}) async {
  final end = DateTime.now().add(timeout);
  while (!cond()) {
    if (DateTime.now().isAfter(end)) fail('等待条件超时');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

Future<(int, Map<String, dynamic>)> _getJson(String url, {String? key}) async {
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 4);
  try {
    final req = await http.getUrl(Uri.parse(url));
    if (key != null) req.headers.set('x-et-key', key);
    final resp = await req.close();
    final body = await resp.transform(utf8.decoder).join();
    return (resp.statusCode, Map<String, dynamic>.from(jsonDecode(body) as Map));
  } finally {
    http.close(force: true);
  }
}

void main() {
  late RelayServer server;
  late String base;
  late List<String> logs;

  setUp(() async {
    logs = [];
    server = RelayServer(
      key: _key,
      port: 0,
      bindAddress: '127.0.0.1',
      log: logs.add,
      stunPort: 0,
    );
    await server.start();
    base = '127.0.0.1:${server.portInUse}';
  });

  tearDown(() async {
    await server.stop();
  });

  test('内置 STUN 应答 Binding 请求并返回 XOR-MAPPED-ADDRESS', () async {
    final stunServer = RelayServer(
      key: _key,
      port: 0,
      bindAddress: '127.0.0.1',
      stunPort: -1,
    );
    await stunServer.start();
    addTearDown(stunServer.stop);
    expect(stunServer.stunRunning, isTrue);
    final sock = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(sock.close);
    final txid = <int>[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12];
    final req = <int>[0x00, 0x01, 0x00, 0x00, 0x21, 0x12, 0xA4, 0x42, ...txid];
    sock.send(req, InternetAddress.loopbackIPv4, stunServer.stunPortInUse);
    final done = Completer<Datagram>();
    sock.listen((event) {
      if (event == RawSocketEvent.read && !done.isCompleted) {
        final dg = sock.receive();
        if (dg != null) done.complete(dg);
      }
    });
    final dg = await done.future.timeout(const Duration(seconds: 3));
    final d = dg.data;
    expect(d.length, 32);
    expect(d[0], 0x01);
    expect(d[1], 0x01);
    expect(d[20], 0x00);
    expect(d[21], 0x20);
    expect(d[25], 0x01);
    final port = ((d[26] ^ 0x21) << 8) | (d[27] ^ 0x12);
    expect(port, sock.port);
    expect(d[28] ^ 0x21, 127);
    expect(d[29] ^ 0x12, 0);
    expect(d[30] ^ 0xA4, 0);
    expect(d[31] ^ 0x42, 1);
  });

  test('健康检查、设备鉴权与 Key 校验', () async {
    final (status, health) = await _getJson('http://$base/health');
    expect(status, 200);
    expect(health['ok'], isTrue);
    expect(health['service'], 'et-relay');
    expect(health['turnPort'], 3478);

    final (unauth, _) = await _getJson('http://$base/api/devices');
    expect(unauth, 401);
    final (wrong, _) = await _getJson('http://$base/api/devices', key: 'wrong-key-000');
    expect(wrong, 401);
    final (ok, devices) = await _getJson('http://$base/api/devices', key: _key);
    expect(ok, 200);
    expect(devices['devices'], isEmpty);

    await expectLater(
      WebSocket.connect('ws://$base/ws?role=client', headers: {'x-et-key': 'bad-key-xx'}),
      throwsA(isA<WebSocketException>()),
    );
    await expectLater(
      WebSocket.connect('ws://$base/ws?role=other', headers: {'x-et-key': _key}),
      throwsA(isA<WebSocketException>()),
    );
  });

  test('服务端注册、设备列表、客户端经中继透明转发信令与会话清理', () async {
    final host = await WebSocket.connect(
      'ws://$base/ws?role=host&id=123456789&name=${Uri.encodeQueryComponent('客厅电脑')}',
      headers: {'x-et-key': _key},
    );
    final hostIt = StreamIterator<dynamic>(host);
    await _waitUntil(() => server.onlineDeviceCount == 1);

    final (status, payload) = await _getJson('http://$base/api/devices', key: _key);
    expect(status, 200);
    final devices = payload['devices'] as List;
    expect(devices, hasLength(1));
    expect(devices.first['id'], '123456789');
    expect(devices.first['name'], '客厅电脑');
    expect(devices.first['online'], isTrue);

    // 设备改名（房间名变更）实时反映到目录
    host.add(jsonEncode({'relay': 'rename', 'name': '书房电脑'}));
    await _waitUntil(() => server.onlineDeviceCount == 1);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final (_, renamed) = await _getJson('http://$base/api/devices', key: _key);
    expect((renamed['devices'] as List).first['name'], '书房电脑');

    final client = await WebSocket.connect(
      'ws://$base/ws?role=client',
      headers: {'x-et-key': _key},
    );
    final clientIt = StreamIterator<dynamic>(client);

    // 连接不存在的目标：收到 host_offline 错误
    client.add(jsonEncode({'op': 'connect', 'target': '000000000'}));
    final missing = await _nextJson(clientIt);
    expect(missing['relay'], 'error');
    expect(missing['message'], 'host_offline');

    // 连接在线服务端
    client.add(jsonEncode({'op': 'connect', 'target': '123456789'}));
    final connected = await _nextJson(clientIt);
    expect(connected['relay'], 'connected');
    expect(connected['target'], '123456789');
    final cid = connected['cid'] as String;
    expect(cid, isNotEmpty);

    final open = await _nextJson(hostIt);
    expect(open['relay'], 'open');
    expect(open['cid'], cid);
    expect(open['ip'], '127.0.0.1');
    expect(server.activeSessionCount, 1);

    // 服务端 -> 客户端：透传 offer
    host.add(jsonEncode({
      'relay': 'msg',
      'cid': cid,
      'data': {'op': 'offer', 'sdp': 'v=0 offer'},
    }));
    final offer = await _nextJson(clientIt);
    expect(offer['op'], 'offer');
    expect(offer['sdp'], 'v=0 offer');

    // 客户端 -> 服务端：透传 answer / ice
    client.add(jsonEncode({'op': 'answer', 'sdp': 'v=0 answer'}));
    final wrapped = await _nextJson(hostIt);
    expect(wrapped['relay'], 'msg');
    expect(wrapped['cid'], cid);
    expect(wrapped['data']['op'], 'answer');
    expect(wrapped['data']['sdp'], 'v=0 answer');

    client.add(jsonEncode({
      'op': 'ice',
      'candidate': 'candidate:1 1 udp 1 192.168.1.2 5000 typ host',
      'sdpMid': '0',
      'sdpMLineIndex': 0,
    }));
    final ice = await _nextJson(hostIt);
    expect(ice['data']['op'], 'ice');
    expect(ice['data']['sdpMLineIndex'], 0);

    // 客户端断开 -> 服务端收到 close；向旧 cid 发送会被拒绝
    await client.close();
    final closed = await _nextJson(hostIt);
    expect(closed['relay'], 'close');
    expect(closed['cid'], cid);
    await _waitUntil(() => server.activeSessionCount == 0);
    host.add(jsonEncode({
      'relay': 'msg',
      'cid': cid,
      'data': {'op': 'offer', 'sdp': 'late'},
    }));
    final lateClose = await _nextJson(hostIt);
    expect(lateClose['relay'], 'close');

    // 服务端离线 -> 在线客户端收到 host_offline 并被关闭；目录清空
    final client2 = await WebSocket.connect(
      'ws://$base/ws?role=client',
      headers: {'x-et-key': _key},
    );
    final client2It = StreamIterator<dynamic>(client2);
    client2.add(jsonEncode({'op': 'connect', 'target': '123456789'}));
    expect((await _nextJson(client2It))['relay'], 'connected');
    expect((await _nextJson(hostIt))['relay'], 'open');

    await host.close();
    final offline = await _nextJson(client2It);
    expect(offline['relay'], 'host_offline');
    await _waitUntil(() => server.onlineDeviceCount == 0);
    final (_, empty) = await _getJson('http://$base/api/devices', key: _key);
    expect(empty['devices'], isEmpty);
  });

  test('RelayHostClient 虚拟连接收发与状态回调', () async {
    final received = <Map<String, dynamic>>[];
    final closed = <SignalingConnection>[];

    final hostClient = RelayHostClient(
      onRawMessage: (conn, raw) async {
        received.add(Map<String, dynamic>.from(jsonDecode(raw as String) as Map));
        conn.sendOp('offer', {'sdp': 'host-offer'});
      },
      onConnectionClosed: (conn) async {
        closed.add(conn);
      },
      onStatusChanged: () {},
    );
    addTearDown(hostClient.stop);

    final cfg = RelayConfig(
      idServer: 'ws://$base',
      relayServer: 'ws://$base',
      key: _key,
    );
    await hostClient.configure(
      config: cfg,
      deviceId: '987654321',
      deviceName: '测试主机',
    );
    await _waitUntil(() => hostClient.phase == RelayHostPhase.online);
    await _waitUntil(() => server.onlineDeviceCount == 1);
    expect(hostClient.error, isNull);

    final (_, payload) = await _getJson('http://$base/api/devices', key: _key);
    expect((payload['devices'] as List).first['id'], '987654321');

    final client = await WebSocket.connect(
      'ws://$base/ws?role=client',
      headers: {'x-et-key': _key},
    );
    final clientIt = StreamIterator<dynamic>(client);
    client.add(jsonEncode({'op': 'connect', 'target': '987654321'}));
    final connected = await _nextJson(clientIt);
    expect(connected['relay'], 'connected');

    // 等 RelayHostClient 为 cid 建立虚拟连接
    await _waitUntil(() => hostClient.phase == RelayHostPhase.online &&
        server.activeSessionCount == 1);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    client.add(jsonEncode({'op': 'pair', 'code': '1234', 'device': '测试客户端'}));
    await _waitUntil(() => received.isNotEmpty);
    expect(received.first['op'], 'pair');
    expect(received.first['code'], '1234');
    expect(received.first['device'], '测试客户端');

    // 虚拟连接 sendOp 经中继原样送达客户端
    final offer = await _nextJson(clientIt);
    expect(offer['op'], 'offer');
    expect(offer['sdp'], 'host-offer');

    // 客户端断开 -> hostClient 触发 onConnectionClosed（用于清理 MirrorServer 会话）
    await client.close();
    await _waitUntil(() => closed.isNotEmpty);

    // 错误 Key 应进入 error 状态并给出中文提示
    final bad = RelayHostClient(
      onRawMessage: (_, _) async {},
      onConnectionClosed: (_) async {},
    );
    addTearDown(bad.stop);
    await bad.configure(
      config: RelayConfig(idServer: 'ws://$base', relayServer: 'ws://$base', key: 'wrong-key-123'),
      deviceId: '111111111',
      deviceName: 'bad',
    );
    await _waitUntil(() => bad.phase == RelayHostPhase.error);
    expect(bad.error, contains('401'));
  });

  test('TLS 直连：HTTPS 健康检查 + WSS 转发（自签名证书）', () async {
    final cert = 'test/fixtures/relay_tls_cert.pem';
    final key = 'test/fixtures/relay_tls_key.pem';
    final tlsServer = RelayServer(
      key: _key,
      port: 0,
      bindAddress: '127.0.0.1',
      tlsCertPath: cert,
      tlsKeyPath: key,
    );
    await tlsServer.start();
    addTearDown(tlsServer.stop);
    expect(tlsServer.isTls, isTrue);
    final tlsBase = '127.0.0.1:${tlsServer.portInUse}';

    bool trustSelfSigned(X509Certificate? c, String host, int port) => true;
    final http = HttpClient()
      ..connectionTimeout = const Duration(seconds: 4)
      ..badCertificateCallback = trustSelfSigned;
    try {
      final req = await http.getUrl(Uri.parse('https://$tlsBase/health'));
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      final health = Map<String, dynamic>.from(jsonDecode(body) as Map);
      expect(resp.statusCode, 200);
      expect(health['ok'], isTrue);
      expect(health['tls'], isTrue);
    } finally {
      http.close(force: true);
    }

    // 明文 ws:// 无法连接 TLS 端口
    await expectLater(
      WebSocket.connect('ws://$tlsBase/ws?role=client', headers: {'x-et-key': _key}),
      throwsA(isA<Object>()),
    );

    final wsClient = HttpClient()..badCertificateCallback = trustSelfSigned;
    addTearDown(() => wsClient.close(force: true));
    Future<WebSocket> ws(String path) => WebSocket.connect(
          'wss://$tlsBase$path',
          headers: {'x-et-key': _key},
          customClient: wsClient,
        );

    final host = await ws('/ws?role=host&id=555000111&name=tls-host');
    final hostIt = StreamIterator<dynamic>(host);
    await _waitUntil(() => tlsServer.onlineDeviceCount == 1);
    final client = await ws('/ws?role=client');
    final clientIt = StreamIterator<dynamic>(client);
    client.add(jsonEncode({'op': 'connect', 'target': '555000111'}));
    expect((await _nextJson(clientIt))['relay'], 'connected');
    expect((await _nextJson(hostIt))['relay'], 'open');
    client.add(jsonEncode({'op': 'quality', 'quality': '4k'}));
    final forwarded = await _nextJson(hostIt);
    expect(forwarded['relay'], 'msg');
    expect(forwarded['data']['op'], 'quality');
    expect(forwarded['data']['quality'], '4k');
    await client.close();
    await host.close();
  });

  test('TLS 证书与私钥必须同时配置', () async {
    final bad = RelayServer(
      key: _key,
      port: 0,
      bindAddress: '127.0.0.1',
      tlsCertPath: 'test/fixtures/relay_tls_cert.pem',
    );
    await expectLater(bad.start(), throwsArgumentError);
  });
}


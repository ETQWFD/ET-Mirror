import 'dart:convert';

import 'package:et_mirror/core/protocol.dart';
import 'package:et_mirror/core/signaling.dart';
import 'package:et_mirror/server/desktop_capture.dart';
import 'package:flutter_test/flutter_test.dart';

SignalingConnection _virtualConn() => SignalingConnection.virtual(
  id: 'test-1',
  remoteIp: '192.168.1.50',
  onSend: (_) {},
  onClose: () async {},
);

void main() {
  group('扫码配对来源标记', () {
    test('扫码消息 via=qr 时标记为 qr，并透传配对码与设备名', () async {
      final conn = _virtualConn();
      String? gotCode;
      String? gotDevice;
      await dispatchSignalingRaw(
        conn,
        jsonEncode({
          'op': Ops.pair,
          'code': '4821',
          'device': '安卓客户端',
          'via': Ops.pairViaQr,
        }),
        onPair: (c, code, device) async {
          gotCode = code;
          gotDevice = device;
        },
      );
      expect(conn.pairVia, Ops.pairViaQr);
      expect(gotCode, '4821');
      expect(gotDevice, '安卓客户端');
    });

    test('局域网配对未带 via 或 via=lan 时标记为 lan', () async {
      final conn = _virtualConn();
      await dispatchSignalingRaw(
        conn,
        jsonEncode({'op': Ops.pair, 'code': '1111', 'device': 'PC 客户端'}),
        onPair: (c, code, device) async {},
      );
      expect(conn.pairVia, Ops.pairViaLan);

      final conn2 = _virtualConn();
      await dispatchSignalingRaw(
        conn2,
        jsonEncode({
          'op': Ops.pair,
          'code': '2222',
          'device': 'PC 客户端',
          'via': Ops.pairViaLan,
        }),
        onPair: (c, code, device) async {},
      );
      expect(conn2.pairVia, Ops.pairViaLan);
    });

    test('未知 via 一律按局域网处理，避免绕过人工确认', () async {
      final conn = _virtualConn();
      await dispatchSignalingRaw(
        conn,
        jsonEncode({'op': Ops.pair, 'code': '3333', 'via': 'relay'}),
        onPair: (c, code, device) async {},
      );
      expect(conn.pairVia, Ops.pairViaLan);
    });

    test('配对消息携带 cid 与 quality 时写入连接上下文', () async {
      final conn = _virtualConn();
      await dispatchSignalingRaw(
        conn,
        jsonEncode({
          'op': Ops.pair,
          'code': '4821',
          'device': 'PC 客户端',
          'cid': '550e8400-e29b-41d4-a716-446655440000',
          'quality': '480P',
        }),
        onPair: (c, code, device) async {},
      );
      expect(conn.clientId, '550e8400-e29b-41d4-a716-446655440000');
      expect(conn.requestedQuality, '480p');
    });

    test('无效 cid / quality 会被清空，不写入脏数据', () async {
      final conn = _virtualConn();
      await dispatchSignalingRaw(
        conn,
        jsonEncode({
          'op': Ops.pair,
          'code': '4821',
          'cid': 'bad id!',
          'quality': '4k<script>',
        }),
        onPair: (c, code, device) async {},
      );
      expect(conn.clientId, isEmpty);
      expect(conn.requestedQuality, isEmpty);
    });

    test('配对令牌格式规范化与持久授权校验', () {
      const cid = '550e8400-e29b-41d4-a716-446655440000';
      final token = generatePairToken();
      expect(token.length, 32);
      expect(normalizePairToken('  ${token.toUpperCase()} '), token);
      expect(normalizePairToken('short'), isEmpty);
      expect(normalizePairToken('z' * 32), isEmpty);
      expect(normalizeClientId('  $cid  '), cid);
      expect(normalizeClientId('short'), isEmpty);
      expect(normalizeClientId('bad id with space'), isEmpty);
      expect(
        isTrustedPairToken(
          clientId: cid,
          token: token,
          trustedTokens: {cid: token},
        ),
        isTrue,
      );
      expect(
        isTrustedPairToken(
          clientId: cid,
          token: generatePairToken(),
          trustedTokens: {cid: token},
        ),
        isFalse,
      );
      expect(
        isTrustedPairToken(
          clientId: cid,
          token: token,
          trustedTokens: const <String, String>{},
        ),
        isFalse,
      );
      expect(isPairCodeFormat('4821'), isTrue);
      expect(isPairCodeFormat('482a'), isFalse);
    });

    test('配对请求可携带持久令牌且空配对码的令牌请求会进入配对处理', () async {
      final conn = _virtualConn();
      var called = 0;
      String? seenCode;
      await dispatchSignalingRaw(
        conn,
        jsonEncode({
          'op': Ops.pair,
          'code': '',
          'token': 'a' * 32,
          'cid': '550e8400-e29b-41d4-a716-446655440000',
        }),
        onPair: (c, code, device) async {
          called++;
          seenCode = code;
        },
      );
      expect(called, 1);
      expect(seenCode, isEmpty);
      expect(conn.pairToken, 'a' * 32);
    });

    test('扫码来源在协议层使用 qr 常量', () {
      expect(Ops.pairViaQr, 'qr');
      expect(Ops.pairViaLan, 'lan');
      expect(pairReasonText('capture_failed'), contains('服务端录屏失败'));
    });
  });

  group('Windows/Linux 桌面录屏约束', () {
    test('选择第一个非空屏幕源 id，空列表返回 null', () {
      expect(pickDesktopScreenSourceId([]), isNull);
      expect(pickDesktopScreenSourceId(['', '  ']), isNull);
      expect(
        pickDesktopScreenSourceId(['  ', 'screen-0', 'screen-1']),
        'screen-0',
      );
    });

    test('已知屏幕源时以 deviceId.exact 显式指定，帧率 30 且合成鼠标', () {
      final video = buildDesktopCaptureVideoConstraints('screen-0');
      expect(video['deviceId'], {'exact': 'screen-0'});
      expect(video['cursor'], 'always');
      expect((video['mandatory'] as Map)['frameRate'], 30);
    });

    test('未取得源时退化为默认源，不携带 deviceId', () {
      final video = buildDesktopCaptureVideoConstraints(null);
      expect(video.containsKey('deviceId'), isFalse);
      expect(video['cursor'], 'always');
      expect((video['mandatory'] as Map)['frameRate'], 30);
      final blank = buildDesktopCaptureVideoConstraints('  ');
      expect(blank.containsKey('deviceId'), isFalse);
    });
  });
}

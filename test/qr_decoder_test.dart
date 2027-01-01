import 'dart:typed_data';

import 'package:et_mirror/core/qr_decoder.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zxing2/qrcode.dart';

void main() {
  test('从带行对齐填充的 Y 平面中心区域解码服务端配对二维码', () {
    const content =
        'etmirror://pair?id=room-123&ip=192.168.3.38&port=45679&code=8583';
    final qr = Encoder.encode(content, ErrorCorrectionLevel.m);
    final matrix = qr.matrix!;
    const rowStride = 400;
    const dataHeight = 640;
    const scale = 6;
    const quiet = 4;
    final y = Int8List(rowStride * dataHeight)..fillRange(0, rowStride * dataHeight, 235);
    final totalW = (matrix.width + quiet * 2) * scale;
    final totalH = (matrix.height + quiet * 2) * scale;
    final originX = (rowStride - totalW) ~/ 2 + quiet * scale;
    final originY = (dataHeight - totalH) ~/ 2 + quiet * scale;
    for (var my = 0; my < matrix.height; my++) {
      for (var mx = 0; mx < matrix.width; mx++) {
        final v = matrix.get(mx, my) == 1 ? 20 : 235;
        for (var dy = 0; dy < scale; dy++) {
          final off = (originY + my * scale + dy) * rowStride + originX + mx * scale;
          y.fillRange(off, off + scale, v);
        }
      }
    }
    expect(decodeQrFromLumaPlane(y, rowStride, dataHeight), content);
  });

  test('空白/过小画面返回 null 不抛异常', () {
    final blank = Int8List(320 * 240)..fillRange(0, 320 * 240, 128);
    expect(decodeQrFromLumaPlane(blank, 320, 240), isNull);
    expect(decodeQrFromLumaPlane(Int8List(10), 10, 1), isNull);
  });
}

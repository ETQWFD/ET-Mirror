import 'dart:typed_data';

import 'package:zxing2/qrcode.dart';
// zxing2 0.2.4 未从公共库导出 Y 平面亮度源，这里直接复用其实现避免整帧灰度转换
// ignore: implementation_imports
import 'package:zxing2/src/planar_yuv_luminance_source.dart';

/// 从 YUV420 / NV21 的 Y 平面中心裁剪区域解码二维码，失败返回 null。
///
/// [rowStride] 为每行字节数（可能带对齐填充），[dataHeight] 为有效行数。
/// 只截取短边 [cropFraction] 的中央方形区域，兼顾扫码取景框对齐与解码耗时。
String? decodeQrFromLumaPlane(
  Int8List yBytes,
  int rowStride,
  int dataHeight, {
  double cropFraction = 0.76,
}) {
  if (rowStride < 32 || dataHeight < 32) return null;
  if (yBytes.length < rowStride * dataHeight) return null;
  final shortSide = rowStride < dataHeight ? rowStride : dataHeight;
  final side = (shortSide * cropFraction).round() & ~1;
  final cropW = side.clamp(32, rowStride).toInt();
  final cropH = side.clamp(32, dataHeight).toInt();
  final left = (rowStride - cropW) ~/ 2;
  final top = (dataHeight - cropH) ~/ 2;
  try {
    final source = PlanarYUVLuminanceSource(
      yBytes,
      rowStride,
      dataHeight,
      left,
      top,
      cropW,
      cropH,
      false,
    );
    final result = QRCodeReader().decode(BinaryBitmap(HybridBinarizer(source)));
    return result.text;
  } catch (_) {
    return null;
  }
}

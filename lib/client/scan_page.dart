import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../app/theme.dart';
import '../core/protocol.dart';
import '../core/qr_decoder.dart';

/// 扫码配对页：使用系统 CameraX 预览 + 纯 Dart zxing2 解码（不引入 ML Kit，
/// 安装包更小、启动更快）。识别到服务端二维码（etmirror://pair?...）后把
/// [PairQr] 带回上一页。
class ScanPage extends StatefulWidget {
  const ScanPage({super.key});

  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  CameraController? _camera;
  bool _initializing = true;
  bool _handled = false;
  bool _decoding = false;
  String? _error;
  DateTime _lastDecode = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastInvalidTip = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    unawaited(_initCamera());
  }

  Future<void> _initCamera() async {
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        throw CameraException('no_camera', '未检测到可用相机');
      }
      // 优先后置摄像头（扫码通常用主摄），不存在则退回第一颗
      final desc = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      final controller = CameraController(
        desc,
        ResolutionPreset.high,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return;
      }
      _camera = controller;
      setState(() => _initializing = false);
      try {
        await controller.startImageStream(_onFrame);
      } catch (_) {
        // 个别机型不支持图像流，保留预览并提示
        if (mounted) {
          setState(() => _error = '当前设备不支持扫码预览');
        }
      }
    } on CameraException catch (e) {
      if (mounted) {
        setState(() {
          _initializing = false;
          _error = e.code == 'CameraAccessDenied' ||
                  e.code == 'CameraAccessDeniedWithoutPrompt' ||
                  e.code == 'CameraAccessRestricted'
              ? '请检查相机权限'
              : '无法打开相机';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _initializing = false;
          _error = '无法打开相机';
        });
      }
    }
  }

  void _onFrame(CameraImage image) {
    if (_handled || _decoding || image.planes.isEmpty) return;
    final now = DateTime.now();
    // 约 7 次/秒解码，足够跟手又不会占满 CPU
    if (now.difference(_lastDecode) < const Duration(milliseconds: 140)) return;
    _lastDecode = now;
    _decoding = true;
    try {
      final raw = _decode(image);
      if (raw == null) return;
      final qr = PairQr.tryParse(raw);
      if (qr != null) {
        _handled = true;
        unawaited(_stopStream());
        if (mounted) Navigator.of(context).pop(qr);
        return;
      }
      _showInvalidTip();
    } finally {
      _decoding = false;
    }
  }

  /// 从 YUV420/NV21 的 Y 平面中心裁剪区域直接构造灰度图解码。
  String? _decode(CameraImage image) {
    final plane = image.planes.first;
    final bytes = plane.bytes;
    final rowStride = plane.bytesPerRow;
    if (rowStride <= 0 || bytes.isEmpty) return null;
    final dataHeight = bytes.length ~/ rowStride;
    final y = bytes.buffer.asInt8List(bytes.offsetInBytes, bytes.length);
    return decodeQrFromLumaPlane(y, rowStride, dataHeight);
  }

  void _showInvalidTip() {
    final now = DateTime.now();
    if (now.difference(_lastInvalidTip) <= const Duration(seconds: 2)) return;
    _lastInvalidTip = now;
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('二维码无效')));
  }

  Future<void> _stopStream() async {
    final c = _camera;
    if (c == null) return;
    try {
      if (c.value.isStreamingImages) {
        await c.stopImageStream();
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    final c = _camera;
    _camera = null;
    if (c != null) {
      // dispose 会自动停止图像流并释放相机；不阻塞页面退出
      unawaited(c.dispose());
    }
    super.dispose();
  }

  Widget _buildCameraLayer() {
    final c = _camera;
    if (c != null && c.value.isInitialized) {
      return Center(child: CameraPreview(c));
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Symbols.no_photography_rounded,
                size: 40, color: EtColors.muted),
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(fontSize: 16)),
            if (_error == '请检查相机权限') ...[
              const SizedBox(height: 6),
              const Text(
                '请在系统设置中允许 ET Mirror 使用相机',
                style: TextStyle(fontSize: 13, color: EtColors.muted),
              ),
            ],
          ],
        ),
      );
    }
    return Center(
      child: _initializing
          ? const CircularProgressIndicator(strokeWidth: 2)
          : const SizedBox.shrink(),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          _buildCameraLayer(),
          // 取景框
          Center(
            child: Container(
              width: 240,
              height: 240,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: EtColors.primary, width: 3),
              ),
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                child: Row(
                  children: [
                    const ByEtBadge(),
                    const SizedBox(width: 12),
                    const Text(
                      '扫码配对',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                    ),
                    const Spacer(),
                    EtOutlinedButton(
                      label: '返回',
                      icon: Symbols.arrow_back_rounded,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const Positioned(
            bottom: 48,
            left: 0,
            right: 0,
            child: Center(
              child: Text(
                '对准服务端二维码',
                style: TextStyle(fontSize: 14, color: EtColors.text),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

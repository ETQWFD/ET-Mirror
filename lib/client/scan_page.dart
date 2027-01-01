import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../app/theme.dart';
import '../core/protocol.dart';

/// 扫码配对页：识别服务端二维码（etmirror://pair?...），解析成功后把 [PairQr] 带回上一页。
class ScanPage extends StatefulWidget {
  const ScanPage({super.key});

  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  final MobileScannerController _controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.noDuplicates,
  );
  bool _handled = false;
  DateTime _lastInvalidTip = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_handled) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw == null) continue;
      final qr = PairQr.tryParse(raw);
      if (qr != null) {
        _handled = true;
        Navigator.of(context).pop(qr);
        return;
      }
      final now = DateTime.now();
      if (now.difference(_lastInvalidTip) > const Duration(seconds: 2)) {
        _lastInvalidTip = now;
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('二维码无效')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: _onDetect,
            errorBuilder: (context, error) => const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Symbols.no_photography_rounded,
                      size: 40, color: EtColors.muted),
                  SizedBox(height: 12),
                  Text('无法打开相机', style: TextStyle(fontSize: 16)),
                  SizedBox(height: 6),
                  Text(
                    '请检查相机权限',
                    style: TextStyle(fontSize: 13, color: EtColors.muted),
                  ),
                ],
              ),
            ),
          ),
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

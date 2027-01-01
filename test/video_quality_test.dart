import 'package:et_mirror/core/video_quality.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('VideoQualityPreset', () {
    test('档位顺序与对外 ID 固定', () {
      expect(
        VideoQualityPreset.values.map((e) => e.id).toList(),
        ['auto', '4k', '1080p', '720p', '480p'],
      );
      expect(VideoQualityPreset.uhd4k.targetHeight, 2160);
      expect(VideoQualityPreset.fhd1080.targetHeight, 1080);
      expect(VideoQualityPreset.hd720.targetHeight, 720);
      expect(VideoQualityPreset.sd480.targetHeight, 480);
      // 码率必须随清晰度单调递减（4K 最高、480P 最低）。
      expect(VideoQualityPreset.uhd4k.maxBitrate,
          greaterThan(VideoQualityPreset.fhd1080.maxBitrate));
      expect(VideoQualityPreset.fhd1080.maxBitrate,
          greaterThan(VideoQualityPreset.hd720.maxBitrate));
      expect(VideoQualityPreset.hd720.maxBitrate,
          greaterThan(VideoQualityPreset.sd480.maxBitrate));
    });

    test('scaleForHeight 按源画面高度计算降采样倍数', () {
      expect(VideoQualityPreset.fhd1080.scaleForHeight(2160), 2.0);
      expect(VideoQualityPreset.fhd1080.scaleForHeight(1080), 1.0);
      expect(VideoQualityPreset.hd720.scaleForHeight(1440), 2.0);
      expect(VideoQualityPreset.hd720.scaleForHeight(720), 1.0);
      expect(VideoQualityPreset.sd480.scaleForHeight(1080), closeTo(2.25, 1e-9));
      // 源分辨率低于目标时不能放大，也不能把倍数压到 0。
      expect(VideoQualityPreset.uhd4k.scaleForHeight(1080), 1.0);
      expect(VideoQualityPreset.sd480.scaleForHeight(360), 1.0);
      expect(VideoQualityPreset.fhd1080.scaleForHeight(0), 1.0);
      // 源尺寸未知时保持原分辨率，等探测后再应用。
      expect(VideoQualityPreset.fhd1080.scaleForHeight(null), 1.0);
    });

    test('fromId 兼容未知值与空值', () {
      expect(VideoQualityPreset.fromId('4k'), VideoQualityPreset.uhd4k);
      expect(VideoQualityPreset.fromId('1080p'), VideoQualityPreset.fhd1080);
      expect(VideoQualityPreset.fromId('720p'), VideoQualityPreset.hd720);
      expect(VideoQualityPreset.fromId('480p'), VideoQualityPreset.sd480);
      expect(VideoQualityPreset.fromId('auto'), VideoQualityPreset.auto);
      expect(VideoQualityPreset.fromId(null), VideoQualityPreset.auto);
      expect(VideoQualityPreset.fromId(''), VideoQualityPreset.auto);
      expect(VideoQualityPreset.fromId('8k'), VideoQualityPreset.auto);
    });
  });
}

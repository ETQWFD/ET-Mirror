/// 客户端可选画质档位。
///
/// 画质由观看端通过信令 `quality` 指令下发，服务端针对该观看端的
/// RTCRtpSender 动态调整 `scaleResolutionDownBy`、`maxBitrate` 与帧率上限，
/// 每个客户端独立生效，多设备同时观看时可各自选择不同画质。
class VideoQualityPreset {
  const VideoQualityPreset({
    required this.id,
    required this.label,
    required this.shortLabel,
    required this.detail,
    required this.targetHeight,
    required this.maxBitrate,
    required this.minBitrate,
    required this.maxFps,
    required this.maintainResolution,
  });

  /// 协议中的稳定 ID。
  final String id;

  /// 完整中文名称，例如「1080P 超清」。
  final String label;

  /// 窄屏 / 顶栏按钮使用的短名称，例如「1080P」。
  final String shortLabel;

  /// 画质说明，展示在画质菜单第二行。
  final String detail;

  /// 目标画面高度（像素）；若源画面不高于该值则不放大、不降采样。
  final int targetHeight;

  /// 该档位的视频码率上限（bps）。
  final int maxBitrate;

  /// 该档位的视频码率下限（bps）。
  final int minBitrate;

  /// 帧率上限。
  final int maxFps;

  /// true 时网络抖动优先保持分辨率（4K / 1080P），false 时优先保持帧率。
  final bool maintainResolution;

  /// 依据源画面高度计算 WebRTC 编码降采样倍数（>= 1.0）。
  ///
  /// 源高度未知（null / <= 0）返回 1.0，保持原生捕获分辨率。
  double scaleForHeight(int? sourceHeight) {
    if (sourceHeight == null || sourceHeight <= 0) return 1.0;
    if (sourceHeight <= targetHeight) return 1.0;
    return sourceHeight / targetHeight;
  }

  static const VideoQualityPreset auto = VideoQualityPreset(
    id: 'auto',
    label: '自动',
    shortLabel: '自动',
    detail: '自动适配网络，默认 1080P · 最高 6 Mbps',
    targetHeight: 1080,
    maxBitrate: 6 * 1024 * 1024,
    minBitrate: 192 * 1024,
    maxFps: 30,
    maintainResolution: false,
  );

  static const VideoQualityPreset uhd4k = VideoQualityPreset(
    id: '4k',
    label: '4K 原画',
    shortLabel: '4K',
    detail: '保持源分辨率（最高 4K）· 20 Mbps',
    targetHeight: 2160,
    maxBitrate: 20 * 1024 * 1024,
    minBitrate: 512 * 1024,
    maxFps: 30,
    maintainResolution: true,
  );

  static const VideoQualityPreset fhd1080 = VideoQualityPreset(
    id: '1080p',
    label: '1080P 超清',
    shortLabel: '1080P',
    detail: '最高 1920×1080 · 8 Mbps',
    targetHeight: 1080,
    maxBitrate: 8 * 1024 * 1024,
    minBitrate: 256 * 1024,
    maxFps: 30,
    maintainResolution: true,
  );

  static const VideoQualityPreset hd720 = VideoQualityPreset(
    id: '720p',
    label: '720P 高清',
    shortLabel: '720P',
    detail: '最高 1280×720 · 4 Mbps',
    targetHeight: 720,
    maxBitrate: 4 * 1024 * 1024,
    minBitrate: 192 * 1024,
    maxFps: 30,
    maintainResolution: false,
  );

  static const VideoQualityPreset sd480 = VideoQualityPreset(
    id: '480p',
    label: '480P 流畅',
    shortLabel: '480P',
    detail: '最高 854×480 · 约 1.2 Mbps，省流量',
    targetHeight: 480,
    maxBitrate: 1200 * 1024,
    minBitrate: 128 * 1024,
    maxFps: 30,
    maintainResolution: false,
  );

  /// 画质菜单顺序。
  static const List<VideoQualityPreset> values = <VideoQualityPreset>[
    auto,
    uhd4k,
    fhd1080,
    hd720,
    sd480,
  ];

  /// 解析协议 / 本地存储中的画质 ID；未知值回退到 [auto]。
  static VideoQualityPreset fromId(Object? raw) {
    final id = '${raw ?? ''}'.trim().toLowerCase();
    for (final preset in values) {
      if (preset.id == id) return preset;
    }
    return auto;
  }
}

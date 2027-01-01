import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'app_info.dart';

/// 某个角色（服务端 / 客户端）的可用更新信息。
class AppUpdateInfo {
  const AppUpdateInfo({
    required this.role,
    required this.version,
    required this.releaseUrl,
    this.notes = '',
    this.downloads = const <String, String>{},
  });

  /// `server` 或 `client`。
  final String role;
  final String version;
  final String releaseUrl;
  final String notes;

  /// 平台键 → 下载地址：
  /// android-arm64 / android-armv7 / android-x64 / windows-x64 /
  /// windows-x64-portable / linux-x64 / linux-x64-deb
  final Map<String, String> downloads;

  factory AppUpdateInfo.fromJson(String role, Map<String, dynamic> json) {
    final rawDownloads = json['downloads'];
    final map = <String, String>{};
    if (rawDownloads is Map) {
      rawDownloads.forEach((k, v) {
        if (k is String && v is String && v.isNotEmpty) map[k] = v;
      });
    }
    return AppUpdateInfo(
      role: role,
      version: (json['version'] ?? '').toString(),
      releaseUrl: (json['release_url'] ?? '').toString(),
      notes: (json['notes'] ?? '').toString(),
      downloads: map,
    );
  }

  /// 当前平台对应的下载地址；没有精确匹配时退回该角色的发布页。
  String? downloadForPlatform([String? platformKey]) {
    final key = platformKey ?? UpdateService.platformKey();
    final direct = downloads[key];
    if (direct != null && direct.isNotEmpty) return direct;
    switch (key) {
      case 'windows-x64':
        return downloads['windows-x64-portable'];
      case 'linux-x64':
        return downloads['linux-x64-deb'];
      case 'android-arm64':
      case 'android-armv7':
      case 'android-x64':
        for (final k in const ['android-arm64', 'android-armv7', 'android-x64']) {
          final url = downloads[k];
          if (url != null && url.isNotEmpty) return url;
        }
        return releaseUrl.isEmpty ? null : releaseUrl;
    }
    return releaseUrl.isEmpty ? null : releaseUrl;
  }

  /// 立即更新时要跳转的地址（优先角色 + 当前平台对应的 GitHub 仓库下载地址）。
  String get updateUrl {
    final url = downloadForPlatform();
    if (url != null && url.isNotEmpty) return url;
    return releaseUrl;
  }
}

/// 更新检查结果。
class UpdateCheckResult {
  const UpdateCheckResult({
    required this.role,
    required this.currentVersion,
    this.info,
    this.hasUpdate = false,
    this.skipped = false,
    this.error,
  });

  final String role;
  final String currentVersion;
  final AppUpdateInfo? info;
  final bool hasUpdate;

  /// 用户此前对同一版本点击过“暂不更新”。
  final bool skipped;
  final String? error;
}

/// 更新检查服务：只检查并下载“本角色”自己的版本，不会把客户端更新成服务端。
class UpdateService {
  UpdateService._();

  static const Map<String, String> _platformLabels = {
    'android-arm64': 'Android（arm64-v8a）',
    'android-armv7': 'Android（armeabi-v7a）',
    'android-x64': 'Android（x86_64）',
    'windows-x64': 'Windows x64 安装包',
    'windows-x64-portable': 'Windows x64 便携包',
    'linux-x64': 'Linux x64 免安装包',
    'linux-x64-deb': 'Linux amd64 deb 安装包',
    'macos-x64': 'macOS 构建',
  };

  static String get platformLabel =>
      _platformLabels[platformKey()] ?? platformKey();

  static String platformKey() {
    if (Platform.isAndroid) {
      try {
        final abi = Abi.current();
        if (abi == Abi.androidArm64) return 'android-arm64';
        if (abi == Abi.androidArm) return 'android-armv7';
        if (abi == Abi.androidX64) return 'android-x64';
      } catch (_) {}
      return 'android-arm64';
    }
    if (Platform.isWindows) return 'windows-x64';
    if (Platform.isLinux) return 'linux-x64';
    if (Platform.isMacOS) return 'macos-x64';
    return '';
  }

  /// 语义化版本比较：返回 -1 / 0 / 1。
  static int compareVersions(String a, String b) {
    final pa = _parseVersion(a);
    final pb = _parseVersion(b);
    for (var i = 0; i < 3; i++) {
      if (pa[i] != pb[i]) return pa[i] > pb[i] ? 1 : -1;
    }
    return 0;
  }

  static List<int> _parseVersion(String v) {
    var s = v.trim();
    if (s.startsWith('v') || s.startsWith('V')) s = s.substring(1);
    final core = s.split('+').first.split('-').first;
    final parts = core.split('.');
    return [
      for (var i = 0; i < 3; i++)
        i < parts.length ? (int.tryParse(parts[i]) ?? 0) : 0,
    ];
  }

  /// 默认的网络读取实现。
  static Future<String> _defaultFetch(String url) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..userAgent = 'ET-Mirror/${AppInfo.version} (${AppInfo.brand})';
    try {
      final req = await client.getUrl(Uri.parse(url)).timeout(
            const Duration(seconds: 12),
          );
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final resp = await req.close().timeout(const Duration(seconds: 12));
      final body = await resp.transform(utf8.decoder).join().timeout(
            const Duration(seconds: 12),
          );
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw HttpException('HTTP ${resp.statusCode}', uri: Uri.parse(url));
      }
      return body;
    } finally {
      client.close(force: true);
    }
  }

  /// 检查本角色是否有新版本。
  ///
  /// [fetch] 可在测试中注入；默认依次尝试 update.json 清单与 GitHub Releases API。
  static Future<UpdateCheckResult> check({
    required String role,
    required String currentVersion,
    String? manifestUrl,
    Future<String> Function(String url)? fetch,
  }) async {
    final fetcher = fetch ?? _defaultFetch;
    AppUpdateInfo? info;

    // 1) 仓库根目录 update.json（每个角色独立字段）
    try {
      final text = await fetcher(manifestUrl ?? AppInfo.manifestUrl);
      final decoded = jsonDecode(text);
      if (decoded is Map && decoded['latest'] is Map) {
        final latest = decoded['latest'] as Map;
        final raw = latest[role];
        if (raw is Map) {
          info = AppUpdateInfo.fromJson(role, Map<String, dynamic>.from(raw));
        }
      }
    } catch (_) {
      info = null;
    }

    // 2) 兜底：GitHub Releases API，只匹配本角色标签（server-v* / client-v*）
    if (info == null || info.version.isEmpty) {
      try {
        final text = await fetcher(AppInfo.releasesApiUrl);
        final decoded = jsonDecode(text);
        if (decoded is List) {
          final prefix = '$role-v';
          for (final item in decoded) {
            if (item is! Map) continue;
            if (item['draft'] == true || item['prerelease'] == true) continue;
            final tag = (item['tag_name'] ?? '').toString();
            if (!tag.startsWith(prefix)) continue;
            final version = tag.substring(prefix.length);
            final downloads = <String, String>{};
            final assets = item['assets'];
            if (assets is List) {
              for (final asset in assets) {
                if (asset is! Map) continue;
                final name = (asset['name'] ?? '').toString();
                final url = (asset['browser_download_url'] ?? '').toString();
                final key = roleAssetKey(name);
                if (key != null && url.isNotEmpty) downloads[key] = url;
              }
            }
            info = AppUpdateInfo(
              role: role,
              version: version,
              releaseUrl: (item['html_url'] ?? '').toString(),
              notes: (item['body'] ?? '').toString(),
              downloads: downloads,
            );
            break;
          }
        }
      } catch (_) {
        info = null;
      }
    }

    if (info == null || info.version.isEmpty) {
      return UpdateCheckResult(
        role: role,
        currentVersion: currentVersion,
        error: '无法连接更新服务器（请检查网络后重试）',
      );
    }

    final hasUpdate = compareVersions(info.version, currentVersion) > 0;
    var skipped = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      skipped = prefs.getString(_skipKey(role)) == info.version;
    } catch (_) {}

    return UpdateCheckResult(
      role: role,
      currentVersion: currentVersion,
      info: info,
      hasUpdate: hasUpdate,
      skipped: skipped,
    );
  }

  static String _skipKey(String role) => 'update_skipped_$role';

  /// 点击“暂不更新”：记住该版本，下次自动检查不再打扰（手动检查仍可看到）。
  static Future<void> markSkipped(String role, String version) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_skipKey(role), version);
    } catch (_) {}
  }

  /// 根据产物文件名识别平台键（用于 Releases API 兜底解析）。
  static String? roleAssetKey(String assetName) {
    final lower = assetName.toLowerCase();
    if (lower.endsWith('.apk')) {
      if (lower.contains('arm64-v8a')) return 'android-arm64';
      if (lower.contains('armeabi-v7a')) return 'android-armv7';
      if (lower.contains('x86_64')) return 'android-x64';
      return null;
    }
    if (lower.endsWith('.exe')) return 'windows-x64';
    if (lower.endsWith('-portable.zip')) return 'windows-x64-portable';
    if (lower.endsWith('.tar.gz')) return 'linux-x64';
    if (lower.endsWith('.deb')) return 'linux-x64-deb';
    return null;
  }

  /// 打开外部浏览器（Windows / Linux / Android 通用）。
  static Future<bool> openUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !url.startsWith('http')) return false;
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  /// 立即更新：跳转到本仓库中该角色自己的最新版本下载地址。
  static Future<bool> openUpdate(AppUpdateInfo info) => openUrl(info.updateUrl);
}

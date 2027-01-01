/// 应用元信息：版本、品牌、仓库地址与更新清单地址。
///
/// 版本号需与 `pubspec.yaml` 的 `version:` 保持一致（构建脚本同样读取 1.2.2）。
class AppInfo {
  AppInfo._();

  /// 产品名（功能名）。
  static const String productName = 'ET Mirror';

  /// 品牌名：界面左上角徽标、关于页、许可协议与版权声明均展示 ETOS。
  static const String brand = 'ETOS';

  /// 当前版本号。
  static const String version = '1.2.2';

  /// 当前构建号（Android versionCode）。
  static const String buildNumber = '2007';

  /// 版权声明（中文）。
  static const String copyright = '版权所有 © 2027 ETOS 保留所有权利';

  /// 官方仓库。
  static const String repoOwner = 'ETQWFD';
  static const String repoName = 'ET-Mirror';
  static const String repoUrl = 'https://github.com/ETQWFD/ET-Mirror';

  /// 更新清单（仓库 main 分支根目录的 update.json）。
  /// 可用 --dart-define=ET_UPDATE_MANIFEST=... 覆盖，便于自建镜像或测试。
  static const String manifestUrl = String.fromEnvironment(
    'ET_UPDATE_MANIFEST',
    defaultValue:
        'https://raw.githubusercontent.com/ETQWFD/ET-Mirror/main/update.json',
  );

  /// 兜底：GitHub Releases API（清单不可达时按角色标签 server-v*/client-v* 查找）。
  static const String releasesApiUrl =
      'https://api.github.com/repos/ETQWFD/ET-Mirror/releases?per_page=30';

  /// 角色显示名：server / client。
  static String displayName(String role) =>
      role == 'client' ? '$productName 客户端' : '$productName 服务端';

  /// 角色中文名。
  static String roleName(String role) => role == 'client' ? '客户端' : '服务端';

  /// 角色专属标题（含 ETOS 品牌）。
  static String windowTitle(String role) =>
      '$brand · $productName ${roleName(role)}';
}

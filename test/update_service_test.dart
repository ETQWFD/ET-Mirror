import 'dart:convert';

import 'package:et_mirror/core/update_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const manifest = {
    'schema': 1,
    'latest': {
      'server': {
        'version': '1.2.0',
        'release_url': 'https://github.com/ETQWFD/ET-Mirror/releases/tag/server-v1.2.0',
        'notes': '服务端更新',
        'downloads': {
          'android-arm64':
              'https://github.com/ETQWFD/ET-Mirror/releases/download/server-v1.2.0/ET-Mirror-Server-1.2.0-arm64-v8a.apk',
          'windows-x64':
              'https://github.com/ETQWFD/ET-Mirror/releases/download/server-v1.2.0/ET-Mirror-Server-Setup-1.2.0-x64.exe',
          'linux-x64':
              'https://github.com/ETQWFD/ET-Mirror/releases/download/server-v1.2.0/et-mirror-server-1.2.0-linux-x64.tar.gz',
        },
      },
      'client': {
        'version': '1.1.0',
        'release_url': 'https://github.com/ETQWFD/ET-Mirror/releases/tag/client-v1.1.0',
        'notes': '',
        'downloads': {},
      },
    },
  };

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('语义化版本比较', () {
    expect(UpdateService.compareVersions('1.1.0', '1.0.9'), 1);
    expect(UpdateService.compareVersions('1.1.0', '1.1.0'), 0);
    expect(UpdateService.compareVersions('v1.2.0', '1.1.9'), 1);
    expect(UpdateService.compareVersions('1.0.0', '1.0'), 0);
  });

  test('各角色只读取自己的版本与下载地址', () async {
    final server = await UpdateService.check(
      role: 'server',
      currentVersion: '1.1.0',
      fetch: (_) async => jsonEncode(manifest),
    );
    expect(server.hasUpdate, isTrue);
    expect(server.info!.version, '1.2.0');
    expect(server.info!.updateUrl, contains('/server-v1.2.0/'));
    expect(server.info!.updateUrl, isNot(contains('Client')));
    expect(server.info!.downloads['windows-x64'], contains('ET-Mirror-Server-Setup'));

    final client = await UpdateService.check(
      role: 'client',
      currentVersion: '1.1.0',
      fetch: (_) async => jsonEncode(manifest),
    );
    expect(client.hasUpdate, isFalse);
    expect(client.info!.version, '1.1.0');
  });

  test('清单不可达时按角色标签回退 GitHub Releases API，且不会串角色', () async {
    final releases = [
      {
        'tag_name': 'client-v9.9.9',
        'html_url': 'https://github.com/ETQWFD/ET-Mirror/releases/tag/client-v9.9.9',
        'body': '客户端更新',
        'draft': false,
        'prerelease': false,
        'assets': [
          {
            'name': 'ET-Mirror-Client-9.9.9-arm64-v8a.apk',
            'browser_download_url':
                'https://github.com/ETQWFD/ET-Mirror/releases/download/client-v9.9.9/ET-Mirror-Client-9.9.9-arm64-v8a.apk',
          },
        ],
      },
      {
        'tag_name': 'server-v1.2.0',
        'html_url': 'https://github.com/ETQWFD/ET-Mirror/releases/tag/server-v1.2.0',
        'body': '服务端更新',
        'draft': false,
        'prerelease': false,
        'assets': [
          {
            'name': 'ET-Mirror-Server-Setup-1.2.0-x64.exe',
            'browser_download_url':
                'https://github.com/ETQWFD/ET-Mirror/releases/download/server-v1.2.0/ET-Mirror-Server-Setup-1.2.0-x64.exe',
          },
          {
            'name': 'et-mirror-server_1.2.0_amd64.deb',
            'browser_download_url':
                'https://github.com/ETQWFD/ET-Mirror/releases/download/server-v1.2.0/et-mirror-server_1.2.0_amd64.deb',
          },
        ],
      },
    ];
    var calls = 0;
    Future<String> fetch(String url) async {
      calls++;
      if (url.contains('update.json')) {
        throw Exception('offline');
      }
      return jsonEncode(releases);
    }

    final server = await UpdateService.check(
      role: 'server',
      currentVersion: '1.1.0',
      fetch: fetch,
    );
    expect(calls, 2);
    expect(server.hasUpdate, isTrue);
    expect(server.info!.version, '1.2.0');
    expect(server.info!.releaseUrl, contains('/server-v1.2.0'));
    expect(server.info!.downloads['windows-x64'], contains('Server'));
    expect(server.info!.downloads['linux-x64-deb'], contains('server_1.2.0_amd64.deb'));

    final client = await UpdateService.check(
      role: 'client',
      currentVersion: '1.1.0',
      fetch: fetch,
    );
    expect(client.info!.version, '9.9.9');
    expect(client.info!.downloadForPlatform('android-arm64'), contains('Client'));
    expect(client.info!.updateUrl, contains('client-v9.9.9'));
  });

  test('暂不更新会记住版本', () async {
    await UpdateService.markSkipped('server', '1.2.0');
    final result = await UpdateService.check(
      role: 'server',
      currentVersion: '1.1.0',
      fetch: (_) async => jsonEncode(manifest),
    );
    expect(result.hasUpdate, isTrue);
    expect(result.skipped, isTrue);

    final client = await UpdateService.check(
      role: 'client',
      currentVersion: '1.1.0',
      fetch: (_) async => jsonEncode(manifest),
    );
    expect(client.skipped, isFalse);
  });

  test('资产文件名平台映射', () {
    expect(UpdateService.roleAssetKey('ET-Mirror-Server-1.1.0-arm64-v8a.apk'), 'android-arm64');
    expect(UpdateService.roleAssetKey('ET-Mirror-Client-1.1.0-armeabi-v7a.apk'), 'android-armv7');
    expect(UpdateService.roleAssetKey('ET-Mirror-Client-1.1.0-x86_64.apk'), 'android-x64');
    expect(UpdateService.roleAssetKey('ET-Mirror-Server-Setup-1.1.0-x64.exe'), 'windows-x64');
    expect(UpdateService.roleAssetKey('ET-Mirror-Server-1.1.0-windows-x64-portable.zip'), 'windows-x64-portable');
    expect(UpdateService.roleAssetKey('et-mirror-client-1.1.0-linux-x64.tar.gz'), 'linux-x64');
    expect(UpdateService.roleAssetKey('et-mirror-client_1.1.0_amd64.deb'), 'linux-x64-deb');
  });
}

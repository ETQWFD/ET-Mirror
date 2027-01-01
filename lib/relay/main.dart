import 'dart:async';
import 'dart:io';

import '../core/app_info.dart';
import 'relay_server.dart';

/// ET Relay 中继服务器命令行入口。
///
/// 用法：
///   et-relay-server --key <预共享密钥> [--port 45680] [--bind 0.0.0.0]
/// 环境变量：ET_RELAY_KEY、ET_RELAY_PORT、ET_RELAY_BIND
Future<void> main(List<String> argv) async {
  String? key;
  int port = int.tryParse(Platform.environment['ET_RELAY_PORT'] ?? '') ?? 45680;
  String? bind = Platform.environment['ET_RELAY_BIND'];

  for (var i = 0; i < argv.length; i++) {
    final arg = argv[i];
    if (arg == '--help' || arg == '-h') {
      stdout.writeln(_usage());
      return;
    }
    if (arg == '--key' && i + 1 < argv.length) {
      key = argv[++i];
    } else if (arg.startsWith('--key=')) {
      key = arg.substring('--key='.length);
    } else if (arg == '--port' && i + 1 < argv.length) {
      port = int.tryParse(argv[++i]) ?? port;
    } else if (arg.startsWith('--port=')) {
      port = int.tryParse(arg.substring('--port='.length)) ?? port;
    } else if (arg == '--bind' && i + 1 < argv.length) {
      bind = argv[++i];
    } else if (arg.startsWith('--bind=')) {
      bind = arg.substring('--bind='.length);
    } else if (arg == '--version' || arg == '-v') {
      stdout.writeln('ET Relay ${AppInfo.version}');
      return;
    }
  }

  final effectiveKey = key ?? Platform.environment['ET_RELAY_KEY'] ?? '';
  if (effectiveKey.trim().isEmpty) {
    stderr.writeln('错误：必须通过 --key 或环境变量 ET_RELAY_KEY 设置预共享密钥。\n');
    stderr.writeln(_usage());
    exitCode = 2;
    return;
  }
  if (effectiveKey.length < 8) {
    stderr.writeln('错误：中继 Key 至少 8 位，请使用更长的随机密钥。');
    exitCode = 2;
    return;
  }

  final server = RelayServer(
    key: effectiveKey,
    port: port,
    bindAddress: bind,
    log: (msg) {
      final now = DateTime.now().toLocal().toString().substring(0, 19);
      stdout.writeln('[$now] $msg');
    },
  );
  await server.start();
  stdout.writeln('ET Relay ${AppInfo.version} 正在运行，Ctrl+C 停止。');
  stdout.writeln('健康检查: http://<服务器地址>:$port/health');
  stdout.writeln('设备列表: http://<服务器地址>:$port/api/devices （请求头 x-et-key）');
  stdout.writeln('WebSocket: ws://<服务器地址>:$port/ws');

  Future<void> shutdown(ProcessSignal signal) async {
    stdout.writeln('收到停止信号，正在关闭中继服务器…');
    await server.stop();
    exit(0);
  }

  try {
    ProcessSignal.sigint.watch().listen(shutdown);
  } catch (_) {}
  try {
    if (!Platform.isWindows) {
      ProcessSignal.sigterm.watch().listen(shutdown);
    }
  } catch (_) {}
}

String _usage() => '''
ET Relay ${AppInfo.version} —— ET Mirror 自部署中继服务器

用法：
  et-relay-server --key <预共享密钥> [--port 45680] [--bind 0.0.0.0]

参数：
  --key, -k      必填。与 App“连接中继器”里填写的 Key 保持一致（至少 8 位）。
  --port         中继 HTTP/WebSocket 端口，默认 45680。
  --bind         监听地址，默认双栈监听（IPv4 + IPv6）；可填 0.0.0.0 或 ::。
  --version      显示版本号。
  --help, -h     显示本帮助。

环境变量：
  ET_RELAY_KEY、ET_RELAY_PORT、ET_RELAY_BIND

配套 coturn（STUN/TURN，端口 3478）请运行 packaging/relay/deploy_relay.sh 一键部署，
或参考 packaging/relay/README.md 手动配置；coturn 的 static-auth-secret 必须与 --key 相同。
''';

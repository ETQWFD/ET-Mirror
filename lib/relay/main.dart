import 'dart:async';
import 'dart:io';

import '../core/app_info.dart';
import 'relay_server.dart';

/// ET Relay 中继服务器命令行入口。
///
/// 用法：
///   et-relay-server --key <预共享密钥> [--port 45680] [--bind 0.0.0.0]
///                   [--stun-port 3478] [--tls-cert fullchain.pem --tls-key privkey.pem] [--check]
/// 环境变量：ET_RELAY_KEY、ET_RELAY_PORT、ET_RELAY_BIND、ET_RELAY_STUN_PORT、
///           ET_RELAY_TLS_CERT、ET_RELAY_TLS_KEY
Future<void> main(List<String> argv) async {
  String? key;
  int port = int.tryParse(Platform.environment['ET_RELAY_PORT'] ?? '') ?? 45680;
  int stunPort =
      int.tryParse(Platform.environment['ET_RELAY_STUN_PORT'] ?? '') ?? 3478;
  String? bind = Platform.environment['ET_RELAY_BIND'];
  String? tlsCert = Platform.environment['ET_RELAY_TLS_CERT'];
  String? tlsKey = Platform.environment['ET_RELAY_TLS_KEY'];
  var checkOnly = false;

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
    } else if (arg == '--stun-port' && i + 1 < argv.length) {
      stunPort = int.tryParse(argv[++i]) ?? stunPort;
    } else if (arg.startsWith('--stun-port=')) {
      stunPort = int.tryParse(arg.substring('--stun-port='.length)) ?? stunPort;
    } else if (arg == '--bind' && i + 1 < argv.length) {
      bind = argv[++i];
    } else if (arg.startsWith('--bind=')) {
      bind = arg.substring('--bind='.length);
    } else if (arg == '--tls-cert' && i + 1 < argv.length) {
      tlsCert = argv[++i];
    } else if (arg.startsWith('--tls-cert=')) {
      tlsCert = arg.substring('--tls-cert='.length);
    } else if (arg == '--tls-key' && i + 1 < argv.length) {
      tlsKey = argv[++i];
    } else if (arg.startsWith('--tls-key=')) {
      tlsKey = arg.substring('--tls-key='.length);
    } else if (arg == '--check') {
      checkOnly = true;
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
  if (!RegExp(r'^[\x21-\x7E]+$').hasMatch(effectiveKey)) {
    stderr.writeln('错误：中继 Key 只能包含可见 ASCII 字符（字母、数字、符号），不能包含空格、中文或换行。');
    exitCode = 2;
    return;
  }
  if (port < 1 || port > 65535) {
    stderr.writeln('错误：端口必须在 1-65535 之间。');
    exitCode = 2;
    return;
  }
  final cert = (tlsCert ?? '').trim();
  final certKey = (tlsKey ?? '').trim();
  if (cert.isNotEmpty != certKey.isNotEmpty) {
    stderr.writeln('错误：启用 TLS 时必须同时提供 --tls-cert 与 --tls-key。');
    exitCode = 2;
    return;
  }
  final useTls = cert.isNotEmpty;

  if (checkOnly) {
    // 自检：用临时端口验证监听与证书是否可用，不影响正在运行的中继服务。
    final probe = RelayServer(
      key: effectiveKey,
      port: 0,
      bindAddress: bind,
      tlsCertPath: useTls ? cert : null,
      tlsKeyPath: useTls ? certKey : null,
      stunPort: 0,
    );
    try {
      await probe.start();
      await probe.stop();
      stdout.writeln(
        'ET Relay ${AppInfo.version} 自检通过：Key 格式、${useTls ? 'TLS 证书与私钥' : '明文监听'}、WebSocket 端口监听均正常。',
      );
    } catch (e) {
      stderr.writeln('自检失败：$e');
      exitCode = 1;
    }
    return;
  }

  final server = RelayServer(
    key: effectiveKey,
    port: port,
    bindAddress: bind,
    tlsCertPath: useTls ? cert : null,
    tlsKeyPath: useTls ? certKey : null,
    stunPort: stunPort,
    log: (msg) {
      final now = DateTime.now().toLocal().toString().substring(0, 19);
      stdout.writeln('[$now] $msg');
    },
  );
  await server.start();
  final scheme = useTls ? 'https' : 'http';
  final wsScheme = useTls ? 'wss' : 'ws';
  stdout.writeln('ET Relay ${AppInfo.version} 正在运行，Ctrl+C 停止。');
  stdout.writeln('健康检查: $scheme://<服务器地址>:$port/health');
  stdout.writeln('设备列表: $scheme://<服务器地址>:$port/api/devices （请求头 x-et-key）');
  stdout.writeln('WebSocket: $wsScheme://<服务器地址>:$port/ws');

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
                  [--stun-port 3478] [--tls-cert fullchain.pem --tls-key privkey.pem] [--check]

参数：
  --key, -k        必填。与 App“连接中继器”里填写的 Key 保持一致（至少 8 位可见 ASCII 字符）。
  --port           中继 HTTP/WebSocket 端口，默认 45680。
  --stun-port      内置 STUN 端口，默认 3478；填 0 关闭（被 coturn 占用时自动跳过）。
  --bind           监听地址，默认双栈监听（IPv4 + IPv6）；可填 0.0.0.0 或 ::。
  --tls-cert       PEM 证书链（如 Let's Encrypt fullchain.pem）；填写后直接提供 HTTPS/WSS。
  --tls-key        证书私钥（privkey.pem）；必须与 --tls-cert 同时提供。
  --check          只做配置与监听自检（使用临时端口），通过后退出。
  --version        显示版本号。
  --help, -h       显示本帮助。

环境变量：
  ET_RELAY_KEY、ET_RELAY_PORT、ET_RELAY_BIND、ET_RELAY_STUN_PORT、ET_RELAY_TLS_CERT、ET_RELAY_TLS_KEY

配套 coturn（STUN/TURN，端口 3478）请运行 packaging/relay/deploy_relay.sh 一键部署，
或参考 packaging/relay/README.md 手动配置；coturn 的 static-auth-secret 必须与 --key 相同。
''';

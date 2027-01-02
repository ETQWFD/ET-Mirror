import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app/role_icon.dart';
import '../app/theme.dart';
import '../core/app_info.dart';
import '../core/local_info.dart';
import 'relay_server.dart';

/// ET Relay 手机端入口：把手机作为自部署中继服务器（ID 服务器 + 信令中继）。
class RelayApp extends StatelessWidget {
  const RelayApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '${AppInfo.brand} · ET Relay 中继端',
      debugShowCheckedModeBanner: false,
      theme: buildEtTheme(),
      home: const RelayPage(),
    );
  }
}

class RelayPage extends StatefulWidget {
  const RelayPage({super.key});

  @override
  State<RelayPage> createState() => _RelayPageState();
}

class _RelayPageState extends State<RelayPage> {
  static const MethodChannel _channel = MethodChannel('etmirror/relay_service');

  final TextEditingController _key = TextEditingController();
  final TextEditingController _port = TextEditingController(text: '45680');
  SharedPreferences? _prefs;
  RelayServer? _server;
  Timer? _tick;
  bool _running = false;
  bool _starting = false;
  bool _autoStart = true;
  bool _showKey = false;
  String? _error;
  String _ip = '127.0.0.1';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      _prefs = await SharedPreferences.getInstance();
    } catch (_) {
      _prefs = null;
    }
    final savedKey = _prefs?.getString('relay_host_key') ?? '';
    final savedPort = _prefs?.getInt('relay_host_port') ?? 45680;
    _autoStart = _prefs?.getBool('relay_host_autostart') ?? true;
    if (!mounted) return;
    setState(() {
      _key.text = savedKey;
      _port.text = '$savedPort';
    });
    final ip = await LocalInfo.primaryIp();
    if (mounted) setState(() => _ip = ip);
    if (_autoStart && savedKey.trim().length >= 8) {
      unawaited(_start());
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    final server = _server;
    _server = null;
    if (server != null) {
      unawaited(server.stop().then((_) => _notifyService(false)));
    }
    _key.dispose();
    _port.dispose();
    super.dispose();
  }

  Future<void> _notifyService(bool start) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod(start ? 'start' : 'stop');
    } catch (_) {}
  }

  void _generateKey() {
    final random = Random.secure();
    final key = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    setState(() {
      _key.text = key;
      _error = null;
    });
  }

  Future<void> _start() async {
    if (_starting || _running) return;
    final key = _key.text.trim();
    final port = int.tryParse(_port.text.trim()) ?? 0;
    if (key.length < 8) {
      setState(() => _error = 'Key 至少需要 8 位（建议点击右侧随机生成）');
      return;
    }
    if (!RegExp(r'^[\x21-\x7E]+$').hasMatch(key)) {
      setState(() => _error = 'Key 只能包含英文字母、数字和常用符号，不能包含空格或中文');
      return;
    }
    if (port < 1 || port > 65535) {
      setState(() => _error = '端口必须在 1-65535 之间');
      return;
    }
    setState(() {
      _starting = true;
      _error = null;
    });
    final server = RelayServer(
      key: key,
      port: port,
      log: (msg) {
        debugPrint('ET Relay: $msg');
      },
    );
    try {
      await server.start();
      if (!mounted) {
        await server.stop();
        return;
      }
      _server = server;
      await _prefs?.setString('relay_host_key', key);
      await _prefs?.setInt('relay_host_port', port);
      await _prefs?.setBool('relay_host_autostart', _autoStart);
      await _notifyService(true);
      _tick?.cancel();
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
      setState(() {
        _running = true;
        _starting = false;
      });
    } catch (e) {
      try {
        await server.stop();
      } catch (_) {}
      if (mounted) {
        setState(() {
          _starting = false;
          _error = '启动失败：$e（请检查端口 $port 是否被其他应用占用）';
        });
      }
    }
  }

  Future<void> _stop() async {
    _tick?.cancel();
    _tick = null;
    final server = _server;
    _server = null;
    try {
      await server?.stop();
    } catch (_) {}
    await _notifyService(false);
    if (mounted) {
      setState(() {
        _running = false;
        _starting = false;
      });
    }
  }

  Future<void> _setAutoStart(bool value) async {
    setState(() => _autoStart = value);
    await _prefs?.setBool('relay_host_autostart', value);
  }

  Map<String, String> get _appConfig {
    final key = _key.text.trim();
    final port = int.tryParse(_port.text.trim()) ?? 45680;
    final host = _ip;
    return {
      'ID 服务器': '$host:$port',
      '中继服务器': '$host:$port',
      'API 服务器': 'http://$host:$port',
      'Key': key,
    };
  }

  Future<void> _copyConfig() async {
    final cfg = _appConfig;
    final text = cfg.entries.map((e) => '${e.key}：${e.value}').join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制中继配置：粘贴到服务端/客户端的“设置 → 连接中继器”')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final server = _server;
    final port = server?.portInUse ??
        (int.tryParse(_port.text.trim()) ?? 45680);
    final config = _appConfig;
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 26),
          children: [
            Row(
              children: [
                const ByEtBadge(),
                const SizedBox(width: 10),
                const RoleIcon(role: 'relay', size: 26),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'ET Relay 中继端',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: _running
                        ? const Color(0x1F2E7D32)
                        : EtColors.surface,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: _running
                          ? const Color(0xFF43A047)
                          : EtColors.border,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.circle,
                        size: 8,
                        color: _running
                            ? const Color(0xFF43A047)
                            : EtColors.muted,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        _running ? '运行中' : '已停止',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: _running
                              ? const Color(0xFF2E7D32)
                              : EtColors.muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            _Card(
              title: '中继配置',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    '把手机作为自部署中继服务器：同时提供 ID 服务器、WebSocket 信令中继与设备目录。'
                    '服务端和客户端填写同一份配置后，即可跨网络/跨洲远程观看。',
                    style: TextStyle(
                      color: EtColors.muted,
                      fontSize: 12.5,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _key,
                    enabled: !_running,
                    obscureText: !_showKey,
                    decoration: InputDecoration(
                      labelText: '预共享 Key（至少 8 位）',
                      hintText: '服务端、客户端、中继端必须完全一致',
                      suffixIcon: IconButton(
                        tooltip: _showKey ? '隐藏 Key' : '显示 Key',
                        onPressed: () => setState(() => _showKey = !_showKey),
                        icon: Icon(
                          _showKey
                              ? Symbols.visibility_off_rounded
                              : Symbols.visibility_rounded,
                          size: 20,
                        ),
                      ),
                    ),
                    onChanged: (_) => setState(() => _error = null),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _port,
                          enabled: !_running,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '信令端口',
                            hintText: '45680',
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      EtOutlinedButton(
                        label: '随机生成 Key',
                        icon: Symbols.key_rounded,
                        onPressed: _running ? null : _generateKey,
                      ),
                    ],
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0x1FFF5252),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        _error!,
                        style: const TextStyle(
                          color: Color(0xFFC62828),
                          fontSize: 12.5,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: _running
                            ? EtDangerButton(
                                label: '停止中继',
                                icon: Symbols.stop_circle_rounded,
                                onPressed: _stop,
                              )
                            : EtPrimaryButton(
                                label: _starting ? '正在启动…' : '启动中继服务',
                                icon: Symbols.play_circle_rounded,
                                onPressed: _starting ? null : _start,
                              ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text(
                      '打开应用时自动启动中继',
                      style: TextStyle(fontSize: 13.5),
                    ),
                    value: _autoStart,
                    onChanged: _running ? null : _setAutoStart,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            _Card(
              title: '运行状态',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      _StatTile(
                        label: '在线服务端',
                        value: '${server?.onlineDeviceCount ?? 0}',
                      ),
                      _StatTile(
                        label: '活跃会话',
                        value: '${server?.activeSessionCount ?? 0}',
                      ),
                      _StatTile(
                        label: '监听端口',
                        value: _running ? '$port' : '—',
                      ),
                      _StatTile(
                        label: '内置 STUN',
                        value: !_running
                            ? '—'
                            : (server?.stunRunning == true
                                  ? 'UDP ${server!.stunPortInUse}'
                                  : '由 coturn 提供'),
                      ),
                    ],
                  ),
                  if (_running) ...[
                    const SizedBox(height: 10),
                    Text(
                      '本机地址：$_ip:$port · 健康检查：http://$_ip:$port/health',
                      style: const TextStyle(
                        color: EtColors.muted,
                        fontSize: 12,
                        height: 1.4,
                      ),
                    ),
                    if (_ip == '127.0.0.1' || _ip.startsWith('10.') || _ip.startsWith('192.168.') || _ip.startsWith('172.'))
                      const Padding(
                        padding: EdgeInsets.only(top: 4),
                        child: Text(
                          '提示：当前是局域网地址。跨公网/跨洲使用请把手机接入拥有公网 IPv4/IPv6 的网络，'
                          '或在路由器上做端口映射（TCP 45680、UDP 3478、UDP 49160-49200），'
                          '并把下方配置里的主机地址改为你的公网 IP 或域名。',
                          style: TextStyle(
                            color: EtColors.muted,
                            fontSize: 12,
                            height: 1.45,
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
            _Card(
              title: 'App 服务端 / 客户端填写这份配置',
              trailing: TextButton.icon(
                onPressed: _copyConfig,
                icon: const Icon(Icons.copy_rounded, size: 16),
                label: const Text('复制'),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final entry in config.entries)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 86,
                            child: Text(
                              entry.key,
                              style: const TextStyle(
                                fontSize: 12.5,
                                color: EtColors.muted,
                              ),
                            ),
                          ),
                          Expanded(
                            child: SelectableText(
                              entry.value.isEmpty ? '（未填写）' : entry.value,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  const Text(
                    '在服务端和客户端打开：设置 → 连接中继器，填入以上四项并保存。'
                    '启用 UDP 打洞后可直连；关闭 WebRTC P2P 则强制走 TURN 中继。'
                    '跨公网/跨洲部署需要公网可达地址并放行 TCP 45680、TCP/UDP 3478、UDP 49160-49200。',
                    style: TextStyle(
                      color: EtColors.muted,
                      fontSize: 12,
                      height: 1.45,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.title, required this.child, this.trailing});

  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: EtColors.card,
        borderRadius: BorderRadius.circular(EtDims.radius),
        border: Border.all(color: EtColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 126),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: EtColors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: EtColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: const TextStyle(fontSize: 11.5, color: EtColors.muted),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

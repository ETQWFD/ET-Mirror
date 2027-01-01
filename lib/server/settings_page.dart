import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../app/license_page.dart';
import '../app/relay_ui.dart';
import '../app/role_icon.dart';
import '../app/theme.dart';
import '../app/update_ui.dart';
import '../core/app_info.dart';
import '../core/relay_host.dart';
import '../core/update_service.dart';
import 'server_controller.dart';

/// 服务端设置页：房间名、设备信息、Android 后台保活入口、关于。
class ServerSettingsPage extends ConsumerStatefulWidget {
  const ServerSettingsPage({super.key});

  @override
  ConsumerState<ServerSettingsPage> createState() => _ServerSettingsPageState();
}

class _ServerSettingsPageState extends ConsumerState<ServerSettingsPage>
    with WidgetsBindingObserver {
  final TextEditingController _nameController = TextEditingController();
  bool _batteryOk = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = ref.read(serverControllerProvider);
    _nameController.text = state.roomName;
    if (Platform.isAndroid) {
      _refreshBattery();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _nameController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    // 从系统白名单页面返回后刷新状态
    if (lifecycle == AppLifecycleState.resumed && Platform.isAndroid) {
      _refreshBattery();
    }
  }

  Future<void> _refreshBattery() async {
    final ok =
        await ref.read(serverControllerProvider.notifier).checkBatteryWhitelist();
    if (mounted) setState(() => _batteryOk = ok);
  }

  Future<void> _openRelaySettings() async {
    final controller = ref.read(serverControllerProvider.notifier);
    final current = ref.read(serverControllerProvider);
    final result = await showRelaySettingsDialog(
      context,
      initial: current.relayConfig,
      role: 'server',
      deviceId: current.relayDeviceId,
    );
    if (!mounted || result == null) return;
    await controller.updateRelayConfig(result);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(result.isConfigured
          ? '中继配置已保存并立即生效，正在连接中继服务器…'
          : '已清除中继配置，当前仅支持局域网直连'),
    ));
  }

  String _relayStatus(ServerState state) {
    if (!state.relayConfig.isConfigured) return '未配置（仅局域网直连）';
    switch (state.relayPhase) {
      case RelayHostPhase.disabled:
        return '未连接中继服务器';
      case RelayHostPhase.connecting:
        return '正在连接中继服务器…';
      case RelayHostPhase.online:
        return '已连接中继服务器 · 远程 ID ${state.relayDeviceId}';
      case RelayHostPhase.error:
        return state.relayError ?? '连接中继服务器失败，正在自动重试…';
    }
  }

  Color _relayColor(ServerState state) {
    if (!state.relayConfig.isConfigured) return EtColors.muted;
    switch (state.relayPhase) {
      case RelayHostPhase.online:
        return EtColors.success;
      case RelayHostPhase.connecting:
      case RelayHostPhase.disabled:
        return EtColors.warn;
      case RelayHostPhase.error:
        return EtColors.danger;
    }
  }

  Future<void> _save() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('请输入房间名')));
      return;
    }
    await ref.read(serverControllerProvider.notifier).updateRoomName(name);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('已保存')));
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(serverControllerProvider);
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 18, 24, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const ByEtBadge(),
                  const SizedBox(width: 12),
                  const Text(
                    '设置',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                  ),
                  const Spacer(),
                  EtOutlinedButton(
                    label: '返回',
                    icon: Symbols.arrow_back_rounded,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              Expanded(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 680),
                    child: ListView(
                      children: [
                        _Section(
                          title: '房间名',
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              TextField(
                                controller: _nameController,
                                maxLength: 24,
                                maxLines: 1,
                                decoration: const InputDecoration(
                                  hintText: '输入房间名',
                                  counterText: '',
                                ),
                                onSubmitted: (_) => _save(),
                              ),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  EtPrimaryButton(
                                    label: '保存',
                                    icon: Symbols.save_rounded,
                                    onPressed: _save,
                                  ),
                                  const SizedBox(width: 14),
                                  const Expanded(
                                    child: Text(
                                      '保存后客户端重新扫描即可看到新名字。',
                                      style: TextStyle(
                                        color: EtColors.muted,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        _Section(
                          title: '连接中继器',
                          child: RelayConfigPanel(
                            role: 'server',
                            config: state.relayConfig,
                            statusText: _relayStatus(state),
                            statusColor: _relayColor(state),
                            detailText: state.relayConfig.isConfigured
                                ? '远程 ID：${state.relayDeviceId}（远程客户端在列表中选择本机或填写此 ID）'
                                : null,
                            onConfigure: _openRelaySettings,
                          ),
                        ),
                        const SizedBox(height: 16),
                        _Section(
                          title: '设备信息',
                          child: Column(
                            children: [
                              _KeyValue(label: '房间 ID', value: state.id),
                              const SizedBox(height: 10),
                              _KeyValue(
                                label: '本机地址',
                                value: '${state.localIp}:${state.wsPort}',
                              ),
                              const SizedBox(height: 10),
                              _KeyValue(label: 'UDP 发现端口', value: '45678'),
                              const SizedBox(height: 10),
                              const _KeyValue(
                                label: '版本',
                                value: 'v${AppInfo.version}（服务端）',
                              ),
                            ],
                          ),
                        ),
                        if (Platform.isAndroid) ...[
                          const SizedBox(height: 16),
                          _Section(
                            title: '后台保活',
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '加入电池优化白名单并允许自启动，减少共享时被系统清理。',
                                  style: const TextStyle(
                                    color: EtColors.muted,
                                    fontSize: 13,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                _KeyValue(
                                  label: '电池优化',
                                  value: _batteryOk ? '已加入白名单' : '未加入白名单',
                                ),
                                const SizedBox(height: 14),
                                Wrap(
                                  spacing: 12,
                                  runSpacing: 12,
                                  children: [
                                    EtOutlinedButton(
                                      label: '电池白名单',
                                      icon: Symbols.battery_full_rounded,
                                      onPressed: () async {
                                        await ref
                                            .read(serverControllerProvider
                                                .notifier)
                                            .requestBatteryWhitelist();
                                        await Future<void>.delayed(
                                            const Duration(seconds: 2));
                                        await _refreshBattery();
                                      },
                                    ),
                                    EtOutlinedButton(
                                      label: '自启动设置',
                                      icon: Symbols.restart_alt_rounded,
                                      onPressed: () => ref
                                          .read(serverControllerProvider.notifier)
                                          .openAutoStartSettings(),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        _Section(
                          title: '关于',
                          child: Row(
                            children: [
                              const RoleIcon(role: 'server', size: 36),
                              const SizedBox(width: 14),
                              const Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'ET Mirror 服务端',
                                      style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    SizedBox(height: 4),
                                    Text(
                                      '局域网 / 中继远程实时投屏 · 版本 ${AppInfo.version}',
                                      style: TextStyle(
                                        color: EtColors.muted,
                                        fontSize: 13,
                                      ),
                                    ),
                                    SizedBox(height: 4),
                                    Text(
                                      '${AppInfo.brand} 出品 · ${AppInfo.copyright}',
                                      style: TextStyle(
                                        color: EtColors.muted,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const ByEtBadge(),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        _Section(
                          title: '版本与更新',
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const _KeyValue(
                                label: '当前版本',
                                value: 'v${AppInfo.version}（服务端）',
                              ),
                              const SizedBox(height: 10),
                              const _KeyValue(
                                label: '更新来源',
                                value: 'ETOS 官方 GitHub 仓库',
                              ),
                              const SizedBox(height: 10),
                              const _KeyValue(
                                label: '更新对象',
                                value: '仅更新服务端（不会更新成客户端）',
                              ),
                              const SizedBox(height: 14),
                              Row(
                                children: [
                                  EtPrimaryButton(
                                    label: '检查更新',
                                    icon: Symbols.system_update_rounded,
                                    onPressed: () => UpdateUi.manualCheck(
                                      context,
                                      role: 'server',
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  const Expanded(
                                    child: Text(
                                      '有新版本时可选择“暂不更新”保持当前版本，或“立即更新”跳转到本软件 GitHub 仓库下载服务端新版本。',
                                      style: TextStyle(
                                        color: EtColors.muted,
                                        fontSize: 13,
                                        height: 1.5,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        _Section(
                          title: '许可协议与免责声明',
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                '使用本软件即表示您已阅读并同意《ET Mirror 软件许可协议与免责声明》：软件按“现状”提供，官方不对使用或无法使用本软件造成的任何损失承担责任。',
                                style: TextStyle(
                                  color: EtColors.muted,
                                  fontSize: 13,
                                  height: 1.6,
                                ),
                              ),
                              const SizedBox(height: 14),
                              Wrap(
                                spacing: 12,
                                runSpacing: 12,
                                children: [
                                  EtOutlinedButton(
                                    label: '查看许可协议',
                                    icon: Symbols.description_rounded,
                                    onPressed: () =>
                                        openLicensePage(context, 'server'),
                                  ),
                                  EtOutlinedButton(
                                    label: '打开 GitHub 仓库',
                                    icon: Symbols.open_in_new_rounded,
                                    onPressed: () => UpdateService.openUrl(
                                        AppInfo.repoUrl),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return EtCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: EtColors.text,
            ),
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }
}

class _KeyValue extends StatelessWidget {
  const _KeyValue({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(color: EtColors.muted, fontSize: 13),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w500,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../app/role_icon.dart';
import '../app/theme.dart';
import '../app/update_ui.dart';
import '../core/app_info.dart';
import '../core/protocol.dart';
import '../core/relay_host.dart';
import '../desktop/desktop_shell.dart';
import 'mirror_server.dart';
import 'server_controller.dart';
import 'settings_page.dart';

final GlobalKey<NavigatorState> serverNavigatorKey = GlobalKey<NavigatorState>();

class ServerApp extends StatelessWidget {
  const ServerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: AppInfo.windowTitle('server'),
      debugShowCheckedModeBanner: false,
      theme: buildEtTheme(),
      navigatorKey: serverNavigatorKey,
      home: const ServerPage(),
    );
  }
}

class ServerPage extends ConsumerStatefulWidget {
  const ServerPage({
    super.key,
    this.enableDesktopShell = true,
    this.autoCheckUpdate = true,
  });

  /// 测试环境下可关闭窗口/托盘初始化与自动更新检查。
  final bool enableDesktopShell;
  final bool autoCheckUpdate;

  @override
  ConsumerState<ServerPage> createState() => _ServerPageState();
}

class _ServerPageState extends ConsumerState<ServerPage> {
  DesktopShell? _shell;

  @override
  void initState() {
    super.initState();
    if (!Platform.isAndroid && widget.enableDesktopShell) {
      _shell = DesktopShell(
        title: AppInfo.windowTitle('server'),
        navigatorKey: serverNavigatorKey,
        role: 'server',
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _shell!.init();
        _shell!.setStatus('等待开始监控');
      });
    }
    // 启动后自动检查更新：只看服务端自己的版本，无更新/已跳过时不打扰
    if (widget.autoCheckUpdate) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        Future<void>.delayed(const Duration(seconds: 4), () {
          if (mounted) unawaited(UpdateUi.autoCheck(context, role: 'server'));
        });
      });
    }
  }

  String _shellStatus(ServerState s) {
    switch (s.phase) {
      case ServerPhase.starting:
        return '正在启动实时监控';
      case ServerPhase.sharing:
        return s.connectedCount > 0
            ? '实时监控中 · 投屏 ${s.connectedCount} 台'
            : '实时监控中';
      case ServerPhase.standby:
        return '等待开始监控';
    }
  }

  Future<void> _showPairDialog(PairPrompt prompt) async {
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('配对请求'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _InfoRow(label: '来源设备', value: prompt.device),
            const SizedBox(height: 10),
            _InfoRow(label: '配对码', value: prompt.code),
            const SizedBox(height: 10),
            _InfoRow(label: '来源地址', value: prompt.ip),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('拒绝'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认'),
          ),
        ],
      ),
    );
    ref.read(serverControllerProvider.notifier).resolvePrompt(ok == true);
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const ServerSettingsPage()),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<ServerState>(serverControllerProvider, (prev, next) {
      _shell?.setStatus(_shellStatus(next));
      final prompt = next.prompt;
      if (prompt != null && !identical(prev?.prompt, prompt)) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _showPairDialog(prompt));
        // 配对请求来自 WebSocket 异步回调：主动请求一帧，避免窗口空闲时
        // 后帧回调迟迟不执行、局域网确认框延迟弹出的问题。
        WidgetsBinding.instance.scheduleFrame();
      }
      final notice = next.notice;
      if (notice != null && notice.isNotEmpty && notice != prev?.notice) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(notice)));
          ref.read(serverControllerProvider.notifier).clearNotice();
        });
        WidgetsBinding.instance.scheduleFrame();
      }
    });

    final state = ref.watch(serverControllerProvider);
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 18, 24, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _ServerHeader(state: state, onSettings: _openSettings),
              const SizedBox(height: 18),
              Expanded(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1000),
                    child: _ServerBody(state: state),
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

class _ServerHeader extends StatelessWidget {
  const _ServerHeader({required this.state, required this.onSettings});

  final ServerState state;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final settings = EtOutlinedButton(
      label: '设置',
      icon: Symbols.settings_rounded,
      onPressed: onSettings,
      compact: true,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 640;
        const rolePill = _RolePill();
        if (!compact) {
          return Row(
            children: [
              const ByEtBadge(),
              const SizedBox(width: 12),
              const RoleIcon(role: 'server', size: 26),
              const SizedBox(width: 8),
              const Text(
                'ET Mirror',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
              const SizedBox(width: 8),
              rolePill,
              const Spacer(),
              _ServerStatusChip(state: state),
              const SizedBox(width: 16),
              settings,
            ],
          );
        }
        // 手机窄屏：标题单独一行，状态与设置放第二行，避免头部被裁切。
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const ByEtBadge(),
                const SizedBox(width: 10),
                const RoleIcon(role: 'server', size: 24),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'ET Mirror',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(width: 8),
                rolePill,
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(child: _ServerStatusChip(state: state)),
                const SizedBox(width: 8),
                settings,
              ],
            ),
          ],
        );
      },
    );
  }
}

class _RolePill extends StatelessWidget {
  const _RolePill();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: EtColors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: EtColors.border),
      ),
      child: const Text(
        '服务端',
        style: TextStyle(fontSize: 12, color: EtColors.muted),
      ),
    );
  }
}

class _ServerStatusChip extends StatelessWidget {
  const _ServerStatusChip({required this.state});

  final ServerState state;

  @override
  Widget build(BuildContext context) {
    if (state.phase == ServerPhase.starting) {
      return const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 12,
            height: 12,
            child: CircularProgressIndicator(strokeWidth: 2, color: EtColors.warn),
          ),
          SizedBox(width: 8),
          Flexible(
            child: Text(
              '正在启动实时监控',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 14),
            ),
          ),
        ],
      );
    }
    if (state.isSharing) {
      return StatusDot(
        color: EtColors.success,
        label: state.connectedCount > 0
            ? '实时监控中 · 投屏 ${state.connectedCount} 台'
            : '实时监控中',
      );
    }
    return const StatusDot(color: EtColors.muted, label: '等待开始监控');
  }
}

class _ServerBody extends StatelessWidget {
  const _ServerBody({required this.state});

  final ServerState state;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final qr = _QrPanel(state: state);
        final info = _InfoPanel(state: state);
        if (constraints.maxWidth >= 800) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 5, child: qr),
              const SizedBox(width: 20),
              Expanded(flex: 6, child: info),
            ],
          );
        }
        return ListView(
          children: [
            qr,
            const SizedBox(height: 16),
            info,
          ],
        );
      },
    );
  }
}

class _QrPanel extends ConsumerWidget {
  const _QrPanel({required this.state});

  final ServerState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qrText = PairQr(
      id: state.id,
      ip: state.localIp,
      port: state.wsPort,
      code: state.pairCode,
    ).toUriString();

    return EtCard(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Row(
            children: [
              Icon(Symbols.qr_code_2_rounded, size: 20, color: EtColors.muted),
              SizedBox(width: 8),
              Text(
                '扫码配对',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: 18),
          LayoutBuilder(
            builder: (context, constraints) {
              // 手机窄屏自适应二维码尺寸，避免固定 248px 撑破卡片
              final available = constraints.maxWidth.isFinite
                  ? constraints.maxWidth
                  : 248.0;
              final qrBox = (available - 4).clamp(160.0, 248.0);
              final qrInner = qrBox - 20;
              return Container(
                width: qrBox,
                height: qrBox,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(EtDims.radius),
                ),
                child: state.ready
                    ? QrImageView(
                        data: qrText,
                        size: qrInner,
                        version: QrVersions.auto,
                        backgroundColor: Colors.white,
                        eyeStyle: const QrEyeStyle(
                          eyeShape: QrEyeShape.square,
                          color: Color(0xFF0D1117),
                        ),
                        dataModuleStyle: const QrDataModuleStyle(
                          dataModuleShape: QrDataModuleShape.square,
                          color: Color(0xFF0D1117),
                        ),
                      )
                    : const Center(
                        child: CircularProgressIndicator(
                          color: EtColors.primary,
                          strokeWidth: 2,
                        ),
                      ),
              );
            },
          ),
          const SizedBox(height: 18),
          Text(
            state.pairCode,
            style: const TextStyle(
              fontSize: 42,
              fontWeight: FontWeight.w700,
              letterSpacing: 12,
              height: 1.0,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            '配对码',
            style: TextStyle(color: EtColors.muted, fontSize: 13),
          ),
          const SizedBox(height: 18),
          EtOutlinedButton(
            label: '刷新配对码',
            icon: Symbols.refresh_rounded,
            onPressed: state.ready
                ? () => ref.read(serverControllerProvider.notifier).refreshCode()
                : null,
          ),
        ],
      ),
    );
  }
}

class _InfoPanel extends ConsumerWidget {
  const _InfoPanel({required this.state});

  final ServerState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(serverControllerProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (state.firewallBlocked) ...[
          _FirewallCard(onFix: controller.fixWindowsFirewall),
          const SizedBox(height: 16),
        ],
        EtCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _InfoRow(label: '房间名', value: state.roomName),
              const SizedBox(height: 12),
              _InfoRow(label: '本机地址', value: '${state.localIp}:${state.wsPort}'),
              if (state.relayConfig.isConfigured) ...[
                const SizedBox(height: 12),
                _InfoRow(
                  label: '中继状态',
                  value: state.relayPhase == RelayHostPhase.online
                      ? '已连接 · 远程 ID ${state.relayDeviceId}'
                      : state.relayPhase == RelayHostPhase.error
                          ? '连接失败（自动重试中）'
                          : '正在连接中继服务器…',
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  const Text(
                    '状态',
                    style: TextStyle(color: EtColors.muted, fontSize: 13),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: _PhaseIndicator(state: state),
                    ),
                  ),
                ],
              ),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Divider(height: 1),
              ),
              LayoutBuilder(
                builder: (context, constraints) {
                  final compact = constraints.maxWidth < 340;
                  final countRow = Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        '${state.connectedCount}',
                        style: const TextStyle(
                          fontSize: 40,
                          fontWeight: FontWeight.w700,
                          height: 1.0,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(width: 6),
                      const Padding(
                        padding: EdgeInsets.only(bottom: 4),
                        child: Text(
                          '台设备',
                          style: TextStyle(color: EtColors.muted, fontSize: 13),
                        ),
                      ),
                    ],
                  );
                  final action = _MonitorButton(state: state, controller: controller);
                  if (compact) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            const Text(
                              '当前连接数',
                              style: TextStyle(
                                color: EtColors.muted,
                                fontSize: 13,
                              ),
                            ),
                            const Spacer(),
                            countRow,
                          ],
                        ),
                        const SizedBox(height: 12),
                        Align(alignment: Alignment.centerRight, child: action),
                      ],
                    );
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      const Text(
                        '当前连接数',
                        style: TextStyle(color: EtColors.muted, fontSize: 13),
                      ),
                      const SizedBox(width: 12),
                      countRow,
                      const Spacer(),
                      action,
                    ],
                  );
                },
              ),
              if (state.viewers.isNotEmpty) ...[
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: state.viewers
                      .map((name) => _ViewerChip(name: name))
                      .toList(),
                ),
              ],
              if (state.error != null) ...[
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: EtColors.danger.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(EtDims.radius),
                    border: Border.all(color: EtColors.danger.withValues(alpha: 0.5)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Symbols.error_rounded,
                          size: 18, color: EtColors.danger),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          state.error!,
                          style: const TextStyle(color: EtColors.danger, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            '启动后自动实时监控并持续同步屏幕与实时声音；客户端输入正确配对码即可直接观看（一次配对永久免输入），全部断开后仍保持监控。',
            style: TextStyle(color: EtColors.muted, fontSize: 13, height: 1.5),
          ),
        ),
      ],
    );
  }
}

/// 实时监控操作按钮：未开始/未授权时显示“开始监控”，监控中显示“停止监控”。
class _MonitorButton extends StatelessWidget {
  const _MonitorButton({required this.state, required this.controller});

  final ServerState state;
  final ServerController controller;

  @override
  Widget build(BuildContext context) {
    if (state.phase == ServerPhase.starting) {
      return const EtOutlinedButton(
        label: '启动中…',
        icon: Symbols.sensors_rounded,
        onPressed: null,
        compact: true,
      );
    }
    if (state.isSharing) {
      return EtDangerButton(
        label: '停止监控',
        icon: Symbols.stop_circle_rounded,
        compact: true,
        onPressed: () => controller.stopSharing(),
      );
    }
    return EtPrimaryButton(
      label: '开始监控',
      icon: Symbols.sensors_rounded,
      onPressed: () => controller.startMonitoring(),
    );
  }
}

class _FirewallCard extends StatelessWidget {
  const _FirewallCard({required this.onFix});

  final VoidCallback onFix;

  @override
  Widget build(BuildContext context) {
    final warn = EtColors.warn;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: warn.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(EtDims.radius),
        border: Border.all(color: warn.withValues(alpha: 0.55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Symbols.shield_rounded, size: 20, color: warn),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Windows 防火墙可能拦截客户端连接',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            '客户端能看到本机却连接超时，通常是 Windows 防火墙未放行 TCP 45679。点击下方按钮并在系统提示中点击“是”，即可放行端口。',
            style: TextStyle(color: EtColors.muted, fontSize: 13, height: 1.5),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: EtPrimaryButton(
              label: '一键放行端口',
              icon: Symbols.shield_rounded,
              onPressed: onFix,
            ),
          ),
        ],
      ),
    );
  }
}

class _PhaseIndicator extends StatelessWidget {
  const _PhaseIndicator({required this.state});

  final ServerState state;

  @override
  Widget build(BuildContext context) {
    return _ServerStatusChip(state: state);
  }
}

class _ViewerChip extends StatelessWidget {
  const _ViewerChip({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: EtColors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: EtColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Symbols.devices_rounded, size: 16, color: EtColors.muted),
          const SizedBox(width: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220),
            child: Text(
              name,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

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
            overflow: TextOverflow.ellipsis,
            maxLines: 2,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../app/role_icon.dart';
import '../app/theme.dart';
import '../app/update_ui.dart';
import '../core/app_info.dart';
import '../core/protocol.dart';
import '../core/relay_config.dart';
import '../core/video_quality.dart';
import '../desktop/desktop_shell.dart';
import 'client_controller.dart';
import 'client_settings_page.dart';
import 'mirror_client.dart';
import 'scan_page.dart';

final GlobalKey<NavigatorState> clientNavigatorKey = GlobalKey<NavigatorState>();

class ClientApp extends StatelessWidget {
  const ClientApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: AppInfo.windowTitle('client'),
      debugShowCheckedModeBanner: false,
      theme: buildEtTheme(),
      navigatorKey: clientNavigatorKey,
      home: const ClientPage(),
    );
  }
}

class ClientPage extends ConsumerStatefulWidget {
  const ClientPage({
    super.key,
    this.enableDesktopShell = true,
    this.autoCheckUpdate = true,
  });

  /// 测试环境下可关闭窗口/托盘初始化与自动更新检查。
  final bool enableDesktopShell;
  final bool autoCheckUpdate;

  @override
  ConsumerState<ClientPage> createState() => _ClientPageState();
}

class _ClientPageState extends ConsumerState<ClientPage> {
  DesktopShell? _shell;
  final Map<String, FocusNode> _roomFocus = {};
  final GlobalKey<_PlayerViewState> _playerKey = GlobalKey<_PlayerViewState>();

  @override
  void initState() {
    super.initState();
    if (!Platform.isAndroid && widget.enableDesktopShell) {
      _shell = DesktopShell(
        title: AppInfo.windowTitle('client'),
        navigatorKey: clientNavigatorKey,
        role: 'client',
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _shell!.init();
        _shell!.setStatus('等待连接');
      });
    }
    // 启动后自动检查更新：只看客户端自己的版本，无更新/已跳过时不打扰
    if (widget.autoCheckUpdate) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // 自动检查更新延后到 10 秒：避开启动/首次配对的高峰，不抢网络
        Future<void>.delayed(const Duration(seconds: 10), () {
          if (mounted) unawaited(UpdateUi.autoCheck(context, role: 'client'));
        });
      });
    }
  }

  @override
  void dispose() {
    for (final node in _roomFocus.values) {
      node.dispose();
    }
    super.dispose();
  }

  FocusNode _focusFor(ServerInfo info) =>
      _roomFocus.putIfAbsent(info.id, () => FocusNode(debugLabel: 'room-${info.id}'));

  String _shellStatus(ClientState s) {
    if (s.streaming) return '实时投屏中';
    if (s.busy) return s.phase == ClientPhase.pairing ? '正在验证配对授权' : '正在连接';
    if (s.phase == ClientPhase.failed) return '连接失败';
    return '等待连接';
  }

  void _handleBack() {
    final state = ref.read(clientControllerProvider);
    if (state.streaming) {
      // 手机播放页：返回键呼出/收起“遥控器”控制面板，而不是直接断开投屏。
      final handled = _playerKey.currentState?.handleBack() ?? false;
      if (handled) return;
      unawaited(ref.read(clientControllerProvider.notifier).disconnect());
      return;
    }
    if (state.busy) {
      unawaited(ref.read(clientControllerProvider.notifier).disconnect());
    }
  }

  /// 扫码配对：Android 走相机扫码；桌面端没有摄像头时退化为手动输入。
  Future<void> _openScan() async {
    if (!Platform.isAndroid) {
      await _openManualPair();
      return;
    }
    final qr = await Navigator.of(context).push<PairQr>(
      MaterialPageRoute<PairQr>(builder: (_) => const ScanPage()),
    );
    if (!mounted || qr == null) return;
    // 扫码成功：配对码由二维码自动填入并直接发起配对
    await ref.read(clientControllerProvider.notifier).connectByQr(qr);
  }

  /// 手动配对：输入服务端地址、端口与 4 位配对码。
  Future<void> _openManualPair() async {
    final value = await showDialog<List<String>>(
      context: context,
      builder: (_) => const _ManualPairDialog(),
    );
    if (!mounted || value == null) return;
    final ip = value[0].trim();
    final port = int.tryParse(value[1].trim()) ?? EtPorts.signaling;
    final code = value[2].trim();
    final info = ServerInfo(
      id: 'manual-$ip:$port',
      name: ip,
      ip: ip,
      wsPort: port,
    );
    final controller = ref.read(clientControllerProvider.notifier);
    final trusted = controller.hasTrustedServer(info);
    if (trusted) {
      // 已授权过的地址：直接使用持久令牌免配对码直连
      await controller.connect(info, '', useSavedToken: true);
      return;
    }
    if (ip.isEmpty || code.length != 4) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('请填写地址与 4 位配对码')));
      return;
    }
    await controller.connect(info, code);
  }

  /// 点击房间：已授权设备直接免配对码直连；首次连接只需输入正确配对码。
  Future<void> _askCode(ServerInfo info) async {
    final controller = ref.read(clientControllerProvider.notifier);
    if (controller.hasTrustedServer(info)) {
      await controller.connect(info, '', useSavedToken: true);
      return;
    }
    final code = await showDialog<String>(
      context: context,
      builder: (_) => _CodeDialog(info: info),
    );
    if (!mounted || code == null) return;
    if (code.length != 4) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('请输入 4 位配对码')));
      return;
    }
    await controller.connect(info, code);
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const ClientSettingsPage()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(clientControllerProvider);
    final controller = ref.read(clientControllerProvider.notifier);
    ref.listen<ClientState>(clientControllerProvider, (_, next) {
      _shell?.setStatus(_shellStatus(next));
    });

    Widget body;
    if (state.streaming) {
      body = _PlayerView(key: _playerKey, state: state);
    } else if (state.busy) {
      body = _ConnectingView(state: state);
    } else if (state.phase == ClientPhase.failed) {
      body = _FailedView(state: state, onScan: _openScan);
    } else {
      body = _DeviceListView(
        state: state,
        focusFor: _focusFor,
        onRefresh: () => controller.refresh(),
        onScan: _openScan,
        onManual: _openManualPair,
        onPick: _askCode,
        onSettings: _openSettings,
        relayConfig: state.relayConfig,
        relayError: state.relayError,
      );
    }

    return PopScope(
      canPop: !state.streaming && !state.busy,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _handleBack();
      },
      child: Scaffold(body: body),
    );
  }
}

class _ClientHeader extends StatelessWidget {
  const _ClientHeader({
    required this.title,
    this.count,
    this.trailing = const <Widget>[],
  });

  final String title;
  final int? count;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 640;
        final titleStyle =
            const TextStyle(fontSize: 20, fontWeight: FontWeight.w700);
        if (!compact) {
          return Row(
            children: [
              const ByEtBadge(),
              const SizedBox(width: 12),
              const RoleIcon(role: 'client', size: 24),
              const SizedBox(width: 8),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        overflow: TextOverflow.ellipsis,
                        style: titleStyle,
                      ),
                    ),
                    if (count != null) ...[
                      const SizedBox(width: 10),
                      Text(
                        '$count',
                        style: const TextStyle(
                          fontSize: 16,
                          color: EtColors.muted,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: trailing,
              ),
            ],
          );
        }
        // 手机窄屏：第一行 品牌 + 角色图标 + 标题 + 数量；
        // 功能按钮单独放第二行，使用紧凑尺寸并允许换行，不再被屏幕边缘裁切。
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const ByEtBadge(),
                const SizedBox(width: 10),
                const RoleIcon(role: 'client', size: 24),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: titleStyle,
                  ),
                ),
                if (count != null) ...[
                  const SizedBox(width: 8),
                  Text(
                    '$count',
                    style: const TextStyle(
                      fontSize: 16,
                      color: EtColors.muted,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ],
            ),
            if (trailing.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: trailing,
              ),
            ],
          ],
        );
      },
    );
  }
}

class _DeviceListView extends StatelessWidget {
  const _DeviceListView({
    required this.state,
    required this.focusFor,
    required this.onRefresh,
    required this.onScan,
    required this.onManual,
    required this.onPick,
    required this.onSettings,
    required this.relayConfig,
    required this.relayError,
  });

  final ClientState state;
  final FocusNode Function(ServerInfo) focusFor;
  final VoidCallback onRefresh;
  final VoidCallback onScan;
  final VoidCallback onManual;
  final void Function(ServerInfo) onPick;
  final VoidCallback onSettings;
  final RelayConfig relayConfig;
  final String? relayError;

  @override
  Widget build(BuildContext context) {
    // 远程服务端（中继发现）排在前面，其次为局域网扫描结果
    final servers = <ServerInfo>[...state.remoteServers, ...state.servers];
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 18, 24, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _ClientHeader(
              title: '附近设备',
              count: servers.length,
              trailing: [
                EtOutlinedButton(
                  label: '刷新',
                  icon: Symbols.refresh_rounded,
                  onPressed: onRefresh,
                  compact: true,
                ),
                EtOutlinedButton(
                  label: '扫码配对',
                  icon: Symbols.qr_code_scanner_rounded,
                  onPressed: onScan,
                  compact: true,
                ),
                EtOutlinedButton(
                  label: '设置',
                  icon: Symbols.settings_rounded,
                  onPressed: onSettings,
                  compact: true,
                ),
              ],
            ),
            const SizedBox(height: 18),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 780),
                  child: servers.isEmpty
                      ? _EmptyBody(
                          onScan: onScan,
                          onManual: onManual,
                          onRelaySettings: onSettings,
                          relayConfig: relayConfig,
                          relayError: relayError,
                        )
                      : Column(
                          children: [
                            Expanded(
                              child: FocusTraversalGroup(
                                child: ListView.separated(
                                  itemCount: servers.length,
                                  separatorBuilder: (_, _) =>
                                      const SizedBox(height: 12),
                                  itemBuilder: (context, index) {
                                    final info = servers[index];
                                    return _RoomTile(
                                      info: info,
                                      focusNode: focusFor(info),
                                      autofocus: index == 0,
                                      onTap: () => onPick(info),
                                    );
                                  },
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),
                            const Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Symbols.keyboard_double_arrow_down_rounded,
                                    size: 16, color: EtColors.muted),
                                SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    '方向键选择 · OK 键连接 · 返回键退出',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: EtColors.muted,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyBody extends StatelessWidget {
  const _EmptyBody({
    required this.onScan,
    required this.onManual,
    required this.onRelaySettings,
    required this.relayConfig,
    this.relayError,
  });

  final VoidCallback onScan;
  final VoidCallback onManual;
  final VoidCallback onRelaySettings;
  final RelayConfig relayConfig;
  final String? relayError;

  @override
  Widget build(BuildContext context) {
    final relayOn = relayConfig.isConfigured;
    return EtCard(
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Symbols.wifi_tethering_rounded,
              size: 44, color: EtColors.muted),
          const SizedBox(height: 14),
          Text(
            relayOn ? '正在搜索局域网与远程设备' : '正在搜索局域网设备',
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(
            relayOn
                ? (relayError != null
                    ? '中继服务器连接失败：$relayError\n请检查设置中的中继地址与 Key，或确认服务端已上线。'
                    : '请确认服务端已启动并连接了同一个中继器；未上线的服务端不会出现在列表中。')
                : '请确认服务端已启动，并与本机处于同一局域网。\n需要跨公网远程观看？点击下方“连接中继器”进行配置。',
            textAlign: TextAlign.center,
            style: const TextStyle(color: EtColors.muted, fontSize: 13, height: 1.45),
          ),
          const SizedBox(height: 20),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            alignment: WrapAlignment.center,
            children: [
              EtPrimaryButton(
                label: '扫码配对',
                icon: Symbols.qr_code_scanner_rounded,
                onPressed: onScan,
              ),
              EtOutlinedButton(
                label: '手动配对',
                icon: Symbols.keyboard_rounded,
                onPressed: onManual,
              ),
              EtOutlinedButton(
                label: '连接中继器',
                icon: Symbols.hub_rounded,
                onPressed: onRelaySettings,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RoomTile extends StatefulWidget {
  const _RoomTile({
    required this.info,
    required this.focusNode,
    required this.autofocus,
    required this.onTap,
  });

  final ServerInfo info;
  final FocusNode focusNode;
  final bool autofocus;
  final VoidCallback onTap;

  @override
  State<_RoomTile> createState() => _RoomTileState();
}

class _RoomTileState extends State<_RoomTile> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      decoration: BoxDecoration(
        color: _focused ? EtColors.primarySoft : EtColors.card,
        borderRadius: BorderRadius.circular(EtDims.radius),
        border: Border.all(
          color: _focused ? EtColors.primary : EtColors.border,
          width: _focused ? 2 : 1,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          focusNode: widget.focusNode,
          autofocus: widget.autofocus,
          onFocusChange: (f) => setState(() => _focused = f),
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(EtDims.radius),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
            child: Row(
              children: [
                const RoleIcon(role: 'server', size: 40),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.info.name,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        widget.info.addressLabel,
                        style: const TextStyle(
                          color: EtColors.muted,
                          fontSize: 13,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.info.remote) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: EtColors.primarySoft,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: EtColors.primary.withValues(alpha: 0.45)),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Symbols.hub_rounded, size: 13, color: EtColors.primary),
                        SizedBox(width: 4),
                        Text(
                          '远程',
                          style: TextStyle(fontSize: 11.5, color: EtColors.primary, fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Icon(
                  Symbols.chevron_right_rounded,
                  color: _focused ? EtColors.primary : EtColors.muted,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ConnectingView extends ConsumerWidget {
  const _ConnectingView({required this.state});

  final ClientState state;

  String get _stageText {
    switch (state.phase) {
      case ClientPhase.connecting:
        return '正在连接服务端';
      case ClientPhase.pairing:
        return '等待服务端确认';
      case ClientPhase.negotiating:
        return '正在建立画面通道';
      default:
        return '';
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(clientControllerProvider.notifier);
    return SafeArea(
      child: Stack(
        children: [
          const Positioned(
            left: 24,
            top: 18,
            child: ByEtBadge(),
          ),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 36,
                  height: 36,
                  child: CircularProgressIndicator(
                    strokeWidth: 3,
                    color: EtColors.primary,
                  ),
                ),
                const SizedBox(height: 22),
                Text(
                  state.roomName ?? '',
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _stageText,
                  style: const TextStyle(fontSize: 14, color: EtColors.muted),
                ),
                const SizedBox(height: 22),
                EtOutlinedButton(
                  label: '取消',
                  icon: Symbols.close_rounded,
                  onPressed: () => controller.disconnect(),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _FailedView extends ConsumerWidget {
  const _FailedView({required this.state, required this.onScan});

  final ClientState state;
  final VoidCallback onScan;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(clientControllerProvider.notifier);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _ClientHeader(title: '连接失败'),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: EtCard(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 28, vertical: 32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Symbols.error_rounded,
                            size: 44, color: EtColors.danger),
                        const SizedBox(height: 14),
                        Text(
                          state.error ?? '连接失败',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (state.roomName != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            state.roomName!,
                            style: const TextStyle(
                              color: EtColors.muted,
                              fontSize: 13,
                            ),
                          ),
                        ],
                        const SizedBox(height: 22),
                        Wrap(
                          spacing: 12,
                          runSpacing: 12,
                          alignment: WrapAlignment.center,
                          children: [
                            EtPrimaryButton(
                              label: '扫码配对',
                              icon: Symbols.qr_code_scanner_rounded,
                              onPressed: onScan,
                            ),
                            EtOutlinedButton(
                              label: '返回列表',
                              icon: Symbols.list_rounded,
                              onPressed: () {
                                controller.clearError();
                                controller.disconnect();
                              },
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PlayerView extends ConsumerStatefulWidget {
  const _PlayerView({super.key, required this.state});

  final ClientState state;

  @override
  ConsumerState<_PlayerView> createState() => _PlayerViewState();
}

class _PlayerViewState extends ConsumerState<_PlayerView> {
  final TransformationController _transform = TransformationController();
  Timer? _hintTimer;
  bool _zoomed = false;
  bool _showHint = true;
  bool _controlsVisible = false;
  Offset _doubleTapPosition = Offset.zero;

  bool get _isMobile =>
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  @override
  void initState() {
    super.initState();
    _enterLandscapeFullscreen();
    _hintTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _showHint = false);
    });
    _transform.addListener(_onTransformChanged);
  }

  void _onTransformChanged() {
    final zoomed = _transform.value.getMaxScaleOnAxis() > 1.05;
    if (zoomed != _zoomed && mounted) {
      setState(() => _zoomed = zoomed);
    }
  }

  /// 手机播放页按返回键：呼出 / 收起遥控器面板（画面中央浮层）。
  /// 返回 true 表示已消费该返回事件（不会断开投屏）。
  bool handleBack() {
    if (!_isMobile) return false;
    if (!mounted) return true;
    setState(() {
      _controlsVisible = !_controlsVisible;
      _showHint = false;
    });
    return true;
  }

  void _setControlsVisible(bool visible) {
    if (!mounted || _controlsVisible == visible) return;
    setState(() {
      _controlsVisible = visible;
      _showHint = false;
    });
  }

  /// 手机端进入播放页自动切到横屏 + 沉浸式全屏，让画面尽可能铺满屏幕。
  void _enterLandscapeFullscreen() {
    if (!_isMobile) return;
    unawaited(
      SystemChrome.setPreferredOrientations(const <DeviceOrientation>[
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]),
    );
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
  }

  void _restorePortraitSystemUi() {
    if (!_isMobile) return;
    unawaited(
      SystemChrome.setPreferredOrientations(const <DeviceOrientation>[
        DeviceOrientation.portraitUp,
      ]),
    );
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  }

  @override
  void dispose() {
    _hintTimer?.cancel();
    _transform.removeListener(_onTransformChanged);
    _transform.dispose();
    _restorePortraitSystemUi();
    super.dispose();
  }

  void _resetZoom() {
    _transform.value = Matrix4.identity();
  }

  /// 双击 / 点击放大按钮：在 1x 与 2x 间切换；双击时围绕点击位置放大。
  void _toggleZoom([Offset? focal]) {
    if (_zoomValue > 1.05) {
      _resetZoom();
      return;
    }
    Offset center = focal ?? Offset.zero;
    if (focal == null) {
      final box = context.findRenderObject() as RenderBox?;
      if (box != null) center = box.size.center(Offset.zero);
    }
    const factor = 2.0;
    _transform.value = Matrix4.identity()
      ..translateByDouble(center.dx, center.dy, 0, 1)
      ..scaleByDouble(factor, factor, 1, 1)
      ..translateByDouble(-center.dx, -center.dy, 0, 1);
  }

  double get _zoomValue => _transform.value.getMaxScaleOnAxis();

  String _statsText(ClientState state, {bool includeAudio = false}) {
    final stats = state.stats;
    final statsParts = <String>[];
    if (stats != null) {
      if (stats.width != null && stats.height != null) {
        statsParts.add('${stats.width}×${stats.height}');
      }
      if (stats.fps != null) {
        statsParts.add('${stats.fps!.round()} fps');
      }
      if (stats.rttMs != null) {
        statsParts.add('延迟 ${stats.rttMs!.toStringAsFixed(0)} ms');
      }
      if (stats.path != null && stats.path!.isNotEmpty) {
        statsParts.add(stats.path!);
      }
    }
    if (includeAudio) {
      if (stats?.audioActive == true) {
        statsParts.add(state.audioMuted ? '实时声音（已静音）' : '实时声音');
      } else {
        statsParts.add(state.audioMuted ? '已静音' : '声音连接中');
      }
    }
    statsParts.add(state.quality.shortLabel);
    return statsParts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final controller = ref.read(clientControllerProvider.notifier);
    final renderer = controller.renderer;
    final statsParts = _statsText(state);
    final mobile = _isMobile;
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 双指缩放 / 放大后单指拖动；双击在 1x / 2x 间切换。
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onDoubleTapDown: (details) {
              _doubleTapPosition = details.localPosition;
            },
            onDoubleTap: () => _toggleZoom(_doubleTapPosition),
            child: InteractiveViewer(
              transformationController: _transform,
              minScale: 1.0,
              maxScale: 4.0,
              clipBehavior: Clip.hardEdge,
              child: SizedBox.expand(
                child: RepaintBoundary(
                  child: RTCVideoView(
                    renderer,
                    objectFit:
                        RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                    mirror: false,
                  ),
                ),
              ),
            ),
          ),
          // 桌面端保留顶部栏（统计 / 画质 / 断开）；手机端连接后隐藏顶部统计，
          // 改为按返回键呼出遥控器面板，保持纯净全屏观看。
          if (!mobile)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 26),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xCC000000), Color(0x00000000)],
                  ),
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final compact = constraints.maxWidth < 700;
                    final title = state.roomName ?? '';
                    final qualityButton = _QualityButton(
                      current: state.quality,
                      compact: compact,
                      onSelected: (preset) =>
                          controller.setQuality(preset),
                    );
                    final disconnect = EtDangerButton(
                      label: '断开',
                      icon: Symbols.link_off_rounded,
                      compact: compact,
                      onPressed: () => controller.disconnect(),
                    );
                    if (!compact) {
                      return Row(
                        children: [
                          const ByEtBadge(),
                          const SizedBox(width: 12),
                          const RoleIcon(role: 'server', size: 22),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              title,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                          ),
                          const Spacer(),
                          if (statsParts.isNotEmpty) ...[
                            Text(
                              statsParts,
                              style: const TextStyle(
                                fontSize: 12,
                                color: EtColors.muted,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                            const SizedBox(width: 14),
                          ],
                          qualityButton,
                          const SizedBox(width: 10),
                          disconnect,
                        ],
                      );
                    }
                    return Row(
                      children: [
                        const ByEtBadge(),
                        const SizedBox(width: 10),
                        const RoleIcon(role: 'server', size: 22),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white,
                                ),
                              ),
                              if (statsParts.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  statsParts,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: EtColors.muted,
                                    fontFeatures: [FontFeature.tabularFigures()],
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        qualityButton,
                        const SizedBox(width: 8),
                        disconnect,
                      ],
                    );
                  },
                ),
              ),
            ),
          // 手机遥控器面板：延迟 / 画质 / 声音 / 放大 / 断开。
          if (mobile && _controlsVisible)
            Positioned.fill(
              child: Container(
                color: const Color(0x88000000),
                alignment: Alignment.center,
                child: SafeArea(
                  child: _MobileRemotePanel(
                    roomName: state.roomName ?? '',
                    statsText: _statsText(state, includeAudio: true),
                    quality: state.quality,
                    audioMuted: state.audioMuted,
                    audioVolume: state.audioVolume,
                    audioActive: state.stats?.audioActive == true,
                    zoomed: _zoomed,
                    onClose: () => _setControlsVisible(false),
                    onQuality: (preset) => controller.setQuality(preset),
                    onToggleMute: () =>
                        controller.setAudioMuted(!state.audioMuted),
                    onVolume: (v) => unawaited(controller.setAudioVolume(v)),
                    onToggleZoom: () => _toggleZoom(),
                    onDisconnect: () {
                      _setControlsVisible(false);
                      unawaited(controller.disconnect());
                    },
                  ),
                ),
              ),
            ),
          // 放大 / 还原按钮：桌面端以及手机未展开遥控器时常驻，方便一键放大。
          if (!mobile || !_controlsVisible)
            Positioned(
              right: 14,
              bottom: 14,
              child: SafeArea(
                child: _RoundOverlayButton(
                  icon: _zoomed
                      ? Symbols.zoom_out_map_rounded
                      : Symbols.zoom_in_rounded,
                  tooltip: _zoomed ? '还原画面' : '放大画面',
                  label: _zoomed ? '1×' : '放大',
                  onTap: () => _toggleZoom(),
                ),
              ),
            ),
          if (_showHint)
            Positioned(
              left: 16,
              bottom: 18,
              child: SafeArea(
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0x99000000),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      mobile ? '按返回键呼出遥控器 · 双指缩放' : '双指缩放 · 双击放大',
                      style: const TextStyle(fontSize: 12, color: Colors.white70),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 手机端“遥控器”面板：集中显示延迟统计并调节画质、声音、缩放与断开。
class _MobileRemotePanel extends StatelessWidget {
  const _MobileRemotePanel({
    required this.roomName,
    required this.statsText,
    required this.quality,
    required this.audioMuted,
    required this.audioVolume,
    required this.audioActive,
    required this.zoomed,
    required this.onClose,
    required this.onQuality,
    required this.onToggleMute,
    required this.onVolume,
    required this.onToggleZoom,
    required this.onDisconnect,
  });

  final String roomName;
  final String statsText;
  final VideoQualityPreset quality;
  final bool audioMuted;
  final double audioVolume;
  final bool audioActive;
  final bool zoomed;
  final VoidCallback onClose;
  final ValueChanged<VideoQualityPreset> onQuality;
  final VoidCallback onToggleMute;
  final ValueChanged<double> onVolume;
  final VoidCallback onToggleZoom;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    final muted = audioMuted || audioVolume <= 0.001;
    return Container(
      constraints: const BoxConstraints(maxWidth: 760),
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: BoxDecoration(
        color: const Color(0xF21A1D23),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0x33FFFFFF)),
        boxShadow: const [
          BoxShadow(color: Color(0x99000000), blurRadius: 18, offset: Offset(0, 6)),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const ByEtBadge(),
              const SizedBox(width: 8),
              const RoleIcon(role: 'server', size: 20),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  roomName.isEmpty ? '遥控器' : '$roomName · 遥控器',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: onClose,
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(Icons.close_rounded, size: 20, color: Colors.white70),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            statsText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 11.5,
              color: Colors.white70,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              const Text(
                '画质',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Colors.white70,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final preset in VideoQualityPreset.values) ...[
                        _RemoteChip(
                          label: preset == VideoQualityPreset.auto
                              ? '自动'
                              : preset.shortLabel,
                          selected: preset.id == quality.id,
                          onTap: () => onQuality(preset),
                        ),
                        const SizedBox(width: 6),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              IconButton(
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                tooltip: muted ? '取消静音' : '静音',
                onPressed: onToggleMute,
                icon: Icon(
                  muted ? Symbols.volume_off_rounded : Symbols.volume_up_rounded,
                  size: 20,
                  color: muted ? const Color(0xFFE57373) : Colors.white,
                ),
              ),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                    overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                    activeTrackColor: EtColors.primary,
                    inactiveTrackColor: const Color(0x44FFFFFF),
                    thumbColor: Colors.white,
                    overlayColor: const Color(0x33FFFFFF),
                  ),
                  child: Slider(
                    value: audioVolume.clamp(0.0, 1.0),
                    onChanged: onVolume,
                  ),
                ),
              ),
              Text(
                audioActive ? (muted ? '静音' : '${(audioVolume * 100).round()}%') : (muted ? '静音' : '连接中'),
                style: const TextStyle(
                  fontSize: 11.5,
                  color: Colors.white70,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              _RemoteActionButton(
                icon: zoomed
                    ? Symbols.zoom_out_map_rounded
                    : Symbols.zoom_in_rounded,
                label: zoomed ? '还原画面' : '放大画面',
                onTap: onToggleZoom,
              ),
              const Spacer(),
              _RemoteActionButton(
                icon: Symbols.link_off_rounded,
                label: '断开投屏',
                danger: true,
                onTap: onDisconnect,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RemoteChip extends StatelessWidget {
  const _RemoteChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? EtColors.primary : const Color(0x22FFFFFF),
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? EtColors.primary : const Color(0x33FFFFFF),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: selected ? Colors.white : Colors.white70,
            ),
          ),
        ),
      ),
    );
  }
}

class _RemoteActionButton extends StatelessWidget {
  const _RemoteActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final bg = danger ? const Color(0x33EF5350) : const Color(0x22FFFFFF);
    final fg = danger ? const Color(0xFFFF8A80) : Colors.white;
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 17, color: fg),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QualityButton extends StatelessWidget {
  const _QualityButton({
    required this.current,
    required this.compact,
    required this.onSelected,
  });

  final VideoQualityPreset current;
  final bool compact;
  final ValueChanged<VideoQualityPreset> onSelected;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<VideoQualityPreset>(
      tooltip: '切换画质',
      initialValue: current,
      position: PopupMenuPosition.under,
      color: EtColors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(EtDims.radius),
        side: const BorderSide(color: EtColors.border),
      ),
      onSelected: onSelected,
      itemBuilder: (context) => [
        for (final preset in VideoQualityPreset.values)
          PopupMenuItem<VideoQualityPreset>(
            value: preset,
            height: 58,
            child: Row(
              children: [
                SizedBox(
                  width: 22,
                  child: preset.id == current.id
                      ? const Icon(
                          Icons.check_rounded,
                          size: 18,
                          color: EtColors.primary,
                        )
                      : null,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        preset.label,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        preset.detail,
                        style: const TextStyle(
                          fontSize: 11,
                          color: EtColors.muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 8 : 10,
          vertical: 7,
        ),
        decoration: BoxDecoration(
          color: const Color(0x22FFFFFF),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0x44FFFFFF)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Symbols.hd_rounded, size: 16, color: Colors.white),
            const SizedBox(width: 4),
            Text(
              compact ? current.shortLabel : '画质 ${current.label}',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
            const Icon(
              Symbols.expand_more_rounded,
              size: 16,
              color: Colors.white70,
            ),
          ],
        ),
      ),
    );
  }
}

class _RoundOverlayButton extends StatelessWidget {
  const _RoundOverlayButton({
    required this.icon,
    required this.tooltip,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: const Color(0x99000000),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 18, color: Colors.white),
                const SizedBox(width: 5),
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 输入 4 位配对码弹窗：由 State 持有控制器，避免弹窗关闭动画期间提前释放崩溃。
class _CodeDialog extends StatefulWidget {
  const _CodeDialog({required this.info});

  final ServerInfo info;

  @override
  State<_CodeDialog> createState() => _CodeDialogState();
}

class _CodeDialogState extends State<_CodeDialog> {
  final TextEditingController _code = TextEditingController();

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.info.name),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            widget.info.addressLabel,
            style: const TextStyle(color: EtColors.muted, fontSize: 13),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _code,
            autofocus: true,
            maxLength: 4,
            textAlign: TextAlign.center,
            keyboardType: TextInputType.number,
            style: const TextStyle(
              fontSize: 30,
              fontWeight: FontWeight.w700,
              letterSpacing: 12,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
            decoration: const InputDecoration(
              counterText: '',
              hintText: '0000',
              hintStyle: TextStyle(
                fontSize: 30,
                fontWeight: FontWeight.w700,
                letterSpacing: 12,
                color: EtColors.border,
              ),
            ),
            onSubmitted: (v) => Navigator.pop(context, v.trim()),
          ),
          const SizedBox(height: 8),
          const Text(
            '输入服务端显示的 4 位配对码即可直接连接，无需对方确认；一次配对后永久免输入',
            textAlign: TextAlign.center,
            style: TextStyle(color: EtColors.muted, fontSize: 12.5, height: 1.45),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _code.text.trim()),
          child: const Text('连接'),
        ),
      ],
    );
  }
}

/// 手动配对弹窗：由 State 持有三个输入控制器。
class _ManualPairDialog extends StatefulWidget {
  const _ManualPairDialog();

  @override
  State<_ManualPairDialog> createState() => _ManualPairDialogState();
}

class _ManualPairDialogState extends State<_ManualPairDialog> {
  final TextEditingController _ip = TextEditingController();
  final TextEditingController _port =
      TextEditingController(text: '${EtPorts.signaling}');
  final TextEditingController _code = TextEditingController();

  @override
  void dispose() {
    _ip.dispose();
    _port.dispose();
    _code.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.pop(context, [_ip.text, _port.text, _code.text]);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('手动配对'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _ip,
            autofocus: true,
            decoration: const InputDecoration(hintText: '服务端地址'),
            keyboardType: TextInputType.url,
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _port,
            decoration: const InputDecoration(hintText: '端口'),
            keyboardType: TextInputType.number,
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _code,
            maxLength: 4,
            decoration: const InputDecoration(
              hintText: '配对码（已配对过的地址可留空）',
              counterText: '',
            ),
            keyboardType: TextInputType.number,
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('连接'),
        ),
      ],
    );
  }
}

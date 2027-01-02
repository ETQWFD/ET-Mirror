import 'package:et_mirror/app/theme.dart';
import 'package:et_mirror/client/client_controller.dart';
import 'package:et_mirror/client/client_ui.dart';
import 'package:et_mirror/client/mirror_client.dart';
import 'package:et_mirror/core/protocol.dart';
import 'package:et_mirror/core/video_quality.dart';
import 'package:et_mirror/server/mirror_server.dart';
import 'package:et_mirror/server/server_controller.dart';
import 'package:et_mirror/server/server_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeClientController extends ClientController {
  _FakeClientController(this.initial);

  final ClientState initial;

  @override
  ClientState build() => initial;
}

class _CapturingClientController extends ClientController {
  _CapturingClientController(this.initial);

  final ClientState initial;
  VideoQualityPreset? selected;

  @override
  ClientState build() => initial;

  @override
  Future<void> setQuality(VideoQualityPreset preset) async {
    selected = preset;
  }
}

class _MutableServerController extends ServerController {
  _MutableServerController(this.initial);

  final ServerState initial;
  bool? resolved;

  @override
  ServerState build() => initial;

  void showPrompt(PairPrompt prompt) {
    state = state.copyWith(prompt: prompt);
  }

  @override
  void resolvePrompt(bool approve) {
    resolved = approve;
    state = state.copyWith(prompt: null);
  }
}

class _FakeServerController extends ServerController {
  _FakeServerController(this.initial);

  final ServerState initial;

  @override
  ServerState build() => initial;
}

Future<void> _setPhoneSize(WidgetTester tester, {Size size = const Size(360, 800)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Widget _wrapClient(ClientState state) {
  return ProviderScope(
    overrides: [clientControllerProvider.overrideWith(() => _FakeClientController(state))],
    child: MaterialApp(
      theme: buildEtTheme(),
      home: const ClientPage(enableDesktopShell: false, autoCheckUpdate: false),
    ),
  );
}

Widget _wrapServer(ServerState state) {
  return ProviderScope(
    overrides: [serverControllerProvider.overrideWith(() => _FakeServerController(state))],
    child: MaterialApp(
      theme: buildEtTheme(),
      home: const ServerPage(enableDesktopShell: false, autoCheckUpdate: false),
    ),
  );
}

ServerState _serverState({
  ServerPhase phase = ServerPhase.sharing,
  int connected = 0,
  bool firewallBlocked = false,
  String? error,
}) {
  return ServerState(
    id: 'test-room-id',
    roomName: 'ETOS Mirror',
    pairCode: '1234',
    localIp: '192.168.3.38',
    wsPort: EtPorts.signaling,
    phase: phase,
    connectedCount: connected,
    pairedCount: connected,
    viewers: connected > 0 ? const ['Xiaomi 14'] : const <String>[],
    error: error,
    firewallBlocked: firewallBlocked,
  );
}

void main() {
  group('手机窄屏布局（360×800，对应反馈截图）', () {
    testWidgets('客户端附近设备页头部按钮完整显示且不溢出', (tester) async {
      await _setPhoneSize(tester);
      final info = ServerInfo(
        id: 's1',
        name: 'ETOS Mirror',
        ip: '192.168.3.38',
        wsPort: EtPorts.signaling,
        lastSeen: DateTime.now(),
      );
      await tester.pumpWidget(_wrapClient(ClientState(
        servers: [info],
        phase: ClientPhase.idle,
      )));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('附近设备'), findsOneWidget);
      expect(find.text('刷新'), findsOneWidget);
      expect(find.text('扫码配对'), findsOneWidget);
      expect(find.text('设置'), findsOneWidget);
      // 设置按钮必须在屏幕宽度内（修复截图中被右边缘裁切的问题）
      final rect = tester.getRect(find.text('设置'));
      expect(rect.right, lessThanOrEqualTo(360));
      final scanRect = tester.getRect(find.text('扫码配对'));
      expect(scanRect.right, lessThanOrEqualTo(360));
    });

    testWidgets('客户端连接超时失败页长文案不溢出', (tester) async {
      await _setPhoneSize(tester);
      await tester.pumpWidget(_wrapClient(const ClientState(
        servers: <ServerInfo>[],
        phase: ClientPhase.failed,
        roomName: 'ETOS Mirror',
        error: '连接超时（192.168.3.38:45679）\n请确认服务端已启动，并在服务端 Windows 防火墙放行 TCP 45679 端口',
      )));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('连接超时'), findsOneWidget);
      expect(find.text('返回列表'), findsOneWidget);
    });

    testWidgets('手机播放页隐藏顶部统计，返回键呼出遥控器面板', (tester) async {
      await _setPhoneSize(tester);
      await tester.pumpWidget(_wrapClient(const ClientState(
        servers: <ServerInfo>[],
        phase: ClientPhase.streaming,
        roomName: 'ETOS Mirror',
        stats: VideoStats(
          rttMs: 8,
          fps: 30,
          width: 1280,
          height: 720,
          audioActive: true,
        ),
      )));
      await tester.pump();
      expect(tester.takeException(), isNull);
      // 连接后默认纯净全屏：隐藏顶部延迟/帧率统计和断开按钮
      expect(find.textContaining('1280×720'), findsNothing);
      expect(find.textContaining('延迟'), findsNothing);
      expect(find.text('断开'), findsNothing);
      // 按返回键呼出遥控器（不会断开连接）
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('遥控器'), findsOneWidget);
      expect(find.textContaining('1280×720'), findsOneWidget);
      expect(find.textContaining('延迟 8 ms'), findsOneWidget);
      expect(find.textContaining('实时声音'), findsOneWidget);
      expect(find.text('画质'), findsOneWidget);
      for (final label in ['自动', '4K', '1080P', '720P', '480P']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.byType(Slider), findsOneWidget);
      expect(find.text('放大画面'), findsOneWidget);
      expect(find.text('断开投屏'), findsOneWidget);
      // 再按一次返回键收起面板，仍停留在播放页
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.textContaining('遥控器'), findsNothing);
      expect(find.textContaining('1280×720'), findsNothing);
    });

    testWidgets('手机遥控器面板可切换画质（含 4K 原画）', (tester) async {
      await _setPhoneSize(tester);
      final controller = _CapturingClientController(const ClientState(
        servers: <ServerInfo>[],
        phase: ClientPhase.streaming,
        roomName: 'ETOS Mirror',
        quality: VideoQualityPreset.fhd1080,
        stats: VideoStats(rttMs: 8, fps: 30, width: 1920, height: 1080),
      ));
      await tester.pumpWidget(ProviderScope(
        overrides: [
          clientControllerProvider.overrideWith(() => controller),
        ],
        child: MaterialApp(
          theme: buildEtTheme(),
          home: const ClientPage(enableDesktopShell: false, autoCheckUpdate: false),
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('画质'), findsOneWidget);
      await tester.tap(find.text('4K'));
      await tester.pumpAndSettle();
      expect(controller.selected, VideoQualityPreset.uhd4k);
      expect(tester.takeException(), isNull);
    });

    testWidgets('客户端播放页放大按钮在 1x 与 2x 间切换', (tester) async {
      await _setPhoneSize(tester);
      await tester.pumpWidget(_wrapClient(const ClientState(
        servers: <ServerInfo>[],
        phase: ClientPhase.streaming,
        roomName: 'ETOS Mirror',
        stats: VideoStats(rttMs: 8, fps: 30, width: 1280, height: 720),
      )));
      await tester.pump();
      expect(find.text('放大'), findsOneWidget);
      await tester.tap(find.text('放大'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('1×'), findsOneWidget);
      expect(find.text('放大'), findsNothing);
      await tester.tap(find.text('1×'));
      await tester.pump();
      expect(find.text('放大'), findsOneWidget);
    });

    testWidgets('进入播放页自动申请横屏与沉浸式，退出后恢复竖屏', (tester) async {
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          calls.add(call);
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });
      await _setPhoneSize(tester);
      await tester.pumpWidget(_wrapClient(const ClientState(
        servers: <ServerInfo>[],
        phase: ClientPhase.streaming,
        roomName: 'ETOS Mirror',
      )));
      await tester.pump();
      final orientationCalls = calls
          .where((c) => c.method == 'SystemChrome.setPreferredOrientations')
          .toList();
      expect(orientationCalls, isNotEmpty);
      expect(
        orientationCalls.last.arguments,
        containsAll(<String>['DeviceOrientation.landscapeLeft', 'DeviceOrientation.landscapeRight']),
      );
      expect(
        calls.any((c) =>
            c.method == 'SystemChrome.setEnabledSystemUIMode' &&
            c.arguments == 'SystemUiMode.immersiveSticky'),
        isTrue,
      );
      // 退出播放页：销毁时恢复竖屏并退出沉浸式。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      final afterExit = calls
          .where((c) => c.method == 'SystemChrome.setPreferredOrientations')
          .toList();
      expect(afterExit.last.arguments, <String>['DeviceOrientation.portraitUp']);
      expect(
        calls.any((c) =>
            c.method == 'SystemChrome.setEnabledSystemUIMode' &&
            c.arguments == 'SystemUiMode.edgeToEdge'),
        isTrue,
      );
    });

    testWidgets('服务端收到局域网配对请求后弹出确认框并可确认', (tester) async {
      await _setPhoneSize(tester);
      final controller = _MutableServerController(_serverState(connected: 0));
      await tester.pumpWidget(ProviderScope(
        overrides: [
          serverControllerProvider.overrideWith(() => controller),
        ],
        child: MaterialApp(
          theme: buildEtTheme(),
          home: const ServerPage(enableDesktopShell: false, autoCheckUpdate: false),
        ),
      ));
      await tester.pump();
      controller.showPrompt(PairPrompt(
        device: '局域网测试设备',
        code: '5375',
        ip: '192.168.3.50',
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('配对请求'), findsOneWidget);
      expect(find.text('局域网测试设备'), findsOneWidget);
      expect(find.text('5375'), findsWidgets);
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(controller.resolved, isTrue);
      expect(find.text('配对请求'), findsNothing);
    });

    testWidgets('服务端实时监控首页（含设备与二维码）窄屏不溢出', (tester) async {
      await _setPhoneSize(tester);
      await tester.pumpWidget(_wrapServer(_serverState(connected: 1)));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('实时监控中'), findsWidgets);
      expect(find.text('停止监控'), findsOneWidget);
      expect(find.text('1234'), findsOneWidget);
    });

    testWidgets('服务端防火墙提示卡与开始监控按钮窄屏不溢出', (tester) async {
      await _setPhoneSize(tester);
      await tester.pumpWidget(_wrapServer(_serverState(
        phase: ServerPhase.standby,
        firewallBlocked: true,
      )));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Windows 防火墙'), findsWidgets);
      expect(find.text('一键放行端口'), findsOneWidget);
      expect(find.text('开始监控'), findsOneWidget);
    });

    testWidgets('服务端启动中状态窄屏不溢出', (tester) async {
      await _setPhoneSize(tester);
      await tester.pumpWidget(_wrapServer(_serverState(phase: ServerPhase.starting)));
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
      expect(find.textContaining('正在启动实时监控'), findsWidgets);
    });

    testWidgets('更窄的 320×640 屏幕客户端设备列表不溢出', (tester) async {
      await _setPhoneSize(tester, size: const Size(320, 640));
      final info = ServerInfo(
        id: 's1',
        name: 'ETOS Mirror 很长的房间名称测试',
        ip: '192.168.3.38',
        wsPort: EtPorts.signaling,
        lastSeen: DateTime.now(),
      );
      await tester.pumpWidget(_wrapClient(ClientState(
        servers: [info],
        phase: ClientPhase.idle,
      )));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('更窄的 320×640 屏幕服务端监控页不溢出', (tester) async {
      await _setPhoneSize(tester, size: const Size(320, 640));
      await tester.pumpWidget(_wrapServer(_serverState(connected: 1)));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });
}

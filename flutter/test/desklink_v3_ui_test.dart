import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/android_home_panel.dart';
import 'package:flutter_hbb/desklink/android_profile_page.dart';
import 'package:flutter_hbb/desklink/android_remote_assist_page.dart';
import 'package:flutter_hbb/desklink/coding_toolbar.dart';
import 'package:flutter_hbb/desklink/desklink_account_client.dart';
import 'package:flutter_hbb/desklink/desklink_account_store.dart';
import 'package:flutter_hbb/desklink/desklink_auth_widgets.dart';
import 'package:flutter_hbb/desklink/desklink_build_config.dart';
import 'package:flutter_hbb/desklink/desklink_control_center.dart';
import 'package:flutter_hbb/desklink/desklink_desktop_home.dart';
import 'package:flutter_hbb/desklink/desklink_glass.dart';
import 'package:flutter_hbb/desklink/desklink_outgoing_session_tracker.dart';
import 'package:flutter_hbb/desklink/desklink_remote_session_bar.dart';
import 'package:flutter_hbb/desklink/desklink_settings_view.dart';
import 'package:flutter_hbb/desklink/desklink_tailscale.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_hbb/desklink/prompt_sender_sheet.dart';
import 'package:flutter_hbb/desklink/session_metrics_hud.dart';
import 'package:flutter_hbb/desktop/pages/desktop_setting_page.dart';
import 'package:flutter_hbb/desktop/pages/remote_page.dart' show RemotePage;
import 'package:flutter_hbb/desktop/widgets/remote_toolbar.dart' show ToolbarState;
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart'
    show DesktopTab, DesktopTabController, DesktopTabType, TabInfo;
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/mobile/pages/remote_page.dart'
    show DeskLinkImeInsetPadding, ImagePaint;
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

final _testSessionId = const Uuid().v4obj();

class _V3TestBinding extends Fake implements RustdeskImpl {
  final List<(UuidValue, int)> setFpsCalls = <(UuidValue, int)>[];

  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  String mainGetAppNameSync({dynamic hint}) => 'XX Link';

  @override
  bool mainIsInstalled({dynamic hint}) => false;

  @override
  bool mainIsInstalledLowerVersion({dynamic hint}) => false;

  @override
  bool isDisableInstallation({dynamic hint}) => false;

  @override
  bool isIncomingOnly({dynamic hint}) => false;

  @override
  bool isOutgoingOnly({dynamic hint}) => false;

  @override
  Future<bool> mainIsUsingPublicServer({dynamic hint}) async => false;

  @override
  String getLocalFlutterOption({required String k, dynamic hint}) => '';

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';

  @override
  String mainGetBuildinOption({required String key, dynamic hint}) => '';

  @override
  String mainGetOptionSync({required String key, dynamic hint}) => '';

  @override
  Future<String?> sessionGetOption(
          {required UuidValue sessionId, required String arg, dynamic hint}) async =>
      '60';

  @override
  Future<void> sessionSetCustomFps(
      {required UuidValue sessionId, required int fps, dynamic hint}) async {
    setFpsCalls.add((sessionId, fps));
  }
}

class _V3FakeFFI extends Fake implements FFI {
  @override
  final UuidValue sessionId = _testSessionId;

  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));

  @override
  late final ImageModel imageModel = ImageModel(WeakReference(this));

  @override
  late final CanvasModel canvasModel = CanvasModel(WeakReference(this));

  @override
  late final CursorModel cursorModel = CursorModel(WeakReference(this));

  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));

  void cleanup() {
    canvasModel.clear();
    canvasModel.dispose();
    cursorModel.dispose();
    ffiModel.dispose();
  }
}

Client _makeClient({
  int id = 1,
  String name = 'Xiaomi15',
  String peerId = '987654321',
  bool disconnected = false,
}) {
  return Client(id, true, false, false, name, peerId, true, true, false)
    ..disconnected = disconnected;
}

DeskLinkDeviceInfo _device({
  required String peerId,
  required String hostname,
  String alias = '',
  bool online = true,
  bool unattendedEnabled = true,
  String tailscaleIp = '',
}) {
  return DeskLinkDeviceInfo(
    peerId: peerId,
    hostname: hostname,
    alias: alias,
    os: 'windows',
    online: online,
    lastSeenAt: 1765000000,
    unattendedEnabled: unattendedEnabled,
    boundAt: 1765000000,
    tailscaleIp: tailscaleIp,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    isTest = true;
    platformFFI.setBindingForTesting(_V3TestBinding());
  });

  tearDown(() {
    isTest = false;
  });

  if (DeskLinkBuildConfig.manualOnly) {
    testWidgets('manual-only editions expose connections and network settings without login',
        (tester) async {
      final store = DeskLinkAccountStore(
        bridge: _V3FakeLocalBridge(isWindows: true, isAndroid: false),
      );
      addTearDown(store.dispose);
      await store.initialize();
      var passwordRequested = false;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: DeskLinkDesktopHome(
            accountStore: store,
            onConfigurePassword: () => passwordRequested = true,
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.byType(DeskLinkLoginCard), findsNothing);
      expect(find.text('配置 ID / 中继服务器'), findsOneWidget);
      expect(find.text('伙伴的设备ID'), findsOneWidget);
      expect(find.text('100 200 300'), findsOneWidget);
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      expect(find.text('允许本机被远程控制'), findsOneWidget);
      await tester.tap(find.text('安全'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置 / 修改密码'));
      await tester.pumpAndSettle();
      expect(passwordRequested, isTrue);
      expect(find.text('当前被控会话'), findsOneWidget);
      await tester.tap(find.text('网络'));
      await tester.pumpAndSettle();
      expect(find.text('配置 ID / 中继服务器'), findsOneWidget);
      await tester.tap(find.text('返回'));
      await tester.pumpAndSettle();
      expect(find.text('伙伴的设备ID'), findsOneWidget);

      String? target;
      Future<List<Peer>> localPeers() async => [
        Peer.fromJson({'id': '123456789', 'alias': '本地电脑'}),
      ];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AndroidRemoteAssistPage(
            accountStore: store,
            loadRecentPeersOverride: localPeers,
            loadFavoritePeersOverride: localPeers,
            connectDispatcher: (context, id, {password, isSharedPassword, displayName}) {
              expect(password, isNull);
              expect(isSharedPassword, isNull);
              target = id;
            },
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('配置 ID / 中继服务器'), findsOneWidget);
      expect(find.text('请先登录账号后再发起远程协助'), findsNothing);
      await tester.enterText(find.byType(TextField), '555666777');
      await tester.pump();
      await tester.tap(find.text('开始远控'));
      await tester.pumpAndSettle();
      expect(target, '555666777');
      expect(urlLinkToCmdArgs(Uri.parse('xxlinkcommunity://555666777')),
          ['--connect', '555666777']);
      for (final label in ['最近连接', '收藏设备']) {
        target = null;
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(find.text('本地电脑'), findsOneWidget);
        await tester.tap(find.text('远控'));
        await tester.pumpAndSettle();
        expect(target, '123456789');
      }
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: AndroidProfilePage(accountStore: store)),
      ));
      await tester.pumpAndSettle();
      expect(find.text('配置 ID / 中继服务器'), findsOneWidget);
      expect(find.text('我的账号'), findsNothing);
      expect(find.text('账号与免密状态'), findsNothing);
    });
  }

  group('a) DeskLinkLoginCard V3 stripped UI', () {
    testWidgets(
        'renders username, password, login button, inline error only with zero V2 toggles or registration',
        (tester) async {
      tester.view.physicalSize = const Size(920, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final server = _V3FakeAuthBackend();
      final bridge = _V3FakeLocalBridge(isWindows: true, isAndroid: false);
      final store = DeskLinkAccountStore(
        client: server.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);

      var loginSuccess = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: DeskLinkLoginCard(
                accountStore: store,
                onLoginSuccess: () => loginSuccess = true,
              ),
            ),
          ),
        ),
      );

      expect(DeskLinkLabels.loginTitle, '登录 ${DeskLinkLabels.appDisplayName}');
      expect(find.text('登录 ${DeskLinkLabels.appDisplayName}'), findsOneWidget);
      expect(find.textContaining('DeskLink'), findsNothing);
      expect(find.byType(DeskLinkBrandMark), findsOneWidget);
      expect(find.byType(TextField), findsNWidgets(2));
      expect(find.text(DeskLinkLabels.usernameLabel), findsOneWidget);
      expect(find.text(DeskLinkLabels.passwordLabel), findsOneWidget);
      expect(find.text(DeskLinkLabels.loginButton), findsOneWidget);

      // Zero manual server / by-ID / registration text or controls.
      expect(find.textContaining('手动服务器'), findsNothing);
      expect(find.textContaining('按 ID'), findsNothing);
      expect(find.textContaining('注册'), findsNothing);
      expect(find.textContaining('Register'), findsNothing);
      expect(find.textContaining('Sign up'), findsNothing);
      expect(find.text(DeskLinkLabels.manualConnectAndServerToggle), findsNothing);
      expect(find.text(DeskLinkLabels.manualServerSettings), findsNothing);

      // Empty validation
      await tester.tap(find.text(DeskLinkLabels.loginButton));
      await tester.pump();
      expect(find.text('请输入用户名'), findsOneWidget);

      await tester.enterText(find.byType(TextField).at(0), 'alice');
      await tester.tap(find.text(DeskLinkLabels.loginButton));
      await tester.pump();
      expect(find.text('请输入密码'), findsOneWidget);

      // Invalid password shows backend error inline
      await tester.enterText(find.byType(TextField).at(1), 'bad-pw');
      await tester.tap(find.text(DeskLinkLabels.loginButton));
      await tester.pumpAndSettle();
      expect(find.text('用户名或密码错误'), findsOneWidget);
      expect(loginSuccess, isFalse);

      // Valid password succeeds
      await tester.enterText(find.byType(TextField).at(1), 'alice-secret');
      await tester.tap(find.text(DeskLinkLabels.loginButton));
      await tester.pumpAndSettle();
      expect(store.isAuthenticated, isTrue);
      expect(loginSuccess, isTrue);
    });

    testWidgets(
        'renders fullBleed Liquid Glass login cleanly in light and dark themes with zero overflow',
        (tester) async {
      tester.view.physicalSize = const Size(920, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final server = _V3FakeAuthBackend();
      final bridge = _V3FakeLocalBridge(isWindows: true, isAndroid: false);
      final store = DeskLinkAccountStore(
        client: server.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);

      for (final theme in [MyTheme.lightTheme, MyTheme.darkTheme]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: DeskLinkLoginCard(
                accountStore: store,
                fullBleed: true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(DeskLinkLiquidCanvas), findsOneWidget);
        expect(find.text('登录 ${DeskLinkLabels.appDisplayName}'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('b) DeskLinkDesktopHome (920x680 Figure 1 layout & strict states)', () {
    testWidgets(
        'renders sidebar 我的设备 once per device, empty/unbound host bind, device switching, and omits UU showcase',
        (tester) async {
      tester.view.physicalSize = const Size(920, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      tester.view.physicalSize = const Size(920, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final server = _V3FakeAuthBackend();
      final bridge = _V3FakeLocalBridge(
        isWindows: true,
        isAndroid: false,
        myId: '555666777',
        uuid: 'uuid-win-self',
        hostname: 'MY-SELF-PC',
      );
      final store = DeskLinkAccountStore(
        client: server.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);
      final tracker = DeskLinkOutgoingSessionTracker();
      addTearDown(tracker.dispose);

      await store.login(username: 'alice', password: 'alice-secret');

      final ffi = _V3FakeFFI();
      addTearDown(ffi.cleanup);
      final serverModel = ServerModel(WeakReference(ffi));
      serverModel.serverId.text = '555 666 777';

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeskLinkDesktopHome(
              accountStore: store,
              serverModel: serverModel,
              sessionTracker: tracker,
              overrideServiceStopped: false,
              overrideVideoConnCount: 0,
              overridePermanentPasswordSet: true,
              overrideInstalled: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Empty account + unbound host state
      expect(find.text('暂无已绑定的设备'), findsOneWidget);
      expect(find.text(DeskLinkLabels.bindCurrentDevice), findsWidgets);
      expect(find.byType(Image), findsNothing);
      expect(find.textContaining('Demo'), findsNothing);
      expect(find.textContaining('示例'), findsNothing);

      // Technical / V2 fallback items remain strictly absent
      for (final forbidden in const [
        '按 ID 连接',
        'ID 服务器',
        '中继服务器',
        'Tailscale',
      ]) {
        expect(find.textContaining(forbidden), findsNothing);
      }

      // Fig 7 UU sidebar navigation & pinned bottom-left 设置
      expect(find.text(DeskLinkLabels.myDevicesTitle), findsOneWidget);
      expect(find.text(DeskLinkLabels.allDevicesTitle), findsOneWidget);
      expect(find.text(DeskLinkLabels.remoteAssistTitle), findsOneWidget);
      expect(find.text(DeskLinkLabels.startAssistTitle), findsOneWidget);
      expect(find.text(DeskLinkLabels.favoriteDevicesTitle), findsOneWidget);
      expect(find.text(DeskLinkLabels.settingsTabLabel), findsOneWidget);

      // Tap 将本机加入我的设备 -> binds current host cleanly, while keeping isSelf hidden from sidebar 我的设备.
      await tester.tap(find.text(DeskLinkLabels.bindCurrentDevice).first);
      await tester.pumpAndSettle();
      expect(store.isCurrentDeviceBound, isTrue);
      expect(find.text('MY-SELF-PC'), findsNothing);
      expect(find.text('当前为本机'), findsNothing);
      expect(find.text('暂无其他已绑定设备'), findsOneWidget);
      expect(find.text(DeskLinkLabels.remoteAssistTitle), findsWidgets);
      expect(find.text(DeskLinkLabels.allDevicesTitle), findsWidgets);

      // Seed two remote devices (plus duplicate spaced peerId to test dedupe)
      server.seedDevice(
        ownerUsername: 'alice',
        device: _device(peerId: '111222333', hostname: 'DEV-A', alias: '主力编译机'),
      );
      server.seedDevice(
        ownerUsername: 'alice',
        device: _device(peerId: '111 222 333', hostname: 'DEV-A-DUP', alias: '主力编译机'),
      );
      server.seedDevice(
        ownerUsername: 'alice',
        device: _device(
            peerId: '222333444', hostname: 'OFFLINE-PC', alias: '离线测试机', online: false),
      );
      await store.refreshDevices();
      await tester.pumpAndSettle();

      // 主力编译机 is deduplicated in sidebar and auto-selected in detail header (2 widgets total: sidebar + detail title).
      expect(find.text('主力编译机'), findsNWidgets(2));
      await tester.tap(find.text('主力编译机').first);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.text(DeskLinkLabels.enterDesktop), findsOneWidget);
      expect(find.text('文件传输'), findsOneWidget);
      expect(find.text('观看模式'), findsOneWidget);
      expect(find.text('终端'), findsOneWidget);
      expect(find.text('端口映射'), findsOneWidget);
      expect(find.text(DeskLinkLabels.quickLaunchTitle), findsOneWidget);

      // Clicking 离线测试机 switches to offline stage with 刷新状态
      await tester.tap(find.text('离线测试机'));
      await tester.pumpAndSettle();
      expect(find.text(DeskLinkLabels.refreshStatus), findsOneWidget);
      expect(find.text(DeskLinkLabels.enterDesktop), findsNothing);

      // Verify sidebar nav panes: 全部设备, 开始协助, 收藏设备 (isSelf still visible in 全部设备)
      await tester.tap(find.text(DeskLinkLabels.allDevicesTitle).first);
      await tester.pumpAndSettle();
      expect(find.text('共 3 台绑定设备'), findsOneWidget);
      expect(find.text('MY-SELF-PC'), findsOneWidget);
      expect(find.text('被控设置'), findsOneWidget);

      await tester.tap(find.text(DeskLinkLabels.startAssistTitle));
      await tester.pumpAndSettle();
      expect(find.text('远控伙伴设备'), findsOneWidget);

      await tester.tap(find.text(DeskLinkLabels.favoriteDevicesTitle));
      await tester.pumpAndSettle();
      expect(find.text('暂无收藏设备'), findsOneWidget);

      // Cancel heartbeat timer created by bindCurrentHost before invariant check.
      await store.logout();
    });

    testWidgets(
        'enforces online/connecting/connected/offline stage buttons, strict Fig 11 vs Fig 6 separation, and config sync retry/relogin',
        (tester) async {
      tester.view.physicalSize = const Size(920, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final server = _V3FakeAuthBackend();
      server.failBootstrapOnce = true;
      server.seedDevice(
        ownerUsername: 'alice',
        device: _device(peerId: '111222333', hostname: 'DEV-ONLINE', alias: '远控目标机'),
      );
      server.seedDevice(
        ownerUsername: 'alice',
        device: _device(
            peerId: '444555666', hostname: 'DEV-OFFLINE', alias: '离线目标机', online: false),
      );

      final bridge = _V3FakeLocalBridge(
        isWindows: true,
        isAndroid: false,
        myId: '999000111',
        uuid: 'uuid-self-999',
        hostname: 'LOCAL-WIN',
      );
      final store = DeskLinkAccountStore(
        client: server.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);
      final tracker = DeskLinkOutgoingSessionTracker();
      addTearDown(tracker.dispose);

      await store.login(username: 'alice', password: 'alice-secret');
      expect(store.configSyncError, isNotNull);

      final ffi = _V3FakeFFI();
      addTearDown(ffi.cleanup);
      final serverModel = ServerModel(WeakReference(ffi));
      serverModel.serverId.text = '999 000 111';
      serverModel.clients.add(_makeClient(id: 7, name: 'PhoneX', peerId: '888777666'));

      var videoConnCount = 1;
      var startRemoteCalls = 0;
      var focusRemoteCalls = 0;
      var cancelConnectingCalls = 0;
      var disconnectOutgoingCalls = 0;
      var disconnectIncomingCalls = 0;
      var refreshCalls = 0;
      late StateSetter hostSetState;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                hostSetState = setState;
                return DeskLinkDesktopHome(
                  accountStore: store,
                  serverModel: serverModel,
                  sessionTracker: tracker,
                  overrideHbbsOnlineStates: const {
                    '111222333': true,
                    '444555666': false,
                  },
                  overrideServiceStopped: false,
                  overrideVideoConnCount: videoConnCount,
                  overridePermanentPasswordSet: true,
                  onStartRemote: (d) {
                    startRemoteCalls++;
                    tracker.markConnecting(d.peerId);
                  },
                  onFocusRemote: (_) => focusRemoteCalls++,
                  onCancelConnecting: (d) {
                    cancelConnectingCalls++;
                    tracker.markClosed(d.peerId);
                  },
                  onDisconnectOutgoing: (d) {
                    disconnectOutgoingCalls++;
                    tracker.markClosed(d.peerId);
                  },
                  onDisconnectIncoming: () async {
                    disconnectIncomingCalls++;
                    hostSetState(() {
                      videoConnCount = 0;
                      serverModel.clients.clear();
                    });
                  },
                  onRefreshDevices: () async {
                    refreshCalls++;
                  },
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Config sync failure exposes ONLY 重新尝试 + 重新登录 buttons even when Fig 11 is active.
      expect(find.text('配置加载失败，请重试或重新登录'), findsOneWidget);
      expect(find.text(DeskLinkLabels.retryLabel), findsOneWidget);
      expect(find.text(DeskLinkLabels.reloginLabel), findsOneWidget);

      await tester.tap(find.text(DeskLinkLabels.retryLabel));
      await tester.pumpAndSettle();
      expect(store.configSyncError, isNull);
      expect(find.text('配置加载失败，请重试或重新登录'), findsNothing);

      // Fig 11 incoming control full-window view is strictly separate from Fig 6.
      expect(find.text('本机被控中'), findsOneWidget);
      expect(find.text('当前有 1 台设备正在控制此电脑'), findsOneWidget);
      expect(find.text('远程协助设备'), findsOneWidget);
      expect(find.text('PhoneX'), findsOneWidget);
      expect(find.text('本机正在控制此电脑'), findsNothing);

      // Collapse & re-expand Fig 11 before disconnecting incoming session.
      await tester.tap(find.byTooltip('收起全窗视图'));
      await tester.pumpAndSettle();
      expect(find.text('本机被控中 · 点击展开详情（1 台设备）'), findsOneWidget);
      await tester.tap(find.text('本机被控中 · 点击展开详情（1 台设备）'));
      await tester.pumpAndSettle();
      expect(find.text('本机被控中'), findsOneWidget);

      await tester.tap(find.text(DeskLinkLabels.disconnectAllControl));
      await tester.pumpAndSettle();
      expect(disconnectIncomingCalls, 1);

      // Select 远控目标机 (online idle -> 进入桌面)
      await tester.tap(find.text('远控目标机').first);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.text(DeskLinkLabels.enterDesktop), findsOneWidget);
      await tester.tap(find.text(DeskLinkLabels.enterDesktop));
      // Use pump() instead of pumpAndSettle() while CircularProgressIndicator animates.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(startRemoteCalls, 1);

      // Connecting state -> 取消连接
      expect(find.text(DeskLinkLabels.cancelConnect), findsWidgets);
      await tester.tap(find.text(DeskLinkLabels.cancelConnect).last);
      await tester.pumpAndSettle();
      expect(cancelConnectingCalls, 1);
      expect(find.text(DeskLinkLabels.enterDesktop), findsOneWidget);

      // Fig 6 Connected state -> 显示远控窗口 (focus only) + 被控中 banner + 断开所有远控
      tracker.markConnected('111222333');
      await tester.pumpAndSettle();
      expect(find.text(DeskLinkLabels.incomingControlTag), findsOneWidget);
      expect(find.text('本机正在控制此电脑'), findsOneWidget);
      expect(find.text(DeskLinkLabels.establishedConnection), findsOneWidget);
      expect(find.text(DeskLinkLabels.showRemoteWindow), findsOneWidget);
      expect(find.text(DeskLinkLabels.disconnectAllControl), findsOneWidget);

      await tester.tap(find.text(DeskLinkLabels.showRemoteWindow));
      await tester.pump();
      expect(focusRemoteCalls, 1);
      expect(startRemoteCalls, 1); // MUST NOT increment!

      await tester.tap(find.text(DeskLinkLabels.disconnectAllControl));
      await tester.pumpAndSettle();
      expect(disconnectOutgoingCalls, 1);
      expect(find.text(DeskLinkLabels.enterDesktop), findsOneWidget);

      // Offline state -> 刷新状态
      await tester.tap(find.text('离线目标机'));
      await tester.pumpAndSettle();
      expect(find.text(DeskLinkLabels.refreshStatus), findsOneWidget);
      await tester.tap(find.text(DeskLinkLabels.refreshStatus));
      await tester.pump();
      expect(refreshCalls, 1);

      // Config sync failure -> 重新登录 logs out cleanly
      await store.logout();
      server.failBootstrapOnce = true;
      await store.login(username: 'alice', password: 'alice-secret');
      await tester.pumpAndSettle();
      expect(find.text(DeskLinkLabels.reloginLabel), findsOneWidget);
      await tester.tap(find.text(DeskLinkLabels.reloginLabel));
      await tester.pumpAndSettle();
      expect(store.isAuthenticated, isFalse);
      expect(find.text(DeskLinkLabels.loginTitle), findsOneWidget);
    });

    testWidgets(
        'renders 44px XX Link window titlebar without DeskLinkLiquidCanvas or Tailscale clutter in light/dark home',
        (tester) async {
      tester.view.physicalSize = const Size(920, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final server = _V3FakeAuthBackend();
      server.seedDevice(
        ownerUsername: 'alice',
        device: _device(
          peerId: '111222333',
          hostname: 'DEV-TS',
          alias: '主力开发机',
          tailscaleIp: '100.88.12.34',
        ),
      );
      final bridge = _V3FakeLocalBridge(isWindows: true, isAndroid: false);
      final store = DeskLinkAccountStore(
        client: server.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
        tailscaleDetector: DeskLinkTailscaleDetector(
          detectOverride: () async => '100.64.20.1',
        ),
      );
      addTearDown(store.dispose);
      final tracker = DeskLinkOutgoingSessionTracker();
      addTearDown(tracker.dispose);
      await store.login(username: 'alice', password: 'alice-secret');

      final ffi = _V3FakeFFI();
      addTearDown(ffi.cleanup);
      final serverModel = ServerModel(WeakReference(ffi));
      serverModel.serverId.text = '999 000 111';

      const windowManagerChannel = MethodChannel('window_manager');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        windowManagerChannel,
        (call) async => false,
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(windowManagerChannel, null));

      for (final theme in [MyTheme.lightTheme, MyTheme.darkTheme]) {
        final tabController = DesktopTabController(tabType: DesktopTabType.main);
        tabController.add(TabInfo(
          key: kTabLabelHomePage,
          label: kTabLabelHomePage,
          closable: false,
          page: DeskLinkDesktopHome(
            accountStore: store,
            serverModel: serverModel,
            sessionTracker: tracker,
            overrideHbbsOnlineStates: const {'111222333': true},
            overrideServiceStopped: false,
            overrideVideoConnCount: 0,
            overridePermanentPasswordSet: true,
          ),
        ));

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: DesktopTab(
                controller: tabController,
                showLogo: true,
                showTitle: true,
                showMinimize: true,
                showMaximize: false,
                showClose: true,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pumpAndSettle();

        expect(find.text(DeskLinkLabels.appDisplayName), findsOneWidget);
        expect(find.byType(DeskLinkLiquidCanvas), findsNothing);
        expect(tester.getTopLeft(find.byType(DeskLinkDesktopHome)).dy,
            closeTo(44.0, 0.5));
        expect(find.textContaining('Tailscale'), findsNothing);
        expect(find.byIcon(IconFont.menu), findsNothing);
        expect(find.byType(DesktopSettingPage), findsNothing);
        expect(find.textContaining('rustdesk.com'), findsNothing);
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('c) DeskLinkSettingsView 4-tab whitelist (Fig 8 Windows vs Android)', () {
    testWidgets(
        'Windows mode exposes only whitelisted 4-tab controls and zero legacy settings or rustdesk.com',
        (tester) async {
      tester.view.physicalSize = const Size(920, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final server = _V3FakeAuthBackend();
      final bridge = _V3FakeLocalBridge(
        isWindows: true,
        isAndroid: false,
        myId: '555666777',
        uuid: 'uuid-win-settings',
        hostname: 'WIN-SETTINGS-PC',
      );
      final store = DeskLinkAccountStore(
        client: server.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'alice-secret');

      final ffi = _V3FakeFFI();
      addTearDown(ffi.cleanup);
      final serverModel = ServerModel(WeakReference(ffi));
      serverModel.serverId.text = '555 666 777';

      bool? toggledIncoming;
      var passwordConfigured = false;
      var disconnectedIncoming = false;
      var installCalled = false;
      var upgradeCalled = false;

      Widget buildView({
        required bool installed,
        required bool lowerVersion,
        required bool serviceStopped,
        required int videoConnCount,
      }) {
        return MaterialApp(
          home: Scaffold(
            body: DeskLinkSettingsServiceScope(
              onInstallService: () => installCalled = true,
              onUpgradeService: () => upgradeCalled = true,
              child: DeskLinkSettingsView(
                accountStore: store,
                serverModel: serverModel,
                isAndroidPureController: false,
                overrideServiceStopped: serviceStopped,
                overrideVideoConnCount: videoConnCount,
                overridePermanentPasswordSet: true,
                overrideInstalled: installed,
                overrideInstalledLowerVersion: lowerVersion,
                onToggleIncomingControl: (v) async => toggledIncoming = v,
                onConfigurePassword: () => passwordConfigured = true,
                onDisconnectIncoming: () async => disconnectedIncoming = true,
              ),
            ),
          ),
        );
      }

      // 1) Portable + active incoming session
      await tester.pumpWidget(buildView(
        installed: false,
        lowerVersion: false,
        serviceStopped: false,
        videoConnCount: 1,
      ));
      await tester.pumpAndSettle();

      for (final tab in const ['常规', '安全', '键盘', '网络']) {
        expect(find.text(tab), findsOneWidget);
      }

      // 常规 tab checks
      expect(find.text('alice'), findsOneWidget);
      expect(find.text(DeskLinkLabels.logoutButton), findsOneWidget);
      expect(find.text(DeskLinkLabels.bindCurrentDevice), findsOneWidget);
      expect(find.text('允许本机被远程控制'), findsOneWidget);
      expect(find.text('防止电脑休眠'), findsOneWidget);
      expect(find.textContaining('便携版运行中'), findsOneWidget);
      expect(find.text('安装系统服务'), findsOneWidget);
      expect(find.text('浅色'), findsOneWidget);
      expect(find.text('深色'), findsOneWidget);
      expect(find.text('跟随系统'), findsOneWidget);
      expect(find.text('关于 ${DeskLinkLabels.appDisplayName}'), findsOneWidget);
      expect(find.byType(DesktopSettingPage), findsNothing);

      // Bind PC -> switches to 解绑本机
      await tester.tap(find.text(DeskLinkLabels.bindCurrentDevice));
      await tester.pumpAndSettle();
      expect(store.isCurrentDeviceBound, isTrue);
      expect(find.text('解绑本机'), findsOneWidget);

      // Toggle incoming control (second '开' label corresponds to 允许本机被远程控制;
      // first '开'/'关' is on 防止电脑休眠? No, 防止电脑休眠 is below it! So first '开' is 允许本机被远程控制.)
      await tester.tap(find.text('开').first);
      await tester.pump();
      expect(toggledIncoming, isFalse);

      // Theme segmented control switches cleanly without overflow
      await tester.ensureVisible(find.text('深色'));
      await tester.tap(find.text('深色'));
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(find.text('安装系统服务'));
      await tester.tap(find.text('安装系统服务'));
      await tester.pump();
      expect(installCalled, isTrue);

      // 安全 tab checks
      await tester.tap(find.text('安全'));
      await tester.pumpAndSettle();
      expect(find.text('同账号免密直连'), findsOneWidget);
      expect(find.text('已启用'), findsOneWidget);
      expect(find.text('无人值守访问密码'), findsOneWidget);
      expect(find.text('设置 / 修改密码'), findsOneWidget);
      expect(find.text('当前被控会话'), findsOneWidget);
      expect(find.text(DeskLinkLabels.disconnectAllControl), findsOneWidget);
      expect(find.text('同步剪贴板'), findsOneWidget);

      await tester.tap(find.text('设置 / 修改密码'));
      await tester.pump();
      expect(passwordConfigured, isTrue);

      await tester.tap(find.text(DeskLinkLabels.disconnectAllControl));
      await tester.pump();
      expect(disconnectedIncoming, isTrue);

      // 键盘 tab checks
      await tester.tap(find.text('键盘'));
      await tester.pumpAndSettle();
      expect(find.text('键盘输入模式'), findsOneWidget);
      expect(find.text('Ctrl + Alt + F'), findsOneWidget);
      expect(find.text('Ctrl + Alt + →'), findsOneWidget);

      // 网络 tab checks
      await tester.tap(find.text('网络'));
      await tester.pumpAndSettle();
      expect(find.text('智能直连引擎'), findsOneWidget);
      expect(find.text('自动直连 / 中继'), findsOneWidget);
      expect(find.text('默认开启统计浮窗'), findsOneWidget);

      // Strictly ZERO forbidden technical / legacy items
      for (final forbidden in const [
        'ID 服务器',
        '中继服务器',
        'Key',
        'API',
        '端口',
        '代理',
        'Socks5',
        '编解码',
        '2FA',
        '白名单',
        'Tailscale',
        'rustdesk.com',
      ]) {
        expect(find.textContaining(forbidden), findsNothing);
      }

      // 2) Installed lower version -> honest status + 升级系统服务
      await tester.pumpWidget(buildView(
        installed: true,
        lowerVersion: true,
        serviceStopped: true,
        videoConnCount: 0,
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('常规'));
      await tester.pumpAndSettle();
      expect(find.textContaining('系统后台服务已安装'), findsOneWidget);
      await tester.tap(find.text('升级系统服务'));
      await tester.pump();
      expect(upgradeCalled, isTrue);

      // 3) Logout confirmation logs out cleanly
      await tester.tap(find.text(DeskLinkLabels.logoutButton));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(DeskLinkGlassDialog),
          matching: find.widgetWithText(
            LiquidGlassButton,
            DeskLinkLabels.logoutButton,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(store.isAuthenticated, isFalse);
    });

    testWidgets(
        'Android pure controller mode shows ONLY Account/Logout, Theme, About, Clipboard & Network summary with ZERO Windows host controls',
        (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final server = _V3FakeAuthBackend();
      final bridge = _V3FakeLocalBridge(isWindows: false, isAndroid: true);
      final store = DeskLinkAccountStore(
        client: server.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'alice-secret');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeskLinkSettingsView(
              accountStore: store,
              isAndroidPureController: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('alice'), findsOneWidget);
      expect(find.text(DeskLinkLabels.logoutButton), findsOneWidget);
      expect(find.text('主题外观'), findsOneWidget);
      expect(find.text('关于 ${DeskLinkLabels.appDisplayName}'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.byType(DesktopSettingPage), findsNothing);
      expect(find.textContaining('允许本机被远程控制'), findsNothing);
      expect(find.textContaining('将本机加入我的设备'), findsNothing);
      expect(find.textContaining('防止电脑休眠'), findsNothing);
      expect(find.textContaining('系统后台服务'), findsNothing);

      await tester.tap(find.text('安全'));
      await tester.pumpAndSettle();
      expect(find.text('同步剪贴板'), findsOneWidget);
      expect(find.textContaining('无人值守'), findsNothing);
      expect(find.textContaining('同账号免密直连'), findsNothing);
      expect(find.textContaining('当前被控会话'), findsNothing);

      await tester.tap(find.text('网络'));
      await tester.pumpAndSettle();
      expect(find.text('智能直连引擎'), findsOneWidget);
      expect(find.text('自动直连 / 中继'), findsOneWidget);
      expect(find.text('Tailscale 组网状态'), findsOneWidget);
      expect(find.text('重新检测'), findsOneWidget);
      expect(find.text('默认开启统计浮窗'), findsOneWidget);
      expect(find.textContaining('rustdesk.com'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('d) Windows Remote UI (Fig 9 & 10): SessionBar + NetworkStats + ControlCenter + HUD',
      () {
    testWidgets(
        'renders 40px Chrome DeskLinkRemoteSessionBar, NetworkStatsPopover, white ControlCenter + left submenus, bottom-right HUD, and Escape close',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final binding = _V3TestBinding();
      platformFFI.setBindingForTesting(binding);

      final ffi = _V3FakeFFI();
      addTearDown(ffi.cleanup);
      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.pi.displays.addAll([
        Display()
          ..width = 1920
          ..height = 1080,
        Display()
          ..width = 2560
          ..height = 1440,
      ]);
      ffi.ffiModel.setConnectionType('111222333', true, true, 'UDP');
      ffi.qualityMonitorModel.updateQualityStatus({
        'fps': '{"0":60}',
        'speed': '87.425',
        'delay': '12',
        'codec_format': 'H265',
        'chroma': '4:2:0',
        'video_width': '2560',
        'video_height': '1440',
        'frame_interval_p95_ms': 19,
        'decoder_impl': '硬解 (VRAM)',
      });

      const displayLabels = <String>[
        '显示器 1 · 1920×1080',
        '显示器 2 · 2560×1440',
      ];
      final startedAt = DateTime.now()
          .subtract(const Duration(minutes: 5, seconds: 42, milliseconds: 200));

      var controlCenterOpen = false;
      var networkStatsOpen = false;
      var showMetrics = false;
      var audioMuted = false;
      var imageQuality = kRemoteImageQualityBalanced;
      var targetFps = 60;
      var viewStyle = kRemoteViewStyleAdaptive;
      var isFullscreen = false;
      var displayCount = 2;
      var currentDisplay = 0;
      var ctrlAltDelCalls = 0;
      var lockScreenCalls = 0;
      var refreshVideoCalls = 0;
      var pasteTextCalls = 0;
      var fileTransferCalls = 0;
      var terminalCalls = 0;
      var disconnectCalls = 0;
      var minimizeCalls = 0;
      var maximizeCalls = 0;
      var closeCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return Stack(
                  children: [
                    Column(
                      children: [
                        DeskLinkRemoteSessionBar(
                          deviceName: '主力开发机',
                          isConnected: true,
                          connectedDuration:
                              const Duration(minutes: 5, seconds: 42),
                          latencyMs: 12,
                          displayCount: displayCount,
                          currentDisplay: currentDisplay,
                          displayLabels: displayLabels,
                          controlCenterOpen: controlCenterOpen,
                          networkStatsOpen: networkStatsOpen,
                          audioMuted: audioMuted,
                          showWindowControls: true,
                          onSelectDisplay: (idx) =>
                              setState(() => currentDisplay = idx),
                          onToggleNetworkStats: () => setState(() {
                            networkStatsOpen = !networkStatsOpen;
                            if (networkStatsOpen) controlCenterOpen = false;
                          }),
                          onToggleAudioMute: () =>
                              setState(() => audioMuted = !audioMuted),
                          onToggleControlCenter: () => setState(() {
                            controlCenterOpen = !controlCenterOpen;
                            if (controlCenterOpen) networkStatsOpen = false;
                          }),
                          onMinimize: () => minimizeCalls++,
                          onToggleMaximize: () => maximizeCalls++,
                          onClose: () => closeCalls++,
                        ),
                        Expanded(
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              Container(color: const Color(0xFF0E131D)),
                              if (showMetrics)
                                Positioned(
                                  right: 14,
                                  bottom: 14,
                                  child: SessionMetricsHud(
                                    qualityMonitorModel:
                                        ffi.qualityMonitorModel,
                                    ffiModel: ffi.ffiModel,
                                    canvasModel: ffi.canvasModel,
                                    connectedAt: startedAt,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (networkStatsOpen)
                      Positioned(
                        top: kDeskLinkRemoteBarHeight + 4,
                        left: 230,
                        child: DeskLinkNetworkStatsPopover(
                          latencyMs: 12,
                          frameDelayMs: 19,
                          fpsText: '60',
                          bitrateText: '699.4 Kbps',
                          lossRate: 0.0,
                          transportText: 'UDP P2P',
                          remoteDeviceText: '主力开发机',
                          clientVersionText: '1.5.3',
                          remoteSystemText: 'Windows',
                          decoderText: '硬解 (VRAM)',
                          codecText: 'H265',
                          resolutionText: '2560×1440',
                        ),
                      ),
                    if (controlCenterOpen)
                      Positioned(
                        top: kDeskLinkRemoteBarHeight + 4,
                        right: 12,
                        child: CallbackShortcuts(
                          bindings: <ShortcutActivator, VoidCallback>{
                            const SingleActivator(LogicalKeyboardKey.escape):
                                () => setState(() => controlCenterOpen = false),
                          },
                          child: Focus(
                            autofocus: true,
                            child: DeskLinkControlCenterPanel(
                              deviceName: '主力开发机',
                              imageQuality: imageQuality,
                              targetFps: targetFps,
                              viewStyle: viewStyle,
                              isFullscreen: isFullscreen,
                              displayCount: displayCount,
                              currentDisplay: currentDisplay,
                              displayLabels: displayLabels,
                              showMetrics: showMetrics,
                              audioMuted: audioMuted,
                              canSendCtrlAltDel: true,
                              onSelectQuality: (q) =>
                                  setState(() => imageQuality = q),
                              onSelectTargetFps: (fps) {
                                setState(() => targetFps = fps);
                                ffi.qualityMonitorModel
                                    .setTargetFps(ffi.sessionId, fps);
                              },
                              onSelectViewStyle: (s) =>
                                  setState(() => viewStyle = s),
                              onToggleFullscreen: () =>
                                  setState(() => isFullscreen = !isFullscreen),
                              onSelectDisplay: (idx) =>
                                  setState(() => currentDisplay = idx),
                              onToggleAudioMute: () =>
                                  setState(() => audioMuted = !audioMuted),
                              onSendCtrlAltDel: () => ctrlAltDelCalls++,
                              onLockScreen: () => lockScreenCalls++,
                              onRefreshVideo: () => refreshVideoCalls++,
                              onSendClipboardText: () => pasteTextCalls++,
                              onToggleMetrics: (v) =>
                                  setState(() => showMetrics = v),
                              onOpenFileTransfer: () => fileTransferCalls++,
                              onOpenTerminal: () => terminalCalls++,
                              onDisconnect: () => disconnectCalls++,
                              onClose: () =>
                                  setState(() => controlCenterOpen = false),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 40px Chrome header bar & core elements
      final barSize = tester.getSize(find.byType(DeskLinkRemoteSessionBar));
      expect(barSize.height, kDeskLinkRemoteBarHeight);
      expect(kDeskLinkRemoteBarHeight, 40.0);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.text('主力开发机'), findsOneWidget);
      expect(find.text('显示器 1'), findsOneWidget);
      expect(find.text('00:05:42'), findsOneWidget);
      expect(find.text(DeskLinkLabels.controlCenter), findsOneWidget);

      // Audio mute & window controls work
      await tester.tap(find.byTooltip('静音'));
      await tester.pump();
      expect(audioMuted, isTrue);
      await tester.tap(find.byTooltip('最小化'));
      await tester.tap(find.byTooltip('最大化'));
      await tester.tap(find.byTooltip('关闭'));
      await tester.pump();
      expect(minimizeCalls, 1);
      expect(maximizeCalls, 1);
      expect(closeCalls, 1);

      // Fig 9: Clicking signal+timer pill opens DeskLinkNetworkStatsPopover
      await tester.tap(find.text('00:05:42'));
      await tester.pumpAndSettle();
      expect(find.byType(DeskLinkNetworkStatsPopover), findsOneWidget);
      expect(find.text('网络延时：12 ms'), findsOneWidget);
      expect(find.text('帧间隔 P95:'), findsOneWidget);
      expect(find.text('19 ms'), findsOneWidget);
      expect(find.text('60 fps'), findsOneWidget);
      expect(find.text('699.4 Kbps'), findsOneWidget);
      expect(find.text('UDP P2P'), findsOneWidget);
      expect(find.text('硬解 (VRAM)'), findsOneWidget);
      expect(find.text('2560×1440'), findsOneWidget);

      // Fig 10: Opening 控制中心 closes Network Stats Popover and shows white dropdown
      await tester.tap(find.text(DeskLinkLabels.controlCenter));
      await tester.pumpAndSettle();
      expect(find.byType(DeskLinkNetworkStatsPopover), findsNothing);
      expect(find.byType(DeskLinkControlCenterPanel), findsOneWidget);
      expect(find.text('切换下一个屏幕'), findsOneWidget);
      expect(find.text('Ctrl+Alt+→'), findsOneWidget);
      expect(find.text('Ctrl+Alt+F'), findsOneWidget);

      // Stats HUD is OFF by default
      expect(find.byType(SessionMetricsHud), findsNothing);

      // Left-cascading submenu: 画质 (原画（高画质） / 流畅（低延迟） / 30 帧 / 60 帧)
      await tester.tap(find.text('画质'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('原画（高画质）'));
      await tester.pump();
      expect(imageQuality, kRemoteImageQualityBest);
      await tester.tap(find.text('流畅（低延迟）'));
      await tester.pump();
      expect(imageQuality, kRemoteImageQualityLow);
      await tester.tap(find.text('30 帧'));
      await tester.pump();
      expect(targetFps, 30);
      expect(binding.setFpsCalls, [(_testSessionId, 30)]);
      await tester.tap(find.text('60 帧'));
      await tester.pump();
      expect(targetFps, 60);
      expect(binding.setFpsCalls.last, (_testSessionId, 60));

      // Left-cascading submenu: 窗口 (原始比例 + 连接统计浮窗 -> mounts HUD)
      await tester.tap(find.text('窗口'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('原始比例'));
      await tester.pump();
      expect(viewStyle, kRemoteViewStyleOriginal);

      await tester.tap(find.text('连接统计浮窗'));
      await tester.pumpAndSettle();
      expect(showMetrics, isTrue);
      expect(find.byType(SessionMetricsHud), findsOneWidget);
      expect(find.text('UDP 直连'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(SessionMetricsHud),
          matching: find.text('60 fps'),
        ),
        findsOneWidget,
      );
      expect(find.text('699.4 Kbps'), findsOneWidget);
      expect(find.text('12 ms'), findsOneWidget);
      expect(find.text('19 ms frm.'), findsOneWidget);
      expect(find.text('1440P · H265'), findsOneWidget);

      final hudRect = tester.getRect(find.byType(SessionMetricsHud));
      expect(hudRect.right, closeTo(1280 - 14, 1.0));
      expect(hudRect.bottom, closeTo(720 - 14, 1.0));
      final ccRect = tester.getRect(find.byType(DeskLinkControlCenterPanel));
      expect(ccRect.overlaps(hudRect), isFalse);

      // Left-cascading submenu: 声音, 安全, 外设, 工具, 显示器
      await tester.tap(find.text('声音'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('开启远程声音'));
      await tester.pump();
      expect(audioMuted, isFalse);

      await tester.tap(find.text('安全'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('发送 Ctrl+Alt+Del'));
      await tester.tap(find.text('锁定远程屏幕'));
      await tester.pump();
      expect(ctrlAltDelCalls, 1);
      expect(lockScreenCalls, 1);

      await tester.tap(find.text('外设'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('刷新画面'));
      await tester.tap(find.text('粘贴文本输入'));
      await tester.pump();
      expect(refreshVideoCalls, 1);
      expect(pasteTextCalls, 1);

      await tester.tap(find.text('工具'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('文件传输'));
      await tester.tap(find.text('远程终端'));
      await tester.pump();
      expect(fileTransferCalls, 1);
      expect(terminalCalls, 1);

      await tester.tap(find.text('显示器 1').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('显示器 2 · 2560×1440'));
      await tester.pump();
      expect(currentDisplay, 1);

      // 切换下一个屏幕 & 全屏 & 退出远控
      await tester.tap(find.text('切换下一个屏幕'));
      await tester.pump();
      expect(currentDisplay, 0);

      await tester.tap(find.text('全屏'));
      await tester.pump();
      expect(isFullscreen, isTrue);
      expect(find.text('退出全屏'), findsOneWidget);

      await tester.tap(find.text('退出远控'));
      await tester.pump();
      expect(disconnectCalls, 1);

      // Escape key closes Control Center cleanly
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(controlCenterOpen, isFalse);
      expect(find.byType(DeskLinkControlCenterPanel), findsNothing);

      // '+' display picker popup in DeskLinkRemoteSessionBar switches display
      await tester.tap(find.byIcon(Icons.add_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('显示器 2 · 2560×1440').last);
      await tester.pumpAndSettle();
      expect(currentDisplay, 1);

      // RemotePage.releaseKeyboardForLocalOverlay is safe when invoked on an unmounted widget handle
      final remoteHandle = RemotePage(
        id: '111222333',
        toolbarState: ToolbarState(),
      );
      remoteHandle.releaseKeyboardForLocalOverlay();

      // Single-display host keeps 切换下一个屏幕 disabled and omits 全部屏幕
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: DeskLinkControlCenterPanel(
              deviceName: '单屏主机',
              displayCount: 1,
            ),
          ),
        ),
      );
      await tester.tap(find.text('显示器 1'));
      await tester.pumpAndSettle();
      expect(find.text('全部屏幕'), findsNothing);
    });
  });

  group('e) End-to-end Android 3-step coding journey', () {
    testWidgets(
        'Login -> 可控设备 detail -> landscape CodingToolbar + PromptSenderSheet Chinese paste + Ctrl+C + IME inset isolation -> return to 可控设备',
        (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.view.resetViewInsets();
      });

      final server = _V3FakeAuthBackend();
      server.seedDevice(
        ownerUsername: 'alice',
        device: _device(peerId: '111222333', hostname: 'DEV-PC', alias: '主力代码机'),
      );
      final bridge = _V3FakeLocalBridge(isWindows: false, isAndroid: true);
      final store = DeskLinkAccountStore(
        client: server.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);

      final ffi = _V3FakeFFI();
      addTearDown(ffi.cleanup);
      final mods = CodingModifierController();
      addTearDown(mods.dispose);

      final dispatchedKeys = <String>[];
      String? syncedPrompt;
      var imagePaintBuilds = 0;
      var bottomInset = 0.0;
      String? activePeerId;
      late StateSetter rootSetState;

      void dispatchKey({
        required String name,
        required bool down,
        required bool press,
        required bool alt,
        required bool ctrl,
        required bool shift,
        required bool command,
      }) {
        dispatchedKeys.add('$name:$down:$press:ctrl=$ctrl');
      }

      final cachedVideoLayer = RepaintBoundary(
        key: const ValueKey('desklink-video-111222333'),
        child: ImagePaint(
          ffiModel: ffi.ffiModel,
          onBuild: () => imagePaintBuilds++,
        ),
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<ImageModel>.value(value: ffi.imageModel),
            ChangeNotifierProvider<CanvasModel>.value(value: ffi.canvasModel),
          ],
          child: MaterialApp(
            builder: (context, child) {
              return StatefulBuilder(
                builder: (context, setState) {
                  rootSetState = setState;
                  final mq = MediaQuery.of(context);
                  return MediaQuery(
                    data: mq.copyWith(
                      viewInsets: EdgeInsets.only(bottom: bottomInset),
                    ),
                    child: child!,
                  );
                },
              );
            },
            home: StatefulBuilder(
              builder: (context, setHomeState) {
                if (activePeerId == null) {
                  return Scaffold(
                    body: AndroidHomePanel(
                      accountStore: store,
                      overrideHbbsOnlineStates: const {'111222333': true},
                      onConnectPeer: (id) {
                        Navigator.of(context).popUntil((r) => r.isFirst);
                        setHomeState(() => activePeerId = id);
                      },
                    ),
                  );
                }

                return Scaffold(
                  resizeToAvoidBottomInset: false,
                  body: Stack(
                    fit: StackFit.expand,
                    children: [
                      cachedVideoLayer,
                      Positioned(
                        top: 8,
                        right: 10,
                        child: TextButton(
                          onPressed: () =>
                              setHomeState(() => activePeerId = null),
                          child: const Text('返回设备页'),
                        ),
                      ),
                      Positioned.fill(
                        child: DeskLinkImeInsetPadding(
                          child: CodingToolbar(
                            modifierController: mods,
                            onDispatchKey: dispatchKey,
                            onOpenPromptComposer: () {
                              showPromptSenderSheet(
                                context: context,
                                writeAndSyncClipboard: (text) async =>
                                    syncedPrompt = text,
                                dispatchKey: dispatchKey,
                                modifierController: mods,
                              );
                            },
                            onPaste: () async {},
                            onInterrupt: () => sendRawCtrlC(
                              dispatchKey,
                              modifierController: mods,
                            ),
                            onSwitchWindow: () => sendAltTab(dispatchKey),
                            onToggleMetrics: () {},
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Step 1: Login -> lands directly on 可控设备 with zero config forms
      expect(find.text(DeskLinkLabels.loginTitle), findsOneWidget);
      await tester.enterText(find.byType(TextField).at(0), 'alice');
      await tester.enterText(find.byType(TextField).at(1), 'alice-secret');
      await tester.tap(find.text(DeskLinkLabels.loginButton));
      await tester.pumpAndSettle();

      expect(find.text('可控设备'), findsOneWidget);
      expect(find.text('主力代码机'), findsOneWidget);
      for (final tech in const ['ID 服务器', '中继', 'Key', 'API', '端口', 'Socks5', '2FA']) {
        expect(find.textContaining(tech), findsNothing);
      }

      // Step 2: Card tap -> Fig 2 detail -> 进入桌面 -> landscape coding session
      await tester.tap(find.text('主力代码机'));
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(915, 412);
      await tester.tap(find.text('进入桌面'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('desklink-video-111222333')), findsOneWidget);
      expect(imagePaintBuilds, 1);

      // Open PromptSenderSheet, paste Chinese multiline prompt, confirm appendEnter defaults false
      await tester.tap(find.text('发送文本'));
      await tester.pumpAndSettle();

      final enterSwitch = tester.widget<Switch>(find.byType(Switch));
      expect(enterSwitch.value, isFalse);

      const prompt = '请重构以下函数：\n\n  const name = "桌连";\n  return name;';
      await tester.enterText(find.byType(TextField), prompt);
      await tester.tap(find.text('发送到远端光标处（粘贴）'));
      await tester.pumpAndSettle();

      expect(syncedPrompt, prompt);
      expect(dispatchedKeys, contains('VK_V:false:true:ctrl=true'));
      expect(dispatchedKeys.any((k) => k.contains('VK_RETURN')), isFalse);

      // Ctrl+C interrupt
      dispatchedKeys.clear();
      await tester.tap(find.text('^C 中断'));
      await tester.pump();
      expect(dispatchedKeys, [
        'VK_CONTROL:true:false:ctrl=true',
        'VK_C:false:true:ctrl=true',
        'VK_CONTROL:false:false:ctrl=false',
      ]);

      // IME open/close keeps RepaintBoundary video layer build count & viewport intact
      rootSetState(() => bottomInset = 210.0);
      await tester.pump();
      expect(
        tester.getSize(find.byKey(const ValueKey('desklink-video-111222333'))),
        const Size(915, 412),
      );
      rootSetState(() => bottomInset = 0.0);
      await tester.pump();
      expect(imagePaintBuilds, 1);

      // Step 3: Return to 可控设备 cleanly
      await tester.tap(find.text('返回设备页'));
      await tester.pumpAndSettle();
      expect(find.text('可控设备'), findsOneWidget);
      expect(find.text('主力代码机'), findsOneWidget);
    });
  });

  group('f) DeskLinkOutgoingSessionTracker & DeskLinkDesktopHomeState', () {
    test('tracker normalizes IDs, handles lifecycle transitions, and reconciles live windows',
        () {
      final tracker = DeskLinkOutgoingSessionTracker();
      addTearDown(tracker.dispose);

      var notifications = 0;
      tracker.addListener(() => notifications++);

      expect(tracker.stateFor(' 111 222 333 '), DeskLinkOutgoingSessionState.idle);

      tracker.markConnecting(' 111 222 333 ');
      expect(tracker.isConnecting('111222333'), isTrue);
      expect(tracker.hasActiveSession('111222333'), isTrue);
      expect(notifications, 1);

      // Idempotent call emits no duplicate notifications
      tracker.markConnecting('111222333');
      expect(notifications, 1);

      tracker.markConnected('111 222 333');
      expect(tracker.isConnected('111222333'), isTrue);
      expect(notifications, 2);

      // Reconcile drops stale peers, retains connecting, and keeps new live
      // windows in connecting until connectedPeerIds confirms them.
      tracker.markConnecting('222 333 444');
      tracker.reconcileActivePeers({'222 333 444', '555666777'});
      expect(tracker.stateFor('111222333'), DeskLinkOutgoingSessionState.idle);
      expect(tracker.stateFor('222333444'),
          DeskLinkOutgoingSessionState.connecting);
      expect(tracker.stateFor('555666777'),
          DeskLinkOutgoingSessionState.connecting);
      tracker.reconcileActivePeers(
        {'222 333 444', '555666777'},
        connectedPeerIds: {'555666777'},
      );
      expect(
          tracker.stateFor('555666777'), DeskLinkOutgoingSessionState.connected);

      tracker.clearAll();
      expect(tracker.activePeerIds, isEmpty);
    });

    testWidgets(
        'DeskLinkDesktopHomeState openSettings/closeSettings and focus/reconcile transition cleanly',
        (tester) async {
      tester.view.physicalSize = const Size(920, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final server = _V3FakeAuthBackend();
      server.seedDevice(
        ownerUsername: 'alice',
        device: _device(peerId: '111222333', hostname: 'REMOTE-DEV', alias: '远端主力'),
      );
      final bridge = _V3FakeLocalBridge(isWindows: true, isAndroid: false);
      final store = DeskLinkAccountStore(
        client: server.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);
      final tracker = DeskLinkOutgoingSessionTracker();
      addTearDown(tracker.dispose);

      await store.login(username: 'alice', password: 'alice-secret');

      final homeKey = GlobalKey<DeskLinkDesktopHomeState>();
      var startCalls = 0;
      var focusCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeskLinkDesktopHome(
              key: homeKey,
              accountStore: store,
              sessionTracker: tracker,
              overrideHbbsOnlineStates: const {'111222333': true},
              overrideServiceStopped: false,
              overrideVideoConnCount: 0,
              overridePermanentPasswordSet: true,
              onStartRemote: (d) {
                startCalls++;
                tracker.markConnected(d.peerId);
              },
              onFocusRemote: (_) => focusCalls++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      homeKey.currentState!.openSettings();
      await tester.pumpAndSettle();
      expect(find.byType(DeskLinkSettingsView), findsOneWidget);

      homeKey.currentState!.closeSettings();
      await tester.pumpAndSettle();
      expect(find.byType(DeskLinkSettingsView), findsNothing);

      // Start remote once -> connected -> focus only
      await tester.tap(find.text(DeskLinkLabels.enterDesktop));
      await tester.pumpAndSettle();
      expect(startCalls, 1);
      expect(find.text(DeskLinkLabels.showRemoteWindow), findsOneWidget);

      await tester.tap(find.text(DeskLinkLabels.showRemoteWindow));
      await tester.pump();
      expect(focusCalls, 1);
      expect(startCalls, 1);

      // Reconcile closed window -> returns to 进入桌面
      tracker.reconcileActivePeers(const <String>{});
      await tester.pumpAndSettle();
      expect(find.text(DeskLinkLabels.enterDesktop), findsOneWidget);
    });

    testWidgets(
        'Fig 11 本机被控中 groups 本账号设备 vs 远程协助设备, disconnects single client, and handles fallback card',
        (tester) async {
      tester.view.physicalSize = const Size(920, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final server = _V3FakeAuthBackend();
      server.seedDevice(
        ownerUsername: 'alice',
        device: _device(peerId: '111222333', hostname: 'OWN-LAPTOP', alias: '我的笔记本'),
      );
      final bridge = _V3FakeLocalBridge(isWindows: true, isAndroid: false);
      final store = DeskLinkAccountStore(
        client: server.createClient(),
        sessionCodec: const FallbackSecureSessionCodec(),
        bridge: bridge,
      );
      addTearDown(store.dispose);
      await store.login(username: 'alice', password: 'alice-secret');

      final ffi = _V3FakeFFI();
      addTearDown(ffi.cleanup);
      final serverModel = ServerModel(WeakReference(ffi));
      serverModel.serverId.text = '999 000 111';
      serverModel.clients.addAll([
        _makeClient(id: 10, name: 'Laptop', peerId: '111 222 333'),
        _makeClient(id: 11, name: 'GuestHelper', peerId: '777888999'),
      ]);

      final closedClientIds = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeskLinkDesktopHome(
              accountStore: store,
              serverModel: serverModel,
              overrideServiceStopped: false,
              overrideVideoConnCount: 2,
              overrideIncomingStartedAt:
                  DateTime.now().subtract(const Duration(seconds: 75)),
              onDisconnectIncomingClient: (client) async {
                closedClientIds.add(client.id);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('本机被控中'), findsOneWidget);
      expect(find.text('当前有 2 台设备正在控制此电脑'), findsOneWidget);
      expect(find.text('本账号设备'), findsOneWidget);
      expect(find.text('我的笔记本'), findsOneWidget);
      expect(find.text('远程协助设备'), findsOneWidget);
      expect(find.text('GuestHelper'), findsOneWidget);
      expect(find.text('00:01:15'), findsOneWidget);

      await tester.tap(find.text('断开远控').last);
      await tester.pump();
      expect(closedClientIds, [11]);
    });
  });
}

class _V3RecordingTransport implements DeskLinkHttpTransport {
  final Future<DeskLinkHttpResponse> Function(DeskLinkHttpRequest req) handler;

  _V3RecordingTransport(this.handler);

  @override
  Future<DeskLinkHttpResponse> send(DeskLinkHttpRequest request) => handler(request);

  @override
  void close() {}
}

class _V3FakeLocalBridge implements DeskLinkLocalBridge {
  @override
  bool isWindows;
  @override
  bool isAndroid;
  @override
  String platformName;

  String myId;
  String uuid;
  String hostname;
  final bool unattendedEnabled = true;

  Map<String, String> options = <String, String>{};
  final Map<String, String> localOptions = <String, String>{};
  List<String> favs = <String>[];
  final Map<String, Map<String, String>> peers =
      <String, Map<String, String>>{};
  String lastRemoteId = '';

  _V3FakeLocalBridge({
    this.isWindows = true,
    this.isAndroid = false,
    this.myId = '100200300',
    this.uuid = 'uuid-host-001',
    this.hostname = 'DEV-WORKSTATION',
  }) : platformName = isWindows ? 'windows' : 'android';

  @override
  Future<String> getOptionsJson() async => jsonEncode(options);

  @override
  Future<void> setOptionsJson(String json) async {
    final decoded = jsonDecode(json) as Map<String, dynamic>;
    options = decoded.map((k, v) => MapEntry(k, '$v'));
  }

  @override
  String getLocalOption(String key) => localOptions[key] ?? '';

  @override
  Future<void> setLocalOption(String key, String value) async {
    if (value.isEmpty) {
      localOptions.remove(key);
    } else {
      localOptions[key] = value;
    }
  }

  @override
  Future<List<String>> getFav() async => List<String>.from(favs);

  @override
  Future<void> storeFav(List<String> favs) async {
    this.favs = List<String>.from(favs);
  }

  @override
  Future<void> loadFavPeers() async {}

  @override
  Future<void> loadRecentPeers() async {}

  @override
  Future<String> loadRecentPeersJson() async => '[]';

  @override
  Future<String> getPeerOption(String id, String key) async =>
      peers[id]?[key] ?? '';

  @override
  Future<void> setPeerAlias(String id, String alias) async {
    final entry = peers.putIfAbsent(id, () => <String, String>{});
    if (alias.isEmpty) {
      entry.remove('alias');
    } else {
      entry['alias'] = alias;
    }
  }

  @override
  Future<void> forgetPassword(String id) async {}

  @override
  Future<void> removePeer(String id) async {
    peers.remove(id);
  }

  @override
  Future<String> getLastRemoteId() async => lastRemoteId;

  @override
  Future<void> clearRemoteId() async {
    lastRemoteId = '';
  }

  @override
  Future<String> getMyId() async => myId;

  @override
  Future<String> getUuid() async => uuid;

  @override
  Future<String> getHostname() async => hostname;

  @override
  Future<bool> isUnattendedEnabled() async => unattendedEnabled;
}

class _V3FakeAuthBackend {
  final Map<String, ({int id, String username, String password})> users = {
    'alice': (id: 1, username: 'alice', password: 'alice-secret'),
    'bob': (id: 2, username: 'bob', password: 'bob-secret'),
  };
  final Map<String, String> tokens = <String, String>{};
  final Map<String, ({int ownerId, String deviceUuid, DeskLinkDeviceInfo info})>
      devices =
      <String, ({int ownerId, String deviceUuid, DeskLinkDeviceInfo info})>{};

  final Map<String, dynamic> serverConfigJson = <String, dynamic>{
    'id_server': '192.0.2.10',
    'relay_server': '',
    'key': base64Encode(List<int>.generate(32, (i) => (i * 9 + 1) & 0xff)),
    'api_server': '',
  };

  bool failBootstrapOnce = false;
  bool failBootstrapNext = false;
  int _tokenSeq = 0;

  void seedDevice({
    required String ownerUsername,
    required DeskLinkDeviceInfo device,
    String? deviceUuid,
  }) {
    final user = users[ownerUsername]!;
    devices[device.peerId] = (
      ownerId: user.id,
      deviceUuid: deviceUuid ?? 'uuid-${device.peerId}',
      info: device,
    );
  }

  DeskLinkAccountClient createClient() {
    return DeskLinkAccountClient(
      baseUrl: 'https://auth.desklink.internal:18443',
      transport: _V3RecordingTransport(_handle),
    );
  }

  Future<DeskLinkHttpResponse> _handle(DeskLinkHttpRequest req) async {
    final path = req.uri.path;
    final body = (req.body != null && req.body!.trim().isNotEmpty)
        ? Map<String, dynamic>.from(jsonDecode(req.body!) as Map)
        : <String, dynamic>{};

    if (path == '/api/v1/auth/login' && req.method == 'POST') {
      final username = (body['username'] as String? ?? '').trim();
      final password = body['password'] as String? ?? '';
      final user = users[username];
      if (user == null || user.password != password) {
        return _json(401, {
          'error': 'INVALID_CREDENTIALS',
          'message': '用户名或密码错误',
        });
      }
      final tok = 'tok_${user.username}_${++_tokenSeq}';
      tokens[tok] = user.username;
      return _json(200, {
        'access_token': tok,
        'user': {'id': user.id, 'username': user.username},
        'server_config': serverConfigJson,
        'device_access_key': 'v3-acct-access-key',
      });
    }

    final authHeader = req.headers[HttpHeaders.authorizationHeader] ?? '';
    if (!authHeader.startsWith('Bearer ')) {
      return _json(401, {'error': 'UNAUTHORIZED', 'message': '未登录'});
    }
    final tok = authHeader.substring('Bearer '.length).trim();
    final username = tokens[tok];
    if (username == null) {
      return _json(401, {'error': 'UNAUTHORIZED', 'message': '会话失效'});
    }
    final user = users[username]!;

    if (path == '/api/v1/auth/logout' && req.method == 'POST') {
      tokens.remove(tok);
      return _json(200, {'ok': true});
    }

    if (path == '/api/v1/bootstrap' && req.method == 'GET') {
      if (failBootstrapOnce || failBootstrapNext) {
        failBootstrapOnce = false;
        failBootstrapNext = false;
        return _json(503, {
          'error': 'BOOTSTRAP_UNAVAILABLE',
          'message': '配置同步失败，请稍后重试',
        });
      }
      return _json(200, {
        'user': {'id': user.id, 'username': user.username},
        'server_config': serverConfigJson,
        'devices': _forUser(user.id).map((d) => d.toJson()).toList(),
        'device_access_key': 'v3-acct-access-key',
      });
    }

    if (path == '/api/v1/devices' && req.method == 'GET') {
      return _json(200, {
        'devices': _forUser(user.id).map((d) => d.toJson()).toList(),
      });
    }

    if (path == '/api/v1/devices/bind' && req.method == 'POST') {
      final peerId = (body['peer_id'] as String? ?? '').trim();
      final deviceUuid = (body['device_uuid'] as String? ?? '').trim();
      final hostname = (body['hostname'] as String? ?? '').trim();
      final alias = (body['alias'] as String? ?? '').trim();
      final unattended = body['unattended_enabled'] == true;

      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final info = DeskLinkDeviceInfo(
        peerId: peerId,
        hostname: hostname,
        alias: alias,
        os: 'windows',
        online: true,
        lastSeenAt: now,
        unattendedEnabled: unattended,
        boundAt: now,
      );
      devices[peerId] = (ownerId: user.id, deviceUuid: deviceUuid, info: info);
      return _json(200, {'ok': true, 'device': info.toJson()});
    }

    if (path == '/api/v1/devices/unbind' && req.method == 'POST') {
      final peerId = (body['peer_id'] as String? ?? '').trim();
      devices.remove(peerId);
      return _json(200, {'ok': true, 'deleted': true});
    }

    if (path == '/api/v1/devices/offline' && req.method == 'POST') {
      return _json(200, {'ok': true});
    }

    return _json(404, {'error': 'NOT_FOUND', 'message': 'not found'});
  }

  List<DeskLinkDeviceInfo> _forUser(int ownerId) => devices.values
      .where((e) => e.ownerId == ownerId)
      .map((e) => e.info)
      .toList(growable: false);

  DeskLinkHttpResponse _json(int status, Map<String, dynamic> payload) =>
      DeskLinkHttpResponse(
        statusCode: status,
        headers: const {HttpHeaders.contentTypeHeader: 'application/json'},
        body: jsonEncode(payload),
      );
}

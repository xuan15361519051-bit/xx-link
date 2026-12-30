import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/desklink/android_device_detail_page.dart';
import 'package:flutter_hbb/desklink/android_profile_page.dart';
import 'package:flutter_hbb/desklink/android_remote_assist_page.dart';
import 'package:flutter_hbb/desklink/desklink_account_store.dart';
import 'package:flutter_hbb/desklink/desklink_motion.dart';
import 'package:flutter_hbb/desklink/desklink_theme.dart';
import 'package:flutter_hbb/desklink/desklink_update_service.dart';
import 'package:flutter_hbb/mobile/pages/settings_page.dart';
import 'package:flutter_hbb/web/settings_page.dart';
import '../../common.dart';
import '../../models/platform_model.dart';
import '../../models/state_model.dart';
import 'connection_page.dart';

abstract class PageShape extends Widget {
  final String title = "";
  final Widget icon = Icon(null);
  final List<Widget> appBarActions = [];
}

class HomePage extends StatefulWidget {
  static final homeKey = GlobalKey<HomePageState>();

  final bool? overrideIsAndroid;
  final DeskLinkAccountStore? accountStore;

  HomePage({
    this.overrideIsAndroid,
    this.accountStore,
  }) : super(key: homeKey);

  @override
  HomePageState createState() => HomePageState();
}

class HomePageState extends State<HomePage> with WidgetsBindingObserver {
  var _selectedIndex = 0;
  int get selectedIndex => _selectedIndex;
  final List<PageShape> _pages = [];
  StreamSubscription? _uniLinksSubscription;
  bool get isChatPageCurrentTab => false;

  DeskLinkAccountStore? get _effectiveAccountStore {
    if (widget.accountStore != null) return widget.accountStore;
    if (isTest) return null;
    return DeskLinkAccountStore.instance;
  }

  void _selectTab(int index) {
    if (_selectedIndex == index) return;
    FocusManager.instance.primaryFocus?.unfocus();
    unawaited(DeskLinkHaptics.selection());
    setState(() {
      _selectedIndex = index;
    });
  }

  void switchToDevicesTab() {
    _selectTab(0);
  }

  void refreshPages() {
    setState(() {
      initPages();
    });
  }

  bool get _isAndroidTarget => widget.overrideIsAndroid ?? isAndroid;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    initPages();
    if (!isWeb && !isTest) {
      _uniLinksSubscription = listenUniLinks();
    }
    final store = _effectiveAccountStore;
    if (!isTest && _isAndroidTarget && store != null) {
      unawaited(store.initialize());
    }
  }

  @override
  void didUpdateWidget(covariant HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.accountStore, widget.accountStore)) {
      initPages();
      final store = _effectiveAccountStore;
      if (!isTest && _isAndroidTarget && store != null) {
        unawaited(store.initialize());
      }
    }
  }

  @override
  void dispose() {
    _uniLinksSubscription?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final store = _effectiveAccountStore;
    if (state == AppLifecycleState.resumed &&
        !isTest &&
        _isAndroidTarget &&
        store != null) {
      unawaited(store.refreshLocalTailscaleIp());
    }
  }

  void initPages() {
    _pages.clear();
    if (!bind.isIncomingOnly()) {
      if (_isAndroidTarget && _effectiveAccountStore?.manualOnly == true) {
        if (!isTest) DeskLinkUpdateService.instance.ensureAutoCheckStarted();
      } else {
        _pages.add(ConnectionPage(
          appBarActions: const [],
          accountStore: widget.accountStore,
          overrideIsAndroid: widget.overrideIsAndroid,
        ));
      }
      if (_isAndroidTarget) {
        _pages.add(AndroidRemoteAssistPage(accountStore: widget.accountStore));
      }
    }
    if (_isAndroidTarget) {
      _pages.add(AndroidProfilePage(accountStore: widget.accountStore));
    } else {
      _pages.add(SettingsPage());
    }
  }

  @override
  Widget build(BuildContext context) {
    final safeIndex =
        _pages.isEmpty ? 0 : _selectedIndex.clamp(0, _pages.length - 1);
    final androidOverlayStyle = UuAndroidColors.systemOverlayStyleOf(context);
    final tabDuration = DeskLinkMotion.effectiveDuration(
      context,
      const Duration(milliseconds: 180),
    );
    return PopScope(
        canPop: _selectedIndex == 0,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && _selectedIndex != 0) {
            _selectTab(0);
          }
        },
        child: _isAndroidTarget
            ? AnnotatedRegion<SystemUiOverlayStyle>(
                value: androidOverlayStyle,
                child: Scaffold(
                  backgroundColor: UuAndroidColors.pageBgOf(context),
                  body: IndexedStack(
                    index: safeIndex,
                    children: [
                      for (int i = 0; i < _pages.length; i++)
                        AnimatedOpacity(
                          opacity: i == safeIndex ? 1.0 : 0.0,
                          duration: tabDuration,
                          curve: DeskLinkMotion.easeOut,
                          child: AnimatedSlide(
                            offset: i == safeIndex
                                ? Offset.zero
                                : const Offset(0.0, 0.015),
                            duration: tabDuration,
                            curve: DeskLinkMotion.easeOut,
                            child: TickerMode(
                              enabled: i == safeIndex,
                              child: _pages[i],
                            ),
                          ),
                        ),
                    ],
                  ),
                  bottomNavigationBar:
                      _buildAndroidBottomNav(context, safeIndex),
                ),
              )
            : Scaffold(
                // backgroundColor: MyTheme.grayBg,
                appBar: AppBar(
                  centerTitle: true,
                  title: appTitle(),
                  actions: _pages.elementAt(safeIndex).appBarActions,
                ),
                bottomNavigationBar: BottomNavigationBar(
                  key: navigationBarKey,
                  items: _pages
                      .map((page) => BottomNavigationBarItem(
                          icon: page.icon, label: page.title))
                      .toList(),
                  currentIndex: safeIndex,
                  type: BottomNavigationBarType.fixed,
                  selectedItemColor: MyTheme.accent, //
                  unselectedItemColor: MyTheme.darkGray,
                  onTap: _selectTab,
                ),
                body: _pages.elementAt(safeIndex),
              ));
  }

  Widget _wrapAndroidNavIcon(
    BuildContext context,
    Widget icon, {
    required bool active,
  }) {
    final isDark = UuAndroidColors.isDark(context);
    final primaryBlue = UuAndroidColors.primaryBlueOf(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
      decoration: active
          ? BoxDecoration(
              color: primaryBlue.withOpacity(isDark ? 0.18 : 0.10),
              borderRadius: BorderRadius.circular(DeskLinkRadii.pill),
            )
          : null,
      child: icon,
    );
  }

  BottomNavigationBarItem _buildAndroidNavItem(
    BuildContext context,
    PageShape page,
  ) {
    BottomNavigationBarItem buildItem(IconData outlined, IconData filled) {
      return BottomNavigationBarItem(
        icon: _wrapAndroidNavIcon(context, Icon(outlined), active: false),
        activeIcon: _wrapAndroidNavIcon(context, Icon(filled), active: true),
        label: page.title,
      );
    }

    if (page is ConnectionPage) {
      return buildItem(Icons.devices_outlined, Icons.devices_rounded);
    }
    if (page is AndroidRemoteAssistPage) {
      return buildItem(Icons.widgets_outlined, Icons.widgets_rounded);
    }
    if (page is AndroidProfilePage) {
      return buildItem(Icons.person_outline_rounded, Icons.person_rounded);
    }
    return BottomNavigationBarItem(icon: page.icon, label: page.title);
  }

  Widget _buildAndroidBottomNav(BuildContext context, int safeIndex) {
    final cardBg = UuAndroidColors.cardBgOf(context);
    final hairline = UuAndroidColors.hairlineOf(context);
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        border: Border(
          top: BorderSide(color: hairline, width: 1.0),
        ),
      ),
      child: SafeArea(
        top: false,
        child: MediaQuery.removePadding(
          context: context,
          removeBottom: true,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 58),
            child: Theme(
              data: Theme.of(context).copyWith(
                splashFactory: NoSplash.splashFactory,
                splashColor: Colors.transparent,
                highlightColor: Colors.transparent,
              ),
              child: BottomNavigationBar(
                key: navigationBarKey,
                currentIndex: safeIndex,
                type: BottomNavigationBarType.fixed,
                backgroundColor: cardBg,
                elevation: 0,
                enableFeedback: false,
                selectedItemColor: UuAndroidColors.primaryBlueOf(context),
                unselectedItemColor: UuAndroidColors.textMutedOf(context),
                selectedFontSize: DeskLinkTypeScale.sizeMicro,
                unselectedFontSize: DeskLinkTypeScale.sizeMicro,
                iconSize: 22,
                selectedLabelStyle: const TextStyle(
                  fontSize: DeskLinkTypeScale.sizeMicro,
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                  fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
                ),
                unselectedLabelStyle: const TextStyle(
                  fontSize: DeskLinkTypeScale.sizeMicro,
                  fontWeight: FontWeight.w400,
                  height: 1.25,
                  fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
                ),
                items: _pages
                    .map((page) => _buildAndroidNavItem(context, page))
                    .toList(),
                onTap: _selectTab,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget appTitle() {
    final rawName = bind.mainGetAppNameSync();
    final name = (rawName == 'DeskLink' || rawName == 'XX Link' || rawName == 'XXLinkCommunity')
        ? DeskLinkLabels.appDisplayName
        : rawName;
    return Text(name);
  }
}

class WebHomePage extends StatelessWidget {
  final connectionPage =
      ConnectionPage(appBarActions: <Widget>[const WebSettingsPage()]);

  @override
  Widget build(BuildContext context) {
    stateGlobal.isInMainPage = true;
    handleUnilink(context);
    return Scaffold(
      // backgroundColor: MyTheme.grayBg,
      appBar: AppBar(
        centerTitle: true,
        title: Text("${bind.mainGetAppNameSync()} (Preview)"),
        actions: connectionPage.appBarActions,
      ),
      body: connectionPage,
    );
  }

  handleUnilink(BuildContext context) {
    if (webInitialLink.isEmpty) {
      return;
    }
    final link = webInitialLink;
    webInitialLink = '';
    final splitter = ["/#/", "/#", "#/", "#"];
    var fakelink = '';
    for (var s in splitter) {
      if (link.contains(s)) {
        var list = link.split(s);
        if (list.length < 2 || list[1].isEmpty) {
          return;
        }
        list.removeAt(0);
        fakelink = "rustdesk://${list.join(s)}";
        break;
      }
    }
    if (fakelink.isEmpty) {
      return;
    }
    final uri = Uri.tryParse(fakelink);
    if (uri == null) {
      return;
    }
    final args = urlLinkToCmdArgs(uri);
    if (args == null || args.isEmpty) {
      return;
    }
    bool isFileTransfer = false;
    bool isViewCamera = false;
    bool isTerminal = false;
    String? id;
    String? password;
    var loginMethod = '';
    for (int i = 0; i < args.length; i++) {
      switch (args[i]) {
        case '--connect':
        case '--play':
          id = args[i + 1];
          i++;
          break;
        case '--file-transfer':
          isFileTransfer = true;
          id = args[i + 1];
          i++;
          break;
        case '--view-camera':
          isViewCamera = true;
          id = args[i + 1];
          i++;
          break;
        case '--terminal':
          isTerminal = true;
          id = args[i + 1];
          i++;
          break;
        case '--terminal-admin':
          setEnvTerminalAdmin();
          isTerminal = true;
          id = args[i + 1];
          i++;
          break;
        case '--password':
          password = args[i + 1];
          i++;
          break;
        case '--request-approval':
          loginMethod = 'request-approval';
          break;
        default:
          break;
      }
    }
    if (id != null) {
      connect(context, id, 
        isFileTransfer: isFileTransfer, 
        isViewCamera: isViewCamera, 
        isTerminal: isTerminal,
        loginMethod: loginMethod,
        password: password);
    }
  }
}

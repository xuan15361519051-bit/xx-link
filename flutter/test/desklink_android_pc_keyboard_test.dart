import 'package:flutter/material.dart';
import 'package:flutter_hbb/desklink/android_shortcut_bar.dart';
import 'package:flutter_hbb/desklink/android_virtual_pc_keyboard.dart';
import 'package:flutter_hbb/desklink/coding_toolbar.dart';
import 'package:flutter_test/flutter_test.dart';

class _KeyCall {
  final String name;
  final bool down;
  final bool press;
  final bool alt;
  final bool ctrl;
  final bool shift;
  final bool command;

  const _KeyCall({
    required this.name,
    required this.down,
    required this.press,
    required this.alt,
    required this.ctrl,
    required this.shift,
    required this.command,
  });

  @override
  String toString() =>
      '$name:down=$down:press=$press:c=$ctrl:a=$alt:s=$shift:w=$command';
}

class _RecordedDispatcher {
  final List<_KeyCall> calls = <_KeyCall>[];

  void call({
    required String name,
    required bool down,
    required bool press,
    required bool alt,
    required bool ctrl,
    required bool shift,
    required bool command,
  }) {
    calls.add(_KeyCall(
      name: name,
      down: down,
      press: press,
      alt: alt,
      ctrl: ctrl,
      shift: shift,
      command: command,
    ));
  }

  void clear() => calls.clear();
}

void main() {
  group('AndroidVirtualPcKeyboard', () {
    testWidgets('supports true multi-touch hold+tap combo without sticky leak',
        (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final mods = CodingModifierController();
      final dispatcher = _RecordedDispatcher();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: AndroidVirtualPcKeyboard(
                modifierController: mods,
                onDispatchKey: dispatcher.call,
              ),
            ),
          ),
        ),
      );

      final ctrlCenter =
          tester.getCenter(find.byKey(const ValueKey('pc-kbd-key-mod-ctrl')));
      final cCenter = tester.getCenter(find.text('C'));
      final vCenter = tester.getCenter(find.text('V'));

      final ctrlGesture = await tester.startGesture(ctrlCenter);
      await tester.pump();

      await tester.tapAt(cCenter);
      await tester.pump();
      await tester.tapAt(vCenter);
      await tester.pump();

      await ctrlGesture.up();
      await tester.pump();

      expect(mods.hasArmedModifiers, isFalse);
      expect(dispatcher.calls.map((e) => e.toString()).toList(), [
        'VK_CONTROL:down=true:press=false:c=true:a=false:s=false:w=false',
        'VK_C:down=false:press=true:c=true:a=false:s=false:w=false',
        'VK_V:down=false:press=true:c=true:a=false:s=false:w=false',
        'VK_CONTROL:down=false:press=false:c=false:a=false:s=false:w=false',
      ]);
    });

    testWidgets('supports sticky one-shot and double-tap lock modifiers',
        (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final mods = CodingModifierController();
      final dispatcher = _RecordedDispatcher();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: AndroidVirtualPcKeyboard(
                modifierController: mods,
                onDispatchKey: dispatcher.call,
              ),
            ),
          ),
        ),
      );

      // Single tap Shift -> oneShot -> tap A -> clears oneShot
      await tester.tap(find.text('Shift'));
      await tester.pump();
      expect(mods.stateOf(CodingModifier.shift), CodingModifierState.oneShot);

      await tester.tap(find.text('A'));
      await tester.pump();
      expect(mods.stateOf(CodingModifier.shift), CodingModifierState.off);
      expect(dispatcher.calls.map((e) => e.toString()).toList(), [
        'VK_SHIFT:down=true:press=false:c=false:a=false:s=true:w=false',
        'VK_A:down=false:press=true:c=false:a=false:s=true:w=false',
        'VK_SHIFT:down=false:press=false:c=false:a=false:s=false:w=false',
      ]);

      // Quick double tap Ctrl -> locked -> persists across multiple keys
      dispatcher.clear();
      final ctrlKey = find.byKey(const ValueKey('pc-kbd-key-mod-ctrl'));
      await tester.tap(ctrlKey);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(ctrlKey);
      await tester.pump();
      expect(mods.stateOf(CodingModifier.ctrl), CodingModifierState.locked);

      await tester.tap(find.text('A'));
      await tester.pump();
      await tester.tap(find.text('B'));
      await tester.pump();
      expect(mods.stateOf(CodingModifier.ctrl), CodingModifierState.locked);
      expect(
        dispatcher.calls.where((c) => c.name == 'VK_A').single.ctrl,
        isTrue,
      );
      expect(
        dispatcher.calls.where((c) => c.name == 'VK_B').single.ctrl,
        isTrue,
      );
    });

    testWidgets('Fn toggles F1-F12, PgUp/PgDn, and PrtScr', (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final dispatcher = _RecordedDispatcher();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: AndroidVirtualPcKeyboard(
                onDispatchKey: dispatcher.call,
              ),
            ),
          ),
        ),
      );

      expect(find.text('Home'), findsOneWidget);
      expect(find.text('End'), findsOneWidget);
      expect(find.text('Ins'), findsOneWidget);
      expect(find.text('F5'), findsNothing);

      await tester.tap(find.byKey(AndroidVirtualPcKeyboard.fnToggleKey));
      await tester.pump();

      expect(find.text('F1'), findsOneWidget);
      expect(find.text('F5'), findsOneWidget);
      expect(find.text('F12'), findsOneWidget);
      expect(find.text('PgUp'), findsOneWidget);
      expect(find.text('PgDn'), findsOneWidget);
      expect(find.text('PrtScr'), findsOneWidget);

      await tester.tap(find.text('F5'));
      await tester.pump();
      expect(dispatcher.calls.single.name, 'VK_F5');
      expect(dispatcher.calls.single.press, isTrue);
    });

    testWidgets('auto-repeats navigation/edit keys at 350ms delay and 65ms interval',
        (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final dispatcher = _RecordedDispatcher();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: AndroidVirtualPcKeyboard(
                onDispatchKey: dispatcher.call,
              ),
            ),
          ),
        ),
      );

      final leftGesture =
          await tester.startGesture(tester.getCenter(find.text('←')));
      await tester.pump();
      expect(dispatcher.calls.length, 1);
      expect(dispatcher.calls.last.name, 'VK_LEFT');

      // Before 350ms: no repeat yet.
      await tester.pump(const Duration(milliseconds: 300));
      expect(dispatcher.calls.length, 1);

      // At 350ms: first repeat fires.
      await tester.pump(const Duration(milliseconds: 55));
      expect(dispatcher.calls.length, 2);

      // Next 130ms (2x 65ms intervals): two more repeats.
      await tester.pump(const Duration(milliseconds: 130));
      expect(dispatcher.calls.length, 4);

      await leftGesture.up();
      await tester.pump(const Duration(milliseconds: 200));
      expect(dispatcher.calls.length, 4);
    });

    testWidgets('dispose releases held modifiers and cancels repeat timers',
        (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final dispatcher = _RecordedDispatcher();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: AndroidVirtualPcKeyboard(
                onDispatchKey: dispatcher.call,
              ),
            ),
          ),
        ),
      );

      final ctrlGesture = await tester.startGesture(
          tester.getCenter(find.byKey(const ValueKey('pc-kbd-key-mod-ctrl'))));
      await tester.pump();
      final backGesture =
          await tester.startGesture(tester.getCenter(find.text('⌫')));
      await tester.pump();

      expect(
        dispatcher.calls.any((c) => c.name == 'VK_CONTROL' && c.down),
        isTrue,
      );

      // Unmount while both fingers are still down.
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      await tester.pump(const Duration(milliseconds: 500));

      expect(
        dispatcher.calls
            .any((c) => c.name == 'VK_CONTROL' && !c.down && !c.press),
        isTrue,
      );
      final countAfterDispose = dispatcher.calls.length;
      await tester.pump(const Duration(milliseconds: 300));
      expect(dispatcher.calls.length, countAfterDispose);

      // Clean up gesture handles.
      await backGesture.cancel();
      await ctrlGesture.cancel();
    });

    testWidgets('renders landscape and portrait pages with zero overflow',
        (tester) async {
      final errors = <FlutterErrorDetails>[];
      final oldHandler = FlutterError.onError;
      FlutterError.onError = (details) => errors.add(details);
      addTearDown(() => FlutterError.onError = oldHandler);

      // Landscape 800x400
      tester.view.physicalSize = const Size(800, 400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: AndroidVirtualPcKeyboard(isPeerMacOS: true),
            ),
          ),
        ),
      );
      expect(find.text('Cmd'), findsAtLeastNWidgets(1));
      expect(find.text('主键盘'), findsNothing);
      expect(errors, isEmpty);

      // Portrait 360x640 (narrow portrait zero overflow)
      tester.view.physicalSize = const Size(360, 640);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: AndroidVirtualPcKeyboard(),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(errors, isEmpty);

      // Portrait 390x844
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: AndroidVirtualPcKeyboard(),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('主键盘'), findsOneWidget);
      expect(find.text('功能/F1-F12'), findsOneWidget);
      expect(find.text('导航/数字'), findsOneWidget);

      await tester.tap(find.text('功能/F1-F12'));
      await tester.pump();
      expect(find.text('F1'), findsOneWidget);
      expect(find.text('F12'), findsOneWidget);

      await tester.tap(find.text('导航/数字'));
      await tester.pump();
      expect(find.text('PgUp'), findsOneWidget);
      expect(find.text('PgDn'), findsOneWidget);

      expect(errors, isEmpty);
    });

    testWidgets('opacity slider updates and persists via option key',
        (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = <String, String>{
        kAndroidPcKeyboardOpacityOptionKey: '0.60',
      };
      double? latestOpacity;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: AndroidVirtualPcKeyboard(
                readOption: (k) => store[k] ?? '',
                writeOption: (k, v) async => store[k] = v,
                onOpacityChanged: (v) => latestOpacity = v,
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(AndroidVirtualPcKeyboard.opacityToggleKey));
      await tester.pump();

      final sliderFinder =
          find.byKey(AndroidVirtualPcKeyboard.opacitySliderKey);
      expect(sliderFinder, findsOneWidget);
      expect(tester.widget<Slider>(sliderFinder).value, closeTo(0.60, 0.01));

      await tester.drag(sliderFinder, const Offset(120, 0));
      await tester.pumpAndSettle();

      expect(latestOpacity, isNotNull);
      expect(latestOpacity!, greaterThan(0.60));
      expect(
        double.parse(store[kAndroidPcKeyboardOpacityOptionKey]!),
        closeTo(latestOpacity!, 0.02),
      );
    });

    testWidgets('top bar actions fire callbacks', (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var imeTapped = false;
      var promptTapped = false;
      var shortcutTapped = false;
      var closeTapped = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: AndroidVirtualPcKeyboard(
                onSwitchToSystemIme: () => imeTapped = true,
                onOpenPromptSender: () => promptTapped = true,
                onToggleShortcutBar: () => shortcutTapped = true,
                onClose: () => closeTapped = true,
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(AndroidVirtualPcKeyboard.imeSwitchKey));
      await tester.tap(find.byKey(AndroidVirtualPcKeyboard.promptSenderKey));
      await tester.tap(find.byKey(AndroidVirtualPcKeyboard.shortcutBarKey));
      await tester.tap(find.byKey(AndroidVirtualPcKeyboard.closeKey));
      await tester.pump();

      expect(imeTapped, isTrue);
      expect(promptTapped, isTrue);
      expect(shortcutTapped, isTrue);
      expect(closeTapped, isTrue);
    });

    testWidgets(
        'uses pure matte borderless flat style with zero BackdropFilter or jargon',
        (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: AndroidVirtualPcKeyboard(),
            ),
          ),
        ),
      );

      final rootFinder = find.byKey(AndroidVirtualPcKeyboard.rootKey);
      expect(
        find.descendant(
          of: rootFinder,
          matching: find.byType(BackdropFilter),
        ),
        findsNothing,
      );

      final containerWidgets = tester.widgetList<Container>(
        find.descendant(of: rootFinder, matching: find.byType(Container)),
      );
      for (final container in containerWidgets) {
        final decoration = container.decoration;
        if (decoration is BoxDecoration) {
          expect(decoration.border, isNull);
        }
      }

      final textWidgets = tester.widgetList<Text>(
        find.descendant(of: rootFinder, matching: find.byType(Text)),
      );
      for (final text in textWidgets) {
        final data = text.data ?? '';
        expect(data.contains('IME'), isFalse);
        expect(data.contains('Trackpad'), isFalse);
        expect(data.contains('dp'), isFalse);
      }
    });

    testWidgets('onHeightChanged fires positive height and resets to 0.0 on dispose',
        (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final heights = <double>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: AndroidVirtualPcKeyboard(
                onHeightChanged: heights.add,
              ),
            ),
          ),
        ),
      );

      expect(heights, isNotEmpty);
      final initialHeight = heights.last;
      expect(initialHeight, greaterThan(0.0));

      await tester.tap(find.byKey(AndroidVirtualPcKeyboard.opacityToggleKey));
      await tester.pump();
      expect(heights.last, greaterThan(initialHeight));

      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      expect(heights.last, 0.0);
    });

    testWidgets(
        'releases held modifiers and cancels repeat timers on readOnly flip and app pause',
        (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final dispatcher = _RecordedDispatcher();
      var readOnly = false;
      late StateSetter hostSetState;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                hostSetState = setState;
                return Align(
                  alignment: Alignment.bottomCenter,
                  child: AndroidVirtualPcKeyboard(
                    onDispatchKey: dispatcher.call,
                    readOnly: readOnly,
                  ),
                );
              },
            ),
          ),
        ),
      );

      final ctrlFinder = find.byKey(const ValueKey('pc-kbd-key-mod-ctrl'));
      final backFinder = find.text('⌫');

      // Hold Ctrl + Backspace (triggers Ctrl down + repeat timer), then flip readOnly.
      final ctrl1 = await tester.startGesture(tester.getCenter(ctrlFinder));
      final back1 = await tester.startGesture(tester.getCenter(backFinder));
      await tester.pump();
      expect(
        dispatcher.calls.any((c) => c.name == 'VK_CONTROL' && c.down),
        isTrue,
      );

      dispatcher.clear();
      hostSetState(() => readOnly = true);
      await tester.pump();

      expect(
        dispatcher.calls
            .any((c) => c.name == 'VK_CONTROL' && !c.down && !c.press),
        isTrue,
      );
      final countAfterReadOnly = dispatcher.calls.length;
      await tester.pump(const Duration(milliseconds: 500));
      expect(dispatcher.calls.length, countAfterReadOnly);
      await back1.cancel();
      await ctrl1.cancel();

      // Re-enable input, hold Ctrl + Backspace, then pause app lifecycle.
      hostSetState(() => readOnly = false);
      await tester.pump();
      final ctrl2 = await tester.startGesture(tester.getCenter(ctrlFinder));
      final back2 = await tester.startGesture(tester.getCenter(backFinder));
      await tester.pump();

      dispatcher.clear();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();

      expect(
        dispatcher.calls
            .any((c) => c.name == 'VK_CONTROL' && !c.down && !c.press),
        isTrue,
      );
      final countAfterPause = dispatcher.calls.length;
      await tester.pump(const Duration(milliseconds: 500));
      expect(dispatcher.calls.length, countAfterPause);
      await back2.cancel();
      await ctrl2.cancel();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
  });

  group('AndroidCustomShortcut JSON & AndroidShortcutFloatingBar', () {
    test('parse and encode custom shortcuts round-trip and tolerate bad JSON',
        () {
      const items = [
        AndroidCustomShortcut(
          id: '1',
          label: 'Ctrl+Shift+P',
          ctrl: true,
          shift: true,
          keyName: 'VK_P',
        ),
        AndroidCustomShortcut(
          id: '2',
          label: 'Ctrl+`',
          ctrl: true,
          keyName: '`',
        ),
      ];

      final encoded = encodeAndroidCustomShortcuts(items);
      final decoded = parseAndroidCustomShortcuts(encoded);
      expect(decoded, items);
      expect(parseAndroidCustomShortcuts('not-json'), isEmpty);
      expect(parseAndroidCustomShortcuts('{"bad":true}'), isEmpty);
    });

    testWidgets('dispatches built-in presets and adapts Cmd labels for macOS',
        (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final dispatcher = _RecordedDispatcher();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidShortcutFloatingBar(
              onDispatchKey: dispatcher.call,
            ),
          ),
        ),
      );

      expect(find.text('Esc'), findsOneWidget);
      expect(find.text('Ctrl+C'), findsOneWidget);
      expect(find.text('Alt+Tab'), findsOneWidget);
      expect(find.text('^C'), findsOneWidget);

      await tester.ensureVisible(find.text('Ctrl+S'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ctrl+S'));
      await tester.pump();
      expect(dispatcher.calls.map((e) => e.toString()).toList(), [
        'VK_CONTROL:down=true:press=false:c=true:a=false:s=false:w=false',
        'VK_S:down=false:press=true:c=true:a=false:s=false:w=false',
        'VK_CONTROL:down=false:press=false:c=false:a=false:s=false:w=false',
      ]);

      dispatcher.clear();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidShortcutFloatingBar(
              isPeerMacOS: true,
              onDispatchKey: dispatcher.call,
            ),
          ),
        ),
      );
      expect(find.text('Cmd+C'), findsOneWidget);
      expect(find.text('Cmd+Tab'), findsOneWidget);

      await tester.ensureVisible(find.text('Cmd+C'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cmd+C'));
      await tester.pump();
      expect(
        dispatcher.calls.where((c) => c.name == 'VK_C').single.command,
        isTrue,
      );
    });

    testWidgets('drag handle enforces >=10dp drag slop and clamps to SafeArea',
        (tester) async {
      tester.view.physicalSize = const Size(800, 420);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(800, 420),
              padding: EdgeInsets.only(top: 24, bottom: 16, left: 12, right: 12),
            ),
            child: Scaffold(
              body: AndroidShortcutFloatingBar(
                onDispatchKey: ({
                  required String name,
                  required bool down,
                  required bool press,
                  required bool alt,
                  required bool ctrl,
                  required bool shift,
                  required bool command,
                }) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final handleFinder = find.byKey(AndroidShortcutFloatingBar.dragHandleKey);
      final initialTopLeft = tester.getTopLeft(handleFinder);

      // Jitter < 10dp does not move the bar.
      final jitter = await tester.startGesture(tester.getCenter(handleFinder));
      await jitter.moveBy(const Offset(5, 4));
      await tester.pump();
      await jitter.up();
      await tester.pump();
      expect(tester.getTopLeft(handleFinder), initialTopLeft);

      // Drag >= 10dp moves the bar, clamped inside SafeArea.
      final drag = await tester.startGesture(tester.getCenter(handleFinder));
      await drag.moveBy(const Offset(12, 0));
      await tester.pump();
      await drag.moveBy(const Offset(40, 80));
      await tester.pump();
      await drag.up();
      await tester.pump();

      final movedTopLeft = tester.getTopLeft(handleFinder);
      expect(movedTopLeft.dx, greaterThan(initialTopLeft.dx));
      expect(movedTopLeft.dy, greaterThan(initialTopLeft.dy));

      // Drag way past bottom-right to verify SafeArea clamping.
      final clampDrag =
          await tester.startGesture(tester.getCenter(handleFinder));
      await clampDrag.moveBy(const Offset(20, 0));
      await tester.pump();
      await clampDrag.moveBy(const Offset(1500, 1500));
      await tester.pump();
      await clampDrag.up();
      await tester.pump();

      final clampedRect = tester.getRect(handleFinder);
      expect(clampedRect.bottom, lessThanOrEqualTo(420 - 16));
      expect(clampedRect.right, lessThanOrEqualTo(800 - 12));
    });

    testWidgets('custom combo editor adds, persists, dispatches, and deletes',
        (tester) async {
      tester.view.physicalSize = const Size(844, 480);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = <String, String>{};
      final dispatcher = _RecordedDispatcher();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidShortcutFloatingBar(
              onDispatchKey: dispatcher.call,
              readOption: (k) => store[k] ?? '',
              writeOption: (k, v) async => store[k] = v,
            ),
          ),
        ),
      );

      // Open editor dialog.
      await tester.tap(find.byKey(AndroidShortcutFloatingBar.addCustomButtonKey));
      await tester.pumpAndSettle();

      // Toggle Shift in addition to default Ctrl, keep key VK_P -> Ctrl+Shift+P.
      await tester.tap(find.text('Shift'));
      await tester.pump();
      await tester.tap(find.byKey(AndroidCustomShortcutEditorDialog.addSubmitKey));
      await tester.pumpAndSettle();

      // Close editor dialog.
      await tester.tap(find.byIcon(Icons.close_rounded).last);
      await tester.pumpAndSettle();

      expect(find.text('Ctrl+Shift+P'), findsOneWidget);
      final saved = parseAndroidCustomShortcuts(
        store[kAndroidCustomShortcutsOptionKey] ?? '',
      );
      expect(saved.length, 1);
      expect(saved.single.label, 'Ctrl+Shift+P');
      expect(saved.single.ctrl, isTrue);
      expect(saved.single.shift, isTrue);
      expect(saved.single.keyName, 'VK_P');

      // Tap newly added custom shortcut pill.
      await tester.tap(find.text('Ctrl+Shift+P'));
      await tester.pump();
      expect(
        dispatcher.calls.where((c) => c.name == 'VK_P').single.ctrl,
        isTrue,
      );
      expect(
        dispatcher.calls.where((c) => c.name == 'VK_P').single.shift,
        isTrue,
      );

      // Re-open editor and delete custom shortcut.
      await tester.tap(find.byKey(AndroidShortcutFloatingBar.addCustomButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('custom-shortcut-delete-${saved.single.id}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.close_rounded).last);
      await tester.pumpAndSettle();

      expect(find.text('Ctrl+Shift+P'), findsNothing);
      expect(
        parseAndroidCustomShortcuts(
          store[kAndroidCustomShortcutsOptionKey] ?? '',
        ),
        isEmpty,
      );
    });
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_hbb/desklink/android_shortcut_bar.dart';
import 'package:flutter_hbb/desklink/android_virtual_mouse_bar.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordedKeyCall {
  final String name;
  final bool down;
  final bool press;
  final bool alt;
  final bool ctrl;
  final bool shift;
  final bool command;

  _RecordedKeyCall({
    required this.name,
    required this.down,
    required this.press,
    required this.alt,
    required this.ctrl,
    required this.shift,
    required this.command,
  });
}

void main() {
  group('AndroidVirtualMouseBar', () {
    testWidgets(
        'renders ~72x112 matte mouse silhouette with zero BackdropFilter and zero Chinese button labels',
        (tester) async {
      tester.view.physicalSize = const Size(915, 412);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidVirtualMouseBar(
              onSendMouse: (_, __) {},
              onScroll: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final barFinder = find.byKey(AndroidVirtualMouseBar.barKey);
      expect(barFinder, findsOneWidget);
      final barSize = tester.getSize(barFinder);
      expect(barSize.width, closeTo(72.0, 1.0));
      expect(barSize.height, closeTo(112.0, 1.0));

      expect(find.byType(BackdropFilter), findsNothing);
      for (final forbidden in ['拖拽锁', '左键', '中键', '右键', '滚轮']) {
        expect(find.text(forbidden), findsNothing);
      }

      expect(find.byKey(AndroidVirtualMouseBar.leftButtonKey), findsOneWidget);
      expect(
          find.byKey(AndroidVirtualMouseBar.rightButtonKey), findsOneWidget);
      expect(
          find.byKey(AndroidVirtualMouseBar.scrollStripKey), findsOneWidget);
      expect(
          find.byKey(AndroidVirtualMouseBar.middleButtonKey), findsOneWidget);
      expect(
          find.byKey(AndroidVirtualMouseBar.dragLockButtonKey), findsOneWidget);
      expect(find.byKey(AndroidVirtualMouseBar.dragHandleKey), findsOneWidget);
    });

    testWidgets(
        'enforces >=10dp drag slop, clamps to SafeArea and rightEdgeAvoidance, supports two-handed hold, drag-lock via icon & double-tap, middle click, scroll inversion, and clean dispose',
        (tester) async {
      tester.view.physicalSize = const Size(915, 412);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final mouseEvents = <(String, MouseButtons)>[];
      final leftHoldStates = <bool>[];
      final dragLockStates = <bool>[];
      final scrollDeltas = <int>[];
      final blockedRects = <Rect?>[];
      var hapticTicks = 0;
      var canvasDrags = 0;
      var invertScroll = false;
      late StateSetter hostSetState;

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(915, 412),
              padding: EdgeInsets.all(16),
            ),
            child: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) {
                  hostSetState = setState;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      Listener(
                        key: const ValueKey('test-canvas-surface'),
                        behavior: HitTestBehavior.opaque,
                        onPointerMove: (_) => canvasDrags++,
                        child: const ColoredBox(color: Colors.black),
                      ),
                      AndroidVirtualMouseBar(
                        onSendMouse: (type, button) =>
                            mouseEvents.add((type, button)),
                        onScroll: scrollDeltas.add,
                        onLeftHoldChanged: leftHoldStates.add,
                        onDragLockChanged: dragLockStates.add,
                        onBlockedRectChanged: blockedRects.add,
                        onHapticTick: () => hapticTicks++,
                        invertScroll: invertScroll,
                        rightEdgeAvoidance: 68.0,
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final barFinder = find.byKey(AndroidVirtualMouseBar.barKey);
      final handleFinder = find.byKey(AndroidVirtualMouseBar.dragHandleKey);
      final leftFinder = find.byKey(AndroidVirtualMouseBar.leftButtonKey);
      final rightFinder = find.byKey(AndroidVirtualMouseBar.rightButtonKey);
      final stripFinder = find.byKey(AndroidVirtualMouseBar.scrollStripKey);
      final dragLockFinder =
          find.byKey(AndroidVirtualMouseBar.dragLockButtonKey);

      expect(blockedRects.last, isNotNull);

      // 1. Drag handle >=10dp slop & SafeArea + rightEdgeAvoidance clamping.
      final initialBarRect = tester.getRect(barFinder);
      final jitterGesture =
          await tester.startGesture(tester.getCenter(handleFinder));
      await jitterGesture.moveBy(const Offset(5, 5));
      await tester.pump();
      expect(tester.getRect(barFinder), initialBarRect);
      await jitterGesture.up();
      await tester.pump();

      final dragRight =
          await tester.startGesture(tester.getCenter(handleFinder));
      await dragRight.moveBy(const Offset(1200, -300));
      await dragRight.up();
      await tester.pump();
      final clampedRightRect = tester.getRect(barFinder);
      // 915 - 16 (safe right) - 68 (right rail) - 8 (margin) = 823.0
      expect(clampedRightRect.right, lessThanOrEqualTo(823.0 + 0.5));
      expect(clampedRightRect.top, greaterThanOrEqualTo(24.0 - 0.5));

      // 2. Single left tap -> down + up.
      await tester.tap(leftFinder);
      await tester.pump(const Duration(milliseconds: 350));
      expect(mouseEvents, [
        ('down', MouseButtons.left),
        ('up', MouseButtons.left),
      ]);
      expect(leftHoldStates, [true, false]);

      // 3. Independent pointerId two-handed left-hold drag.
      mouseEvents.clear();
      leftHoldStates.clear();
      final p1 = await tester.startGesture(
        tester.getCenter(leftFinder),
        pointer: 101,
      );
      await tester.pump();
      expect(mouseEvents, [('down', MouseButtons.left)]);
      expect(leftHoldStates, [true]);

      final p2 = await tester.startGesture(const Offset(450, 200), pointer: 102);
      await p2.moveBy(const Offset(60, 25));
      await p2.up();
      await tester.pump();
      expect(canvasDrags, greaterThan(0));
      expect(mouseEvents, [('down', MouseButtons.left)]);

      await p1.up();
      await tester.pump(const Duration(milliseconds: 350));
      expect(mouseEvents, [
        ('down', MouseButtons.left),
        ('up', MouseButtons.left),
      ]);
      expect(leftHoldStates, [true, false]);

      // 4a. Drag-lock toggle via lock icon button.
      mouseEvents.clear();
      leftHoldStates.clear();
      dragLockStates.clear();
      await tester.tap(dragLockFinder);
      await tester.pump();
      expect(mouseEvents, [('down', MouseButtons.left)]);
      expect(leftHoldStates, [true]);
      expect(dragLockStates, [true]);

      await tester.tap(dragLockFinder);
      await tester.pump();
      expect(mouseEvents, [
        ('down', MouseButtons.left),
        ('up', MouseButtons.left),
      ]);
      expect(leftHoldStates, [true, false]);
      expect(dragLockStates, [true, false]);

      // 4b. Drag-lock toggle via double-tap on left button.
      mouseEvents.clear();
      leftHoldStates.clear();
      dragLockStates.clear();
      await tester.tap(leftFinder);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(leftFinder);
      await tester.pump(const Duration(milliseconds: 350));
      expect(mouseEvents, [
        ('down', MouseButtons.left),
        ('up', MouseButtons.left),
        ('down', MouseButtons.left),
      ]);
      expect(dragLockStates, [true]);
      expect(leftHoldStates, [true, false, true]);

      // Tapping left button once while drag-locked releases the lock cleanly.
      await tester.tap(leftFinder);
      await tester.pump(const Duration(milliseconds: 350));
      expect(dragLockStates, [true, false]);
      expect(mouseEvents.last, ('up', MouseButtons.left));

      // 5. Short tap on wheel strip triggers middle click; right button triggers right click.
      mouseEvents.clear();
      await tester.tap(stripFinder);
      await tester.pump();
      await tester.tap(rightFinder);
      await tester.pump();
      expect(mouseEvents, [
        ('down', MouseButtons.wheel),
        ('up', MouseButtons.wheel),
        ('down', MouseButtons.right),
        ('up', MouseButtons.right),
      ]);

      // Long press >=250ms on wheel strip does NOT emit middle click.
      mouseEvents.clear();
      final longWheel = await tester.startGesture(
        tester.getCenter(stripFinder),
        pointer: 205,
      );
      await tester.pump(const Duration(milliseconds: 300));
      await longWheel.up();
      await tester.pump();
      expect(mouseEvents, isEmpty);

      // 6. Scroll strip fractional accumulator + invertScroll sign reversal.
      mouseEvents.clear();
      scrollDeltas.clear();
      hapticTicks = 0;
      final scrollGesture = await tester.startGesture(
        tester.getCenter(stripFinder),
        pointer: 201,
      );
      await scrollGesture.moveBy(const Offset(0, 10));
      await tester.pump();
      expect(scrollDeltas, isEmpty);
      await scrollGesture.moveBy(const Offset(0, 10)); // +1 notch
      await tester.pump();
      expect(scrollDeltas, [1]);
      expect(hapticTicks, 1);
      await scrollGesture.up();
      await tester.pump();
      // Scroll gesture >= 6dp must NOT emit middle click on release.
      expect(mouseEvents, isEmpty);

      hostSetState(() => invertScroll = true);
      await tester.pump();
      scrollDeltas.clear();
      final invertedScroll = await tester.startGesture(
        tester.getCenter(stripFinder),
        pointer: 202,
      );
      await invertedScroll.moveBy(const Offset(0, 20)); // -1 notch
      await tester.pump();
      expect(scrollDeltas, [-1]);
      await invertedScroll.up();
      await tester.pump();

      // 7. Dispose releases active drag lock & held right button and clears blockedRect.
      mouseEvents.clear();
      leftHoldStates.clear();
      await tester.tap(dragLockFinder);
      await tester.pump();
      await tester.startGesture(
        tester.getCenter(rightFinder),
        pointer: 301,
      );
      await tester.pump();
      expect(mouseEvents, [
        ('down', MouseButtons.left),
        ('down', MouseButtons.right),
      ]);
      mouseEvents.clear();
      leftHoldStates.clear();

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();
      expect(mouseEvents, contains(('up', MouseButtons.left)));
      expect(mouseEvents, contains(('up', MouseButtons.right)));
      expect(leftHoldStates, [false]);
      expect(blockedRects.last, isNull);
    });

    testWidgets(
        'releases active holds and drag lock on readOnly flip and app pause',
        (tester) async {
      tester.view.physicalSize = const Size(915, 412);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final mouseEvents = <(String, MouseButtons)>[];
      final dragLockStates = <bool>[];
      final scrollDeltas = <int>[];
      var readOnly = false;
      late StateSetter hostSetState;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                hostSetState = setState;
                return AndroidVirtualMouseBar(
                  onSendMouse: (type, button) =>
                      mouseEvents.add((type, button)),
                  onScroll: scrollDeltas.add,
                  onDragLockChanged: dragLockStates.add,
                  readOnly: readOnly,
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final leftFinder = find.byKey(AndroidVirtualMouseBar.leftButtonKey);
      final rightFinder = find.byKey(AndroidVirtualMouseBar.rightButtonKey);
      final dragLockFinder =
          find.byKey(AndroidVirtualMouseBar.dragLockButtonKey);
      final stripFinder = find.byKey(AndroidVirtualMouseBar.scrollStripKey);

      // Hold left + drag lock + right + scroll, then flip readOnly false -> true.
      await tester.tap(dragLockFinder);
      await tester.pump();
      final rightGesture = await tester.startGesture(
        tester.getCenter(rightFinder),
        pointer: 401,
      );
      final scrollGesture = await tester.startGesture(
        tester.getCenter(stripFinder),
        pointer: 402,
      );
      await tester.pump();

      mouseEvents.clear();
      dragLockStates.clear();
      scrollDeltas.clear();

      hostSetState(() => readOnly = true);
      await tester.pump();

      expect(mouseEvents, contains(('up', MouseButtons.left)));
      expect(mouseEvents, contains(('up', MouseButtons.right)));
      expect(dragLockStates, [false]);

      // Continuing scroll move or releasing pointers while readOnly emits nothing.
      mouseEvents.clear();
      await scrollGesture.moveBy(const Offset(0, 40));
      await tester.pump();
      await scrollGesture.up();
      await rightGesture.up();
      await tester.pump();
      expect(scrollDeltas, isEmpty);
      expect(mouseEvents, isEmpty);

      // Flip back to writable, hold left button, then pause lifecycle.
      hostSetState(() => readOnly = false);
      await tester.pump();
      final leftGesture = await tester.startGesture(
        tester.getCenter(leftFinder),
        pointer: 403,
      );
      await tester.pump();
      mouseEvents.clear();

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();

      expect(mouseEvents, [('up', MouseButtons.left)]);
      await leftGesture.up();
      await tester.pump();
      expect(mouseEvents, [('up', MouseButtons.left)]);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
  });

  group('AndroidShortcutFloatingBar', () {
    testWidgets(
        'renders borderless matte tiles with zero BackdropFilter, enforces rightEdgeAvoidance snapping, and triggers built-in & ^C combos',
        (tester) async {
      tester.view.physicalSize = const Size(915, 412);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final calls = <_RecordedKeyCall>[];
      final blockedRects = <Rect?>[];

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(915, 412),
              padding: EdgeInsets.only(left: 12, top: 16, right: 12, bottom: 16),
            ),
            child: Scaffold(
              body: AndroidShortcutFloatingBar(
                rightEdgeAvoidance: 68.0,
                onBlockedRectChanged: blockedRects.add,
                onDispatchKey: ({
                  required String name,
                  required bool down,
                  required bool press,
                  required bool alt,
                  required bool ctrl,
                  required bool shift,
                  required bool command,
                }) {
                  calls.add(_RecordedKeyCall(
                    name: name,
                    down: down,
                    press: press,
                    alt: alt,
                    ctrl: ctrl,
                    shift: shift,
                    command: command,
                  ));
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byKey(AndroidShortcutFloatingBar.rootKey), findsOneWidget);
      expect(blockedRects.last, isNotNull);

      // Drag bar toward the right edge -> snaps cleanly left of the 68dp rail.
      final handleFinder = find.byKey(AndroidShortcutFloatingBar.dragHandleKey);
      final drag = await tester.startGesture(tester.getCenter(handleFinder));
      await drag.moveBy(const Offset(16, 0));
      await tester.pump();
      await drag.moveBy(const Offset(800, 40));
      await tester.pump();
      await drag.up();
      await tester.pumpAndSettle();

      final barBox = find.descendant(
        of: find.byKey(AndroidShortcutFloatingBar.rootKey),
        matching: find.byWidgetPredicate(
          (w) => w is Container && w.constraints?.minHeight == 40,
        ),
      );
      final snappedRect = tester.getRect(barBox);
      // 915 - 12 (safe right) - 68 (right rail) - 8 (margin) = 827.0
      expect(snappedRect.right, closeTo(827.0, 1.0));

      // Built-in Esc & ^C triggers.
      await tester.ensureVisible(find.text('Esc'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Esc'));
      await tester.pump();
      expect(calls.any((c) => c.name == 'VK_ESCAPE'), isTrue);

      calls.clear();
      await tester.ensureVisible(find.text('^C'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('^C'));
      await tester.pump();
      expect(
        calls.any((c) => c.name == 'VK_C' && c.ctrl && c.press),
        isTrue,
      );

      // Dispose clears blockedRect.
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();
      expect(blockedRects.last, isNull);
    });

    testWidgets(
        'opens matte borderless custom shortcut editor via + and long-press without overflow on narrow screens, adds, triggers, and deletes custom combo',
        (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = <String, String>{};
      final calls = <_RecordedKeyCall>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AndroidShortcutFloatingBar(
              readOption: (k) => store[k] ?? '',
              writeOption: (k, v) async => store[k] = v,
              onDispatchKey: ({
                required String name,
                required bool down,
                required bool press,
                required bool alt,
                required bool ctrl,
                required bool shift,
                required bool command,
              }) {
                calls.add(_RecordedKeyCall(
                  name: name,
                  down: down,
                  press: press,
                  alt: alt,
                  ctrl: ctrl,
                  shift: shift,
                  command: command,
                ));
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open editor via + button.
      await tester.tap(find.byKey(AndroidShortcutFloatingBar.addCustomButtonKey));
      await tester.pumpAndSettle();
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.text('自定义快捷键组合'), findsOneWidget);

      await tester.tap(find.text('Shift'));
      await tester.pump();
      await tester.tap(find.byKey(AndroidCustomShortcutEditorDialog.addSubmitKey));
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.close_rounded).last);
      await tester.pumpAndSettle();

      expect(find.text('Ctrl+Shift+P'), findsOneWidget);
      await tester.tap(find.text('Ctrl+Shift+P'));
      await tester.pump();
      expect(
        calls.any((c) => c.name == 'VK_P' && c.ctrl && c.shift),
        isTrue,
      );

      // Long-press on the custom shortcut tile re-opens editor to delete it.
      await tester.longPress(find.text('Ctrl+Shift+P'));
      await tester.pumpAndSettle();
      final saved = parseAndroidCustomShortcuts(
        store[kAndroidCustomShortcutsOptionKey] ?? '',
      );
      expect(saved, hasLength(1));
      await tester.tap(
        find.byKey(ValueKey('custom-shortcut-delete-${saved.single.id}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.close_rounded).last);
      await tester.pumpAndSettle();

      expect(find.text('Ctrl+Shift+P'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}

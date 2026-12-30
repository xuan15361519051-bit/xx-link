import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/desklink/coding_toolbar.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordedKeyCall {
  final String name;
  final bool down;
  final bool press;
  final bool alt;
  final bool ctrl;
  final bool shift;
  final bool command;

  const _RecordedKeyCall({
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
  group('CodingModifierController', () {
    test('single tap -> oneShot, quick double tap -> locked, next tap -> off',
        () {
      var now = DateTime(2026, 1, 1, 12, 0, 0);
      final ctrl = CodingModifierController(clock: () => now);

      expect(ctrl.stateOf(CodingModifier.ctrl), CodingModifierState.off);

      ctrl.tap(CodingModifier.ctrl);
      expect(ctrl.stateOf(CodingModifier.ctrl), CodingModifierState.oneShot);

      now = now.add(const Duration(milliseconds: 200));
      ctrl.tap(CodingModifier.ctrl);
      expect(ctrl.stateOf(CodingModifier.ctrl), CodingModifierState.locked);

      now = now.add(const Duration(seconds: 5));
      ctrl.tap(CodingModifier.ctrl);
      expect(ctrl.stateOf(CodingModifier.ctrl), CodingModifierState.off);
    });

    test('slow second tap clears oneShot to off', () {
      var now = DateTime(2026, 1, 1, 12, 0, 0);
      final ctrl = CodingModifierController(clock: () => now);

      ctrl.tap(CodingModifier.alt);
      expect(ctrl.stateOf(CodingModifier.alt), CodingModifierState.oneShot);

      now = now.add(const Duration(milliseconds: 900));
      ctrl.tap(CodingModifier.alt);
      expect(ctrl.stateOf(CodingModifier.alt), CodingModifierState.off);
    });

    test('consumeOneShot clears oneShot modifiers but keeps locked ones', () {
      var now = DateTime(2026, 1, 1, 12, 0, 0);
      final ctrl = CodingModifierController(clock: () => now);

      ctrl.tap(CodingModifier.ctrl); // oneShot
      ctrl.doubleTap(CodingModifier.shift); // locked
      ctrl.tap(CodingModifier.win); // oneShot

      expect(ctrl.ctrlArmed, isTrue);
      expect(ctrl.shiftArmed, isTrue);
      expect(ctrl.winArmed, isTrue);

      ctrl.consumeOneShot();

      expect(ctrl.stateOf(CodingModifier.ctrl), CodingModifierState.off);
      expect(ctrl.stateOf(CodingModifier.win), CodingModifierState.off);
      expect(ctrl.stateOf(CodingModifier.shift), CodingModifierState.locked);
    });
  });

  group('Coding key dispatchers', () {
    test('wraps key with armed modifiers and clears only oneShot', () {
      final calls = <_RecordedKeyCall>[];
      void dispatch({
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
      }

      final mods = CodingModifierController();
      mods.tap(CodingModifier.ctrl); // oneShot
      mods.doubleTap(CodingModifier.shift); // locked

      sendKeyWithCodingModifiers(
        dispatch: dispatch,
        modifierController: mods,
        keyName: 'VK_TAB',
      );

      expect(calls.map((c) => '${c.name}:${c.down}:${c.press}').toList(), [
        'VK_CONTROL:true:false',
        'VK_SHIFT:true:false',
        'VK_TAB:false:true',
        'VK_SHIFT:false:false',
        'VK_CONTROL:false:false',
      ]);
      expect(calls[2].ctrl, isTrue);
      expect(calls[2].shift, isTrue);
      expect(mods.ctrlArmed, isFalse);
      expect(mods.isLocked(CodingModifier.shift), isTrue);
    });

    test('normalizes uppercase soft-keyboard letter when modifiers are armed',
        () {
      expect(
        normalizeKeyNameForModifiers('C', hasArmedModifiers: true),
        'VK_C',
      );
      expect(
        normalizeKeyNameForModifiers('C', hasArmedModifiers: false),
        'C',
      );
    });

    test('resolveCodingKeyNameFromKeyEvent maps non-modifier keys only', () {
      const shiftDown = KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.shiftLeft,
        logicalKey: LogicalKeyboardKey.shiftLeft,
        timeStamp: Duration.zero,
      );
      expect(resolveCodingKeyNameFromKeyEvent(shiftDown), isNull);

      const keyC = KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.keyC,
        logicalKey: LogicalKeyboardKey.keyC,
        timeStamp: Duration.zero,
      );
      expect(resolveCodingKeyNameFromKeyEvent(keyC), 'VK_C');
    });

    test('sendRawCtrlC clears all armed modifiers and sends raw Ctrl+C', () {
      final calls = <_RecordedKeyCall>[];
      void dispatch({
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
      }

      final mods = CodingModifierController();
      mods.doubleTap(CodingModifier.shift);
      mods.tap(CodingModifier.alt);
      var upstreamCleared = false;

      sendRawCtrlC(
        dispatch,
        modifierController: mods,
        clearUpstreamModifiers: () => upstreamCleared = true,
      );

      expect(upstreamCleared, isTrue);
      expect(mods.hasArmedModifiers, isFalse);
      expect(calls.map((c) => '${c.name}:${c.down}:${c.press}').toList(), [
        'VK_CONTROL:true:false',
        'VK_C:false:true',
        'VK_CONTROL:false:false',
      ]);
      for (final c in calls) {
        expect(c.shift, isFalse);
        expect(c.alt, isFalse);
        expect(c.command, isFalse);
      }
    });

    test('syncAndSendPaste syncs clipboard then sends Ctrl+V (never Ctrl+C)',
        () async {
      final events = <String>[];
      final mods = CodingModifierController();
      mods.tap(CodingModifier.shift);

      await syncAndSendPaste(
        dispatch: ({
          required String name,
          required bool down,
          required bool press,
          required bool alt,
          required bool ctrl,
          required bool shift,
          required bool command,
        }) {
          events.add('$name:$down:$press:ctrl=$ctrl:shift=$shift');
        },
        syncClipboard: () async => events.add('sync_clipboard'),
        syncDelay: Duration.zero,
        modifierController: mods,
      );

      expect(events, [
        'sync_clipboard',
        'VK_CONTROL:true:false:ctrl=true:shift=false',
        'VK_V:false:true:ctrl=true:shift=false',
        'VK_CONTROL:false:false:ctrl=false:shift=false',
      ]);
    });

    test('sendAltTab sends Alt+Tab', () {
      final names = <String>[];
      sendAltTab(({
        required String name,
        required bool down,
        required bool press,
        required bool alt,
        required bool ctrl,
        required bool shift,
        required bool command,
      }) {
        names.add('$name:$down:$press:alt=$alt');
      });

      expect(names, [
        'VK_MENU:true:false:alt=true',
        'VK_TAB:false:true:alt=true',
        'VK_MENU:false:false:alt=false',
      ]);
    });
  });

  group('CodingToolbar widget', () {
    testWidgets('renders coding controls and toggles collapse chip',
        (tester) async {
      final mods = CodingModifierController();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Positioned.fill(
                  child: CodingToolbar(
                    modifierController: mods,
                    onDispatchKey: ({
                      required String name,
                      required bool down,
                      required bool press,
                      required bool alt,
                      required bool ctrl,
                      required bool shift,
                      required bool command,
                    }) {},
                    onOpenPromptComposer: () {},
                    onPaste: () async {},
                    onInterrupt: () {},
                    onSwitchWindow: () {},
                    onToggleMetrics: () {},
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('发送文本'), findsOneWidget);
      expect(find.text('粘贴'), findsOneWidget);
      expect(find.text('^C 中断'), findsOneWidget);
      expect(find.text('切窗'), findsOneWidget);
      expect(find.text('2K/状态'), findsOneWidget);
      expect(find.text('Esc'), findsOneWidget);
      expect(find.text('Tab'), findsOneWidget);
      expect(find.text('Ctrl'), findsOneWidget);
      expect(find.text('Alt'), findsOneWidget);
      expect(find.text('Shift'), findsOneWidget);
      expect(find.text('Win'), findsOneWidget);
      expect(find.byIcon(Icons.keyboard_arrow_down), findsOneWidget);

      await tester.tap(find.byTooltip('收起快捷栏'));
      await tester.pumpAndSettle();

      expect(find.text('>_'), findsOneWidget);
      expect(find.text('快捷栏'), findsOneWidget);
      expect(find.text('发送文本'), findsNothing);

      await tester.tap(find.text('快捷栏'));
      await tester.pumpAndSettle();
      expect(find.text('发送文本'), findsOneWidget);
    });
  });
}

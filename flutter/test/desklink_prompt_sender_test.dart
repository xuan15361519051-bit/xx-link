import 'package:flutter/material.dart';
import 'package:flutter_hbb/desklink/coding_toolbar.dart';
import 'package:flutter_hbb/desklink/prompt_sender_sheet.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('normalizePromptText', () {
    test('normalizes CRLF while preserving Chinese, quotes, blank lines, and indentation',
        () {
      const raw =
          '  请重构 `parseConfig`：\r\n\r\n\t“注意”保留 ' "'单引号' 和 " '"双引号"' '  \r\n  末尾不加回车';
      final normalized = normalizePromptText(raw);
      expect(
        normalized,
        '  请重构 `parseConfig`：\n\n\t“注意”保留 ' "'单引号' 和 " '"双引号"' '  \n  末尾不加回车',
      );
      expect(normalized.endsWith('\n'), isFalse);
      expect(normalized.startsWith('  '), isTrue);
    });
  });

  group('executePromptSend', () {
    test('paste without appendEnter writes clipboard and sends Ctrl+V only',
        () async {
      String? syncedText;
      final keys = <String>[];
      final mods = CodingModifierController();
      mods.doubleTap(CodingModifier.shift);

      await executePromptSend(
        rawText: '第一行\r\n\r\n  第二行',
        pasteToCursor: true,
        appendEnter: false,
        writeAndSyncClipboard: (text) async => syncedText = text,
        dispatchKey: ({
          required String name,
          required bool down,
          required bool press,
          required bool alt,
          required bool ctrl,
          required bool shift,
          required bool command,
        }) {
          keys.add('$name:$down:$press:ctrl=$ctrl:shift=$shift');
        },
        modifierController: mods,
        pasteDelay: Duration.zero,
        enterDelay: Duration.zero,
      );

      expect(syncedText, '第一行\n\n  第二行');
      expect(mods.hasArmedModifiers, isFalse);
      expect(keys, [
        'VK_CONTROL:true:false:ctrl=true:shift=false',
        'VK_V:false:true:ctrl=true:shift=false',
        'VK_CONTROL:false:false:ctrl=false:shift=false',
      ]);
      expect(keys.any((k) => k.contains('VK_RETURN')), isFalse);
    });

    test('paste with appendEnter sends Ctrl+V followed by VK_RETURN', () async {
      final keys = <String>[];
      await executePromptSend(
        rawText: 'git status',
        pasteToCursor: true,
        appendEnter: true,
        writeAndSyncClipboard: (_) async {},
        dispatchKey: ({
          required String name,
          required bool down,
          required bool press,
          required bool alt,
          required bool ctrl,
          required bool shift,
          required bool command,
        }) {
          keys.add('$name:$down:$press');
        },
        pasteDelay: Duration.zero,
        enterDelay: Duration.zero,
      );

      expect(keys, [
        'VK_CONTROL:true:false',
        'VK_V:false:true',
        'VK_CONTROL:false:false',
        'VK_RETURN:false:true',
      ]);
    });

    test('clipboard-only mode skips keystrokes completely', () async {
      String? syncedText;
      final keys = <String>[];
      await executePromptSend(
        rawText: '  保留缩进\r\n内容',
        pasteToCursor: false,
        appendEnter: true,
        writeAndSyncClipboard: (text) async => syncedText = text,
        dispatchKey: ({
          required String name,
          required bool down,
          required bool press,
          required bool alt,
          required bool ctrl,
          required bool shift,
          required bool command,
        }) {
          keys.add(name);
        },
        pasteDelay: Duration.zero,
      );

      expect(syncedText, '  保留缩进\n内容');
      expect(keys, isEmpty);
    });

    test('terminalPaste mode sends Ctrl+Shift+V after syncing clipboard',
        () async {
      String? syncedText;
      final keys = <String>[];

      await executePromptSend(
        rawText: 'npm test',
        pasteToCursor: true,
        appendEnter: true,
        sendMode: PromptSendMode.terminalPaste,
        writeAndSyncClipboard: (text) async => syncedText = text,
        dispatchKey: ({
          required String name,
          required bool down,
          required bool press,
          required bool alt,
          required bool ctrl,
          required bool shift,
          required bool command,
        }) {
          keys.add('$name:$down:$press:ctrl=$ctrl:shift=$shift:cmd=$command');
        },
        pasteDelay: Duration.zero,
        enterDelay: Duration.zero,
      );

      expect(syncedText, 'npm test');
      expect(keys, [
        'VK_CONTROL:true:false:ctrl=true:shift=false:cmd=false',
        'VK_SHIFT:true:false:ctrl=true:shift=true:cmd=false',
        'VK_V:false:true:ctrl=true:shift=true:cmd=false',
        'VK_SHIFT:false:false:ctrl=true:shift=false:cmd=false',
        'VK_CONTROL:false:false:ctrl=false:shift=false:cmd=false',
        'VK_RETURN:false:true:ctrl=false:shift=false:cmd=false',
      ]);
    });

    test(
        'directType mode injects text without touching clipboard or checking permission',
        () async {
      var clipboardCalled = false;
      String? typedText;
      final keys = <String>[];

      final normalized = await executePromptSend(
        rawText: 'echo hi\r\n',
        pasteToCursor: true,
        appendEnter: false,
        sendMode: PromptSendMode.directType,
        clipboardAllowed: false,
        writeAndSyncClipboard: (_) async {
          clipboardCalled = true;
        },
        directTypeText: (text) async {
          typedText = text;
        },
        dispatchKey: ({
          required String name,
          required bool down,
          required bool press,
          required bool alt,
          required bool ctrl,
          required bool shift,
          required bool command,
        }) {
          keys.add(name);
        },
        pasteDelay: const Duration(seconds: 5),
        enterDelay: Duration.zero,
      );

      expect(normalized, 'echo hi\n');
      expect(clipboardCalled, isFalse);
      expect(typedText, 'echo hi\n');
      expect(keys, isEmpty);
    });
  });

  group('PromptSenderSheet widget', () {
    testWidgets('defaults appendEnter switch to false and sends without Enter',
        (tester) async {
      String? syncedText;
      final keys = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PromptSenderSheet(
              writeAndSyncClipboard: (text) async => syncedText = text,
              dispatchKey: ({
                required String name,
                required bool down,
                required bool press,
                required bool alt,
                required bool ctrl,
                required bool shift,
                required bool command,
              }) {
                keys.add(name);
              },
              pasteDelay: Duration.zero,
              enterDelay: Duration.zero,
            ),
          ),
        ),
      );

      final switchFinder = find.byType(Switch);
      expect(switchFinder, findsOneWidget);
      expect(tester.widget<Switch>(switchFinder).value, isFalse);
      expect(
        find.text('默认不追加回车，粘贴至终端/Codex/Gemini CLI 后可先核对再手动执行'),
        findsOneWidget,
      );

      await tester.enterText(find.byType(TextField), '请检查这段代码\n\n  print(1)');
      await tester.tap(find.text('发送到远端光标处（粘贴）'));
      await tester.pumpAndSettle();

      expect(syncedText, '请检查这段代码\n\n  print(1)');
      expect(keys, ['VK_CONTROL', 'VK_V', 'VK_CONTROL']);
      expect(keys.contains('VK_RETURN'), isFalse);
    });

    testWidgets('supports directType mode even when clipboard disallowed',
        (tester) async {
      String? syncedText;
      String? typedText;
      final keys = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () {
                    showPromptSenderSheet(
                      context: context,
                      clipboardAllowed: false,
                      writeAndSyncClipboard: (text) async => syncedText = text,
                      directTypeText: (text) async => typedText = text,
                      dispatchKey: ({
                        required String name,
                        required bool down,
                        required bool press,
                        required bool alt,
                        required bool ctrl,
                        required bool shift,
                        required bool command,
                      }) {
                        keys.add('$name:$down:$press:ctrl=$ctrl:shift=$shift');
                      },
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'ls -la');
      await tester.tap(find.text('直接输入 (免剪贴板)'));
      await tester.pump();
      await tester.tap(find.text('直接逐字输入到远端'));
      await tester.pumpAndSettle();

      expect(syncedText, isNull);
      expect(typedText, 'ls -la');
      expect(keys, isEmpty);
    });

    testWidgets('supports terminalPaste mode sending Ctrl+Shift+V',
        (tester) async {
      String? syncedText;
      final keys = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PromptSenderSheet(
              clipboardAllowed: true,
              writeAndSyncClipboard: (text) async => syncedText = text,
              dispatchKey: ({
                required String name,
                required bool down,
                required bool press,
                required bool alt,
                required bool ctrl,
                required bool shift,
                required bool command,
              }) {
                keys.add('$name:$down:$press:ctrl=$ctrl:shift=$shift');
              },
              pasteDelay: Duration.zero,
              enterDelay: Duration.zero,
            ),
          ),
        ),
      );

      await tester.enterText(find.byType(TextField), 'pwd');
      await tester.tap(find.text('终端粘贴 (Ctrl+Shift+V)'));
      await tester.pump();
      await tester.tap(find.text('发送到远端终端（Ctrl+Shift+V）'));
      await tester.pumpAndSettle();

      expect(syncedText, 'pwd');
      expect(keys, [
        'VK_CONTROL:true:false:ctrl=true:shift=false',
        'VK_SHIFT:true:false:ctrl=true:shift=true',
        'VK_V:false:true:ctrl=true:shift=true',
        'VK_SHIFT:false:false:ctrl=true:shift=false',
        'VK_CONTROL:false:false:ctrl=false:shift=false',
      ]);
    });
  });
}

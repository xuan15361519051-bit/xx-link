import 'package:flutter/material.dart';

final _terminalControls = RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]');
bool needsTerminalPreview(String text) =>
    text.contains(RegExp(r'[\r\n\t]')) || _terminalControls.hasMatch(text);

String prepareTerminalPrompt(String text, {required bool bracketed}) {
  final lines = text
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll(_terminalControls, '')
      .replaceFirst(RegExp(r'\n+$'), '');
  return bracketed ? lines : lines.replaceAll(RegExp(r'[\n\t]+'), ' ');
}

Future<String?> showTerminalPrompt(
  BuildContext context, {
  required String initial,
  required bool bracketed,
}) =>
    showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF171B24),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => _Editor(initial: initial, bracketed: bracketed),
    );

class _Editor extends StatefulWidget {
  final String initial;
  final bool bracketed;
  const _Editor({required this.initial, required this.bracketed});

  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late final _text = TextEditingController(text: widget.initial);
  late bool _oneLine = !widget.bracketed;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 14),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  const Expanded(
                      child: Text('终端 Prompt',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 17,
                              fontWeight: FontWeight.w600))),
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('取消')),
                ]),
                TextField(
                  controller: _text,
                  autofocus: widget.initial.isEmpty,
                  minLines: 2,
                  maxLines: 6,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  autocorrect: false,
                  enableSuggestions: false,
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontFamily: 'monospace'),
                  decoration: const InputDecoration(
                    hintText: '写下任务或粘贴代码，确认后送入当前终端',
                    hintStyle: TextStyle(color: Color(0xFF929BAE)),
                    filled: true,
                    fillColor: Color(0xFF0F1219),
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 10),
                Text(
                    widget.bracketed
                        ? '已开启括号粘贴。去掉末尾换行和控制字符，不追加回车。'
                        : '终端未开启括号粘贴。换行与制表符将转为空格，防止提前执行。',
                    style: const TextStyle(
                        color: Color(0xFFB5BED1), fontSize: 12)),
                const SizedBox(height: 8),
                Row(children: [
                  if (widget.bracketed)
                    TextButton.icon(
                      onPressed: () => setState(() => _oneLine = !_oneLine),
                      icon: Icon(
                          _oneLine
                              ? Icons.check_box
                              : Icons.check_box_outline_blank,
                          size: 18),
                      label: const Text('合并单行'),
                    ),
                  const Spacer(),
                  FilledButton(
                    onPressed:
                        prepareTerminalPrompt(_text.text, bracketed: !_oneLine)
                                .trim()
                                .isEmpty
                            ? null
                            : () => Navigator.pop(
                                context,
                                prepareTerminalPrompt(_text.text,
                                    bracketed: !_oneLine)),
                    child: const Text('仅粘贴'),
                  ),
                ]),
              ]),
        ),
      ),
    );
  }
}

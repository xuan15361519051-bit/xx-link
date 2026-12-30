import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'desklink_build_config.dart';

class DeskLinkSourceNotice extends StatelessWidget {
  const DeskLinkSourceNotice({super.key});

  @override
  Widget build(BuildContext context) {
    final source = Uri.tryParse(DeskLinkBuildConfig.sourceUrl.trim());
    final validSource = source != null &&
        source.scheme == 'https' &&
        source.host.isNotEmpty &&
        source.userInfo.isEmpty;
    return TextButton.icon(
      icon: const Icon(Icons.code, size: 18),
      label: const Text('AGPL-3.0 · 获取源代码'),
      onPressed: () => showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('开源许可与源代码'),
          scrollable: true,
          content: SelectableText(
            '${DeskLinkBuildConfig.displayName} 基于 RustDesk 修改，依照 GNU AGPL 第 3 版发布，不提供担保。\n\n'
            '${validSource ? '此版本的完整源代码及许可文本可免费下载：\n$source' : '请从本版本的分发者处获取对应源代码和 LICENCE 文件。'}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
            if (validSource)
              TextButton(
                onPressed: () async {
                  try {
                    if (await launchUrl(source)) return;
                  } catch (_) {
                    // The selectable URL stays available without a browser.
                  }
                  if (!ctx.mounted) return;
                  ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(
                    const SnackBar(content: Text('无法打开浏览器，请复制上方链接访问')),
                  );
                },
                child: const Text('打开源码链接'),
              ),
          ],
        ),
      ),
    );
  }
}

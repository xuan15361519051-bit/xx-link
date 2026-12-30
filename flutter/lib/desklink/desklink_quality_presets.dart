import 'package:flutter/material.dart';
import 'package:flutter_hbb/consts.dart';

import 'desklink_theme.dart';

class DeskLinkQualityPresets extends StatelessWidget {
  const DeskLinkQualityPresets({
    super.key,
    required this.quality,
    required this.targetFps,
    required this.trueColor,
    required this.supportsTrueColor,
    required this.onQuality,
    required this.onFps,
    required this.onTrueColor,
    this.mobile = false,
  });

  final String quality;
  final int targetFps;
  final bool trueColor;
  final bool supportsTrueColor;
  final ValueChanged<String> onQuality;
  final ValueChanged<int> onFps;
  final ValueChanged<bool>? onTrueColor;
  final bool mobile;

  @override
  Widget build(BuildContext context) {
    final dark = mobile || DeskLinkTheme.isDark(context);
    final accent = dark ? const Color(0xff91bdff) : const Color(0xff185acf);
    final ink = dark
        ? DeskLinkTheme.darkTextPrimary
        : DeskLinkTheme.textPrimary(context);
    final officeColor = supportsTrueColor && onTrueColor != null;
    Widget preset(String title, IconData icon, String mode, int fps, bool color,
        String detail) {
      final selected =
          quality == mode && targetFps == fps && trueColor == color;
      final foreground = selected ? accent : ink;
      return Expanded(
        child: Semantics(
          selected: selected,
          button: true,
          child: Tooltip(
            message: '$detail · 目标 $fps 帧',
            child: Material(
              color: selected ? accent.withOpacity(0.14) : Colors.transparent,
              borderRadius: BorderRadius.circular(9),
              child: InkWell(
                key: ValueKey('desklink-scene-$title'),
                borderRadius: BorderRadius.circular(9),
                onTap: () {
                  // A selected mobile preset can be a temporary relay override.
                  if (mode != quality || (mobile && selected)) onQuality(mode);
                  if (fps != targetFps) onFps(fps);
                  if (trueColor != color) onTrueColor?.call(color);
                },
                child: SizedBox(
                  height: 54,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(icon, size: 18, color: foreground),
                      const SizedBox(height: 3),
                      Flexible(
                        child: Text(title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.25,
                              fontWeight:
                                  selected ? FontWeight.w700 : FontWeight.w500,
                              color: foreground,
                              fontFamilyFallback:
                                  DeskLinkTheme.fontFamilyFallback,
                            )),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        preset('自动', Icons.auto_awesome_outlined, kRemoteImageQualityBalanced,
            mobile ? 30 : 60, false, '均衡画质，按链路负载调整'),
        preset('办公', Icons.text_fields_rounded, kRemoteImageQualityBest, 30,
            officeColor, officeColor ? '文字优先，尝试真彩' : '文字优先，高画质'),
        preset('动态', Icons.speed_rounded, kRemoteImageQualityLow, 60, false,
            '优先保持滚动与拖动流畅'),
        preset('省流', Icons.data_saver_on_rounded, kRemoteImageQualityLow, 30,
            false, '降低画质与带宽需求'),
      ],
    );
  }
}

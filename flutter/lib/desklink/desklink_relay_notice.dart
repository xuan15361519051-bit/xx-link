import 'package:flutter/material.dart';
import 'package:flutter_hbb/models/model.dart';

import 'desklink_theme.dart';

String? relayStatusText(String? status, {bool brief = false}) {
  if (status == 'manual') return '手动中继 · 不限时';
  if (status == 'transfer') return '正在传输文件 · 暂缓断开中继';
  final seconds = int.tryParse(status ?? '');
  if (seconds == null || seconds <= 0 || seconds > 300) return null;
  if (seconds <= 60) return '临时中继 · $seconds 秒后自动断开，请保存工作';
  if (brief) return seconds > 292 ? '临时中继限时 5 分钟 · 转为直连后不限时' : null;
  return '临时中继 · 剩余 ${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
}

class DeskLinkRelayNotice extends StatelessWidget {
  const DeskLinkRelayNotice({super.key, required this.monitor});

  final QualityMonitorModel monitor;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: monitor,
        builder: (context, _) {
          final status = monitor.data.relayStatus;
          final text = relayStatusText(status, brief: true);
          if (text == null ||
              (status == 'manual' && monitor.routeAgeMs > 8000)) {
            return const SizedBox.shrink();
          }
          final warning = (int.tryParse(status ?? '') ?? 300) <= 60;
          final ink =
              warning ? const Color(0xffffd89b) : DeskLinkTheme.darkTextPrimary;
          return SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: Container(
                constraints: const BoxConstraints(maxWidth: 420),
                margin: const EdgeInsets.fromLTRB(12, 48, 12, 0),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                decoration: BoxDecoration(
                  color: DeskLinkTheme.darkSidebar.withOpacity(0.96),
                  border: Border.all(color: ink.withOpacity(0.28)),
                  borderRadius: BorderRadius.circular(DeskLinkRadii.card),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                        warning
                            ? Icons.timer_outlined
                            : Icons.swap_horiz_rounded,
                        size: 17,
                        color: ink),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        text,
                        style: TextStyle(
                          color: ink,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          height: 1.35,
                          fontFamilyFallback: DeskLinkTheme.fontFamilyFallback,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_hbb/common.dart' show showToast, version;
import 'package:flutter_hbb/models/model.dart';

import 'desklink_relay_notice.dart';
import 'desklink_theme.dart';

String _recoveryLabel(QualityMonitorData data) {
  final reason = data.recoveryReason == 'first' ? '首帧等待' : '画面停滞';
  return switch (data.videoRecovery) {
    'first' || 'stalled' => '$reason · 请求刷新',
    'decoder' => '$reason · 重置解码',
    'retry' => '$reason · 建议重连',
    'recovered' => '$reason · 已恢复',
    _ => '无',
  };
}

String _routeLabel(QualityMonitorData data) {
  if (data.routeChangedAtMs == null) return '0 次';
  final direction = data.lastDirect == true ? '中继→直连' : '直连→中继';
  return '${data.routeChanges} 次 · $direction @${(data.routeChangedAtMs! / 1000).toStringAsFixed(1)}s';
}

String _directProbeLabel(String value) => switch (value) {
  'forced' => '已强制中继',
  'login_blocked' => '认证或会话保护限制',
  'policy' => '当前连接策略不允许',
  'scheduled' => '等待探测',
  'mapping' => '本地网络与映射检测',
  'no_mapping' => '无 UDP 映射或 IPv6 候选',
  'rendezvous' => '等待候选地址',
  'peer_disabled' => '对端未启用 UDP 打洞',
  'relay_only' => '本轮仅中继可用',
  'symmetric' => '双端对称 NAT',
  'no_endpoint' => '无可用候选地址',
  'connect' => '候选连通性验证',
  'auth' => '身份与登录验证',
  'preview' => '首帧与回声验证',
  'slower' => '候选延迟过高',
  'busy' => '当前会话不宜切换',
  _ => '未知',
};

String _encoderLabel(QualityMonitorData data) {
  final reason = switch (data.lastEncoderStart) {
    3 => '全量刷新',
    4 => '单屏刷新回退',
    5 => 'DXGI 采集失效',
    6 => '新增观看端',
    7 => '编码异常',
    8 => '显示变化',
    _ => '初始或其他',
  };
  return '${data.encoderStarts ?? '—'} 次 · $reason';
}

String sessionDiagnosticReport(SessionMetricsSnapshot snapshot,
    QualityMonitorData data, String clientVersion, String? hostVersion) {
  // Peer metadata can contain arbitrary text. Export only recognized fields.
  String release(String? raw) =>
      RegExp(r'^\d{1,4}\.\d{1,4}\.\d{1,5}(?:\+\d{1,6})?$').hasMatch(raw ?? '')
          ? raw!
          : '—';
  String number(String? raw) => int.tryParse(raw ?? '')?.toString() ?? '—';
  String known(String? value, Set<String> values) =>
      values.contains(value?.toUpperCase()) ? value!.toUpperCase() : '—';
  final codec = known(snapshot.compactCodecTag, {'H264', 'H265', 'VP8', 'VP9', 'AV1'});
  final decoder = known(data.decoderImpl, {'硬解 (VRAM)', '硬解 (HW)', '硬解 (MEDIACODEC)', '软解'});
  final drop = data.lossRate;
  final loss = drop != null && drop.isFinite && drop >= 0 && drop <= 100
      ? '${drop.toStringAsFixed(1)}%' : '—';
  return [
    'XX Link 诊断 · 主控 ${release(clientVersion)} / 被控 ${release(hostVersion)}',
    '链路 ${snapshot.hudTransportText} · 切换 ${_routeLabel(data)}',
    if (snapshot.direct == false) '后台直连最近阶段 ${_directProbeLabel(data.directProbe)}',
    '建链 / 首帧 (ms)  ${data.transportMs ?? '—'} / ${data.firstFrameMs ?? '—'}',
    '视频 ${snapshot.videoResolutionText} · $codec · 解码 $decoder',
    'FPS ${number(data.fps)} / ${snapshot.effectiveTargetFps} · 目标码率 ${number(data.targetBitrate)} kbps',
    'RTT ${snapshot.rttMs ?? '—'} ms · 帧间隔 P95 ${data.frameIntervalP95Ms ?? '—'} ms',
    '丢帧 $loss · 解码队列 ${data.decodeQueueFrames ?? '—'} 帧',
    '采集 / 编码 / 解码 / 提交峰值 (µs，独立采样)  ${data.captureUs ?? '—'} / ${data.encodeUs ?? '—'} / ${data.decodeUs ?? '—'} / ${data.submitUs ?? '—'}',
    '最长到帧通知间隔（含静止） ${data.longestFrameGapMs ?? '—'} ms',
    if (data.encoderStarts != null || data.refreshIdrs > 0)
      '收到编码启动帧 ${_encoderLabel(data)} · 原位刷新 ${data.refreshIdrs} 次',
    if (data.sampleSeq > 0)
      '连续采集间的提交间隔（181–1000 ms） ${data.longGaps} 次 · 最长 ${data.longestBurstGapMs} ms',
    '最近画面恢复 ${_recoveryLabel(data)}',
  ].join('\n');
}

class ExpandableSessionMetricsHud extends StatefulWidget {
  final QualityMonitorModel qualityMonitorModel;
  final FfiModel? ffiModel;
  final CanvasModel? canvasModel;
  final DateTime? connectedAt;
  final int? targetFps;
  const ExpandableSessionMetricsHud({super.key, required this.qualityMonitorModel,
    this.ffiModel, this.canvasModel, this.connectedAt, this.targetFps});

  @override
  State<ExpandableSessionMetricsHud> createState() => _ExpandableSessionMetricsHudState();
}

class _ExpandableSessionMetricsHudState extends State<ExpandableSessionMetricsHud> {
  bool expanded = false;

  @override
  Widget build(BuildContext context) {
    void toggle(bool value) => setState(() => expanded = value);
    final hud = SessionMetricsHud(
      qualityMonitorModel: widget.qualityMonitorModel,
      ffiModel: widget.ffiModel,
      canvasModel: widget.canvasModel,
      connectedAt: widget.connectedAt,
      targetFps: widget.targetFps,
      expanded: expanded,
      onToggleExpanded: expanded ? toggle : null,
    );
    if (expanded) return hud;
    return Stack(alignment: Alignment.topRight, children: [
      Padding(padding: const EdgeInsets.only(right: 32), child: hud),
      Semantics(
        button: true,
        label: '展开链路诊断',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => toggle(true),
          child: const DecoratedBox(
            decoration: BoxDecoration(color: Color(0xDD22242A), shape: BoxShape.circle),
            child: Padding(
              padding: EdgeInsets.all(7),
              child: Icon(Icons.unfold_more_rounded, size: 16, color: Colors.white),
            ),
          ),
        ),
      ),
    ]);
  }
}

/// Honest notice displayed when the remote desktop resolution is below 2K.
const String kDeskLinkBelow2KNotice =
    '当前主机桌面低于 2560×1440；第一版不含虚拟显示器驱动，客户端缩放仅放大画面，不代表传输 2K 视频流。';

/// Immutable, testable snapshot of DeskLink session video & transport telemetry.
class SessionMetricsSnapshot {
  final int? videoWidth;
  final int? videoHeight;
  final int? hostWidth;
  final int? hostHeight;
  final double? canvasScale;
  final String? fps;
  final String? delay;
  final String? codecFormat;
  final String? chroma;
  final bool? direct;
  final String? speed;
  final String? targetBitrate;
  final int? frameIntervalP95Ms;
  final String? decoderImpl;
  final int? targetFps;
  final double? lossRate;
  final String? streamType;
  final DateTime? connectedAt;

  const SessionMetricsSnapshot({
    this.videoWidth,
    this.videoHeight,
    this.hostWidth,
    this.hostHeight,
    this.canvasScale,
    this.fps,
    this.delay,
    this.codecFormat,
    this.chroma,
    this.direct,
    this.speed,
    this.targetBitrate,
    this.frameIntervalP95Ms,
    this.decoderImpl,
    this.targetFps,
    this.lossRate,
    this.streamType,
    this.connectedAt,
  });

  /// Builds a snapshot from live models or explicit test overrides.
  ///
  /// Never extrapolates [videoWidth]/[videoHeight] from display size or
  /// [canvasScale]; before the first decoded video frame arrives, both remain
  /// `null` so [videoResolutionText] reports `"等待首帧"`.
  factory SessionMetricsSnapshot.from({
    int? videoWidth,
    int? videoHeight,
    int? hostWidth,
    int? hostHeight,
    double? canvasScale,
    String? fps,
    String? delay,
    String? codecFormat,
    String? chroma,
    bool? direct,
    String? speed,
    String? targetBitrate,
    int? frameIntervalP95Ms,
    String? decoderImpl,
    int? targetFps,
    double? lossRate,
    String? streamType,
    DateTime? connectedAt,
    QualityMonitorData? qualityData,
    FfiModel? ffiModel,
    CanvasModel? canvasModel,
  }) {
    int? resolvedHostWidth = hostWidth;
    int? resolvedHostHeight = hostHeight;
    if ((resolvedHostWidth == null || resolvedHostHeight == null) &&
        ffiModel != null &&
        ffiModel.pi.isSet.value &&
        ffiModel.pi.displays.isNotEmpty) {
      final displayRect =
          ffiModel.pi.getDisplayRect(ffiModel.pi.currentDisplay) ??
              ffiModel.rect;
      if (displayRect != null &&
          displayRect.width > 0 &&
          displayRect.height > 0) {
        resolvedHostWidth ??= displayRect.width.round();
        resolvedHostHeight ??= displayRect.height.round();
      }
    }

    return SessionMetricsSnapshot(
      videoWidth: videoWidth ?? qualityData?.videoWidth,
      videoHeight: videoHeight ?? qualityData?.videoHeight,
      hostWidth: resolvedHostWidth,
      hostHeight: resolvedHostHeight,
      canvasScale: canvasScale ?? canvasModel?.scale,
      fps: fps ?? qualityData?.fps,
      delay: delay ?? qualityData?.delay,
      codecFormat: codecFormat ?? qualityData?.codecFormat,
      chroma: chroma ?? qualityData?.chroma,
      direct: direct ?? ffiModel?.direct,
      speed: speed ?? qualityData?.speed,
      targetBitrate: targetBitrate ?? qualityData?.targetBitrate,
      frameIntervalP95Ms: frameIntervalP95Ms ?? qualityData?.frameIntervalP95Ms,
      decoderImpl: decoderImpl ?? qualityData?.decoderImpl,
      targetFps: targetFps,
      lossRate: lossRate ?? qualityData?.lossRate,
      streamType: streamType ?? ffiModel?.cachedPeerData.streamType,
      connectedAt: connectedAt,
    );
  }

  bool get hasVideoFrame =>
      videoWidth != null &&
      videoWidth! > 0 &&
      videoHeight != null &&
      videoHeight! > 0;

  bool get hasHostResolution =>
      hostWidth != null &&
      hostWidth! > 0 &&
      hostHeight != null &&
      hostHeight! > 0;

  bool get isVideo2kOrHigher =>
      hasVideoFrame && videoWidth! >= 2560 && videoHeight! >= 1440;

  bool get isHostBelow2K =>
      hasHostResolution && (hostWidth! < 2560 || hostHeight! < 1440);

  String get videoResolutionText =>
      hasVideoFrame ? '$videoWidth×$videoHeight' : '等待首帧';

  String get hostResolutionText =>
      hasHostResolution ? '$hostWidth×$hostHeight' : '—';

  String get clientScaleText =>
      canvasScale == null ? '—' : '${(canvasScale! * 100).round()}%';

  String get fpsText {
    final v = fps?.trim() ?? '';
    return v.isEmpty ? '—' : v;
  }

  String get codecText {
    final fmt = codecFormat?.trim() ?? '';
    if (fmt.isEmpty) return '—';
    final ch = chroma?.trim() ?? '';
    return ch.isEmpty ? fmt : '$fmt / $ch';
  }

  String get linkTypeText {
    if (direct == true) return '直连 (P2P)';
    if (direct == false) return '中继 (Relay)';
    return '检测中';
  }

  String get delayText {
    final d = delay?.trim() ?? '';
    if (d.isEmpty) return '—';
    return d.endsWith('ms') ? d : '${d}ms';
  }

  String get rttText => delayText;

  String get p95Text =>
      frameIntervalP95Ms == null ? '—' : '${frameIntervalP95Ms}ms';

  int? get currentFpsInt {
    final raw = fps?.trim() ?? '';
    if (raw.isEmpty || raw == '-' || raw == '—') return null;
    final stripped = raw.toLowerCase().endsWith('fps')
        ? raw.substring(0, raw.length - 3).trim()
        : raw;
    if (stripped.isEmpty) return null;
    int? maxFps;
    for (final token in stripped.split(RegExp(r'\s+'))) {
      final parsed = int.tryParse(token);
      if (parsed != null && parsed >= 0) {
        if (maxFps == null || parsed > maxFps) {
          maxFps = parsed;
        }
      }
    }
    return maxFps;
  }

  /// Motion- and target-FPS-aware frame interval alert severity:
  /// `0` = normal, `1` = amber warning, `2` = red stall alert.
  /// Static or blinking-cursor desktops (`0..1 fps`) never trigger alerts.
  int get frameIntervalSeverity {
    final p95 = frameIntervalP95Ms;
    if (p95 == null) return 0;
    final liveFps = currentFpsInt;
    if (liveFps != null && liveFps <= 1) return 0;
    final clampedTarget = effectiveTargetFps.clamp(15, 240);
    final budgetMs = 1000.0 / clampedTarget;
    final scaledAmber = (budgetMs * 1.75).round();
    final scaledRed = (budgetMs * 2.65).round();
    final amberThresholdMs = scaledAmber < 36 ? 36 : scaledAmber;
    final redThresholdMs = scaledRed < 60 ? 60 : scaledRed;
    if (p95 > redThresholdMs) return 2;
    if (p95 > amberThresholdMs) return 1;
    return 0;
  }

  String get decoderImplText {
    final impl = decoderImpl?.trim() ?? '';
    return impl.isEmpty ? '—' : impl;
  }

  int get effectiveTargetFps => targetFps ?? 30;

  String? get resolutionNotice => isHostBelow2K ? kDeskLinkBelow2KNotice : null;

  int? get rttMs {
    final raw = delay?.trim() ?? '';
    if (raw.isEmpty) return null;
    final stripped = raw.toLowerCase().endsWith('ms')
        ? raw.substring(0, raw.length - 2).trim()
        : raw;
    final parsedInt = int.tryParse(stripped);
    if (parsedInt != null && parsedInt >= 0) return parsedInt;
    final parsedDouble = double.tryParse(stripped);
    if (parsedDouble != null && parsedDouble.isFinite && parsedDouble >= 0) {
      return parsedDouble.round();
    }
    return null;
  }

  String get compactTransportText => hudTransportText;

  String get compactBitrateText {
    final raw = speed?.trim() ?? '';
    if (raw.isEmpty || raw == '-' || raw == '—') return '—';
    final match =
        RegExp(r'^([0-9]+(?:\.[0-9]+)?)\s*([a-zA-Z/]+)?$').firstMatch(raw);
    if (match == null) return raw;
    final value = double.tryParse(match.group(1)!);
    if (value == null || !value.isFinite || value < 0) return '—';
    final unit = (match.group(2) ?? '').toLowerCase();
    final double kbps;
    if (unit == 'mbps') {
      kbps = value * 1000.0;
    } else if (unit == 'kbps') {
      kbps = value;
    } else if (unit == 'mb/s') {
      kbps = value * 1024.0 * 8.0;
    } else if (unit == 'bps') {
      kbps = value / 1000.0;
    } else if (unit == 'b/s') {
      kbps = (value * 8.0) / 1000.0;
    } else {
      // `io_loop.rs` reports `speed` in `kB/s`; convert to kilobits/sec.
      kbps = value * 8.0;
    }
    if (kbps >= 1000.0) {
      return '${(kbps / 1000.0).toStringAsFixed(1)} Mbps';
    }
    return '${kbps.toStringAsFixed(1)} Kbps';
  }

  String? get compactCodecTag {
    final raw = (codecFormat ?? '').trim();
    if (raw.isEmpty || raw == '-' || raw == '—') return null;
    final upper = raw.toUpperCase();
    if (upper == 'HEVC') return 'H265';
    if (upper == 'AVC') return 'H264';
    return upper;
  }

  String get compactResolutionText {
    if (!hasVideoFrame) return '等待首帧';
    final String res;
    if (videoWidth == 3840 && videoHeight == 2160) {
      res = '2160P';
    } else if (videoWidth == 2560 && videoHeight == 1440) {
      res = '1440P';
    } else if (videoWidth == 1920 && videoHeight == 1080) {
      res = '1080P';
    } else if (videoWidth == 1280 && videoHeight == 720) {
      res = '720P';
    } else {
      res = '$videoWidth×$videoHeight';
    }
    final tag = compactCodecTag;
    return tag != null ? '$res · $tag' : res;
  }

  String get hudTransportText {
    final raw = (streamType ?? '').trim();
    final upper = raw.toUpperCase();
    if (direct == false || upper == 'RELAY') {
      if (upper.contains('UDP') || upper.contains('KCP')) {
        return 'UDP 中继';
      }
      if (upper == 'TCP') {
        return 'TCP 中继';
      }
      return '中继';
    }
    if (upper.contains('TAILSCALE')) {
      return 'Tailscale';
    }
    if (direct == true ||
        upper == 'UDP' ||
        upper == 'KCP' ||
        upper == 'IPV6' ||
        upper == 'TCP' ||
        upper.startsWith('WEBRTC')) {
      if (upper == 'TCP') {
        return 'TCP 直连';
      }
      if (upper == 'IPV6') {
        return 'IPv6 直连';
      }
      if (upper.startsWith('WEBRTC')) {
        return 'WebRTC 直连';
      }
      if (upper == 'UDP' || upper == 'KCP') {
        return 'UDP 直连';
      }
      return '直连';
    }
    return '检测中';
  }

  String? get lossText {
    final rate = lossRate;
    if (rate == null || !rate.isFinite || rate < 0) return null;
    final clamped = rate > 100.0 ? 100.0 : rate;
    return '丢帧 ${clamped.toStringAsFixed(1)}%';
  }

  String? get hudLossText {
    final rate = lossRate;
    if (rate == null || !rate.isFinite || rate < 0) return null;
    final clamped = rate > 100.0 ? 100.0 : rate;
    return '${clamped.toStringAsFixed(1)}% drop';
  }

  bool get isHighLoss {
    final rate = lossRate;
    return rate != null && rate.isFinite && rate >= 3.0;
  }

  String connectedDurationTextAt(DateTime now) {
    final start = connectedAt;
    if (start == null) return '00:00:00';
    final duration = now.difference(start);
    final safeSeconds = duration.isNegative ? 0 : duration.inSeconds;
    final hours = safeSeconds ~/ 3600;
    final minutes = (safeSeconds % 3600) ~/ 60;
    final seconds = safeSeconds % 60;
    String twoDigits(int v) => v.toString().padLeft(2, '0');
    return '${twoDigits(hours)}:${twoDigits(minutes)}:${twoDigits(seconds)}';
  }

  String get connectedDurationText => connectedDurationTextAt(DateTime.now());
}

/// Ultra-minimal click-through floating HUD anchored at the bottom-right corner.
///
/// Compact mode stays 100% click-through via [IgnorePointer] when [expanded] is
/// `false` and [onToggleExpanded] is omitted. Providing [expanded] or
/// [onToggleExpanded] enables an expandable neutral-matte diagnostic card.
class SessionMetricsHud extends StatefulWidget {
  final QualityMonitorModel qualityMonitorModel;
  final FfiModel? ffiModel;
  final CanvasModel? canvasModel;
  final DateTime? connectedAt;
  final int? targetFps;
  final bool expanded;
  final ValueChanged<bool>? onToggleExpanded;

  const SessionMetricsHud({
    super.key,
    required this.qualityMonitorModel,
    this.ffiModel,
    this.canvasModel,
    this.connectedAt,
    this.targetFps,
    this.expanded = false,
    this.onToggleExpanded,
  });

  @override
  State<SessionMetricsHud> createState() => _SessionMetricsHudState();
}

class _SessionMetricsHudState extends State<SessionMetricsHud> {
  static const Color _greenColor = DeskLinkTheme.onlineColor;
  static const Color _amberColor = Color(0xFFF59E0B);
  static const Color _redColor = Color(0xFFFF5A5F);

  Timer? _durationTimer;
  late Listenable _mergedListenable;

  void _rebuildMergedListenable() {
    _mergedListenable = Listenable.merge([
      widget.qualityMonitorModel,
      if (widget.ffiModel != null) widget.ffiModel!,
      if (widget.canvasModel != null) widget.canvasModel!,
    ]);
  }

  @override
  void initState() {
    super.initState();
    _rebuildMergedListenable();
    _syncDurationTimer();
  }

  @override
  void didUpdateWidget(covariant SessionMetricsHud oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.qualityMonitorModel, widget.qualityMonitorModel) ||
        !identical(oldWidget.ffiModel, widget.ffiModel) ||
        !identical(oldWidget.canvasModel, widget.canvasModel)) {
      _rebuildMergedListenable();
    }
    if (oldWidget.connectedAt != widget.connectedAt) {
      _syncDurationTimer();
    }
  }

  void _syncDurationTimer() {
    if (widget.connectedAt == null) {
      _durationTimer?.cancel();
      _durationTimer = null;
      return;
    }
    _durationTimer ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _durationTimer?.cancel();
    super.dispose();
  }

  Color _resolveRttColor(int? rtt, Color fallback) {
    if (rtt == null) return fallback;
    if (rtt > 120) return _redColor;
    if (rtt >= 50) return _amberColor;
    return _greenColor;
  }

  Color _resolveP95Color(int? p95, int severity, Color fallback) {
    if (p95 == null) return fallback;
    if (severity >= 2) return _redColor;
    if (severity == 1) return _amberColor;
    return _greenColor;
  }

  Color _resolveLossColor(double? lossRate, Color fallback) {
    if (lossRate == null || !lossRate.isFinite || lossRate < 0) {
      return fallback;
    }
    if (lossRate >= 10.0) return _redColor;
    if (lossRate >= 3.0) return _amberColor;
    return _greenColor;
  }

  Color _resolveOverallTierColor(SessionMetricsSnapshot snapshot) {
    final rtt = snapshot.rttMs;
    final loss = snapshot.lossRate;
    final p95Severity = snapshot.frameIntervalSeverity;
    if ((rtt != null && rtt > 120) ||
        p95Severity >= 2 ||
        (loss != null && loss.isFinite && loss >= 10.0)) {
      return _redColor;
    }
    if ((rtt != null && rtt >= 50) ||
        p95Severity == 1 ||
        (loss != null && loss.isFinite && loss >= 3.0)) {
      return _amberColor;
    }
    return _greenColor;
  }

  Widget _buildDiagnosticRow(
    String label,
    String value, {
    required TextStyle labelStyle,
    required TextStyle valueStyle,
    Color? valueColor,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisSize: MainAxisSize.max,
        children: [
          Text(label, style: labelStyle),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: valueColor == null
                  ? valueStyle
                  : valueStyle.copyWith(color: valueColor),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final baseColor = DeskLinkTheme.darkTextPrimary.withOpacity(0.94);
    final baseStyle = TextStyle(
      fontSize: 11.5,
      fontFamily: 'Consolas',
      fontFamilyFallback: const [
        'SF Mono',
        'Menlo',
        'Microsoft YaHei',
        'Noto Sans CJK SC',
        'PingFang SC',
        'monospace',
      ],
      fontFeatures: const [FontFeature.tabularFigures()],
      height: 1.35,
      color: baseColor,
      fontWeight: FontWeight.w500,
    );

    final isClickThrough = widget.onToggleExpanded == null;

    Widget content = AnimatedBuilder(
      animation: _mergedListenable,
      builder: (context, _) {
        final snapshot = SessionMetricsSnapshot.from(
          qualityData: widget.qualityMonitorModel.data,
          ffiModel: widget.ffiModel,
          canvasModel: widget.canvasModel,
          targetFps:
              widget.targetFps ?? widget.qualityMonitorModel.targetFps,
          connectedAt: widget.connectedAt,
        );

        final fpsValue = snapshot.fpsText;
        final fpsLine = fpsValue == '—'
            ? '—'
            : (fpsValue.toLowerCase().endsWith('fps')
                ? fpsValue
                : '$fpsValue fps');

        final rtt = snapshot.rttMs;
        final rttLine = rtt == null ? '— ms' : '$rtt ms';
        final rttColor = _resolveRttColor(rtt, baseColor);

        final p95 = snapshot.frameIntervalP95Ms;
        final p95Line = p95 == null ? '— ms frm.' : '$p95 ms frm.';
        final p95Color =
            _resolveP95Color(p95, snapshot.frameIntervalSeverity, baseColor);

        final lossRate = snapshot.lossRate;
        final hudLossLine = snapshot.hudLossText;
        final lossColor = _resolveLossColor(lossRate, baseColor);
        final tierColor = _resolveOverallTierColor(snapshot);

        if (widget.expanded) {
          final labelStyle = baseStyle.copyWith(
            color: DeskLinkTheme.darkTextMuted,
            fontWeight: FontWeight.w500,
          );
          final valueStyle = baseStyle.copyWith(
            color: DeskLinkTheme.darkTextPrimary,
            fontWeight: FontWeight.w600,
          );
          final data = widget.qualityMonitorModel.data;
          final relay = relayStatusText(data.relayStatus);
          String ms(int? us) => us == null ? '—' : (us / 1000).toStringAsFixed(1);
          final rawTargetBitrate = snapshot.targetBitrate?.trim() ?? '';
          final targetBitrateDisplay = rawTargetBitrate.isEmpty
              ? '—'
              : (rawTargetBitrate.toLowerCase().contains('bps')
                  ? rawTargetBitrate
                  : '${rawTargetBitrate}kbps');
          final lossDetailText = (lossRate == null || !lossRate.isFinite || lossRate < 0)
              ? '—'
              : '${lossRate.clamp(0.0, 100.0).toStringAsFixed(1)}%';

          return Container(
            key: const ValueKey('desklink-hud-diagnostic-card'),
            width: 244,
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.78),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: DeskLinkTheme.darkSidebar.withOpacity(0.94),
              borderRadius: BorderRadius.circular(DeskLinkRadii.card),
              border: Border.all(color: DeskLinkTheme.darkBorder, width: 1.0),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.38),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: SingleChildScrollView(
              primary: false,
              child: DefaultTextStyle(
              style: baseStyle,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: tierColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '实时链路诊断 · ${snapshot.hudTransportText}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: valueStyle.copyWith(fontSize: 12),
                        ),
                      ),
                      if (widget.onToggleExpanded != null)
                        GestureDetector(
                          key: const ValueKey('desklink-hud-expand-toggle'),
                          behavior: HitTestBehavior.opaque,
                          onTap: () => widget.onToggleExpanded!(false),
                          child: const Padding(
                            padding: EdgeInsets.all(2),
                            child: Icon(
                              Icons.unfold_less_rounded,
                              size: 15,
                              color: DeskLinkTheme.darkTextMuted,
                            ),
                          ),
                        ),
                    ],
                  ),
                  Semantics(
                    button: true,
                    label: '复制脱敏诊断报告',
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () async {
                        try {
                          final report = sessionDiagnosticReport(
                              snapshot, data, version, widget.ffiModel?.pi.version);
                          await Clipboard.setData(ClipboardData(text: report));
                          if (mounted) showToast('诊断已复制到剪贴板');
                        } catch (_) {
                          if (mounted) showToast('复制失败，请检查剪贴板权限');
                        }
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text('复制脱敏报告 · 剪贴板可能同步至远端',
                            style: valueStyle.copyWith(color: const Color(0xFF93C5FD), fontSize: 11)),
                      ),
                    ),
                  ),
                  _buildDiagnosticRow('链路切换', _routeLabel(data),
                      labelStyle: labelStyle, valueStyle: valueStyle),
                  if (snapshot.direct == false)
                    _buildDiagnosticRow('后台直连最近阶段', _directProbeLabel(data.directProbe),
                        labelStyle: labelStyle, valueStyle: valueStyle),
                  if (data.encoderStarts != null)
                    _buildDiagnosticRow('编码启动帧', _encoderLabel(data),
                        labelStyle: labelStyle, valueStyle: valueStyle),
                  if (data.refreshIdrs > 0)
                    _buildDiagnosticRow('原位刷新', '${data.refreshIdrs} 次',
                        labelStyle: labelStyle, valueStyle: valueStyle),
                  if (data.longGaps > 0)
                    _buildDiagnosticRow('连续采集长间隔', '${data.longGaps} 次 · 最长 ${data.longestBurstGapMs} ms',
                        labelStyle: labelStyle, valueStyle: valueStyle),
                  if (data.videoRecovery.isNotEmpty)
                    _buildDiagnosticRow('画面恢复', _recoveryLabel(data),
                        labelStyle: labelStyle, valueStyle: valueStyle),
                  const SizedBox(height: 6),
                  Container(height: 1, color: DeskLinkTheme.darkHairline),
                  const SizedBox(height: 6),
                  _buildDiagnosticRow(
                    '连接时长',
                    snapshot.connectedDurationText,
                    labelStyle: labelStyle,
                    valueStyle: valueStyle,
                  ),
                  _buildDiagnosticRow(
                    '帧率 / 目标',
                    '$fpsLine / ${snapshot.effectiveTargetFps} fps',
                    labelStyle: labelStyle,
                    valueStyle: valueStyle,
                  ),
                  _buildDiagnosticRow(
                    '实时码率',
                    snapshot.compactBitrateText,
                    labelStyle: labelStyle,
                    valueStyle: valueStyle,
                  ),
                  _buildDiagnosticRow(
                    '目标码率',
                    targetBitrateDisplay,
                    labelStyle: labelStyle,
                    valueStyle: valueStyle,
                  ),
                  _buildDiagnosticRow(
                    '网络延时',
                    rttLine,
                    labelStyle: labelStyle,
                    valueStyle: valueStyle,
                    valueColor: rttColor,
                  ),
                  _buildDiagnosticRow(
                    '帧间隔 P95',
                    snapshot.p95Text,
                    labelStyle: labelStyle,
                    valueStyle: valueStyle,
                    valueColor: p95Color,
                  ),
                  if (data.autoFps != null)
                    _buildDiagnosticRow(
                      '主控请求上限',
                      '${data.autoFps} fps',
                      labelStyle: labelStyle,
                      valueStyle: valueStyle,
                    ),
                  if (data.decodeUs != null) ...[
                    _buildDiagnosticRow(
                      '采集 / 编码峰值',
                      '${ms(data.captureUs)} / ${ms(data.encodeUs)} ms',
                      labelStyle: labelStyle,
                      valueStyle: valueStyle,
                    ),
                    _buildDiagnosticRow(
                      '解码 / 提交峰值',
                      '${ms(data.decodeUs)} / ${ms(data.submitUs)} ms',
                      labelStyle: labelStyle,
                      valueStyle: valueStyle,
                    ),
                  ],
                  if (data.frameGapMs != null)
                    _buildDiagnosticRow(
                      '本轮最长间隔（含静止）',
                      '${data.frameGapMs} ms',
                      labelStyle: labelStyle,
                      valueStyle: valueStyle,
                    ),
                  _buildDiagnosticRow(
                    '视频丢帧率',
                    lossDetailText,
                    labelStyle: labelStyle,
                    valueStyle: valueStyle,
                    valueColor: lossColor,
                  ),
                  _buildDiagnosticRow(
                    '视频分辨率',
                    snapshot.videoResolutionText,
                    labelStyle: labelStyle,
                    valueStyle: valueStyle,
                  ),
                  _buildDiagnosticRow(
                    '主机分辨率',
                    snapshot.hostResolutionText,
                    labelStyle: labelStyle,
                    valueStyle: valueStyle,
                  ),
                  _buildDiagnosticRow(
                    '画布缩放',
                    snapshot.clientScaleText,
                    labelStyle: labelStyle,
                    valueStyle: valueStyle,
                  ),
                  _buildDiagnosticRow(
                    '解码方式',
                    snapshot.decoderImplText,
                    labelStyle: labelStyle,
                    valueStyle: valueStyle,
                  ),
                  _buildDiagnosticRow(
                    '编码格式',
                    snapshot.codecText,
                    labelStyle: labelStyle,
                    valueStyle: valueStyle,
                  ),
                  if (data.firstFrameMs != null || data.decodeQueueFrames != null || relay != null) ...[
                    const SizedBox(height: 6),
                    Container(height: 1, color: DeskLinkTheme.darkHairline),
                    const SizedBox(height: 6),
                    if (data.firstFrameMs != null)
                      _buildDiagnosticRow(
                        '建链 / 首帧',
                        "${data.transportMs ?? '—'} / ${data.firstFrameMs} ms",
                        labelStyle: labelStyle,
                        valueStyle: valueStyle,
                      ),
                    if (data.longestFrameGapMs != null)
                      _buildDiagnosticRow(
                        '最大到帧通知间隔（含静止）',
                        '${data.longestFrameGapMs} ms',
                        labelStyle: labelStyle,
                        valueStyle: valueStyle,
                      ),
                    if (data.decodeQueueFrames != null)
                      _buildDiagnosticRow(
                        '解码队列',
                        '${data.decodeQueueFrames} 帧',
                        labelStyle: labelStyle,
                        valueStyle: valueStyle,
                      ),
                    if (relay != null)
                      Text(relay, style: valueStyle),
                  ],
                ],
              ),
              ),
            ),
          );
        }

        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
          decoration: BoxDecoration(
            color: DeskLinkTheme.darkSidebar.withOpacity(0.86),
            borderRadius: BorderRadius.circular(DeskLinkRadii.chip),
            border: Border.all(
              color: DeskLinkTheme.darkBorder.withOpacity(0.85),
              width: 0.75,
            ),
          ),
          child: DefaultTextStyle(
            style: baseStyle,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: tierColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(snapshot.connectedDurationText),
                    if (widget.onToggleExpanded != null) ...[
                      const SizedBox(width: 6),
                      GestureDetector(
                        key: const ValueKey('desklink-hud-expand-toggle'),
                        behavior: HitTestBehavior.opaque,
                        onTap: () => widget.onToggleExpanded!(true),
                        child: const Icon(
                          Icons.unfold_more_rounded,
                          size: 13,
                          color: DeskLinkTheme.darkTextMuted,
                        ),
                      ),
                    ],
                  ],
                ),
                Text(snapshot.hudTransportText),
                Text(fpsLine),
                Text(snapshot.compactBitrateText),
                Text(rttLine, style: baseStyle.copyWith(color: rttColor)),
                Text(p95Line, style: baseStyle.copyWith(color: p95Color)),
                if (hudLossLine != null)
                  Text(
                    hudLossLine,
                    style: baseStyle.copyWith(color: lossColor),
                  ),
                Text(snapshot.compactResolutionText),
              ],
            ),
          ),
        );
      },
    );

    if (isClickThrough) {
      return IgnorePointer(
        ignoring: true,
        child: content,
      );
    }
    return content;
  }
}

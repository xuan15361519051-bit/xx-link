import 'package:flutter/material.dart';
import 'package:flutter_hbb/desklink/desklink_relay_notice.dart';
import 'package:flutter_hbb/desklink/session_metrics_hud.dart';
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

final _testSessionId = UuidValue('00000000-0000-0000-0000-000000000000');

class _FakeBinding extends Fake implements RustdeskImpl {
  @override
  Future<String?> sessionGetOption(
          {required UuidValue sessionId, required String arg, dynamic hint}) async =>
      '60';
}

class _FakeFFI implements FFI {
  @override
  UuidValue get sessionId => _testSessionId;

  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('a temporary relay warns at 60s and clears on direct upgrade',
      (tester) async {
    final ffi = _FakeFFI();
    final monitor = QualityMonitorModel(WeakReference(ffi))..beginSession();
    monitor.recordRoute(false);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 280,
          child: DeskLinkRelayNotice(monitor: monitor),
        ),
      ),
    ));
    Future<void> sample(String value) async {
      monitor.updateQualityStatus({'speed': '0.0kB/s', 'relay_status': value});
      await tester.pump();
    }

    await sample('300');
    expect(find.textContaining('5 分钟'), findsOneWidget);
    await sample('61');
    expect(find.textContaining('临时中继'), findsNothing);
    await sample('60');
    expect(find.textContaining('60 秒后自动断开'), findsOneWidget);
    await sample('transfer');
    expect(find.textContaining('暂缓断开'), findsOneWidget);
    await sample('1');
    monitor.updateQualityStatus({'speed': '', 'relay_status': ''});
    await tester.pump();
    expect(find.textContaining('1 秒后自动断开'), findsOneWidget);
    monitor.recordRoute(true);
    await tester.pump();
    expect(find.textContaining('临时中继'), findsNothing);
    expect(monitor.data.relayStatus, isNull);
    expect(relayStatusText('manual'), contains('不限时'));
    await sample('1');
    final beforeExpiry = monitor.resetSeq;
    monitor.clearRelayNotice();
    await tester.pump();
    expect(find.textContaining('自动断开'), findsNothing);
    expect(monitor.resetSeq, beforeExpiry);
  });

  test('session timings and frame drops reset between connections', () {
    final ffi = _FakeFFI();
    final monitor = QualityMonitorModel(WeakReference(ffi))..beginSession();
    monitor.recordRoute(true);
    monitor.recordVideoFrame();
    monitor.updateQualityStatus({
      'speed': '12kB/s',
      'frame_drop_rate': '1.2',
      'relay_status': '',
      'decode_queue_frames': '3',
    });
    expect(monitor.data.transportMs, isNotNull);
    expect(monitor.data.firstFrameMs, isNotNull);
    expect(monitor.data.decodeQueueFrames, 3);
    expect(monitor.data.lossRate, 1.2);
    monitor.updateQualityStatus({'speed': '', 'frame_drop_rate': ''});
    expect(monitor.data.lossRate, 1.2);
    monitor.updateQualityStatus({'speed': '0kB/s', 'frame_drop_rate': ''});
    expect(monitor.data.lossRate, isNull);
    monitor.clear();
    expect(monitor.data.firstFrameMs, isNull);
    expect(monitor.data.transportMs, isNull);
    expect(monitor.data.decodeQueueFrames, isNull);
  });

  group('SessionMetricsSnapshot', () {
    test('shows 等待首帧 before first video frame without extrapolating', () {
      final snapshot = SessionMetricsSnapshot.from(
        videoWidth: null,
        videoHeight: null,
        hostWidth: 2560,
        hostHeight: 1440,
        canvasScale: 1.5,
        direct: null,
      );

      expect(snapshot.videoResolutionText, '等待首帧');
      expect(snapshot.compactResolutionText, '等待首帧');
      expect(snapshot.hostResolutionText, '2560×1440');
      expect(snapshot.clientScaleText, '150%');
      expect(snapshot.linkTypeText, '检测中');
      expect(snapshot.compactTransportText, '检测中');
      expect(snapshot.hudTransportText, '检测中');
      expect(snapshot.compactCodecTag, isNull);
      expect(snapshot.fpsText, '—');
      expect(snapshot.p95Text, '—');
      expect(snapshot.decoderImplText, '—');
      expect(snapshot.codecText, '—');
      expect(snapshot.delayText, '—');
      expect(snapshot.rttText, '—');
      expect(snapshot.lossText, isNull);
      expect(snapshot.effectiveTargetFps, 30);
      expect(snapshot.isHostBelow2K, isFalse);
      expect(snapshot.resolutionNotice, isNull);
    });

    test('reports below-2K host notice accurately and keeps scale separate', () {
      final snapshot = SessionMetricsSnapshot.from(
        videoWidth: 1920,
        videoHeight: 1080,
        hostWidth: 1920,
        hostHeight: 1080,
        canvasScale: 1.35,
        fps: '30',
        delay: '18',
        codecFormat: 'H265',
        chroma: '4:2:0',
        direct: false,
      );

      expect(snapshot.videoResolutionText, '1920×1080');
      expect(snapshot.compactResolutionText, '1080P · H265');
      expect(snapshot.hostResolutionText, '1920×1080');
      expect(snapshot.clientScaleText, '135%');
      expect(snapshot.fpsText, '30');
      expect(snapshot.codecText, 'H265 / 4:2:0');
      expect(snapshot.linkTypeText, '中继 (Relay)');
      expect(snapshot.compactTransportText, '中继');
      expect(snapshot.hudTransportText, '中继');
      expect(snapshot.delayText, '18ms');
      expect(snapshot.isHostBelow2K, isTrue);
      expect(snapshot.resolutionNotice, kDeskLinkBelow2KNotice);
    });

    test('reads videoWidth and videoHeight from QualityMonitorModel updates',
        () {
      final ffi = _FakeFFI();
      final qm = QualityMonitorModel(WeakReference(ffi));
      ffi.ffiModel.setConnectionType('peer1', true, true, 'Direct');

      qm.updateQualityStatus({
        'fps': '{"0":30}',
        'delay': '11',
        'codec_format': 'H265',
        'chroma': '4:2:0',
        'video_width': '2560',
        'video_height': '1440',
      });

      final snapshot = SessionMetricsSnapshot.from(
        qualityData: qm.data,
        ffiModel: ffi.ffiModel,
        hostWidth: 2560,
        hostHeight: 1440,
        canvasScale: 1.0,
      );

      expect(snapshot.videoResolutionText, '2560×1440');
      expect(snapshot.compactResolutionText, '1440P · H265');
      expect(snapshot.isVideo2kOrHigher, isTrue);
      expect(snapshot.linkTypeText, '直连 (P2P)');
      expect(snapshot.compactTransportText, '直连');
      expect(snapshot.hudTransportText, '直连');
      expect(snapshot.delayText, '11ms');
      expect(snapshot.p95Text, '—');
      expect(snapshot.decoderImplText, '—');
      expect(snapshot.resolutionNotice, isNull);
    });

    test('server delay echoes do not replace a complete video sample', () {
      final ffi = _FakeFFI();
      final monitor = QualityMonitorModel(WeakReference(ffi));
      void sample(String speed, String fps, String delay, String interval) =>
          monitor.updateQualityStatus({
            'speed': speed,
            'fps': fps,
            'delay': delay,
            'frame_interval_p95_ms': interval,
          });
      sample('320.00kB/s', '{"0":30}', '24', '35');
      sample('', '{}', '91', '');
      expect(monitor.data.fps, '30');
      expect(monitor.data.frameIntervalP95Ms, 35);
      expect(monitor.data.delay, '24');
      sample('0.00kB/s', '{}', '118', '');
      expect(monitor.data.fps, '0');
      expect(monitor.data.frameIntervalP95Ms, isNull);
      expect(monitor.data.delay, '118');
    });

    test('parses frame_interval_p95_ms and decoder_impl without fabricating',
        () {
      final ffi = _FakeFFI();
      final qm = QualityMonitorModel(WeakReference(ffi));

      // Empty or missing values must remain null ('—'), never fabricated.
      qm.updateQualityStatus({
        'delay': '18',
        'frame_interval_p95_ms': '',
        'decoder_impl': '',
      });
      expect(qm.data.frameIntervalP95Ms, isNull);
      expect(qm.data.decoderImpl, isNull);
      expect(qm.data.lossRate, isNull);

      qm.updateQualityStatus({
        'frame_interval_p95_ms': '34',
        'decoder_impl': '硬解 (VRAM)',
      });
      var snapshot = SessionMetricsSnapshot.from(qualityData: qm.data);
      expect(snapshot.frameIntervalP95Ms, 34);
      expect(snapshot.p95Text, '34ms');
      expect(snapshot.decoderImpl, '硬解 (VRAM)');
      expect(snapshot.decoderImplText, '硬解 (VRAM)');

      qm.updateQualityStatus({
        'frame_interval_p95_ms': 17,
        'decoder_impl': '软解',
      });
      snapshot = SessionMetricsSnapshot.from(qualityData: qm.data);
      expect(snapshot.frameIntervalP95Ms, 17);
      expect(snapshot.p95Text, '17ms');
      expect(snapshot.decoderImplText, '软解');

      // Idle 0 fps empty update clears previously cached P95 instead of freezing stale spikes.
      qm.updateQualityStatus({
        'frame_interval_p95_ms': '',
      });
      expect(qm.data.frameIntervalP95Ms, isNull);
    });

    test('scales frameIntervalSeverity with targetFps and suppresses idle static alerts',
        () {
      // Static / cursor-blink 0..1 fps must never show amber/red alert.
      expect(
        SessionMetricsSnapshot.from(
          fps: '0',
          targetFps: 60,
          frameIntervalP95Ms: 117,
        ).frameIntervalSeverity,
        0,
      );
      expect(
        SessionMetricsSnapshot.from(
          fps: '1',
          targetFps: 60,
          frameIntervalP95Ms: 109,
        ).frameIntervalSeverity,
        0,
      );

      // At 30 fps target (budget 33.3ms -> amber > 58ms, red > 88ms), 45ms is normal.
      expect(
        SessionMetricsSnapshot.from(
          fps: '30',
          targetFps: 30,
          frameIntervalP95Ms: 45,
        ).frameIntervalSeverity,
        0,
      );
      expect(
        SessionMetricsSnapshot.from(
          fps: '26',
          targetFps: 30,
          frameIntervalP95Ms: 65,
        ).frameIntervalSeverity,
        1,
      );
      expect(
        SessionMetricsSnapshot.from(
          fps: '20',
          targetFps: 30,
          frameIntervalP95Ms: 95,
        ).frameIntervalSeverity,
        2,
      );

      // At 60 fps target (budget 16.7ms -> amber > 36ms, red > 60ms), genuine stalls alert cleanly.
      expect(
        SessionMetricsSnapshot.from(
          fps: '60',
          targetFps: 60,
          frameIntervalP95Ms: 24,
        ).frameIntervalSeverity,
        0,
      );
      expect(
        SessionMetricsSnapshot.from(
          fps: '42',
          targetFps: 60,
          frameIntervalP95Ms: 45,
        ).frameIntervalSeverity,
        1,
      );
      expect(
        SessionMetricsSnapshot.from(
          fps: '26',
          targetFps: 60,
          frameIntervalP95Ms: 75,
        ).frameIntervalSeverity,
        2,
      );
    });

    test('formats V4 compact transport, bitrate, lossRate, and duration honestly',
        () {
      final ffi = _FakeFFI();
      final qm = QualityMonitorModel(WeakReference(ffi));
      qm.updateQualityStatus({
        'speed': '87.425',
        'loss_rate': '',
      });
      expect(qm.data.lossRate, isNull);

      ffi.ffiModel.setConnectionType('peer1', true, true, 'Tailscale');
      var snap = SessionMetricsSnapshot.from(
        qualityData: qm.data,
        ffiModel: ffi.ffiModel,
        connectedAt: DateTime(2026, 12, 7, 10, 0, 0),
      );
      expect(snap.compactTransportText, 'Tailscale');
      expect(snap.hudTransportText, 'Tailscale');
      expect(snap.compactBitrateText, '699.4 Kbps');
      expect(snap.lossText, isNull);
      expect(snap.isHighLoss, isFalse);
      expect(
        snap.connectedDurationTextAt(DateTime(2026, 12, 7, 13, 3, 33)),
        '03:03:33',
      );

      ffi.ffiModel.setConnectionType('peer1', true, true, 'UDP');
      qm.updateQualityStatus({
        'speed': '300',
        'loss_rate': 3.2,
      });
      snap = SessionMetricsSnapshot.from(
        qualityData: qm.data,
        ffiModel: ffi.ffiModel,
      );
      expect(snap.compactTransportText, 'UDP 直连');
      expect(snap.hudTransportText, 'UDP 直连');
      expect(snap.compactBitrateText, '2.4 Mbps');
      expect(snap.lossText, '丢帧 3.2%');
      expect(snap.isHighLoss, isTrue);

      ffi.ffiModel.setConnectionType('peer1', true, false, 'UDP');
      snap = SessionMetricsSnapshot.from(
        qualityData: qm.data,
        ffiModel: ffi.ffiModel,
      );
      expect(snap.compactTransportText, 'UDP 中继');
      expect(snap.hudTransportText, 'UDP 中继');
    });

    test('resolves exact direct/relay transport labels consistently', () {
      const cases = <(bool?, String?, String)>[
        (true, 'UDP', 'UDP 直连'),
        (true, 'KCP', 'UDP 直连'),
        (null, 'udp', 'UDP 直连'),
        (true, 'TCP', 'TCP 直连'),
        (null, 'tcp', 'TCP 直连'),
        (true, 'IPv6', 'IPv6 直连'),
        (null, 'IPV6', 'IPv6 直连'),
        (true, 'WebRTC', 'WebRTC 直连'),
        (null, 'WebRTC-UDP', 'WebRTC 直连'),
        (true, '', '直连'),
        (true, null, '直连'),
        (true, 'Tailscale', 'Tailscale'),
        (null, 'Tailscale', 'Tailscale'),
        (false, 'UDP', 'UDP 中继'),
        (false, 'KCP', 'UDP 中继'),
        (false, 'TCP', 'TCP 中继'),
        (false, 'Relay', '中继'),
        (false, '', '中继'),
        (false, null, '中继'),
        (null, 'Relay', '中继'),
        (null, null, '检测中'),
        (null, '', '检测中'),
      ];

      for (final (direct, streamType, expected) in cases) {
        final snap = SessionMetricsSnapshot.from(
          direct: direct,
          streamType: streamType,
        );
        expect(
          snap.hudTransportText,
          expected,
          reason: 'hudTransportText for direct=$direct streamType=$streamType',
        );
        expect(
          snap.compactTransportText,
          expected,
          reason:
              'compactTransportText for direct=$direct streamType=$streamType',
        );
      }
    });

    test('formats compactCodecTag and compactResolutionText with codec tags',
        () {
      expect(
        SessionMetricsSnapshot.from(
          videoWidth: 2560,
          videoHeight: 1440,
          codecFormat: 'H265',
        ).compactResolutionText,
        '1440P · H265',
      );
      expect(
        SessionMetricsSnapshot.from(
          videoWidth: 2560,
          videoHeight: 1440,
          codecFormat: ' hevc ',
        ).compactResolutionText,
        '1440P · H265',
      );
      expect(
        SessionMetricsSnapshot.from(
          videoWidth: 2560,
          videoHeight: 1440,
          codecFormat: 'av1',
        ).compactResolutionText,
        '1440P · AV1',
      );
      expect(
        SessionMetricsSnapshot.from(
          videoWidth: 1920,
          videoHeight: 1080,
          codecFormat: 'VP9',
        ).compactResolutionText,
        '1080P · VP9',
      );
      expect(
        SessionMetricsSnapshot.from(
          videoWidth: 1920,
          videoHeight: 1080,
          codecFormat: 'AVC',
        ).compactResolutionText,
        '1080P · H264',
      );
      expect(
        SessionMetricsSnapshot.from(
          videoWidth: 3840,
          videoHeight: 2160,
          codecFormat: 'VP8',
        ).compactResolutionText,
        '2160P · VP8',
      );
      expect(
        SessionMetricsSnapshot.from(
          videoWidth: 1600,
          videoHeight: 900,
          codecFormat: 'H265',
        ).compactResolutionText,
        '1600×900 · H265',
      );
      for (final emptyCodec in <String?>[null, '', '  ', '-', '—']) {
        final snap = SessionMetricsSnapshot.from(
          videoWidth: 2560,
          videoHeight: 1440,
          codecFormat: emptyCodec,
        );
        expect(snap.compactCodecTag, isNull);
        expect(snap.compactResolutionText, '1440P');
      }
      expect(
        SessionMetricsSnapshot.from(
          videoWidth: null,
          videoHeight: null,
          codecFormat: 'H265',
        ).compactResolutionText,
        '等待首帧',
      );
    });
  });

  group('SessionMetricsHud V4 minimal click-through widget', () {
    testWidgets(
        'renders ultra-minimal IgnorePointer vertical stack without header/close/FPS chips',
        (tester) async {
      platformFFI.setBindingForTesting(_FakeBinding());
      final ffi = _FakeFFI();
      final qm = QualityMonitorModel(WeakReference(ffi));
      ffi.ffiModel.setConnectionType('peer1', true, true, 'Tailscale');
      qm.updateQualityStatus({
        'fps': '{"0":60}',
        'speed': '87.425',
        'delay': '14',
        'frame_interval_p95_ms': 17,
        'video_width': '2560',
        'video_height': '1440',
      });

      var underlyingTaps = 0;
      final startedAt = DateTime.now()
          .subtract(const Duration(seconds: 75, milliseconds: 200));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => underlyingTaps++,
                  child: const SizedBox.expand(),
                ),
                Positioned(
                  right: 12,
                  bottom: 12,
                  child: SessionMetricsHud(
                    qualityMonitorModel: qm,
                    ffiModel: ffi.ffiModel,
                    connectedAt: startedAt,
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      // IgnorePointer lets clicks pass directly through the HUD to the remote canvas.
      final ignoreFinder = find.descendant(
        of: find.byType(SessionMetricsHud),
        matching: find.byWidgetPredicate(
          (w) => w is IgnorePointer && w.ignoring,
        ),
      );
      expect(ignoreFinder, findsOneWidget);
      await tester.tapAt(tester.getCenter(find.byType(SessionMetricsHud)));
      await tester.pump();
      expect(underlyingTaps, 1);

      // Required minimal monospace lines (with no lossRate line when null).
      expect(find.text('00:01:15'), findsOneWidget);
      expect(find.text('Tailscale'), findsOneWidget);
      expect(find.text('60 fps'), findsOneWidget);
      expect(find.text('699.4 Kbps'), findsOneWidget);
      expect(find.text('14 ms'), findsOneWidget);
      expect(find.text('17 ms frm.'), findsOneWidget);
      expect(find.text('1440P'), findsOneWidget);
      expect(find.textContaining('drop'), findsNothing);

      // Zero header bar, close X button, FPS toggle chips, or legacy verbose labels.
      expect(find.text('传输与分辨率状态'), findsNothing);
      expect(find.byIcon(Icons.close), findsNothing);
      expect(find.text('30 FPS'), findsNothing);
      expect(find.text('网络 RTT'), findsNothing);
      expect(find.text(kDeskLinkBelow2KNotice), findsNothing);

      // 1-second timer advances duration cleanly when wall-clock & timer tick.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1050)),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('00:01:16'), findsOneWidget);

      // Transport switch to UDP 直连 & UDP 中继, resolution 1080P -> 1080P · H265, and lossRate coloring.
      ffi.ffiModel.setConnectionType('peer1', true, true, 'UDP');
      qm.updateQualityStatus({
        'speed': '300',
        'delay': '22',
        'frame_interval_p95_ms': 20,
        'video_width': '1920',
        'video_height': '1080',
        'loss_rate': 0.8,
      });
      await tester.pump();
      expect(find.text('UDP 直连'), findsOneWidget);
      expect(find.text('2.4 Mbps'), findsOneWidget);
      expect(find.text('1080P'), findsOneWidget);
      final lowLossText = tester.widget<Text>(find.text('0.8% drop'));
      expect(lowLossText.style?.color, isNot(const Color(0xFFF59E0B)));
      expect(lowLossText.style?.color, isNot(const Color(0xFFFF5A5F)));

      // UDP 中继 + codec tag + moderate loss (>= 3.0%) turns amber #F59E0B; severe loss (>= 10%) turns #FF5A5F red.
      ffi.ffiModel.setConnectionType('peer1', true, false, 'UDP');
      qm.updateQualityStatus({
        'codec_format': 'HEVC',
        'loss_rate': 3.2,
      });
      await tester.pump();
      expect(find.text('UDP 中继'), findsOneWidget);
      expect(find.text('1080P · H265'), findsOneWidget);
      final warnLossText = tester.widget<Text>(find.text('3.2% drop'));
      expect(warnLossText.style?.color, const Color(0xFFF59E0B));

      qm.updateQualityStatus({
        'loss_rate': 10.5,
      });
      await tester.pump();
      final highLossText = tester.widget<Text>(find.text('10.5% drop'));
      expect(highLossText.style?.color, const Color(0xFFFF5A5F));

      // Active motion updates fps (37) and frm. (42 ms), then stopping motion sends
      // empty fps dict "{}" while Rust retains last motion P95 (42 ms):
      // display fps resets to "0" ("0 fps") and retained "42 ms frm." stays white.
      qm.updateQualityStatus({
        'fps': '{"0":37}',
        'frame_interval_p95_ms': '42',
      });
      await tester.pump();
      expect(qm.data.fps, '37');
      expect(find.text('37 fps'), findsOneWidget);
      expect(find.text('42 ms frm.'), findsOneWidget);

      qm.updateQualityStatus({
        'fps': '{}',
        'frame_interval_p95_ms': '42',
      });
      await tester.pump();
      expect(qm.data.fps, '0');
      expect(find.text('0 fps'), findsOneWidget);
      expect(find.text('37 fps'), findsNothing);
      final idleFrmText = tester.widget<Text>(find.text('42 ms frm.'));
      expect(idleFrmText.style?.color, isNot(const Color(0xFFF59E0B)));
      expect(idleFrmText.style?.color, isNot(const Color(0xFFFF5A5F)));
      expect(find.text('— frm.'), findsNothing);
    });
  });
}

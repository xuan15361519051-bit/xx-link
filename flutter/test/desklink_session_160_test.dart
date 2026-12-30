import 'package:flutter/material.dart';
import 'package:flutter_hbb/desklink/android_viewport_map.dart';
import 'package:flutter_hbb/desklink/session_metrics_hud.dart';
import 'package:flutter_hbb/desklink/terminal_prompt.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Session extends Fake implements FFI {}

void main() {
  test('diagnostics retain burst gaps and sanitized route stages per session', () {
    final ffi = _Session();
    final monitor = QualityMonitorModel(WeakReference(ffi))..beginSession();
    monitor.updateQualityStatus({
      'speed': '123kB/s', 'delay': '15', 'direct_probe': 'no_mapping',
      'encoder_starts': '2', 'last_start': '5', 'refresh_idrs': '1',
      'burst_gaps': '2', 'burst_gap_ms': '248',
    });
    String report() => sessionDiagnosticReport(
        const SessionMetricsSnapshot(direct: false), monitor.data, '1.6.1', '1.6.1');
    expect(report(), contains('无 UDP 映射或 IPv6 候选'));
    expect(report(), contains('2 次 · DXGI 采集失效'));
    expect(report(), contains('原位刷新 1 次'));
    expect(monitor.data.sampleRttMs, 15);
    monitor.updateQualityStatus({'speed': '2kB/s', 'direct_probe': 'user@10.0.0.1'});
    expect(monitor.data.sampleRttMs, isNull);
    expect(report(), isNot(contains('10.0.0.1')));
    expect(report(), contains('2 次 · 最长 248 ms'));
    monitor.beginSession();
    expect(report(), isNot(contains('248 ms')));
    expect(report(), isNot(contains('DXGI')));
  });

  test('map clamps to the remote desktop and leaves fitting axes centered', () {
    const map = ViewportMapGeometry(
        Size(2000, 1000), Size(500, 1200), Offset(-500, 100));
    expect(map.visible, isTrue);
    expect(map.size, const Size(132, 66));
    expect(map.window, const Rect.fromLTWH(33, 0, 33, 66));
    expect(map.panTo(map.window.center), Offset.zero);
    expect(map.panTo(const Offset(-50, 10)), const Offset(500, 0));
    expect(map.panTo(const Offset(180, 100)), const Offset(-1000, 0));
    expect(
        const ViewportMapGeometry(Size(800, 600), Size(800, 720), Offset.zero)
            .visible,
        isFalse);
  });

  testWidgets(
      'map handles local gestures and collapses until explicitly reopened',
      (tester) async {
    final ffi = _Session();
    const map =
        ViewportMapGeometry(Size(2000, 1000), Size(500, 500), Offset.zero);
    final moves = <Offset>[];
    await tester.pumpWidget(MaterialApp(
        home: Center(
            child: AndroidViewportMap(
      geometry: map,
      image: ImageModel(WeakReference(ffi)),
      panBy: (x, y) => moves.add(Offset(x, y)),
    ))));
    final thumb = find.byType(RawImage);
    await tester.tapAt(tester.getCenter(thumb));
    expect(moves.last.dx, closeTo(-750, 0.1));
    await tester.dragFrom(
        tester.getTopLeft(thumb) + const Offset(10, 10), const Offset(90, 30));
    expect(moves.length, greaterThan(1));
    await tester.pump(const Duration(seconds: 5));
    expect(thumb, findsNothing);
    await tester.tap(find.byIcon(Icons.map_outlined));
    await tester.pump();
    expect(thumb, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'diagnostic card opens and closes without covering the canvas while collapsed',
      (tester) async {
    final ffi = _Session();
    final monitor = QualityMonitorModel(WeakReference(ffi))..beginSession();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Center(
                child: ExpandableSessionMetricsHud(
                    qualityMonitorModel: monitor)))));
    expect(find.textContaining('复制脱敏报告'), findsNothing);
    await tester.tap(find.byIcon(Icons.unfold_more_rounded));
    await tester.pump();
    expect(find.textContaining('复制脱敏报告'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.unfold_less_rounded));
    await tester.pump();
    expect(find.textContaining('复制脱敏报告'), findsNothing);
  });

  test(
      'diagnostics count actual transitions, redact peer strings and reset on reconnect',
      () {
    final ffi = _Session();
    final monitor = QualityMonitorModel(WeakReference(ffi))
      ..beginSession()
      ..recordRoute(false)
      ..recordRoute(false)
      ..recordRoute(true);
    monitor.updateQualityStatus({'speed': '0kB/s', 'video_recovery': 'first'});
    monitor
        .updateQualityStatus({'speed': '1kB/s', 'video_recovery': 'recovered'});
    monitor.updateQualityStatus({'speed': '', 'video_recovery': ''});
    final data = monitor.data
      ..decoderImpl = 'private-user'
      ..codecFormat = 'VP9'
      ..targetBitrate = 'token-abc'
      ..fps = '10.20.30.40';
    final snapshot = SessionMetricsSnapshot.from(
        qualityData: data, direct: true, streamType: 'TCP 10.0.0.1');
    final text =
        sessionDiagnosticReport(snapshot, data, '1.6.0', '192.168.1.8');
    expect(text, contains('1 次 · 中继→直连'));
    expect(text, contains('首帧等待 · 已恢复'));
    expect(text, contains('VP9'));
    for (final sensitive in [
      'private-user',
      'token-abc',
      '10.20.30.40',
      '10.0.0.1',
      '192.168.1.8'
    ]) {
      expect(text, isNot(contains(sensitive)));
    }
    monitor.beginSession();
    expect(monitor.data.routeChanges, 0);
    expect(monitor.data.videoRecovery, isEmpty);
  });

  test(
      'terminal preview normalizes line endings without sending Enter or escape controls',
      () {
    expect(needsTerminalPreview('git status'), isFalse);
    expect(needsTerminalPreview('git status\r'), isTrue);
    expect(needsTerminalPreview('\x1b[201~'), isTrue);
    const raw = 'one\r\ntwo\rthree\n\n';
    expect(prepareTerminalPrompt(raw, bracketed: true), 'one\ntwo\nthree');
    expect(prepareTerminalPrompt(raw, bracketed: false), 'one two three');
    expect(prepareTerminalPrompt('x\x1b[201~\x03\ry\tz', bracketed: false),
        'x[201~ y z');
  });

  testWidgets('prompt only returns edited text after explicit confirmation',
      (tester) async {
    String? result;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () async {
                      result = await showTerminalPrompt(context,
                          initial: 'old\ntext', bracketed: false);
                    },
                    child: const Text('edit'))))));
    await tester.tap(find.text('edit'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    await tester.tap(find.text('edit'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'new\ntext\n');
    await tester.tap(find.text('仅粘贴'));
    await tester.pumpAndSettle();
    expect(result, 'new text');
  });
}

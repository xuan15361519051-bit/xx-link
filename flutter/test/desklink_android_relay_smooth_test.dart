import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desklink/android_relay_smooth.dart';
import 'package:flutter_hbb/desklink/android_remote_rail.dart';
import 'package:flutter_hbb/desklink/coding_toolbar.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _TestFFI extends Fake implements FFI {
  @override
  final UuidValue sessionId = const Uuid().v4obj();

  @override
  final String id = 'peer-android-relay-smooth-test';

  @override
  bool closed = false;

  @override
  ConnType get connType => ConnType.defaultConn;

  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));
}

void main() {
  group('shouldApplyAndroidRelaySmooth', () {
    test('returns false on non-Android platforms or when direct != false', () {
      expect(
        shouldApplyAndroidRelaySmooth(
          isAndroidPlatform: false,
          direct: false,
          imageQuality: kRemoteImageQualityBest,
          targetFps: 60,
          trueColor: true,
        ),
        isFalse,
      );
      expect(
        shouldApplyAndroidRelaySmooth(
          isAndroidPlatform: true,
          direct: null,
          imageQuality: kRemoteImageQualityBest,
          targetFps: 60,
          trueColor: true,
        ),
        isFalse,
      );
      expect(
        shouldApplyAndroidRelaySmooth(
          isAndroidPlatform: true,
          direct: true,
          imageQuality: kRemoteImageQualityBest,
          targetFps: 60,
          trueColor: true,
        ),
        isFalse,
      );
    });

    test('preserves data saver and never raises a lower frame cap', () {
      expect(
        shouldApplyAndroidRelaySmooth(
          isAndroidPlatform: true,
          direct: false,
          imageQuality: kRemoteImageQualityLow,
          targetFps: 30,
          trueColor: false,
        ),
        isFalse,
      );
      expect(
        shouldApplyAndroidRelaySmooth(
          isAndroidPlatform: true,
          direct: false,
          imageQuality: kRemoteImageQualityBest,
          targetFps: 15,
          trueColor: false,
        ),
        isFalse,
      );
    });

    test('returns true on Android relay when quality, fps, or trueColor exceeds smooth baseline', () {
      for (final quality in [
        kRemoteImageQualityBest,
        kRemoteImageQualityBalanced,
        kRemoteImageQualityCustom,
      ]) {
        expect(
          shouldApplyAndroidRelaySmooth(
            isAndroidPlatform: true,
            direct: false,
            imageQuality: quality,
            targetFps: 30,
            trueColor: false,
          ),
          isTrue,
          reason: 'quality=$quality',
        );
      }

      expect(
        shouldApplyAndroidRelaySmooth(
          isAndroidPlatform: true,
          direct: false,
          imageQuality: kRemoteImageQualityLow,
          targetFps: 60,
          trueColor: false,
        ),
        isTrue,
      );

      expect(
        shouldApplyAndroidRelaySmooth(
          isAndroidPlatform: true,
          direct: false,
          imageQuality: kRemoteImageQualityLow,
          targetFps: 30,
          trueColor: true,
        ),
        isTrue,
      );
    });
  });

  group('AndroidRelaySmoothController & QualityMonitorModel.setLocalTargetFps', () {
    test('healthy active relay recovers to balanced, congestion rolls back and manual choice sticks', () async {
      final controller = AndroidRelaySmoothController();
      await controller.evaluateAndApply(
        isAndroidPlatform: true,
        direct: false,
        imageQuality: kRemoteImageQualityBest,
        targetFps: 60,
        trueColor: true,
        applyEphemeralSmooth: () async {},
        onToast: (_) {},
      );
      final changes = <String>[];
      var quality = kRemoteImageQualityLow;
      Future<void> sample(int seq, {int? rtt = 40, int fps = 28, double speed = 240}) async {
        quality = await controller.adaptRelayQuality(
          direct: false,
          quality: quality,
          sampleSeq: seq,
          rttMs: rtt,
          fps: fps,
          dropRate: 0,
          queueFrames: 0,
          receivedKBps: speed,
          applyQuality: (value) async {
            changes.add(value);
            return value;
          },
        ) ?? quality;
      }
      for (var i = 1; i <= 7; i++) {
        await sample(i);
      }
      await sample(8, speed: 2);
      for (var i = 9; i <= 15; i++) {
        await sample(i);
      }
      await sample(16, fps: 0);
      for (var i = 17; i <= 23; i++) {
        await sample(i);
      }
      await sample(24, rtt: null);
      for (var i = 25; i <= 31; i++) {
        await sample(i);
        await sample(i);
      }
      expect(changes, isEmpty);
      await sample(32);
      expect(quality, kRemoteImageQualityBalanced);
      await sample(33, rtt: 180);
      expect(quality, kRemoteImageQualityBalanced);
      await sample(34, rtt: 180);
      expect(quality, kRemoteImageQualityLow);
      controller.markUserManualOverride();
      for (var i = 35; i <= 44; i++) {
        await sample(i);
      }
      expect(changes, [kRemoteImageQualityBalanced, kRemoteImageQualityLow]);
    });

    test('congestion rollback backs off min healthy samples 8 -> 24 -> 72 and resets on reset()', () async {
      final controller = AndroidRelaySmoothController();
      Future<void> applySmooth() => controller.evaluateAndApply(
            isAndroidPlatform: true,
            direct: false,
            imageQuality: kRemoteImageQualityBest,
            targetFps: 60,
            trueColor: true,
            applyEphemeralSmooth: () async {},
            onToast: (_) {},
          );

      await applySmooth();
      final changes = <String>[];
      var quality = kRemoteImageQualityLow;
      var seq = 0;

      Future<void> step({int rtt = 40}) async {
        quality = await controller.adaptRelayQuality(
              direct: false,
              quality: quality,
              sampleSeq: ++seq,
              rttMs: rtt,
              fps: 28,
              dropRate: 0,
              queueFrames: 0,
              receivedKBps: 240,
              applyQuality: (value) async {
                changes.add(value);
                return value;
              },
            ) ??
            quality;
      }

      // Initial upgrade after 8 healthy samples, then 1st congestion rollback.
      for (var i = 0; i < 7; i++) {
        await step();
      }
      expect(quality, kRemoteImageQualityLow);
      await step();
      expect(quality, kRemoteImageQualityBalanced);
      await step(rtt: 180);
      await step(rtt: 180);
      expect(quality, kRemoteImageQualityLow);

      // After 1st rollback: 23 healthy samples do not upgrade; 24th upgrades.
      for (var i = 0; i < 23; i++) {
        await step();
      }
      expect(quality, kRemoteImageQualityLow);
      await step();
      expect(quality, kRemoteImageQualityBalanced);

      // 2nd congestion rollback: 71 healthy samples do not upgrade; 72nd upgrades.
      await step(rtt: 180);
      await step(rtt: 180);
      expect(quality, kRemoteImageQualityLow);
      for (var i = 0; i < 71; i++) {
        await step();
      }
      expect(quality, kRemoteImageQualityLow);
      await step();
      expect(quality, kRemoteImageQualityBalanced);

      // 3rd congestion rollback: threshold stays capped at 72.
      await step(rtt: 180);
      await step(rtt: 180);
      expect(quality, kRemoteImageQualityLow);
      for (var i = 0; i < 71; i++) {
        await step();
      }
      expect(quality, kRemoteImageQualityLow);
      await step();
      expect(quality, kRemoteImageQualityBalanced);

      // After reset() and re-applying, upgrades again after 8 healthy samples.
      controller.reset();
      seq = 0;
      quality = kRemoteImageQualityLow;
      await applySmooth();
      for (var i = 0; i < 7; i++) {
        await step();
      }
      expect(quality, kRemoteImageQualityLow);
      await step();
      expect(quality, kRemoteImageQualityBalanced);
      expect(changes, [
        kRemoteImageQualityBalanced,
        kRemoteImageQualityLow,
        kRemoteImageQualityBalanced,
        kRemoteImageQualityLow,
        kRemoteImageQualityBalanced,
        kRemoteImageQualityLow,
        kRemoteImageQualityBalanced,
        kRemoteImageQualityBalanced,
      ]);
    });

    test(
      'applies ephemeral smooth once on Android relay, emits toast, and preserves saved direct preferences for next Wi-Fi session',
      () async {
        expect(kOptionDeskLinkRelaySmooth, 'desklink-session-relay-smooth');

        final controller = AndroidRelaySmoothController();
        final ffi = _TestFFI();
        final qualityMonitor = ffi.qualityMonitorModel;
        addTearDown(qualityMonitor.dispose);

        var listenerNotifications = 0;
        qualityMonitor.addListener(() => listenerNotifications++);

        // Saved direct preferences live in a separate persisted store that
        // ephemeral relay auto-smooth must never mutate.
        var savedDirectQuality = kRemoteImageQualityBest;
        var savedDirectFps = 60;
        var savedDirectTrueColor = true;

        var activeQuality = savedDirectQuality;
        var activeTrueColor = savedDirectTrueColor;
        qualityMonitor.setLocalTargetFps(savedDirectFps);
        expect(listenerNotifications, 1);

        final ephemeralCalls = <String>[];
        final toasts = <String>[];

        Future<void> applyEphemeral() async {
          ephemeralCalls.add('$kOptionDeskLinkRelaySmooth=Y');
        }

        // First evaluation on relay (direct == false) applies ephemeral smooth.
        final applied = await controller.evaluateAndApply(
          isAndroidPlatform: true,
          direct: false,
          imageQuality: activeQuality,
          targetFps: qualityMonitor.targetFps,
          trueColor: activeTrueColor,
          applyEphemeralSmooth: applyEphemeral,
          onToast: toasts.add,
        );
        if (applied) {
          qualityMonitor.setLocalTargetFps(30);
          activeQuality = kRemoteImageQualityLow;
          activeTrueColor = false;
        }

        expect(applied, isTrue);
        expect(controller.evaluated, isTrue);
        expect(controller.applied, isTrue);
        expect(controller.userManuallyOverrode, isFalse);
        expect(ephemeralCalls, ['$kOptionDeskLinkRelaySmooth=Y']);
        expect(toasts, [kAndroidRelayAutoSmoothToast]);
        expect(activeQuality, kRemoteImageQualityLow);
        expect(activeTrueColor, isFalse);
        expect(qualityMonitor.targetFps, 30);
        expect(listenerNotifications, 2);

        // Calling setLocalTargetFps with the same fps does not emit duplicate notifications.
        qualityMonitor.setLocalTargetFps(30);
        expect(listenerNotifications, 2);

        // Persisted direct preferences remain untouched.
        expect(savedDirectQuality, kRemoteImageQualityBest);
        expect(savedDirectFps, 60);
        expect(savedDirectTrueColor, isTrue);

        // Repeated relay events in the same session are ignored.
        final secondAttempt = await controller.evaluateAndApply(
          isAndroidPlatform: true,
          direct: false,
          imageQuality: kRemoteImageQualityBalanced,
          targetFps: 90,
          trueColor: true,
          applyEphemeralSmooth: applyEphemeral,
          onToast: toasts.add,
        );
        expect(secondAttempt, isFalse);
        expect(ephemeralCalls.length, 1);
        expect(toasts.length, 1);

        // Next Wi-Fi direct session resets controller and loads preserved direct prefs.
        controller.reset();
        qualityMonitor.clear();
        activeQuality = savedDirectQuality;
        activeTrueColor = savedDirectTrueColor;
        qualityMonitor.setLocalTargetFps(savedDirectFps);

        final wifiApplied = await controller.evaluateAndApply(
          isAndroidPlatform: true,
          direct: true,
          imageQuality: activeQuality,
          targetFps: qualityMonitor.targetFps,
          trueColor: activeTrueColor,
          applyEphemeralSmooth: applyEphemeral,
          onToast: toasts.add,
        );
        expect(wifiApplied, isFalse);
        expect(controller.evaluated, isTrue);
        expect(controller.applied, isFalse);
        expect(activeQuality, kRemoteImageQualityBest);
        expect(qualityMonitor.targetFps, 60);
        expect(activeTrueColor, isTrue);
        expect(ephemeralCalls.length, 1);
        expect(toasts.length, 1);
      },
    );

    test('direct == true never downgrades and direct == null stays unevaluated until ready', () async {
      final controller = AndroidRelaySmoothController();
      var applyCount = 0;
      final toasts = <String>[];

      // Unknown transport (direct == null) must not lock out later evaluation.
      expect(
        await controller.evaluateAndApply(
          isAndroidPlatform: true,
          direct: null,
          imageQuality: kRemoteImageQualityBest,
          targetFps: 60,
          trueColor: true,
          applyEphemeralSmooth: () async => applyCount++,
          onToast: toasts.add,
        ),
        isFalse,
      );
      expect(controller.evaluated, isFalse);
      expect(applyCount, 0);

      // Direct session marks evaluated without downgrading or toasting.
      expect(
        await controller.evaluateAndApply(
          isAndroidPlatform: true,
          direct: true,
          imageQuality: kRemoteImageQualityBest,
          targetFps: 60,
          trueColor: true,
          applyEphemeralSmooth: () async => applyCount++,
          onToast: toasts.add,
        ),
        isFalse,
      );
      expect(controller.evaluated, isTrue);
      expect(controller.applied, isFalse);
      expect(applyCount, 0);
      expect(toasts, isEmpty);
    });

    test('relay already at low + 30 FPS + trueColor=false skips apply and toast', () async {
      final controller = AndroidRelaySmoothController();
      var applyCount = 0;
      final toasts = <String>[];

      final applied = await controller.evaluateAndApply(
        isAndroidPlatform: true,
        direct: false,
        imageQuality: kRemoteImageQualityLow,
        targetFps: 30,
        trueColor: false,
        applyEphemeralSmooth: () async => applyCount++,
        onToast: toasts.add,
      );

      expect(applied, isFalse);
      expect(controller.evaluated, isTrue);
      expect(controller.applied, isFalse);
      expect(applyCount, 0);
      expect(toasts, isEmpty);
    });

    test('non-Android platform never downgrades', () async {
      final controller = AndroidRelaySmoothController();
      var applyCount = 0;
      final toasts = <String>[];

      final applied = await controller.evaluateAndApply(
        isAndroidPlatform: false,
        direct: false,
        imageQuality: kRemoteImageQualityBest,
        targetFps: 120,
        trueColor: true,
        applyEphemeralSmooth: () async => applyCount++,
        onToast: toasts.add,
      );

      expect(applied, isFalse);
      expect(controller.evaluated, isFalse);
      expect(controller.applied, isFalse);
      expect(applyCount, 0);
      expect(toasts, isEmpty);
    });

    test('manual override prevents downgrade before/during flight, errors clear inFlight, and reset re-enables evaluation', () async {
      final controller = AndroidRelaySmoothController();
      var applyCount = 0;
      final toasts = <String>[];

      // Manual override before evaluation blocks downgrade on relay events.
      controller.markUserManualOverride();
      expect(controller.userManuallyOverrode, isTrue);
      expect(controller.evaluated, isTrue);
      expect(
        await controller.evaluateAndApply(
          isAndroidPlatform: true,
          direct: false,
          imageQuality: kRemoteImageQualityBest,
          targetFps: 60,
          trueColor: true,
          applyEphemeralSmooth: () async => applyCount++,
          onToast: toasts.add,
        ),
        isFalse,
      );
      expect(applyCount, 0);
      expect(toasts, isEmpty);

      // Reset re-enables evaluation for a new session or reconnect.
      controller.reset();
      expect(controller.evaluated, isFalse);
      expect(controller.applied, isFalse);
      expect(controller.userManuallyOverrode, isFalse);

      // Error during applyEphemeralSmooth does not leave _inFlight stuck.
      expect(
        await controller.evaluateAndApply(
          isAndroidPlatform: true,
          direct: false,
          imageQuality: kRemoteImageQualityBalanced,
          targetFps: 60,
          trueColor: false,
          applyEphemeralSmooth: () async {
            applyCount++;
            throw StateError('transient error');
          },
          onToast: toasts.add,
        ),
        isFalse,
      );
      expect(applyCount, 1);
      expect(controller.applied, isFalse);
      expect(toasts, isEmpty);

      // Subsequent attempt can succeed, and concurrent calls while inFlight are ignored.
      final completer = Completer<void>();
      final firstFuture = controller.evaluateAndApply(
        isAndroidPlatform: true,
        direct: false,
        imageQuality: kRemoteImageQualityBalanced,
        targetFps: 60,
        trueColor: false,
        applyEphemeralSmooth: () {
          applyCount++;
          return completer.future;
        },
        onToast: toasts.add,
      );
      final concurrentResult = await controller.evaluateAndApply(
        isAndroidPlatform: true,
        direct: false,
        imageQuality: kRemoteImageQualityBalanced,
        targetFps: 60,
        trueColor: false,
        applyEphemeralSmooth: () async => applyCount++,
        onToast: toasts.add,
      );
      expect(concurrentResult, isFalse);
      expect(applyCount, 2);

      // User manually overrides while in-flight -> suppresses toast & applied state.
      controller.markUserManualOverride();
      completer.complete();
      expect(await firstFuture, isFalse);
      expect(controller.applied, isFalse);
      expect(toasts, isEmpty);

      // Reset again -> full clean downgrade succeeds.
      controller.reset();
      expect(
        await controller.evaluateAndApply(
          isAndroidPlatform: true,
          direct: false,
          imageQuality: kRemoteImageQualityBest,
          targetFps: 60,
          trueColor: false,
          applyEphemeralSmooth: () async => applyCount++,
          onToast: toasts.add,
        ),
        isTrue,
      );
      expect(applyCount, 3);
      expect(controller.applied, isTrue);
      expect(toasts, [kAndroidRelayAutoSmoothToast]);
    });
  });

  group('AndroidOperationsDrawer manual override integration', () {
    testWidgets(
      'quality, custom quality, FPS, and TrueColor actions trigger manual override and block re-downgrade until reset',
      (tester) async {
        tester.view.physicalSize = const Size(1024, 460);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final mods = CodingModifierController();
        addTearDown(mods.dispose);
        final ffi = _TestFFI();
        final qualityMonitor = ffi.qualityMonitorModel;
        addTearDown(qualityMonitor.dispose);

        final controller = AndroidRelaySmoothController();
        var imageQuality = kRemoteImageQualityLow;
        var customQuality = 80;
        var trueColor = false;
        qualityMonitor.setLocalTargetFps(30);

        Future<void> triggerManualActionAndPump(
          Future<void> Function() interact,
        ) async {
          controller.reset();
          var applyCalls = 0;
          final toasts = <String>[];
          // Simulate relay downgrade having run on session start.
          await controller.evaluateAndApply(
            isAndroidPlatform: true,
            direct: false,
            imageQuality: kRemoteImageQualityBest,
            targetFps: 60,
            trueColor: false,
            applyEphemeralSmooth: () async => applyCalls++,
            onToast: toasts.add,
          );
          expect(applyCalls, 1);
          expect(controller.applied, isTrue);

          await interact();
          expect(controller.userManuallyOverrode, isTrue);

          // Subsequent relay connection event in same session must not re-downgrade.
          final reapplied = await controller.evaluateAndApply(
            isAndroidPlatform: true,
            direct: false,
            imageQuality: imageQuality,
            targetFps: qualityMonitor.targetFps,
            trueColor: trueColor,
            applyEphemeralSmooth: () async => applyCalls++,
            onToast: toasts.add,
          );
          expect(reapplied, isFalse);
          expect(applyCalls, 1);
          expect(toasts.length, 1);
        }

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) => AnimatedBuilder(
                  animation: qualityMonitor,
                  builder: (context, _) => SizedBox(
                    width: 400,
                    height: 460,
                    child: AndroidOperationsDrawer(
                      deviceName: '主力开发机',
                      trafficLabel: '0.43 MB',
                      securityLabel: '已加密 · 中继转发',
                      modifierController: mods,
                      imageQuality: imageQuality,
                      customImageQuality: customQuality,
                      targetFps: qualityMonitor.targetFps,
                      trueColor: trueColor,
                      trueColorSupported: true,
                      viewStyle: kRemoteViewStyleAdaptive,
                      isZoomed: false,
                      displayCount: 1,
                      currentDisplay: 0,
                      displayLabels: const ['屏幕 1'],
                      metricsVisible: false,
                      touchMode: false,
                      audioMuted: false,
                      orientationLocked: true,
                      canvasLocked: false,
                      onClose: () {},
                      onCollapseRail: () {},
                      onSelectQuality: (q) {
                        controller.markUserManualOverride();
                        setState(() => imageQuality = q);
                      },
                      onSelectCustomQuality: (q) {
                        controller.markUserManualOverride();
                        setState(() {
                          customQuality = q;
                          imageQuality = kRemoteImageQualityCustom;
                        });
                      },
                      onSelectTargetFps: (fps) {
                        controller.markUserManualOverride();
                        qualityMonitor.setLocalTargetFps(fps);
                      },
                      onToggleTrueColor: (enabled) {
                        controller.markUserManualOverride();
                        setState(() => trueColor = enabled);
                      },
                      onSelectViewStyle: (_) {},
                      onToggleMetrics: () {},
                      onToggleCanvasLocked: (_) {},
                      onDisconnect: () {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Quality preset tap ('原画')
        await triggerManualActionAndPump(() async {
          await tester.ensureVisible(find.text('原画'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('原画'));
          await tester.pump();
          expect(imageQuality, kRemoteImageQualityBest);
        });

        // 2. FPS tap ('60 帧')
        await triggerManualActionAndPump(() async {
          await tester.ensureVisible(find.text('60 帧'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('60 帧'));
          await tester.pump();
          expect(qualityMonitor.targetFps, 60);
        });

        // 3. TrueColor tap ('真彩')
        await triggerManualActionAndPump(() async {
          await tester.ensureVisible(find.text('真彩'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('真彩'));
          await tester.pump();
          expect(trueColor, isTrue);
        });

        // 4. Custom quality slider ('自定义')
        await triggerManualActionAndPump(() async {
          await tester.ensureVisible(find.text('自定义'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('自定义'));
          await tester.pumpAndSettle();
          final sliderFinder = find.byType(Slider);
          expect(sliderFinder, findsOneWidget);
          await tester.ensureVisible(sliderFinder);
          await tester.pumpAndSettle();
          final slider = tester.widget<Slider>(sliderFinder);
          slider.onChanged?.call(75.0);
          await tester.pump();
          slider.onChangeEnd?.call(75.0);
          await tester.pump();
          expect(customQuality, 75);
          expect(imageQuality, kRemoteImageQualityCustom);
        });
      },
    );
  });

  group('Relay -> Direct transport upgrade UI sync', () {
    test(
        'restores quality/FPS/TrueColor once on Relay -> Direct when auto-smooth applied without manual override',
        () async {
      final controller = AndroidRelaySmoothController();
      var currentQuality = kRemoteImageQualityBest;
      var currentFps = 60;
      var currentTrueColor = true;
      var syncCalls = 0;
      final toasts = <String>[];

      // 1. Starts on relay (direct == false) -> applies ephemeral smooth.
      final applied = await controller.evaluateAndApply(
        isAndroidPlatform: true,
        direct: false,
        imageQuality: currentQuality,
        targetFps: currentFps,
        trueColor: currentTrueColor,
        applyEphemeralSmooth: () async {
          currentQuality = kRemoteImageQualityLow;
          currentFps = 30;
          currentTrueColor = false;
        },
        onToast: toasts.add,
      );
      expect(applied, isTrue);
      expect(controller.seenRelay, isTrue);
      expect(controller.applied, isTrue);
      expect(toasts, [kAndroidRelayAutoSmoothToast]);

      // 2. Upgrades to direct UDP (direct == true) -> restores UI state & toasts once.
      final upgraded = await controller.handleDirectTransportUpgrade(
        isAndroidPlatform: true,
        direct: true,
        syncRestoredProfile: () async {
          syncCalls++;
          currentQuality = kRemoteImageQualityBest;
          currentFps = 60;
          currentTrueColor = true;
        },
        onToast: toasts.add,
      );
      expect(upgraded, isTrue);
      expect(syncCalls, 1);
      expect(controller.applied, isFalse);
      expect(controller.directUpgradeNotified, isTrue);
      expect(currentQuality, kRemoteImageQualityBest);
      expect(currentFps, 60);
      expect(currentTrueColor, isTrue);
      expect(toasts, [
        kAndroidRelayAutoSmoothToast,
        kAndroidDirectUpgradeRestoredToast,
      ]);

      // 3. Duplicate direct == true or relay -> direct flap in same session stays silent.
      final duplicate = await controller.handleDirectTransportUpgrade(
        isAndroidPlatform: true,
        direct: true,
        syncRestoredProfile: () async => syncCalls++,
        onToast: toasts.add,
      );
      expect(duplicate, isFalse);
      expect(syncCalls, 1);
      expect(toasts, [
        kAndroidRelayAutoSmoothToast,
        kAndroidDirectUpgradeRestoredToast,
      ]);

      // 4. reset() clears _seenRelay and _directUpgradeNotified for next session.
      controller.reset();
      expect(controller.seenRelay, isFalse);
      expect(controller.directUpgradeNotified, isFalse);
    });

    test(
        'always calls syncRestoredProfile on Relay -> Direct even after manual user override and emits plain UDP toast once',
        () async {
      final controller = AndroidRelaySmoothController();
      var syncCalls = 0;
      var currentQuality = kRemoteImageQualityBest;
      final toasts = <String>[];

      await controller.evaluateAndApply(
        isAndroidPlatform: true,
        direct: false,
        imageQuality: currentQuality,
        targetFps: 60,
        trueColor: true,
        applyEphemeralSmooth: () async {
          currentQuality = kRemoteImageQualityLow;
        },
        onToast: toasts.add,
      );
      controller.markUserManualOverride();
      currentQuality = kRemoteImageQualityBalanced;

      final upgraded = await controller.handleDirectTransportUpgrade(
        isAndroidPlatform: true,
        direct: true,
        syncRestoredProfile: () async {
          syncCalls++;
          currentQuality = kRemoteImageQualityBest;
        },
        onToast: toasts.add,
      );
      expect(upgraded, isTrue);
      expect(syncCalls, 1);
      expect(controller.applied, isFalse);
      expect(currentQuality, kRemoteImageQualityBest);
      expect(toasts, [
        kAndroidRelayAutoSmoothToast,
        kAndroidDirectUpgradeToast,
      ]);
    });

    test(
        'in-flight evaluateAndApply completing after Relay -> Direct upgrade never marks applied or shows stale relay toast',
        () async {
      final controller = AndroidRelaySmoothController();
      final applyCompleter = Completer<void>();
      var syncCalls = 0;
      final toasts = <String>[];

      final evalFuture = controller.evaluateAndApply(
        isAndroidPlatform: true,
        direct: false,
        imageQuality: kRemoteImageQualityBest,
        targetFps: 60,
        trueColor: true,
        applyEphemeralSmooth: () => applyCompleter.future,
        onToast: toasts.add,
      );
      expect(controller.seenRelay, isTrue);

      final upgraded = await controller.handleDirectTransportUpgrade(
        isAndroidPlatform: true,
        direct: true,
        syncRestoredProfile: () async => syncCalls++,
        onToast: toasts.add,
      );
      expect(upgraded, isTrue);
      expect(syncCalls, 1);

      applyCompleter.complete();
      expect(await evalFuture, isFalse);
      expect(controller.applied, isFalse);
      expect(toasts, [kAndroidDirectUpgradeToast]);

      // Subsequent late relay evaluation in same direct session is ignored.
      expect(
        await controller.evaluateAndApply(
          isAndroidPlatform: true,
          direct: false,
          imageQuality: kRemoteImageQualityBest,
          targetFps: 60,
          trueColor: true,
          applyEphemeralSmooth: () async => fail('must not apply after direct upgrade'),
          onToast: toasts.add,
        ),
        isFalse,
      );
    });

    test(
        'falls back to plain UDP toast when syncRestoredProfile throws on Relay -> Direct',
        () async {
      final controller = AndroidRelaySmoothController();
      final toasts = <String>[];

      await controller.evaluateAndApply(
        isAndroidPlatform: true,
        direct: false,
        imageQuality: kRemoteImageQualityBest,
        targetFps: 60,
        trueColor: true,
        applyEphemeralSmooth: () async {},
        onToast: toasts.add,
      );

      final upgraded = await controller.handleDirectTransportUpgrade(
        isAndroidPlatform: true,
        direct: true,
        syncRestoredProfile: () async => throw StateError('sync failed'),
        onToast: toasts.add,
      );
      expect(upgraded, isTrue);
      expect(controller.applied, isFalse);
      expect(toasts, [
        kAndroidRelayAutoSmoothToast,
        kAndroidDirectUpgradeToast,
      ]);
    });

    test(
        'direct from start never triggers upgrade toast, and non-auto-smoothed relay syncs profile with plain UDP toast',
        () async {
      final controller = AndroidRelaySmoothController();
      var syncCalls = 0;
      final toasts = <String>[];

      // Direct from start -> no seenRelay -> no upgrade toast.
      expect(
        await controller.handleDirectTransportUpgrade(
          isAndroidPlatform: true,
          direct: true,
          syncRestoredProfile: () async => syncCalls++,
          onToast: toasts.add,
        ),
        isFalse,
      );
      expect(syncCalls, 0);
      expect(toasts, isEmpty);

      // Relay already at smooth baseline (applied == false), then upgraded -> syncs + plain toast.
      controller.reset();
      await controller.evaluateAndApply(
        isAndroidPlatform: true,
        direct: false,
        imageQuality: kRemoteImageQualityLow,
        targetFps: 30,
        trueColor: false,
        applyEphemeralSmooth: () async {},
        onToast: toasts.add,
      );
      expect(controller.seenRelay, isTrue);
      expect(controller.applied, isFalse);

      expect(
        await controller.handleDirectTransportUpgrade(
          isAndroidPlatform: true,
          direct: true,
          syncRestoredProfile: () async => syncCalls++,
          onToast: toasts.add,
        ),
        isTrue,
      );
      expect(syncCalls, 1);
      expect(toasts, [kAndroidDirectUpgradeToast]);

      // Non-Android never triggers.
      controller.reset();
      expect(
        await controller.handleDirectTransportUpgrade(
          isAndroidPlatform: false,
          direct: false,
          syncRestoredProfile: () async => syncCalls++,
          onToast: toasts.add,
        ),
        isFalse,
      );
      expect(controller.seenRelay, isFalse);
    });
  });
}

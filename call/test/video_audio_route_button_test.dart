import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/controls/single_call_controls.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_controls.dart';

import 'support/repository_assets.dart';

const _channel = MethodChannel('tencent_calls_uikit');
const _events = MethodChannel('tencent_calls_uikit/audio_outputs');

Widget _app(Widget child, {ThemeData? theme}) => MaterialApp(
  theme: theme,
  builder: (_, content) =>
      DefaultAssetBundle(bundle: RepositoryAssets(), child: content!),
  home: Scaffold(body: Center(child: child)),
);

void main() {
  for (final blocked in [
    '首次查询',
    'getCallAudioOutputs',
    'selectCallAudioOutput',
  ]) {
    testWidgets(
      '安卓单聊视频 $blocked 未回包时仍能再次切换',
      (tester) async {
        final messenger = tester.binding.defaultBinaryMessenger;
        final pending = Completer<void>();
        var current = 'speaker';
        final selections = <String>[];
        messenger.setMockMethodCallHandler(_events, (_) async => null);
        messenger.setMockMethodCallHandler(_channel, (call) async {
          // 只阻塞指定阶段，分别模拟进页面、切换和确认出音时丢失回包。
          if (call.method == 'getCallAudioOutputs') {
            final snapshot = current;
            if ((blocked == '首次查询' && selections.isEmpty) ||
                (blocked == call.method && selections.length == 1)) {
              await pending.future;
            }
            return {'current': snapshot};
          }
          if (call.method == 'selectCallAudioOutput') {
            selections.add(call.arguments as String);
            if (blocked == call.method && selections.length == 1) {
              await pending.future;
            } else if (blocked == '首次查询' || selections.length > 1) {
              current = selections.last;
            }
          }
          return null;
        });
        await tester.pumpWidget(
          _app(
            SingleCallControls(
              video: true,
              incoming: false,
              accepted: true,
              microphoneOn: true,
              speakerOn: true,
              cameraOn: true,
              onSpeaker: () {},
              onEnd: () {},
              onAccept: null,
              onMicrophone: () {},
              onCamera: () {},
              onFlip: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        final button = find.bySemanticsIdentifier('call.speaker');
        expect(button.hitTestable(), findsOneWidget);
        if (blocked == '首次查询') {
          // 首次快照没有到达时仍可从菜单明确指定设备。
          await tester.longPress(button);
          await tester.pumpAndSettle();
          await tester.tap(
            find.bySemanticsIdentifier('call.audio.output.earpiece'),
          );
        } else {
          await tester.tap(button);
        }
        await tester.pump();
        for (var i = 0; i < 30; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(selections, ['earpiece']);
        if (blocked == '首次查询') {
          pending.complete();
          await tester.pumpAndSettle();
          expect(find.text('扬声器已关'), findsOneWidget);
          await tester.pumpWidget(const SizedBox());
          return;
        }
        expect(find.text('扬声器已开'), findsOneWidget);
        expect(find.text('暂时无法切换音频输出'), findsOneWidget);

        // 真正切换成功后再返回第一条旧快照，图标不能退回外放。
        if (blocked == 'selectCallAudioOutput') {
          // 长按菜单复用短按队列，第一次失败不能让菜单选择一并失效。
          await tester.longPress(button);
          await tester.pumpAndSettle();
          await tester.tap(
            find.bySemanticsIdentifier('call.audio.output.earpiece'),
          );
        } else {
          await tester.tap(button);
        }
        await tester.pump();
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(selections, ['earpiece', 'earpiece']);
        pending.complete();
        await tester.pumpAndSettle();
        expect(find.text('扬声器已关'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 3));
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  for (final group in [false, true]) {
    for (final video in [false, true]) {
      testWidgets(
        '${group ? '群聊' : '单聊'}${video ? '视频' : '语音'}长按选择实际音频输出',
        (tester) async {
          final semantics = tester.ensureSemantics();
          final messenger = tester.binding.defaultBinaryMessenger;
          var current = 'speaker';
          var stalled = false;
          Completer<void>? nextSelection;
          final selections = <String>[];
          // 替身没有真实 SDK 路由事件，安卓达到确认期限后才提交系统切换。
          Future<void> waitForSdkOutput() async {
            await tester.pump();
            if (defaultTargetPlatform == TargetPlatform.android) {
              // 分帧推动首次回读、等待回执、再次回读和兜底四个异步阶段。
              for (var frame = 0; frame < 10; frame++) {
                await tester.pump(const Duration(milliseconds: 100));
              }
            }
          }

          Future<void> settleOutput() async {
            await waitForSdkOutput();
            await tester.pumpAndSettle();
          }

          messenger.setMockMethodCallHandler(_events, (_) async => null);
          messenger.setMockMethodCallHandler(
            SystemChannels.platform_views,
            (_) async => null,
          );
          messenger.setMockMethodCallHandler(_channel, (call) async {
            switch (call.method) {
              case 'getCallAudioOutputs':
                return {
                  'current': current,
                  'devices': [
                    {'id': 'device_1', 'label': '测试耳机'},
                  ],
                };
              case 'selectCallAudioOutput':
                final requested = call.arguments as String;
                selections.add(requested);
                final waiting = nextSelection;
                nextSelection = null;
                if (waiting != null) await waiting.future;
                if (!stalled) current = requested;
            }
            return null;
          });

          await tester.pumpWidget(
            _app(
              group
                  ? GroupCallControls(
                      video: video,
                      incoming: false,
                      connected: true,
                      ended: false,
                      retryable: false,
                      microphoneOn: true,
                      cameraOn: false,
                      canFlip: false,
                      onEnd: () {},
                      onAccept: null,
                      onMicrophone: () {},
                      onCamera: () {},
                      onSpeaker: () {},
                      onFlip: null,
                    )
                  : SingleCallControls(
                      video: video,
                      incoming: false,
                      accepted: true,
                      microphoneOn: true,
                      speakerOn: true,
                      cameraOn: false,
                      onSpeaker: () {},
                      onEnd: () {},
                      onAccept: () {},
                      onMicrophone: () {},
                      onCamera: () {},
                      onFlip: () {},
                    ),
            ),
          );
          await tester.pumpAndSettle();
          final speaker = find.bySemanticsIdentifier(
            group ? 'call.group.speaker' : 'call.speaker',
          );
          final earpiece = find.bySemanticsIdentifier(
            'call.audio.output.earpiece',
          );
          await tester.longPress(speaker);
          await tester.pumpAndSettle();
          await tester.tap(earpiece);
          await settleOutput();
          expect(selections, ['earpiece']);
          expect(earpiece, findsNothing);
          expect(find.text('扬声器已关'), findsOneWidget);

          // 短按从系统确认的听筒切回扬声器，外设入口再提交具体设备。
          await tester.tap(speaker);
          await settleOutput();
          expect(find.text('扬声器已开'), findsOneWidget);
          await tester.longPress(speaker);
          await tester.pumpAndSettle();
          await tester.tap(
            find.bySemanticsIdentifier('call.audio.output.external'),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('测试耳机'));
          await tester.pumpAndSettle();
          expect(selections, ['earpiece', 'speaker', 'device_1']);
          if (!group && !video) {
            // 系统回包被阻挡时图标保持实际状态，连点只提交首个和最后一个目标。
            final firstSelection = nextSelection = Completer<void>();
            await tester.tap(speaker);
            await tester.pump();
            expect(find.text('扬声器已关'), findsOneWidget);
            expect(current, 'device_1');
            await waitForSdkOutput();
            expect(selections.last, 'speaker');
            for (var tap = 0; tap < 3; tap++) {
              await tester.tap(speaker);
              await tester.pump();
              expect(find.text('扬声器已关'), findsOneWidget);
            }
            expect(selections, ['earpiece', 'speaker', 'device_1', 'speaker']);
            firstSelection.complete();
            await settleOutput();
            expect(selections, [
              'earpiece',
              'speaker',
              'device_1',
              'speaker',
              'earpiece',
            ]);
            expect(current, 'earpiece');

            // 系统受理指令但出音未变时，保留实际图标并提示失败。
            stalled = true;
            await tester.tap(speaker);
            await tester.pump();
            expect(find.text('扬声器已关'), findsOneWidget);
            await waitForSdkOutput();
            for (var attempt = 0; attempt < 8; attempt++) {
              await tester.pump(const Duration(milliseconds: 100));
            }
            expect(current, 'earpiece');
            expect(find.text('扬声器已关'), findsOneWidget);
            expect(find.text('暂时无法切换音频输出'), findsOneWidget);

            // 通话页关闭后即使旧回包恢复，等待中的下一次点击也不能落到系统。
            await tester.pump(const Duration(seconds: 3));
            stalled = false;
            final closingSelection = nextSelection = Completer<void>();
            final previous = selections.length;
            await tester.tap(speaker);
            await tester.pump();
            await waitForSdkOutput();
            expect(selections, hasLength(previous + 1));
            expect(selections.last, 'speaker');
            await tester.tap(speaker);
            await tester.pump();
            final submitted = selections.length;
            await tester.pumpWidget(const SizedBox());
            closingSelection.complete();
            await tester.pump();
            expect(selections, hasLength(submitted));
          }
          await tester.pumpWidget(const SizedBox());
          await tester.pumpAndSettle(const Duration(seconds: 3));
          semantics.dispose();
        },
        variant: const TargetPlatformVariant({
          TargetPlatform.android,
          TargetPlatform.iOS,
        }),
      );
    }
  }

  testWidgets(
    '安卓音频回读延迟期间，扬声器按压仍逐帧扩展，实际出音确认后才更新文案',
    (tester) async {
      const splashColor = Color(0xFFFF00FF);
      final messenger = tester.binding.defaultBinaryMessenger;
      final heldRead = Completer<Map<String, Object>>();
      var current = 'speaker';
      var shouldHold = false;
      var didHold = false;
      messenger.setMockMethodCallHandler(_events, (_) async => null);
      messenger.setMockMethodCallHandler(_channel, (call) async {
        expect(call.method, 'getCallAudioOutputs');
        if (shouldHold && !didHold) {
          didHold = true;
          return heldRead.future;
        }
        return {'current': current};
      });
      await tester.pumpWidget(
        _app(
          SingleCallControls(
            video: false,
            incoming: false,
            accepted: true,
            microphoneOn: true,
            speakerOn: true,
            cameraOn: false,
            onEnd: () {},
            onAccept: () {},
            onMicrophone: () {},
            onSpeaker: () {},
            onCamera: () {},
            onFlip: () {},
          ),
          theme: ThemeData(
            splashFactory: InkRipple.splashFactory,
            splashColor: splashColor,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final button = find.bySemanticsIdentifier('call.speaker');
      final ink = Material.of(tester.element(button)) as RenderObject;
      // 读取按钮 Material 实际绘制的墨水半径，避免仅检查点击回调。
      double splashRadius() {
        final canvas = TestRecordingCanvas();
        ink.paint(TestRecordingPaintingContext(canvas), Offset.zero);
        final circle = canvas.invocations
            .map((item) => item.invocation)
            .firstWhere(
              (item) =>
                  item.memberName == #drawCircle &&
                  (item.positionalArguments[2] as Paint).color.withAlpha(255) ==
                      splashColor,
            );
        return circle.positionalArguments[1] as double;
      }

      shouldHold = true;
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final firstRadius = splashRadius();
      await tester.pump(const Duration(milliseconds: 64));
      expect(splashRadius(), greaterThan(firstRadius));
      expect(didHold, isTrue);
      expect(heldRead.isCompleted, isFalse);
      expect(find.text('扬声器已开'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 420));
      current = 'earpiece';
      heldRead.complete({'current': current});
      await messenger.handlePlatformMessage(
        _events.name,
        const StandardMethodCodec().encodeSuccessEnvelope({
          'current': 'earpiece',
        }),
        (_) {},
      );
      await tester.pumpAndSettle();
      expect(find.text('扬声器已关'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'iOS 音频会话短暂无输出时保留听筒，实际切换后才更新图标',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_events, (_) async => null);
      messenger.setMockMethodCallHandler(_channel, (_) async {
        return {'current': 'earpiece', 'devices': []};
      });
      await tester.pumpWidget(
        _app(
          SingleCallControls(
            video: true,
            incoming: false,
            accepted: true,
            microphoneOn: true,
            speakerOn: true,
            cameraOn: false,
            onEnd: () {},
            onAccept: () {},
            onMicrophone: () {},
            onSpeaker: () {},
            onCamera: () {},
            onFlip: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // SDK 仍报扬声器开启，系统空快照到达时应保留已确认的听筒。
      expect(find.text('扬声器已关'), findsOneWidget);
      await messenger.handlePlatformMessage(
        _events.name,
        const StandardMethodCodec().encodeSuccessEnvelope({'devices': []}),
        (_) {},
      );
      await tester.pump();
      expect(find.text('扬声器已关'), findsOneWidget);

      await messenger.handlePlatformMessage(
        _events.name,
        const StandardMethodCodec().encodeSuccessEnvelope({
          'current': 'speaker',
        }),
        (_) {},
      );
      await tester.pump();
      expect(find.text('扬声器已开'), findsOneWidget);

      // 系统投送是实际路由变化，即使没有可点选的外部设备也要关闭外放图标。
      await messenger.handlePlatformMessage(
        _events.name,
        const StandardMethodCodec().encodeSuccessEnvelope({
          'current': 'external',
        }),
        (_) {},
      );
      await tester.pump();
      expect(find.text('扬声器已关'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets('鸿蒙视频显示中间扬声器，点按切换，长按锚定输出源菜单', (tester) async {
    final semantics = tester.ensureSemantics();
    final anchors = <Rect>[];
    var taps = 0;
    Future<void> show({required bool video, bool ended = false}) =>
        tester.pumpWidget(
          _app(
            GroupCallControls(
              video: video,
              incoming: false,
              connected: true,
              ended: ended,
              retryable: false,
              microphoneOn: true,
              cameraOn: false,
              canFlip: false,
              onEnd: () {},
              onAccept: null,
              onMicrophone: () {},
              onCamera: () {},
              onSpeaker: () {},
              audioOutputActions: (
                showMenu: (anchor, _) => anchors.add(anchor),
                select: (_) async {
                  taps++;
                },
              ),
              onFlip: null,
            ),
          ),
        );
    await show(video: true);
    final speaker = find.bySemanticsIdentifier('call.group.speaker');
    expect(find.text('扬声器已关'), findsOneWidget);
    expect(
      tester.getCenter(speaker).dx,
      (tester
                  .getCenter(
                    find.bySemanticsIdentifier('call.group.microphone'),
                  )
                  .dx +
              tester
                  .getCenter(find.bySemanticsIdentifier('call.group.camera'))
                  .dx) /
          2,
    );
    await tester.tap(speaker);
    await tester.longPress(speaker);
    expect(taps, 1);
    expect(anchors.single.size, const Size.square(60));
    expect(anchors.single.center.dx, tester.getCenter(speaker).dx);
    expect(anchors.single.top, tester.getTopLeft(speaker).dy);

    await show(video: true, ended: true);
    await tester.longPress(speaker);
    expect(anchors, hasLength(1));
    await show(video: false);
    await tester.longPress(speaker);
    expect(anchors, hasLength(2));
    await tester.pumpWidget(const SizedBox());
    semantics.dispose();
  });
}

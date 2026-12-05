import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/controls/single_call_controls.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_controls.dart';

import 'support/repository_assets.dart';

const _channel = MethodChannel('tencent_calls_uikit');
const _events = MethodChannel('tencent_calls_uikit/audio_outputs');

Widget _app(Widget child) => MaterialApp(
  builder: (_, content) =>
      DefaultAssetBundle(bundle: RepositoryAssets(), child: content!),
  home: Scaffold(body: Center(child: child)),
);

void main() {
  for (final group in [false, true]) {
    for (final video in [false, true]) {
      testWidgets(
        '${group ? '群聊' : '单聊'}${video ? '视频' : '语音'}长按选择实际音频输出',
        (tester) async {
          final semantics = tester.ensureSemantics();
          final messenger = tester.binding.defaultBinaryMessenger;
          var current = 'speaker';
          var stalled = false;
          final selections = <String>[];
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
                if (!stalled) current = requested;
                selections.add(requested);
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
          await tester.pumpAndSettle();
          expect(selections, ['earpiece']);
          expect(earpiece, findsNothing);
          expect(find.text('扬声器已关'), findsOneWidget);

          // 短按从系统确认的听筒切回扬声器，外设入口再提交具体设备。
          await tester.tap(speaker);
          await tester.pumpAndSettle();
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
            // 平台受理指令但出音设备未变化时，界面必须保留实际路由并提示失败。
            stalled = true;
            await tester.longPress(speaker);
            await tester.pumpAndSettle();
            await tester.tap(earpiece);
            for (var attempt = 0; attempt < 8; attempt++) {
              await tester.pump(const Duration(milliseconds: 100));
            }
            expect(current, 'device_1');
            expect(find.text('暂时无法切换音频输出'), findsOneWidget);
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
              onSpeaker: () => taps++,
              onAudioOutput: anchors.add,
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

import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/controls/single_call_controls.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/float/call_scene.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/hint/call_hint_messages.dart';
import 'support/repository_assets.dart';

void main() {
  testWidgets('语音呼叫等待提示避开组织名和操作区，正常窗口保留原位置', (tester) async {
    const organization = '示例集团-技术研发中心-移动技术部 I 测试工程师';
    const waiting = '正在呼叫...';
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var cancelled = 0;
    for (final (size, textScale) in [
      (const Size(390, 844), 1.0),
      (const Size(320, 560), 1.0),
      (const Size(320, 480), 1.3),
    ]) {
      tester.view.physicalSize = size;
      Future<void> show({bool accepted = false}) => tester.pumpWidget(
        MaterialApp(
          theme: AppThemeFactory.create(
            const AppNormalColorScheme(),
            Brightness.light,
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: DefaultAssetBundle(
              bundle: RepositoryAssets(),
              child: child!,
            ),
          ),
          home: CallScene(
            self: (
              id: 'self',
              name: '本人',
              avatarUrl: '',
              subtitle: '',
              cameraOn: false,
            ),
            remote: (
              id: 'peer',
              name: '对端',
              avatarUrl: '',
              subtitle: organization,
              cameraOn: false,
            ),
            video: false,
            accepted: accepted,
            localInMainView: false,
            onSwap: () {},
            videoBuilder: (_) => const SizedBox.shrink(),
            hint: CallHintMessages(
              messages: accepted ? const ['已接通'] : const [waiting],
              waiting: !accepted,
            ),
            timer: accepted ? const Text('02:09') : const SizedBox.shrink(),
            controls: SingleCallControls(
              video: false,
              incoming: false,
              accepted: accepted,
              microphoneOn: true,
              speakerOn: false,
              cameraOn: false,
              onEnd: () => cancelled++,
              onAccept: null,
              onMicrophone: () {},
              onSpeaker: () {},
              onCamera: () {},
              onFlip: () {},
            ),
          ),
        ),
      );
      await show();
      await tester.pump();

      final subtitle = tester.getRect(find.text(organization));
      final hint = tester.getRect(find.text(waiting));
      final controls = tester.getRect(find.byType(SingleCallControls));
      expect(hint.top - subtitle.bottom, greaterThanOrEqualTo(7.99));
      expect(controls.top - hint.bottom, greaterThanOrEqualTo(7.99));
      expect(controls.bottom, size.height - 84);
      if (size.height == 844) {
        expect(subtitle.top, 410);
        expect(hint.top, closeTo(844 * .578, .01));
      }
      expect(tester.takeException(), isNull);
      await tester.tap(find.bySemanticsIdentifier('call.end'));

      // 接通保留同一操作区，避免重新初始化扬声器状态或关闭已打开的菜单。
      final controlsElement = tester.element(find.byType(SingleCallControls));
      await show(accepted: true);
      await tester.pump();
      expect(
        tester.element(find.byType(SingleCallControls)),
        same(controlsElement),
      );
      expect(find.text('02:09'), findsOneWidget);
      expect(find.text(waiting), findsNothing);
      expect(tester.takeException(), isNull);
    }
    expect(cancelled, 3);
  });

  testWidgets('网络不佳仍保留全部设备操作且提示位于按钮上方', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        builder: (_, child) =>
            DefaultAssetBundle(bundle: RepositoryAssets(), child: child!),
        home: CallScene(
          self: (
            id: 'self',
            name: '本人',
            avatarUrl: '',
            subtitle: '',
            cameraOn: false
          ),
          remote: (
            id: 'peer',
            name: '对端',
            avatarUrl: '',
            subtitle: '',
            cameraOn: true
          ),
          video: true,
          accepted: true,
          localInMainView: false,
          onSwap: () {},
          videoBuilder: (_) => const SizedBox.shrink(),
          hint: const Text('当前通话你的网络不佳\n当前通话对方网络不佳'),
          timer: const Text('02:09'),
          controls: SingleCallControls(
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
              onFlip: () {}),
        )));
    await tester.pump();
    for (final id in ['microphone', 'speaker', 'camera', 'end', 'flip']) {
      expect(find.bySemanticsIdentifier('call.$id'), findsOneWidget);
    }
    expect(
        tester.getBottomLeft(find.textContaining('当前通话你的网络不佳')).dy,
        lessThan(tester
            .getTopLeft(find.bySemanticsIdentifier('call.microphone'))
            .dy));
    expect(tester.takeException(), isNull);
  });

  testWidgets('语音和视频的主被叫操作区与接通状态完整且按钮标识可点击', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final semantics = tester.ensureSemantics();
    for (final video in [false, true]) {
      for (final (incoming, accepted) in [
        (false, false),
        (true, false),
        (false, true)
      ]) {
        var end = 0;
        var accept = 0;
        var camera = 0;
        Future<void> show({bool reportedCameraOn = false}) => tester.pumpWidget(
          MaterialApp(
            builder: (_, child) =>
                DefaultAssetBundle(bundle: RepositoryAssets(), child: child!),
            theme: AppThemeFactory.create(
              const AppNormalColorScheme(),
              Brightness.light,
            ),
            home: CallScene(
              self: (
                id: 'self',
                name: '本人',
                avatarUrl: '',
                subtitle: '',
                cameraOn: reportedCameraOn,
              ),
              remote: (
                id: 'peer',
                name: '对端',
                avatarUrl: '',
                subtitle: '众德家族-众森磊-再遇欢 I 主播',
                cameraOn: reportedCameraOn,
              ),
              video: video,
              accepted: accepted,
              localInMainView: false,
              onSwap: () {},
              videoBuilder: (id) => Text('video.$id'),
              hint: const Text('当前状态'),
              timer: Text(accepted ? '02:09' : ''),
              controls: SingleCallControls(
                video: video,
                incoming: incoming,
                accepted: accepted,
                microphoneOn: true,
                speakerOn: false,
                cameraOn: reportedCameraOn,
                onEnd: () => end++,
                onAccept: () => accept++,
                onMicrophone: () {},
                onSpeaker: () {},
                onCamera: () => camera++,
                onFlip: () {}),
          ),
        ));
        await show();
        await tester.pump();
        expect(tester.takeException(), isNull);
        final organization = find.text('众德家族-众森磊-再遇欢 I 主播');
        if (!video || !accepted) {
          expect(
              find.byWidgetPredicate((widget) =>
                  widget is AppUserAvatar && widget.size == (video ? 72 : 96)),
              findsOneWidget);
          expect(organization, findsOneWidget);
          final name = find.byWidgetPredicate(
            (widget) =>
                widget is Text &&
                widget.data == '对端' &&
                widget.style?.fontSize == 20,
          );
          expect(
            tester.getTopLeft(organization).dy -
                tester.getBottomLeft(name).dy,
            16,
          );
        } else {
          expect(organization, findsNothing);
        }
        expect(
          find.bySemanticsIdentifier('call.accept'),
          incoming ? findsOneWidget : findsNothing,
        );
        final cameraButton = find.bySemanticsIdentifier('call.camera');
        final devicesVisible = !incoming || video;
        for (final id in ['microphone', 'speaker']) {
          expect(
            find.bySemanticsIdentifier('call.$id'),
            devicesVisible ? findsOneWidget : findsNothing,
          );
        }
        final cameraVisible = video;
        expect(cameraButton, cameraVisible ? findsOneWidget : findsNothing);
        if (cameraVisible) {
          await tester.tap(cameraButton);
          expect(camera, 1);
        }
        expect(
          find.bySemanticsIdentifier('call.swap'),
          video && accepted ? findsOneWidget : findsNothing,
        );
        final controls = find.byType(SingleCallControls);
        expect(tester.getRect(controls).bottom, 844 - (video ? 50 : 84));
        final rows = find.descendant(of: controls, matching: find.byType(Row));
        expect(rows, video ? findsNWidgets(2) : findsOneWidget);
        if (video) {
          for (final row in [rows.first, rows.last]) {
            final rect = tester.getRect(row);
            expect(rect.left, 34);
            expect(rect.right, 390 - 34);
          }
        }
        // 按实际出现的按钮校验原版图片，并核对点击区尺寸。
        const assets = {
          'microphone': 'mute',
          'speaker': 'handsfree',
          'camera': 'camera_off',
          'end': 'hangup',
          'accept': 'dialing',
          'flip': 'switch_camera_group',
        };
        for (final MapEntry(key: id, value: asset) in assets.entries) {
          final button = find.bySemanticsIdentifier('call.$id');
          if (button.evaluate().isNotEmpty) {
            final imageInk = find.descendant(
              of: button,
              matching: find.byType(Ink),
            );
            // 扬声器的系统浮层可能包装语义节点，圆形点击区仍由内层墨水控件决定。
            expect(
              tester.getSize(
                find
                    .ancestor(of: imageInk, matching: find.byType(InkWell))
                    .first,
              ),
              const Size.square(60),
            );
            final ink = tester.widget<Ink>(imageInk);
            if (id == 'flip') {
              expect(tester.getSize(imageInk), const Size.square(60));
            }
            final image = (ink.decoration as BoxDecoration).image!.image;
            expect(
              image,
              AssetImage('call_assets/$asset.png', package: 'tuikit_atomic_x'),
            );
          }
        }
        if (video && accepted) {
          expect(
              tester
                  .getSemantics(find.bySemanticsIdentifier('call.swap'))
                  .getSemanticsData()
                  .hasAction(SemanticsAction.tap),
              isTrue);
        }
        if (incoming) {
          expect(tester.getCenter(find.bySemanticsIdentifier('call.end')).dx,
              closeTo(video ? 87.67 : 97.5, 1));
          expect(tester.getCenter(find.bySemanticsIdentifier('call.accept')).dx,
              closeTo(video ? 302.33 : 292.5, 1));
        } else if (!video) {
          final microphone = find.bySemanticsIdentifier('call.microphone');
          final endButton = find.bySemanticsIdentifier('call.end');
          final speaker = find.bySemanticsIdentifier('call.speaker');
          expect(
            tester.getCenter(microphone).dx,
            lessThan(tester.getCenter(endButton).dx),
          );
          expect(
            tester.getCenter(endButton).dx,
            lessThan(tester.getCenter(speaker).dx),
          );
          expect(find.bySemanticsIdentifier('call.flip'), findsNothing);
        }
        if (!video) {
          // 双方即使收到摄像头开启回调，语音也不能切到视频布局。
          await show(reportedCameraOn: true);
          await tester.pump();
          expect(organization, findsOneWidget);
          expect(find.text('video.self'), findsNothing);
          expect(find.text('video.peer'), findsNothing);
          for (final id in ['camera', 'flip', 'swap']) {
            expect(find.bySemanticsIdentifier('call.$id'), findsNothing);
          }
          await show();
          await tester.pump();
        }
        await tester.tap(find.bySemanticsIdentifier('call.end'));
        expect(end, 1);
        if (incoming) {
          await tester.tap(find.bySemanticsIdentifier('call.accept'));
          expect(accept, 1);
        }
      }
    }
    semantics.dispose();
  });
}

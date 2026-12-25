import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/manager/call_page_router.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/pip/call_pip_widget.dart';
import 'package:tuikit_atomic_x/atomicx.dart' show AndroidPipFeature;

import 'support/call_fakes.dart';

/// 用固定尺寸的窗口和占位纹理检查真实布局，不启动原生采集。
Widget _canvas(
  List<String> ids, {
  bool local = true,
  bool remote = true,
  bool mic = false,
}) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: 270,
        height: 480,
        child: CallPipCanvas(
          self: FakeParticipant('本机'),
          participants: [
            for (final id in ids)
              FakeParticipant(
                id,
                isCameraOpened: remote,
                isMicrophoneOpened: mic,
              ),
          ],
          localCameraOn: local,
          videoBuilder: (id) => SizedBox.expand(key: ValueKey('视频$id')),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('双人远端铺满，本机右上叠加，镜头开关和麦克风变化不换位', (tester) async {
    const ids = ['本机', '', '对端', '对端'];
    final local = find.byKey(const ValueKey('视频本机'));
    final peer = find.byKey(const ValueKey('视频对端'));
    await tester.pumpWidget(_canvas(ids));
    expect(tester.getRect(peer), const Rect.fromLTWH(0, 0, 270, 480));
    const inset = Rect.fromLTWH(175.5, 24, 90, 160);
    expect(tester.getRect(local), inset);
    expect(find.byType(Text), findsNothing);
    final previous = tester.element(peer);
    await tester.pumpWidget(_canvas(['对端'], local: false, mic: true));
    expect(tester.element(peer), same(previous));
    expect(tester.getRect(find.byType(Image)), inset);
    await tester.pumpWidget(_canvas(ids, remote: false));
    expect(tester.getRect(local), inset);
    expect(
      tester.getRect(find.byType(Image)),
      const Rect.fromLTWH(0, 0, 270, 480),
    );
  });

  testWidgets('成员增减按 iOS 三人底排居中、四人四格、其余九格且至多九人', (tester) async {
    for (final count in [3, 4, 5, 9, 10, 1]) {
      final ids = List.generate(count - 1, (i) => '成员$i');
      await tester.pumpWidget(_canvas(ids));
      ids.add('本机');
      expect(find.byType(Positioned), findsNWidgets(count > 9 ? 9 : count));
      for (var i = 0; i < count; i++) {
        final video = find.byKey(ValueKey('视频${ids[i]}'));
        if (i >= 9) {
          expect(video, findsNothing);
          continue;
        }
        final expected = count == 3 && i == 2
            ? const Rect.fromLTWH(67.5, 240, 135, 240)
            : count == 3 || count == 4
            ? Rect.fromLTWH(135.0 * (i % 2), 240.0 * (i ~/ 2), 135, 240)
            : Rect.fromLTWH(90.0 * (i % 3), 160.0 * (i ~/ 3), 90, 160);
        expect(tester.getRect(video), expected);
      }
    }
  });

  test('Android 仅对本机已接通且可见的有效视频或多人场次开启画中画', () {
    String? eligible({
      String id = '本场',
      bool visible = true,
      bool accepted = true,
      bool ended = false,
      bool video = true,
      bool group = false,
    }) => androidPipCallId(
      callId: id,
      visible: visible,
      accepted: accepted,
      ended: ended,
      video: video,
      group: group,
    );

    expect(eligible(), '本场');
    expect(eligible(group: true), '本场');
    expect(eligible(video: false, group: true), '本场');
    expect(eligible(video: false), isNull);
    expect(eligible(id: ''), isNull);
    expect(eligible(visible: false), isNull);
    expect(eligible(accepted: false, group: true), isNull);
    expect(eligible(ended: true, group: true), isNull);
  });

  testWidgets(
    'Android 只按系统事件切换一次，换场后忽略旧启用回包',
    (tester) async {
      const method = MethodChannel('atomic_x/pip');
      const events = MethodChannel('atomic_x_pip_events');
      final messenger = tester.binding.defaultBinaryMessenger;
      final actions = <String>[];
      final lateReply = Completer<bool>();
      var requests = 0;
      messenger.setMockMethodCallHandler(events, (_) async => null);
      messenger.setMockMethodCallHandler(method, (call) async {
        if (call.method == 'closePictureInPicture') {
          actions.add('收起');
          return true;
        }
        expect(call.method, 'enablePictureInPicture');
        final enabled = call.arguments['params']['enable'] == true;
        actions.add(enabled ? '开启' : '禁用');
        if (enabled && ++requests == 1) return lateReply.future;
        return true;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(method, null);
        messenger.setMockMethodCallHandler(events, null);
      });

      final feature = AndroidPipFeature();
      feature.onEnterPip = () => actions.add('进入');
      feature.onLeavePip = () => actions.add('还原');
      Future<void> emit(String state) async {
        await messenger.handlePlatformMessage(
          events.name,
          const StandardMethodCodec().encodeSuccessEnvelope(state),
          (_) {},
        );
        await tester.pump();
      }

      // 第一通结束时请求尚未回包，第二通启用后不接受旧失败结果。
      final old = feature.enable();
      await feature.disable();
      expect(await feature.enable(), isTrue);
      lateReply.complete(false);
      expect(await old, isFalse);
      expect(feature.isEnabled, isTrue);
      expect(feature.isInPipMode, isFalse);
      await emit('state_enter_pip');
      await emit('state_enter_pip');
      expect(feature.isInPipMode, isTrue);
      await emit('state_leave_pip');
      await emit('state_leave_pip');
      await feature.disable();
      expect(feature.isInPipMode, isFalse);
      expect(actions, ['开启', '收起', '禁用', '开启', '进入', '还原', '收起', '禁用']);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}

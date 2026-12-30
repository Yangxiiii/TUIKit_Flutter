import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/view/callview/core/common/widget/controls_button.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/controls/single_call_controls.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_controls.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_member.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_scene.dart';

import 'support/repository_assets.dart';

void main() {
  testWidgets('通话按钮标识保留点击动作、读屏说明和 72 像素圆形画面', (tester) async {
    final semantics = tester.ensureSemantics();
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: ControlsButton(
            icon: AppIcons.micOn,
            tips: '麦克风已开',
            semanticsIdentifier: 'call.microphone',
            backgroundColor: Colors.white,
            imgColor: Colors.black,
            textColor: Colors.black,
            onTap: () => taps++,
          ),
        ),
      ),
    );
    final target = find.bySemanticsIdentifier('call.microphone');
    expect(target, findsOneWidget);
    expect(
      tester
          .getSemantics(target)
          .getSemanticsData()
          .hasAction(SemanticsAction.tap),
      isTrue,
    );
    expect(
      tester.getSize(
        find
            .ancestor(
              of: find.byIcon(AppIcons.micOn),
              matching: find.byType(SizedBox),
            )
            .first,
      ),
      const Size(72, 72),
    );
    await tester.tap(target);
    expect(taps, 1);
    semantics.dispose();
  });

  testWidgets('小屏来电与接通后系统字号叠加六档仍能显示完整标签，圆钮避开底部手势区', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final assets = RepositoryAssets();
    // 由真实应用入口叠加两种字号，避免只验证分别放大时的布局。
    final scales = [
      for (final system in [1.0, 2.0])
        for (final size in AppTextSize.values) (system, size),
    ];
    for (final screen in const [Size(320, 568), Size(360, 640)]) {
      tester.view.physicalSize = screen;
      for (final group in [true, false]) {
        for (final incoming in [false, true]) {
          // 连续切换字号，覆盖显示开关状态的五字标签、接听和下排操作。
          for (final (system, size) in scales) {
            await tester.pumpWidget(
              ProviderScope(
                overrides: [initialTextSizeProvider.overrideWithValue(size)],
                child: MaterialApp(
                  theme: AppThemeFactory.create(
                    const AppNormalColorScheme(),
                    Brightness.light,
                  ),
                  builder: (_, child) => MediaQuery(
                    data: MediaQueryData(
                      size: screen,
                      padding: const EdgeInsets.only(top: 24, bottom: 34),
                      textScaler: TextScaler.linear(system),
                    ),
                    child: AppDisplayScale(child: child!),
                  ),
                  home: DefaultAssetBundle(
                    bundle: assets,
                    child: Scaffold(
                      body: _call(group: group, incoming: incoming),
                    ),
                  ),
                ),
              ),
            );
            await tester.pump();
            // 群通话顶部的计时与底部操作区共享高度，放大后仍应完整留在各自区域。
            if (group && !incoming) {
              final timer = find.text('00:10');
              final header = find
                  .ancestor(of: timer, matching: find.byType(Stack))
                  .first;
              expect(
                tester.getBottomRight(timer).dy,
                lessThanOrEqualTo(tester.getBottomRight(header).dy),
                reason: '$screen $size system=$system',
              );
            }
            expect(
              tester.takeException(),
              isNull,
              reason:
                  '$screen $size system=$system group=$group incoming=$incoming',
            );
            final controls = find.byType(ControlsButton);
            expect(controls, findsNWidgets(group ? (incoming ? 2 : 6) : 5));
            for (final button in tester.widgetList<ControlsButton>(controls)) {
              _checkLabel(tester, button, screen, system * size.fontScale);
            }
          }
        }
      }
    }
  });
}

/// 群聊按实际通话骨架分配媒体区高度，单聊沿用视频操作区的底部间距。
Widget _call({required bool group, required bool incoming}) {
  if (!group) {
    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 50),
        child: SingleCallControls(
          video: true,
          incoming: incoming,
          accepted: !incoming,
          microphoneOn: true,
          speakerOn: false,
          cameraOn: true,
          onEnd: () {},
          onAccept: () {},
          onMicrophone: () {},
          onSpeaker: () {},
          onCamera: () {},
          onFlip: () {},
        ),
      ),
    );
  }
  return GroupCallScene(
    title: '多人通话',
    status: const Text('00:10', style: TextStyle(fontSize: 12, height: 1.25)),
    members: const [
      GroupCallMember(
        id: 'peer',
        name: '成员',
        status: GroupCallMemberStatus.joined,
      ),
    ],
    inviterId: 'peer',
    selfId: 'self',
    incoming: incoming,
    video: true,
    videoBuilder: (_) => const SizedBox.expand(),
    controls: GroupCallControls(
      incoming: incoming,
      connected: !incoming,
      ended: false,
      retryable: false,
      microphoneOn: true,
      cameraOn: true,
      canFlip: true,
      onEnd: () {},
      onAccept: () {},
      onMicrophone: () {},
      onSpeaker: () {},
      onCamera: () {},
      onFlip: () {},
      onRecord: () {},
    ),
  );
}

/// 同时核对段落内的真实字框和变换后的屏幕位置，避免只找到文案却漏掉末字被裁。
void _checkLabel(
  WidgetTester tester,
  ControlsButton button,
  Size screen,
  double scale,
) {
  final label = find.text(button.tips);
  final paragraph = tester.renderObject<RenderParagraph>(label);
  final boxes = paragraph.getBoxesForSelection(
    TextSelection(baseOffset: 0, extentOffset: button.tips.length),
  );
  expect(boxes, isNotEmpty);
  expect(paragraph.didExceedMaxLines, isFalse);
  expect(paragraph.textScaler.scale(14), closeTo(14 * scale, 0.01));
  for (final box in boxes) {
    expect(box.left, greaterThanOrEqualTo(-0.01), reason: button.tips);
    expect(
      box.right,
      lessThanOrEqualTo(paragraph.size.width + 0.01),
      reason: button.tips,
    );
    expect(
      box.bottom,
      lessThanOrEqualTo(paragraph.size.height + 0.01),
      reason: button.tips,
    );
  }
  final target = find.bySemanticsIdentifier(button.semanticsIdentifier!);
  expect(target.hitTestable(), findsOneWidget);
  // 扬声器外层的菜单语义节点可能覆盖整列，只测实际执行点击的圆钮。
  final ink = find.descendant(
    of: find.byWidget(button),
    matching: find.byType(InkWell),
  );
  final circle = tester.getRect(ink);
  final rect = tester.getRect(label);
  expect(tester.getSize(ink), const Size.square(60));
  expect(rect.center.dx, closeTo(circle.center.dx, 0.01));
  expect(rect.top, greaterThan(circle.bottom));
  expect(rect.bottom, lessThanOrEqualTo(screen.height - 34));
  expect(rect.left, greaterThanOrEqualTo(0));
  expect(rect.right, lessThanOrEqualTo(screen.width));
}

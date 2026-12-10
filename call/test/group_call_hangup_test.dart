import 'dart:async';

import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rtc_room_engine/rtc_room_engine.dart'
    show TUICallEngine, TUICallObserver;
import 'package:tencent_calls_uikit/src/state/global_state.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/call_grid_widget.dart';
import 'package:tencent_calls_uikit/src/view/harmony_call_overlay.dart';

import 'support/call_fakes.dart';

final end = find.bySemanticsIdentifier('call.group.end');
final cancel = find.bySemanticsIdentifier('call.group.hangupConfirm.cancel');
final confirm = find.bySemanticsIdentifier('call.group.hangupConfirm.confirm');

Widget _host(Widget child, {bool harmony = false}) => MaterialApp(
  theme: AppThemeFactory.create(const AppNormalColorScheme(), Brightness.light),
  navigatorObservers: [AppDialog.observer],
  builder: AppDialog.init(
    builder: (_, page) => harmony ? HarmonyCallOverlay(child: page!) : page!,
  ),
  home: Scaffold(body: child),
);

void main() {
  testWidgets(
    '已接通群通话展示设计文案，取消保留当前通话',
    (tester) async {
      TUICallEngine.instance = _Engine();
      final state = CallStore.shared.state;
      final active = state.activeCall as ValueNotifier<CallInfo>;
      final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
      final previousCall = active.value;
      final previousSelf = self.value;
      final controller = CallCoreController.create();
      addTearDown(() {
        active.value = previousCall;
        self.value = previousSelf;
        controller.dispose();
      });
      active.value = _ConnectedGroup();
      // 保留已接通按钮状态，同时省略账号，避免在桌面结果夹具中创建移动端视频视图。
      self.value = FakeParticipant('', status: CallParticipantStatus.accept);
      await tester.pumpWidget(_host(CallGridWidget(controller: controller)));
      await tester.tap(end);
      await tester.pumpAndSettle();

      expect(find.text('挂断通话'), findsOneWidget);
      expect(
        find.text('确定要退出本次群通话吗？退出后其他人可继续通话，你仍可以重新加入。', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('退出'), findsOneWidget);
      final dialog = find.byType(AppAlertDialog);
      final panel = find
          .descendant(of: dialog, matching: find.byType(Material))
          .first;
      expect(tester.getSize(panel).width, 300);
      expect(
        tester
            .getSize(
              find
                  .ancestor(of: confirm, matching: find.byType(TextButton))
                  .first,
            )
            .height,
        42,
      );
      final semantics = tester.ensureSemantics();
      try {
        expect(
          tester
              .getSemantics(confirm)
              .getSemanticsData()
              .hasAction(SemanticsAction.tap),
          isTrue,
        );
        expect(
          tester
              .getSemantics(cancel)
              .getSemanticsData()
              .hasAction(SemanticsAction.tap),
          isTrue,
        );
      } finally {
        semantics.dispose();
      }
      await tester.tap(cancel);
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(active.value.callId, 'group-call');
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('鸿蒙群通话挂断先确认，换场收起旧确认，退出仅操作当前通话', (tester) async {
    const channel = MethodChannel('tencent_calls_uikit/harmony_presentation');
    final messenger = tester.binding.defaultBinaryMessenger;
    final actions = <Object?>[];
    const self = {'id': 'self', 'name': '本人', 'avatar': '', 'joined': true};
    const peer = {'id': 'peer', 'name': '成员', 'avatar': '', 'joined': true};
    Map<String, Object?>? snapshot(String id) => {
      'id': id,
      'callId': id,
      'groupId': 'group',
      'chatGroup': true,
      'inviterId': 'peer',
      'accepted': true,
      'duration': 10,
      'self': self,
      'peer': peer,
      'members': [self, peer],
    };
    var current = snapshot('first');
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'harmonyPresentationAction') {
        actions.add(call.arguments);
        current = null;
        return null;
      }
      return current;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(_host(const Text('聊天页'), harmony: true));
    await tester.pumpAndSettle();
    await tester.tap(end);
    await tester.pumpAndSettle();
    expect(find.text('挂断通话'), findsOneWidget);
    expect(actions, isEmpty);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(actions, isEmpty);

    await tester.tap(end);
    await tester.pumpAndSettle();
    current = snapshot('next');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(confirm, findsNothing);
    expect(actions, isEmpty);

    await tester.tap(end);
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(actions, [
      {'id': 'next', 'action': 'end'},
    ]);
    expect(find.text('聊天页'), findsOneWidget);
  });

  testWidgets('鸿蒙发起人确认挂断即停录，两种回包互不等待', (tester) async {
    const channel = MethodChannel('tencent_calls_uikit/harmony_presentation');
    final messenger = tester.binding.defaultBinaryMessenger;
    const self = {'id': 'self', 'name': '本人', 'avatar': '', 'joined': true};
    const peer = {'id': 'peer', 'name': '成员', 'avatar': '', 'joined': true};
    final start = DateTime.now().millisecondsSinceEpoch;
    Map<String, Object?>? snapshot = {
      'id': 'group-view',
      'callId': 'recorded-call',
      'roomId': 'room',
      'groupId': 'group',
      'chatGroup': true,
      'inviterId': 'self',
      'accepted': true,
      'duration': 10,
      'self': self,
      'peer': peer,
      'members': [self, peer],
    };
    final hangup = Completer<void>();
    final stop = Completer<String>();
    final operations = <Object>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'harmonyPresentationAction') {
        operations.add(call.arguments as Object);
        await hangup.future;
        snapshot = null;
      }
      return snapshot;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final recording = GlobalState.instance.groupCallRecording;
    recording.setHandler((callId, _, recordId, _) async {
      if (recordId == null) return 'record';
      operations.add((callId, recordId));
      return stop.future;
    });
    addTearDown(() => recording.setHandler(null));
    await recording.toggle(
      callId: 'recorded-call',
      roomId: 'room',
      connectedAtMs: start,
    );

    await tester.pumpWidget(_host(const Text('聊天页'), harmony: true));
    await tester.pumpAndSettle();
    await tester.tap(end);
    await tester.pumpAndSettle();
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(operations, isEmpty);
    expect(recording.isRecording('recorded-call'), isTrue);

    await tester.tap(end);
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(operations, [
      ('recorded-call', 'record'),
      {'id': 'group-view', 'action': 'end'},
    ]);

    hangup.complete();
    await tester.pumpAndSettle();
    expect(end, findsNothing);
    expect(recording.isPending('recorded-call'), isTrue);
    stop.complete('record');
    await tester.pumpAndSettle();
    expect(operations, hasLength(2));
    expect(recording.isRecording('recorded-call'), isFalse);
    await tester.pumpWidget(const SizedBox());
  });
}

final class _ConnectedGroup extends FakeCallInfo {
  _ConnectedGroup()
    : super(
        callId: 'group-call',
        chatGroupId: 'group',
        mediaType: CallMediaType.audio,
      );

  @override
  int get duration => 10;

  @override
  String get roomId => '';
}

final class _Engine extends Fake implements TUICallEngine {
  @override
  Future<void> addObserver(TUICallObserver observer) async {}
}

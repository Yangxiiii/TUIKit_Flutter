import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_member.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_members_sheet.dart';

import 'group_call_android_preview.dart';
import 'group_call_control_preview_session.dart';
import 'support/repository_assets.dart';

void main() {
  test('离线三端使用正式控制器同步策略并收到各端设备回执', () async {
    final session = GroupControlPreviewSession([
      for (final id in ['self', 'user1', 'user2'])
        GroupCallMember(id: id, name: id, status: GroupCallMemberStatus.joined),
    ]);
    addTearDown(session.dispose);
    await session.start();
    expect(session.host.value.canManage, isTrue);
    final success =
        await session.execute('mute', session.host.value, session.host.muteAll);
    expect(success, isTrue);
    expect(session.host.value.resultsByUserId.keys.toSet(), {'user1', 'user2'});
    expect(session.host.value.allowSelfUnmute, isFalse);
    expect(
        session.members
            .every((member) => member.microphoneOn == (member.id == 'self')),
        isTrue);
    expect(session.host.value.pendingByUserId, isEmpty);
  });

  testWidgets('可管理成员时也隐藏三个批量操作，列表使用底部空间', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(DefaultAssetBundle(
        bundle: RepositoryAssets(), child: const GroupCallPreviewApp()));
    await tester.tap(find.bySemanticsIdentifier('call.preview.scene'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('管理成员'));
    await tester.pump();
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(
        tester
            .widget<GroupCallMembersSheet>(find.byType(GroupCallMembersSheet))
            .controlState!
            .canManage,
        isTrue);
    final sheet = find.byType(GroupCallMembersSheet);
    for (final (id, label) in [
      ('muteAll', '全员静音'),
      ('unmuteAll', '解除全员静音'),
      ('more', '更多管理'),
    ]) {
      expect(find.text(label), findsNothing);
      expect(find.bySemanticsIdentifier('call.group.$id'), findsNothing);
    }
    // 空闲时不保留底栏占位，原有的成员面板关闭操作仍然可用。
    final list = find.descendant(of: sheet, matching: find.byType(ListView));
    expect(tester.getBottomLeft(list).dy, tester.getBottomLeft(sheet).dy);
    final close = find.bySemanticsIdentifier('call.group.members.close');
    final data = tester.getSemantics(close).getSemanticsData();
    expect(data.label, isNotEmpty);
    expect(data.flagsCollection.isButton, isTrue);
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    await tester.tap(close);
    // 背景的呼叫动画会持续播放，只等待成员面板完成退出动画。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(sheet, findsNothing);
    expect(tester.takeException(), isNull);
  });
}

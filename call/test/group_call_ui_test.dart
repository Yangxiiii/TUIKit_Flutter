import 'dart:ui' show Tristate;

import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_controls.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_dots.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_media.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_member.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_member_tile.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_members_sheet.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_scene.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/call_grid_waiting_widget.dart';
import 'package:tencent_calls_uikit/src/view/component/incoming_banner/incoming_banner_widget.dart';

import 'group_call_android_preview.dart';
import 'support/repository_assets.dart';

Widget _app(Widget child) => MaterialApp(
    theme:
        AppThemeFactory.create(const AppNormalColorScheme(), Brightness.light),
    home: DefaultAssetBundle(
        bundle: RepositoryAssets(), child: Scaffold(body: child)));

GroupCallMember _member(int index,
        {GroupCallMemberStatus status = GroupCallMemberStatus.joined}) =>
    GroupCallMember(
        id: '$index', name: '成员$index', status: status, microphoneOn: true);

void main() {
  testWidgets('群通话页头在窄屏、大字号和展开窗口中对齐，两个按钮独立响应', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    var managed = 0;
    var invited = 0;
    const title = '需要省略的长群名和项目名称';
    // 空值模拟不可重呼的结束页，此时只保留管理入口。
    for (final (width, top, scale, enabled) in [
      (320.0, 24.0, 1.0, true),
      (360.0, 46.0, 2.0, false),
      (768.0, 0.0, 1.5, true),
      (768.0, 0.0, 1.5, null),
    ]) {
      final size = Size(width, 844);
      tester.view.physicalSize = size;
      await tester.pumpWidget(_app(MediaQuery(
        data: MediaQueryData(
          size: size,
          padding: EdgeInsets.only(top: top),
          textScaler: TextScaler.linear(scale),
        ),
        child: GroupCallScene(
          title: title,
          status: const Text('00:30'),
          members: [_member(0), _member(1)],
          inviterId: '0',
          selfId: '0',
          incoming: false,
          ended: enabled == null,
          video: false,
          videoBuilder: (_) => const SizedBox.shrink(),
          controls: const SizedBox.shrink(),
          onManage: () => managed++,
          onInvite: enabled == null ? null : () => invited++,
          inviteEnabled: enabled ?? false,
        ),
      )));
      final manage = find.bySemanticsIdentifier('call.group.manageMembers');
      final invite = find.bySemanticsIdentifier('call.group.invite');
      final left = tester.getRect(manage);
      expect(left.center.dx, width - 80);
      if (enabled == null) {
        expect(invite, findsNothing);
        expect(tester.takeException(), isNull);
        continue;
      }
      final right = tester.getRect(invite);
      // 既检查可见图标中心，也检查触控范围，避免标题或邻接按钮抢占点击。
      expect(tester.getCenter(find.byIcon(AppIcons.memberManage)).dy,
          tester.getCenter(find.byIcon(AppIcons.userRoundPlus)).dy);
      expect(left.size, const Size.square(48));
      expect(right.size, left.size);
      expect(left.top, greaterThanOrEqualTo(top));
      expect(left.right, lessThanOrEqualTo(right.left));
      expect(tester.getRect(find.text(title)).right,
          lessThanOrEqualTo(left.left));
      final before = (managed, invited);
      await tester.tap(manage);
      await tester.tap(invite);
      await tester.pump();
      expect(managed, before.$1 + 1);
      expect(invited, before.$2 + (enabled ? 1 : 0));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('姓名蒙层随短名字收缩，长名字仍受卡片宽度约束', (tester) async {
    for (final name in ['我', '这是一个超出单张成员卡片显示宽度的长姓名']) {
      await tester.pumpWidget(_app(Center(
          child: SizedBox(
              width: 195,
              height: 195,
              child: GroupCallMemberTile(
                  member: GroupCallMember(
                      id: '0',
                      name: name,
                      status: GroupCallMemberStatus.joined),
                  video: const SizedBox.shrink())))));
      final label = find.byWidgetPredicate((widget) =>
          widget is Text &&
          widget.data == name &&
          widget.style?.fontSize == 12);
      final surface =
          find.ancestor(of: label, matching: find.byType(Container)).first;
      expect(tester.getSize(surface).width, name == '我' ? lessThan(50) : 195);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('管理页搜索32高、状态同行、重新呼叫保持小描边按钮', (tester) async {
    var retries = 0;
    await tester.pumpWidget(_app(GroupCallMembersSheet(
        members: [
          _member(0),
          const GroupCallMember(
              id: '1',
              name: '成员1',
              subtitle: '开发部',
              status: GroupCallMemberStatus.noResponse),
        ],
        selfId: '0',
        ended: false,
        onMicrophone: () {},
        onCamera: () {},
        onRetry: (_) => retries++)));
    expect(tester.getTopLeft(find.text('管理成员')).dx, 48);
    expect(
        tester
            .getSize(find
                .ancestor(
                    of: find.bySemanticsIdentifier('call.group.members.search'),
                    matching: find.byType(Container))
                .first)
            .height,
        32);
    expect(find.byIcon(AppIcons.black1), findsOneWidget);
    expect(
        (tester.getCenter(find.text('成员1')).dy -
                tester.getCenter(find.text('已超时')).dy)
            .abs(),
        lessThan(1));
    expect(
        tester
            .getSize(find.bySemanticsIdentifier('call.group.members.retry.1')),
        const Size(56, 28));
    expect(find.byType(Divider), findsNWidgets(2));
    final retry = find.bySemanticsIdentifier('call.group.members.retry.1');
    expect(retry, findsOneWidget);
    expect(
        tester
            .getSemantics(retry)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isTrue);
    await tester.tap(retry);
    expect(retries, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('成员搜索支持汉字、完整拼音和首字母，不匹配时显示空状态', (tester) async {
    await tester.pumpWidget(_app(GroupCallMembersSheet(
        members: const [
          GroupCallMember(
              id: 'zhang', name: '张三', status: GroupCallMemberStatus.joined)
        ],
        selfId: 'zhang',
        ended: false,
        onMicrophone: () {},
        onCamera: () {},
        onRetry: (_) {})));
    for (final query in ['张', 'zhangsan', 'ZHANG SAN', 'zs']) {
      await tester.enterText(find.byType(TextField), query);
      await tester.pump(const Duration(milliseconds: 300));
      expect(
          find.byWidgetPredicate((widget) =>
              widget is Text &&
              widget.data == '张三' &&
              widget.style?.fontSize == 14),
          findsOneWidget);
      expect(find.text('暂无匹配成员'), findsNothing);
    }
    await tester.enterText(find.byType(TextField), 'lisi');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('张三'), findsNothing);
    expect(find.text('暂无匹配成员'), findsOneWidget);
  });

  testWidgets('单人使用方形卡片，底部安全区随系统边距', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final bottom in [0.0, 16.0, 34.0, 48.0]) {
      await tester.pumpWidget(
        _app(
          MediaQuery(
            data: MediaQueryData(
              size: const Size(390, 844),
              padding: EdgeInsets.only(top: 46, bottom: bottom),
            ),
            child: GroupCallScene(
              title: '群名',
              status: const SizedBox.shrink(),
              members: const [
                GroupCallMember(
                  id: 'self',
                  name: '我',
                  status: GroupCallMemberStatus.joined,
                ),
              ],
              inviterId: 'self',
              selfId: 'self',
              incoming: false,
              video: true,
              videoBuilder: (_) => const SizedBox.shrink(),
              controls: const SizedBox(key: ValueKey('controls'), height: 216),
            ),
          ),
        ),
      );
      final controls = tester.getRect(find.byKey(const ValueKey('controls')));
      expect(844 - controls.bottom, (bottom < 34 ? 34 : bottom) + 16);
      final main = find.bySemanticsIdentifier('call.group.member.self');
      expect(
        tester.getRect(main),
        const Rect.fromLTWH(0, 220, 195, 195),
      );
      final microphone = find.descendant(
        of: main,
        matching: find.byIcon(AppIcons.micOff),
      );
      final label = find.descendant(
        of: main,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              widget.data == '我' &&
              widget.style?.fontSize == 12,
        ),
      );
      expect(microphone, findsOneWidget);
      expect(label, findsOneWidget);
      expect(tester.getTopLeft(microphone).dy, 225);
      expect(
        find.bySemanticsIdentifier('call.group.thumbnail.self'),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('双人使用方形宫格，大图和另一名成员缩略图保留原位', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final focused in [false, true]) {
      await tester.pumpWidget(
        _app(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(390, 844),
              padding: EdgeInsets.only(top: 46, bottom: 34),
            ),
            child: GroupCallScene(
              key: ValueKey(focused),
              title: '群名',
              status: const SizedBox.shrink(),
              members: List.generate(2, _member),
              inviterId: '0',
              selfId: '0',
              incoming: false,
              video: true,
              controls: const SizedBox(height: 216),
              initialFocusedId: focused ? '0' : null,
              videoBuilder: (_) => const SizedBox.shrink(),
            ),
          ),
        ),
      );
      await tester.pump();
      final main = tester.getRect(
        find.bySemanticsIdentifier('call.group.member.0'),
      );
      expect(
        main,
        focused
            ? const Rect.fromLTWH(0, 110, 390, 340)
            : const Rect.fromLTWH(0, 220, 195, 195),
      );
      if (focused) {
        final thumbnail = tester.getRect(
          find.bySemanticsIdentifier('call.group.thumbnail.1'),
        );
        expect(thumbnail.top, 450);
        expect(thumbnail.size, const Size(94, 94));
      } else {
        final other = tester.getRect(
          find.bySemanticsIdentifier('call.group.member.1'),
        );
        expect(other, main.shift(const Offset(195, 0)));
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('已加入成员关闭摄像头时也能点击头像放大并返回', (tester) async {
    await tester.pumpWidget(
      _app(
        Center(
          child: SizedBox(
            width: 390,
            height: 434,
            child: GroupCallMedia(
              members: List.generate(2, _member),
              videoBuilder: (_) => const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
    final card = find.bySemanticsIdentifier('call.group.member.1');
    final avatar = find.descendant(
      of: card,
      matching: find.byType(AppUserAvatar),
    );
    expect(tester.getSize(card), const Size.square(195));
    expect(tester.getSize(avatar), tester.getSize(card));
    final initials = find.descendant(of: avatar, matching: find.byType(Text));
    expect(tester.widget<Text>(initials).style?.fontSize, 65);

    await tester.tapAt(tester.getCenter(avatar));
    await tester.pump();
    expect(tester.getSize(card), const Size(390, 340));
    expect(avatar, findsOneWidget);
    expect(
      find.bySemanticsIdentifier('call.group.thumbnail.0'),
      findsOneWidget,
    );
    expect(
      tester
          .getSemantics(card)
          .getSemanticsData()
          .hasAction(SemanticsAction.tap),
      isTrue,
    );

    await tester.tapAt(tester.getCenter(avatar));
    await tester.pump();
    expect(tester.getSize(card), const Size.square(195));
  });

  testWidgets('群和多人通话首人接听后仍显示其他呼叫中的成员', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final title in ['群通话', '多人通话']) {
      for (final video in [false, true]) {
        for (final outgoingWaiting in [true, false]) {
          await tester.pumpWidget(_app(GroupCallScene(
            title: title,
            status: Text(outgoingWaiting ? '正在呼叫…' : '00:01'),
            members: [
              _member(0),
              // 成员 3 先接听，成员 1 仍在响铃，成员 2 已拒绝。
              _member(3,
                  status: outgoingWaiting
                      ? GroupCallMemberStatus.waiting
                      : GroupCallMemberStatus.joined),
              _member(1, status: GroupCallMemberStatus.waiting),
              _member(2, status: GroupCallMemberStatus.rejected),
            ],
            inviterId: '0',
            selfId: '0',
            incoming: false,
            outgoingWaiting: outgoingWaiting,
            video: video,
            controls: const SizedBox.shrink(),
            videoBuilder: (_) => const SizedBox.shrink(),
          )));
          final invitee = find.bySemanticsIdentifier('call.group.member.1');
          expect(find.bySemanticsIdentifier('call.group.member.2'), findsNothing);
          expect(find.bySemanticsIdentifier('call.group.member.3'), findsOneWidget);
          expect(invitee, findsOneWidget);
          expect(tester.getSize(invitee), const Size.square(195));
          expect(find.descendant(of: invitee, matching: find.byType(AppUserAvatar)),
              findsOneWidget);
          expect(find.descendant(of: invitee, matching: find.text('成员1')),
              findsOneWidget);
          expect(find.descendant(of: invitee, matching: find.byType(GroupCallDots)),
              findsOneWidget);
          expect(find.byType(GroupCallDots), findsNWidgets(outgoingWaiting ? 2 : 1));

          // 等待接听的成员也能放大，等待状态只随该成员出现一次。
          await tester.tap(invitee);
          await tester.pump();
          expect(tester.getSize(invitee), const Size(390, 340));
          expect(
            find.bySemanticsIdentifier('call.group.thumbnail.1'),
            findsNothing,
          );
          expect(find.byType(GroupCallDots), findsNWidgets(outgoingWaiting ? 2 : 1));
          await tester.tap(invitee);
          await tester.pump();
        }
      }
    }
  });

  testWidgets('接通仅显示已加入和呼叫中成员，离场清理大画面，重新邀请恢复等待卡片', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final hiddenStatuses = [
      GroupCallMemberStatus.rejected,
      GroupCallMemberStatus.noResponse,
      GroupCallMemberStatus.busy,
      GroupCallMemberStatus.left,
      GroupCallMemberStatus.canceled,
      GroupCallMemberStatus.unansweredCaller,
    ];
    Future<void> show(GroupCallMemberStatus status) => tester.pumpWidget(
          _app(
            GroupCallScene(
              title: '多人通话',
              status: const SizedBox.shrink(),
              members: [
                _member(0),
                _member(1, status: status),
                for (final (index, hidden) in hiddenStatuses.indexed)
                  _member(index + 2, status: hidden),
              ],
              inviterId: '0',
              selfId: '0',
              incoming: false,
              video: true,
              controls: const SizedBox.shrink(),
              videoBuilder: (_) => const SizedBox.shrink(),
            ),
          ),
        );
    final peer = find.bySemanticsIdentifier('call.group.member.1');
    final self = find.bySemanticsIdentifier('call.group.member.0');
    final visible = find.bySemanticsIdentifier(RegExp(r'^call.group.member\.'));
    await show(GroupCallMemberStatus.waiting);
    expect(visible, findsNWidgets(2));
    expect(peer, findsOneWidget);
    final solo = tester.getRect(self);

    await show(GroupCallMemberStatus.joined);
    await tester.tap(peer);
    await tester.pump();
    expect(tester.getSize(peer), const Size(390, 340));
    expect(
      find.bySemanticsIdentifier('call.group.thumbnail.0'),
      findsOneWidget,
    );

    await show(GroupCallMemberStatus.left);
    expect(peer, findsNothing);
    expect(
      find.bySemanticsIdentifier(RegExp(r'^call.group.thumbnail\.')),
      findsNothing,
    );
    expect(visible, findsOneWidget);
    expect(tester.getRect(self), solo);

    await show(GroupCallMemberStatus.waiting);
    expect(peer, findsOneWidget);
    expect(find.byType(GroupCallDots), findsOneWidget);

    await show(GroupCallMemberStatus.joined);
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(GroupCallDots), findsNothing);
    expect(tester.getSize(peer), const Size.square(195));
    await tester.tap(self);
    await tester.pump();
    expect(
      find.bySemanticsIdentifier('call.group.thumbnail.1'),
      findsOneWidget,
    );
    await show(GroupCallMemberStatus.left);
    expect(tester.getRect(self), solo);
    await show(GroupCallMemberStatus.joined);
    expect(tester.getSize(self), const Size.square(195));
  });

  testWidgets('来电预览只统计呼叫中及已加入成员，且排除本人', (tester) async {
    await tester.pumpWidget(_app(GroupCallScene(
      title: '群通话',
      status: const SizedBox.shrink(),
      members: [
        _member(0),
        _member(1, status: GroupCallMemberStatus.waiting),
        _member(2, status: GroupCallMemberStatus.rejected),
        _member(3, status: GroupCallMemberStatus.busy),
        _member(4),
        _member(5, status: GroupCallMemberStatus.waiting),
        _member(6, status: GroupCallMemberStatus.noResponse),
        _member(7),
        _member(8, status: GroupCallMemberStatus.left),
      ],
      inviterId: '0',
      selfId: '1',
      incoming: true,
      video: false,
      controls: const SizedBox.shrink(),
      videoBuilder: (_) => const SizedBox.shrink(),
    )));

    final previewAvatars = find.byWidgetPredicate(
      (widget) => widget is AppUserAvatar && widget.size == 40,
    );
    expect(
      tester.widgetList<AppUserAvatar>(previewAvatars).map((avatar) => avatar.userId),
      ['0', '4', '5'],
    );
    expect(find.text('+1'), findsOneWidget);
  });

  testWidgets('多人方形宫格放大和切换后缩略条只显示其他成员，每人仅一份视频纹理', (tester) async {
    final keys = {
      for (var index = 0; index < 9; index++) '$index': GlobalKey(),
    };
    final main = find.bySemanticsIdentifier(RegExp(r'^call.group.member\.'));
    for (var count = 2; count <= 9; count++) {
      final members = List.generate(count, _member);
      await tester.pumpWidget(
        _app(
          Center(
            child: SizedBox(
              width: 390,
              height: 434,
              child: GroupCallMedia(
                key: ValueKey(count),
                members: members,
                videoBuilder: (id) => SizedBox(key: keys[id]),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(main, findsNWidgets(count));
      final first = tester.getRect(
        find.bySemanticsIdentifier('call.group.member.0'),
      );
      final second = tester.getRect(
        find.bySemanticsIdentifier('call.group.member.1'),
      );
      expect(first.size, second.size);
      final gap = count <= 4 ? 0 : 4;
      expect(second.left - first.right, closeTo(gap, 0.01));
      expect(first.width, closeTo(count <= 4 ? 195 : 124.67, 0.01));
      expect(first.height, closeTo(first.width, 0.01));
      if (count > 2) {
        final nextRow = tester.getRect(
          find.bySemanticsIdentifier('call.group.member.${count <= 4 ? 2 : 3}'),
        );
        expect(nextRow.top - first.bottom, closeTo(gap, 0.01));
        expect(nextRow.left, first.left);
      }
      // 先放大首人，再切到另一人。九人时横滑到末尾，验证屏幕外的缩略卡。
      for (final (source, id) in [
        ('member', '0'),
        ('thumbnail', '1'),
        if (count == 9) ('thumbnail', '8'),
      ]) {
        if (id == '8') {
          await tester.drag(find.byType(ListView), const Offset(-480, 0));
          await tester.pumpAndSettle();
          // 鸿蒙框架在滚动后探测动态刷新率，组件测试中需走完 500 毫秒的原生查询超时。
          await tester.pump(const Duration(milliseconds: 500));
        }
        await tester.tap(find.bySemanticsIdentifier('call.group.$source.$id'));
        await tester.pump();
        expect(main, findsOneWidget);
        final data = tester.getSemantics(main).getSemanticsData();
        expect(data.identifier, 'call.group.member.$id');
        expect(data.flagsCollection.isSelected, Tristate.isTrue);
        expect(data.hasAction(SemanticsAction.tap), isTrue);
        expect(
          find.bySemanticsIdentifier('call.group.thumbnail.$id'),
          findsNothing,
        );
        // 视口外仍挂载的卡片也要参与顺序和视频唯一性检查。
        final tiles = tester.widgetList<GroupCallMemberTile>(
          find.byType(GroupCallMemberTile, skipOffstage: false),
        );
        expect(
          tiles.where((tile) => tile.thumbnail).map((tile) => tile.member.id),
          [
            for (final member in members)
              if (member.id != id) member.id,
          ],
        );
        for (final member in members) {
          expect(
            find.byKey(keys[member.id]!, skipOffstage: false),
            findsOneWidget,
          );
        }
      }
      // 点大画面还原完整宫格，清除本次放大选择。
      await tester.tap(main);
      await tester.pump();
      expect(main, findsNWidgets(count));
      expect(
        find.bySemanticsIdentifier(RegExp(r'^call.group.thumbnail\.')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    }
  }, variant: TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
    // 通用 Flutter 工具链没有鸿蒙枚举，使用项目工具链时再覆盖该平台。
    ...TargetPlatform.values.where((platform) => platform.name == 'ohos'),
  }));

  testWidgets('折叠展开只调整宽屏宫格和控件，收起后恢复手机原位', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final taps = <String>[];
    Finder item(String id) => find.bySemanticsIdentifier('call.group.$id');
    Rect rect(String id) => tester.getRect(item(id));

    for (final video in [false, true]) {
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpWidget(
        _app(
          GroupCallScene(
            title: '多人通话',
            status: const SizedBox.shrink(),
            members: List.generate(
              4,
              (i) => GroupCallMember(
                id: '$i',
                name: '成员$i',
                status: GroupCallMemberStatus.joined,
                cameraOn: video,
              ),
            ),
            inviterId: '0',
            selfId: '0',
            incoming: false,
            video: video,
            videoBuilder: (_) => const SizedBox.expand(),
            controls: GroupCallControls(
              incoming: false,
              connected: true,
              ended: false,
              retryable: false,
              video: video,
              microphoneOn: true,
              cameraOn: video,
              canFlip: video,
              onMicrophone: () => taps.add('microphone'),
              onSpeaker: () => taps.add('speaker'),
              onCamera: () => taps.add('camera'),
              onRecord: () => taps.add('record'),
              onEnd: () => taps.add('end'),
              onFlip: () => taps.add('flip'),
              onAccept: null,
            ),
          ),
        ),
      );
      await tester.pump();
      // 记录普通手机的设计尺寸，防止宽屏适配同时改变原来的两行按钮。
      final phone = rect('member.0');
      expect(phone, const Rect.fromLTWH(0, 64, 195, 195));
      expect(rect('microphone').center.dx, 69);
      expect(rect('camera').center.dx, 321);
      final end = rect('end');

      // 近方形内屏不足 600 dp 也展开宫格，控件保持可点且左右对称。
      tester.view.physicalSize = const Size(571, 621);
      await tester.pump();
      final compactInner = rect('member.0');
      expect(compactInner.left, inExclusiveRange(0, 24));
      expect(571 - rect('member.1').right, closeTo(compactInner.left, 0.01));
      expect(rect('member.3').bottom, lessThan(rect('microphone').top));
      expect(rect('microphone').center.dx + rect('camera').center.dx, 571);
      expect(item('end').hitTestable(), findsOneWidget);

      // 不重建通话页面，直接改变窗口，覆盖通话中展开和折回。
      tester.view.physicalSize = const Size(750, 827);
      await tester.pump();
      final left = rect('member.0');
      final right = rect('member.1');
      expect(left.left, inExclusiveRange(0, 24));
      expect(750 - right.right, closeTo(left.left, 0.01));
      expect(right.left, greaterThan(left.right));
      expect(left.width, greaterThan(left.height));
      expect(rect('member.3').bottom, lessThan(rect('camera').top));
      expect(rect('microphone').center.dx, lessThan(180));
      expect(rect('microphone').center.dx + rect('camera').center.dx, 750);
      expect(rect('record').center.dx, rect('microphone').center.dx);
      expect(rect('speaker').center.dx, 375);
      expect(rect('end').center.dx, 375);
      if (video) expect(rect('flip').center.dx, rect('camera').center.dx);
      // 点击头像和视频都能放大，返回宫格时恢复原来分配的卡片位置。
      await tester.tap(item('member.0'));
      await tester.pump();
      expect(item('thumbnail.0'), findsNothing);
      expect(item('thumbnail.1'), findsOneWidget);
      await tester.tap(item('member.0'));
      await tester.pump();
      expect(rect('member.0'), left);
      taps.clear();
      final actions = [
        'microphone',
        'speaker',
        'camera',
        'record',
        if (video) 'flip',
        'end',
      ];
      for (final id in actions) {
        await tester.tap(item(id));
        await tester.pump();
      }
      expect(taps, actions);
      tester.view.physicalSize = const Size(390, 844);
      await tester.pump();
      expect(rect('member.0'), phone);
      expect(rect('end'), end);
      expect(rect('microphone').center.dx, 69);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('平板横竖屏覆盖二至九人，手机横屏和分屏保留方形宫格', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // 同一平板窗口内单独限制组件宽度，验证窄分屏不会套用宽屏布局。
    for (final (size, width, wide) in const [
      (Size(1024, 640), 1024.0, true),
      (Size(800, 1280), 800.0, true),
      (Size(571, 621), 571.0, true),
      (Size(621, 571), 621.0, true),
      (Size(523, 721), 523.0, true),
      (Size(800, 1280), 390.0, false),
      (Size(844, 390), 844.0, false),
      (Size(540, 1100), 540.0, false),
    ]) {
      tester.view.physicalSize = size;
      for (final count in [2, 3, 4, 5, 6, 7, 8, 9]) {
        await tester.pumpWidget(
          _app(
            Center(
              child: SizedBox(
                width: width,
                height: size.height > 600 ? size.height - 386 : 200,
                child: GroupCallMedia(
                  members: List.generate(count, _member),
                  videoBuilder: (_) => const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        );
        final media = tester.getRect(find.byType(GroupCallMedia));
        final cards = List.generate(
          count,
          (i) => tester.getRect(
            find.bySemanticsIdentifier('call.group.member.$i'),
          ),
        );
        if (wide) {
          expect(cards.first.left, inExclusiveRange(0, 24));
          expect(cards.any((card) => card.right > media.right - 24), isTrue);
          for (final card in cards) {
            expect(card.bottom, lessThanOrEqualTo(media.bottom + 0.01));
            expect(card.top, greaterThanOrEqualTo(media.top));
            expect(card.width, lessThanOrEqualTo(card.height * 2.5));
          }
        } else {
          expect(cards.first.width, closeTo(cards.first.height, 0.01));
        }
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('扬声器跟随本机路由，群呼叫与接通可切换，结束后禁用', (tester) async {
    final route = ValueNotifier(false);
    addTearDown(route.dispose);
    var switches = 0;
    Future<void> showControls({
      bool incoming = false,
      bool connected = false,
      bool ended = false,
    }) => tester.pumpWidget(_app(ValueListenableBuilder<bool>(
        valueListenable: route,
        builder: (_, speakerOn, _) => GroupCallControls(
            incoming: incoming,
            connected: connected,
            ended: ended,
            retryable: false,
            microphoneOn: false,
            cameraOn: false,
            speakerOn: speakerOn,
            canFlip: false,
            canOpenMicrophone: false,
            canOpenCamera: false,
            onEnd: () {},
            onAccept: () {},
            onMicrophone: () {},
            onCamera: () {},
            onSpeaker: () => switches++,
            onFlip: null,
            onRetry: () {}))));

    final speaker = find.bySemanticsIdentifier('call.group.speaker');
    ImageProvider speakerImage() {
      final ink = tester.widget<Ink>(
        find.descendant(of: speaker, matching: find.byType(Ink)),
      );
      return (ink.decoration as BoxDecoration).image!.image;
    }

    await showControls(incoming: true);
    expect(speaker, findsNothing);

    for (final connected in [false, true]) {
      await showControls(connected: connected);
      expect(speaker, findsOneWidget);
      expect(
          speakerImage(),
          const AssetImage('call_assets/handsfree.png',
              package: 'tuikit_atomic_x'));
      await tester.tap(speaker);
      await tester.pump();
      expect(find.text('扬声器已关'), findsOneWidget);
    }
    expect(switches, 2);

    Offset buttonPosition(String id) =>
        tester.getTopLeft(find.bySemanticsIdentifier('call.group.$id'));
    final mic = buttonPosition('microphone');
    final speakerPosition = buttonPosition('speaker');
    final camera = buttonPosition('camera');
    final end = buttonPosition('end');
    expect(mic.dx, lessThan(speakerPosition.dx));
    expect(speakerPosition.dx, lessThan(camera.dx));
    expect(mic.dy, speakerPosition.dy);
    expect(camera.dy, speakerPosition.dy);
    expect(end.dy, greaterThan(speakerPosition.dy));
    expect(end.dx, speakerPosition.dx);

    route.value = true;
    await tester.pump();
    expect(
        speakerImage(),
        const AssetImage('call_assets/handsfree_on.png',
            package: 'tuikit_atomic_x'));
    expect(find.text('扬声器已开'), findsOneWidget);

    await showControls(ended: true);
    await tester.tap(speaker);
    expect(switches, 2);
  });

  testWidgets('无人接听后取消居中，重新呼叫在同一排右侧', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var cancellations = 0;
    var retries = 0;
    await tester.pumpWidget(
      _app(
        GroupCallControls(
          incoming: false,
          connected: false,
          ended: true,
          retryable: true,
          microphoneOn: false,
          cameraOn: false,
          canFlip: false,
          onEnd: () => cancellations++,
          onAccept: null,
          onMicrophone: () {},
          onCamera: () {},
          onFlip: null,
          onRetry: () => retries++,
        ),
      ),
    );

    final cancel = find.bySemanticsIdentifier('call.group.end');
    final retry = find.bySemanticsIdentifier('call.group.retry');
    expect(cancel, findsOneWidget);
    expect(retry, findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
    expect(find.text('重新呼叫'), findsOneWidget);
    expect(tester.getCenter(cancel).dx, 195);
    expect(tester.getCenter(retry).dx, greaterThan(195));
    expect(tester.getCenter(retry).dy, tester.getCenter(cancel).dy);
    await tester.tap(cancel);
    expect(cancellations, 1);
    expect(retries, 0);
    await tester.tap(retry);
    expect(cancellations, 1);
    expect(retries, 1);
  });

  testWidgets('接通后支持翻转已开启的摄像头，无录制接口时按钮禁用', (tester) async {
    final semantics = tester.ensureSemantics();
    var flips = 0;
    for (final (incoming, cameraPending) in [
      (true, false),
      (false, false),
      (false, true),
    ]) {
      await tester.pumpWidget(_app(GroupCallControls(
          incoming: incoming,
          connected: !incoming,
          ended: false,
          retryable: false,
          microphoneOn: true,
          cameraOn: true,
          cameraPending: cameraPending,
          canFlip: !incoming,
          onEnd: () {},
          onAccept: () {},
          onMicrophone: () {},
          onCamera: () {},
          onFlip: () => flips++,
          onRetry: () {})));
      await tester.pump();
      expect(find.text('挂断'), incoming ? findsNothing : findsOneWidget);
      expect(
        find.bySemanticsIdentifier('call.group.accept'),
        incoming ? findsOneWidget : findsNothing,
      );
      for (final id in ['microphone', 'speaker', 'camera']) {
        expect(
          find.bySemanticsIdentifier('call.group.$id'),
          incoming ? findsNothing : findsOneWidget,
        );
      }
      if (incoming) {
        final reject = find.bySemanticsIdentifier('call.group.reject');
        final accept = find.bySemanticsIdentifier('call.group.accept');
        expect(reject, findsOneWidget);
        expect(tester.getCenter(reject).dy, tester.getCenter(accept).dy);
      }
      final flip = find.bySemanticsIdentifier('call.group.flip');
      expect(flip, incoming ? findsNothing : findsOneWidget);
      if (!incoming) {
        final flipImage = find.descendant(of: flip, matching: find.byType(Ink));
        expect(tester.getSize(flipImage), const Size.square(60));
        final decoration = tester.widget<Ink>(flipImage).decoration as BoxDecoration;
        expect(
          decoration.image?.image,
          const AssetImage(
            'call_assets/switch_camera_group.png',
            package: 'tuikit_atomic_x',
          ),
        );
        final record = tester
            .getSemantics(find.bySemanticsIdentifier('call.group.record'))
            .getSemanticsData();
        expect(record.flagsCollection.isEnabled, isNot(Tristate.isTrue));
        expect(record.hasAction(SemanticsAction.tap), isFalse);
        await tester.tap(flip);
        expect(flips, 1);
      }
      expect(tester.takeException(), isNull);
    }
    semantics.dispose();
  });

  testWidgets('录制入口按可用性处理等待期预约，服务器确认开始后显示结束录制',
      (tester) async {
    var taps = 0;
    Future<void> show({
      bool connected = true,
      bool canRecord = true,
      bool scheduled = false,
      bool recording = false,
      bool pending = false,
    }) async {
      await tester.pumpWidget(_app(GroupCallControls(
        incoming: false,
        connected: connected,
        ended: false,
        retryable: false,
        microphoneOn: false,
        cameraOn: false,
        canFlip: false,
        onEnd: () {},
        onAccept: () {},
        onMicrophone: () {},
        onCamera: () {},
        onFlip: null,
        onRetry: () {},
        recording: recording,
        recordingScheduled: scheduled,
        recordingPending: pending,
        onRecord: canRecord ? () => taps++ : null,
      )));
      await tester.pump();
    }

    final record = find.bySemanticsIdentifier('call.group.record');
    // 等待时由通话页决定能否预约，已预约后同一位置可取消。
    await show(connected: false, canRecord: false);
    await tester.tap(record);
    expect(taps, 0);
    await show(connected: false);
    await tester.tap(record);
    expect(taps, 1);
    await show(connected: false, scheduled: true);
    expect(find.text('取消录制'), findsOneWidget);
    await tester.tap(record);
    expect(taps, 2);
    taps = 0;
    await show();
    await tester.tap(record);
    expect(taps, 1);
    await show(pending: true);
    expect(find.text('录制通话'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(record);
    expect(taps, 1);
    await show(recording: true);
    expect(find.text('结束录制'), findsOneWidget);
    await tester.tap(record);
    expect(taps, 2);
  });

  testWidgets('管理成员仅本人设备可操作，搜索防抖，未知会控不显示伪权限', (tester) async {
    final semantics = tester.ensureSemantics();
    var selfTaps = 0;
    await tester.pumpWidget(_app(GroupCallMembersSheet(
        members: [
          _member(0),
          _member(1),
          _member(2, status: GroupCallMemberStatus.noResponse)
        ],
        selfId: '0',
        ended: false,
        onMicrophone: () => selfTaps++,
        onCamera: () {},
        onRetry: (_) {})));
    await tester.pump();
    await tester
        .tap(find.bySemanticsIdentifier('call.group.members.microphone.0'));
    expect(selfTaps, 1);
    expect(
        tester
            .getSemantics(
                find.bySemanticsIdentifier('call.group.members.microphone.1'))
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isFalse);
    await tester.enterText(find.byType(TextField), '成员2');
    await tester.pump(const Duration(milliseconds: 299));
    expect(find.text('成员0'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.text('成员0'), findsNothing);
    expect(
        find.byWidgetPredicate(
            (widget) => widget is Text && widget.data == '成员2'),
        findsOneWidget);
    expect(find.text('会控权限尚未同步'), findsNothing);
    expect(find.byTooltip('当前无法操作此设备'), findsNothing);
    await tester.enterText(find.byType(TextField), '');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byTooltip('当前无法操作此设备'), findsWidgets);
    expect(find.bySemanticsLabel(RegExp('主持')), findsNothing);
    for (final id in ['muteAll', 'unmuteAll', 'more']) {
      expect(find.bySemanticsIdentifier('call.group.$id'), findsNothing);
    }
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('翻转能力不可用不限制本人开关摄像头', (tester) async {
    var taps = 0;
    for (final cameraOn in [false, true]) {
      await tester.pumpWidget(_app(GroupCallControls(
          incoming: false,
          connected: true,
          ended: false,
          retryable: false,
          microphoneOn: true,
          cameraOn: cameraOn,
          canFlip: false,
          onEnd: () {},
          onAccept: () {},
          onMicrophone: () {},
          onCamera: () => taps++,
          onFlip: () {},
          onRetry: () {})));
      expect(find.bySemanticsIdentifier('call.group.flip'), findsNothing);
      await tester.tap(find.bySemanticsIdentifier('call.group.camera'));
    }
    expect(taps, 2);
  });

  testWidgets('来电预览使用设计稿的文字颜色并展示真实溢出数量', (tester) async {
    await tester.pumpWidget(_app(CallGridWaitingWidget(
        inviter: const GroupCallMember(
          id: '0',
          name: '发起人',
          subtitle: '产品运营部',
          status: GroupCallMemberStatus.joined,
        ),
        members: List.generate(8, (index) => _member(index + 1)),
        video: false)));
    await tester.pump();
    expect(find.text('+5'), findsOneWidget);
    for (final label in ['产品运营部', '邀请你语音通话', '通话成员']) {
      expect(tester.widget<Text>(find.text(label)).style?.color,
          const Color(0xFFAEAEB2), reason: label);
    }
    for (final label in ['发起人', '+5']) {
      expect(tester.widget<Text>(find.text(label)).style?.color,
          Colors.white, reason: label);
    }
    expect(
        find.byWidgetPredicate(
            (widget) => widget is AppUserAvatar && widget.size == 40),
        findsNWidgets(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Android离线预览不依赖SDK即可启动并切换代表场景', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      DefaultAssetBundle(
        bundle: RepositoryAssets(),
        child: const GroupCallPreviewApp(),
      ),
    );
    await tester.pump();
    expect(find.byType(GroupCallMedia), findsOneWidget);
    expect(find.bySemanticsIdentifier('call.minimize'), findsOneWidget);
    expect(find.bySemanticsIdentifier('call.group.invite'), findsOneWidget);
    expect(tester.getCenter(find.byIcon(AppIcons.memberManage)).dy,
        tester.getCenter(find.byIcon(AppIcons.userRoundPlus)).dy);
    final stage = find.bySemanticsIdentifier(RegExp(r'^call.group.member\.'));
    final sceneMenu = find.bySemanticsIdentifier('call.preview.scene');
    // 接通后等待圆点仍会循环播放，只等待菜单过渡完成。
    Future<void> tapMenu(Finder target) async {
      await tester.tap(target);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    expect(stage, findsNWidgets(7));
    expect(find.byType(GroupCallDots), findsNWidgets(6));
    await tapMenu(sceneMenu);
    await tapMenu(find.text('五人通话'));
    // 样例中五人已接通，另有三人仍在呼叫，一人已拒绝。
    expect(stage, findsNWidgets(8));
    expect(find.byType(GroupCallDots), findsNWidgets(3));
    final invitee = find.bySemanticsIdentifier('call.group.member.user1');
    final thumbnail = find.bySemanticsIdentifier('call.group.thumbnail.user1');
    final name = find.descendant(of: invitee, matching: find.text('测试成员1'));
    final subtitle = find.descendant(of: invitee, matching: find.text('开发部'));
    expect(name, findsOneWidget);
    expect(find.text('开发部'), findsNothing);
    await tester.tap(invitee);
    await tester.pump();
    expect(thumbnail, findsNothing);
    expect(find.text('开发部'), findsOneWidget);
    expect(
      tester.getTopLeft(subtitle).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(name).dy),
    );
    expect(tester.widget<Text>(subtitle).style?.color, const Color(0xFFAEAEB2));
    await tapMenu(find.bySemanticsIdentifier('call.preview.departure'));
    await tapMenu(find.text('测试成员1 离场'));
    expect(invitee, findsNothing);
    expect(stage, findsNWidgets(7));
    expect(find.byType(GroupCallDots), findsNWidgets(3));
    expect(find.bySemanticsIdentifier(RegExp(r'^call.group.thumbnail\.')),
        findsNothing);
    expect(find.text('开发部'), findsNothing);
    expect(find.text('已拒绝'), findsNothing);
    expect(find.bySemanticsIdentifier('call.group.member.user4'), findsOneWidget);
    expect(find.bySemanticsIdentifier('call.group.member.user5'), findsNothing);
    await tapMenu(sceneMenu);
    await tapMenu(find.text('大画面'));
    expect(find.text('开发部'), findsNothing);
    expect(thumbnail, findsOneWidget);
    await tester.tap(thumbnail);
    await tester.pump();
    expect(thumbnail, findsNothing);
    expect(subtitle, findsOneWidget);
    expect(find.text('开发部'), findsOneWidget);
    expect(find.text('摄像头已开'), findsOneWidget);
    expect(find.text('麦克风已关'), findsOneWidget);
    final flip = tester
        .getSemantics(find.bySemanticsIdentifier('call.group.flip'))
        .getSemanticsData();
    expect(flip.hasAction(SemanticsAction.tap), isFalse);
    for (final scene in ['双人大画面', '来电横幅']) {
      await tapMenu(sceneMenu);
      await tapMenu(find.text(scene));
      if (scene == '双人大画面') {
        expect(
          find.bySemanticsIdentifier(RegExp(r'^call.group.thumbnail\.')),
          findsOneWidget,
        );
        expect(
          find.bySemanticsIdentifier('call.group.thumbnail.self'),
          findsNothing,
        );
        expect(find.text('摄像头已开'), findsOneWidget);
      } else {
        expect(find.byType(IncomingBannerContent), findsOneWidget);
        expect(find.byType(GroupCallScene), findsNothing);
        expect(find.text('来电横幅组件预览'), findsOneWidget);
        expect(
          find.bySemanticsIdentifier('call.banner.accept'),
          findsOneWidget,
        );
      }
    }
    expect(tester.takeException(), isNull);
  });
}

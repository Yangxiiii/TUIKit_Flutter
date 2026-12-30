import 'dart:async';

import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/manager/call_page_router.dart';
import 'package:tencent_calls_uikit/src/view/callview/core/common/widget/controls_button.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/float/call_scene.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_scene.dart';
import 'package:tencent_calls_uikit/src/view/harmony_call_overlay.dart';
import 'package:tencent_calls_uikit/src/view/outgoing_call_preparation.dart';
import 'package:tencent_calls_uikit/src/view/outgoing_call_scene.dart';

import 'support/repository_assets.dart';

const _target = (selfId: 'self', invitees: ['peer'], groupId: '', video: false);

void main() {
  Finder cancelButton() =>
      find.bySemanticsIdentifier('tim.call.preparing.cancel');

  testWidgets('单聊准备页复用本人和对端头像，资料延迟返回时原位替换文字占位', (tester) async {
    const scene = OutgoingCallScene(preview: (target: _target, cancel: null));
    const photo = 'https://example.invalid/peer.jpg';
    // 保持准备组件实例不变，只更新外层资料，验证缓存回填会通知已显示的浮层。
    await tester.pumpWidget(_withProfiles(scene));
    final single = find.byType(CallScene);
    expect(tester.widget<CallScene>(single).self.avatarUrl, _selfPhoto);
    expect(tester.widget<CallScene>(single).remote?.avatarUrl, isEmpty);
    expect(find.text('小明'), findsWidgets);

    await tester.pumpWidget(_withProfiles(scene, peerPhoto: photo));
    expect(tester.widget<CallScene>(single).remote?.avatarUrl, photo);
    final avatars = tester.widgetList<AppUserAvatar>(
      find.byType(AppUserAvatar),
    );
    expect(avatars.where((a) => a.userId == 'peer').map((a) => a.url).toSet(), {
      photo,
    });
  });

  testWidgets('群内单选和临时多人准备页按个人标识匹配头像，缺图成员保留占位', (tester) async {
    const photo = 'https://example.invalid/peer.jpg';
    for (final group in [true, false]) {
      final target = (
        selfId: 'self',
        invitees: group ? ['peer'] : ['other', 'peer'],
        groupId: group ? 'group' : '',
        video: true,
      );
      await tester.pumpWidget(
        _withProfiles(
          OutgoingCallScene(preview: (target: target, cancel: null)),
          peerPhoto: photo,
        ),
      );
      final scene = tester.widget<GroupCallScene>(find.byType(GroupCallScene));
      expect(
        {for (final user in scene.members) user.id: user.avatarUrl},
        {'self': _selfPhoto, 'peer': photo, if (!group) 'other': ''},
      );
    }
  });

  testWidgets('设备权限前不入页，业务失败先关页再提示一次', (tester) async {
    final cancel = cancelButton();
    final (:navigator, :preparation, router: _) = await _host(tester);
    final permission = Completer<bool>();
    final checking = Completer<void>();
    var checks = 0;
    final errors = <Object>[];
    final result = preparation.start(
      target: _target,
      isCurrent: () => true,
      authorize: () => permission.future,
      validate: () {
        checks++;
        return checking.future;
      },
      submit: () async => fail('忙线时不得发送邀请'),
      onFailure: (error) {
        expectSync(navigator.canPop(), isFalse);
        errors.add(error);
        AppToast.show('当前正在通话中，无法发起新通话');
      },
    );
    await tester.pump();
    expect(cancel, findsNothing);
    expect(checks, 0);
    permission.complete(true);
    await tester.pump();
    await tester.pump();
    expect(cancel, findsOneWidget);
    expect(checks, 1);
    expect(navigator.canPop(), isFalse);
    expect(find.byType(CallScene), findsOneWidget);
    expect(find.text('正在接入...'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('peer'), findsWidgets);
    checking.completeError(StateError('当前正在通话中，无法发起新通话'));
    await tester.pumpAndSettle();
    await result;
    expect(cancel, findsNothing);
    expect(errors, hasLength(1));
    expect(find.text('当前正在通话中，无法发起新通话'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 3));
  });

  testWidgets('准备页等待账号清理，失败静默收起，重试通过才校验并提交', (tester) async {
    final preparation = (await _host(tester)).preparation;
    final events = <String>[];
    final first = Completer<bool>();
    Future<void> start() => preparation.start(
      target: _target,
      isCurrent: () => true,
      authorize: () async => true,
      prepareAccount: (current) {
        expectSync(current(), isTrue);
        events.add('检查');
        return first.isCompleted ? Future.value(true) : first.future;
      },
      validate: () async => events.add('校验'),
      submit: () async {
        events.add('提交');
        preparation.handOff();
      },
      onFailure: (error) => fail('账号接口失败不得显示通话错误，实际为 $error'),
    );
    final pending = start();
    await tester.pump();
    await tester.pump();
    expect(cancelButton(), findsOneWidget);
    await start();
    expect(events, ['检查']);
    first.complete(false);
    await tester.pumpAndSettle();
    await pending;
    expect(cancelButton(), findsNothing);
    final retry = start();
    await tester.pump();
    await tester.pumpAndSettle();
    await retry;
    expect(events, ['检查', '检查', '校验', '提交']);
  });

  testWidgets('准备中取消后旧查询不能清理房间或提交邀请', (tester) async {
    final preparation = (await _host(tester)).preparation;
    final current = Completer<bool Function()>();
    final response = Completer<bool>();
    final pending = preparation.start(
      target: _target,
      isCurrent: () => true,
      authorize: () async => true,
      prepareAccount: (canContinue) {
        current.complete(canContinue);
        return response.future;
      },
      validate: () async => fail('取消后不继续校验'),
      submit: () async => fail('取消后不提交'),
      onFailure: (_) => fail('取消后不提示'),
    );
    await tester.pump();
    await tester.pump();
    final canContinue = await current.future;
    expect(canContinue(), isTrue);
    await tester.tap(cancelButton());
    await tester.pumpAndSettle();
    await pending;
    expect(canContinue(), isFalse);
    response.complete(true);
    await tester.pumpAndSettle();
    expect(cancelButton(), findsNothing);
  });

  testWidgets('取消立即释放入口，迟到失败不提示且新请求只提交一次', (tester) async {
    final cancel = cancelButton();
    final preparation = (await _host(tester)).preparation;
    final checking = Completer<void>();
    var checks = 0;
    var submissions = 0;
    Future<void> start() => preparation.start(
      target: _target,
      isCurrent: () => true,
      authorize: () async => true,
      validate: () => ++checks == 1 ? checking.future : Future.value(),
      submit: () async {
        submissions++;
        preparation.handOff();
      },
      onFailure: (_) => fail('旧请求取消后不得提示'),
    );
    final first = start();
    await tester.pump();
    await tester.pump();
    await start();
    expect(checks, 1);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    await first;
    expect(cancel, findsNothing);
    expect(submissions, 0);
    final second = start();
    checking.completeError(StateError('旧请求超时'));
    await tester.pump();
    await tester.pumpAndSettle();
    await second;
    expect(checks, 2);
    expect(submissions, 1);
  });

  testWidgets('权限拒绝或准备中切号都不发邀请', (tester) async {
    final cancel = cancelButton();
    final preparation = (await _host(tester)).preparation;
    final checking = Completer<void>();
    var current = true;
    var checks = 0;
    Future<void> start(bool allowed) => preparation.start(
      target: _target,
      isCurrent: () => current,
      authorize: () async => allowed,
      validate: () {
        checks++;
        return checking.future;
      },
      submit: () async => fail('没有授权或账号过期时不得拨号'),
      onFailure: (_) => fail('账号过期不提示'),
    );
    await start(false);
    expect(checks, 0);
    expect(cancel, findsNothing);
    final result = start(true);
    await tester.pump();
    await tester.pump();
    expect(cancel, findsOneWidget);
    current = false;
    checking.complete();
    await tester.pumpAndSettle();
    await result;
    expect(cancel, findsNothing);
  });

  testWidgets('SDK 提交回包失败时先收起呼叫浮层再显示原文案', (tester) async {
    final cancel = cancelButton();
    final (:navigator, :preparation, router: _) = await _host(tester);
    final remote = Completer<void>();
    final errors = <String>[];
    final result = preparation.start(
      target: _target,
      isCurrent: () => true,
      authorize: () async => true,
      validate: () async {},
      submit: () => remote.future,
      onFailure: (error) {
        expectSync(navigator.canPop(), isFalse);
        errors.add((error as StateError).message);
      },
    );
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(cancel, findsOneWidget);
    expect(
      tester.widget<ControlsButton>(find.byType(ControlsButton)).onTap,
      isNull,
    );
    expect(find.byType(CallScene), findsOneWidget);
    remote.completeError(StateError('对方忙'));
    await tester.pumpAndSettle();
    await result;
    expect(cancel, findsNothing);
    expect(errors, ['对方忙']);
  });

  testWidgets('群内选一人及临时多人视频都直接显示宫格，返回和来电终止校验', (tester) async {
    final (:navigator, :preparation, :router) = await _host(tester);
    for (final group in [true, false]) {
      final check = Completer<void>();
      final result = preparation.start(
        target: (
          selfId: 'self',
          invitees: group ? ['peer'] : ['peer', 'other'],
          groupId: group ? 'group' : '',
          video: true,
        ),
        isCurrent: () => true,
        authorize: () async => true,
        validate: () => check.future,
        submit: () async => fail('已取消的校验不能发出邀请'),
        onFailure: (_) => fail('失效时不提示'),
      );
      await tester.pump();
      await tester.pump();
      expect(navigator.canPop(), isFalse);
      expect(find.byType(GroupCallScene), findsOneWidget);
      expect(find.text('正在接入...'), findsOneWidget);
      expect(find.text('未加入'), findsNothing);
      expect(
        find.bySemanticsIdentifier('call.group.member.peer'),
        findsOneWidget,
      );
      expect(
        find.bySemanticsIdentifier('call.group.manageMembers'),
        findsNothing,
      );
      expect(cancelButton(), findsOneWidget);
      if (group) {
        expect(await router.handleBack(), isTrue);
      } else {
        preparation.invalidate();
      }
      await tester.pumpAndSettle();
      await result;
      check.complete();
      await tester.pump();
      expect(find.byType(GroupCallScene), findsNothing);
    }
  });

  testWidgets('过期返回手势不能中止提交，等待展示回调期间不闪回聊天', (tester) async {
    final (:router, :preparation, navigator: _) = await _host(tester);
    final check = Completer<void>();
    final result = preparation.start(
      target: (selfId: 'self', invitees: ['peer'], groupId: '', video: true),
      isCurrent: () => true,
      authorize: () async => true,
      validate: () => check.future,
      submit: () async {},
      onFailure: (_) => fail('真实场次接管后不提示'),
    );
    await tester.pump();
    await tester.pump();
    final back = router.preparePredictiveBack()!;
    check.complete();
    await tester.pump();
    back();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(CallScene), findsOneWidget);
    expect(cancelButton(), findsOneWidget);
    expect(
      tester.widget<ControlsButton>(find.byType(ControlsButton)).onTap,
      isNull,
    );
    expect(await router.handleBack(), isTrue);
    preparation.handOff();
    await tester.pumpAndSettle();
    await result;
    expect(find.byType(CallScene), findsNothing);
  });

  testWidgets('提交成功后缺少展示快照时自动退出等待，不重复发送或伪造失败', (tester) async {
    final preparation = (await _host(tester)).preparation;
    var submissions = 0;
    final result = preparation.start(
      target: _target,
      isCurrent: () => true,
      authorize: () async => true,
      validate: () async {},
      submit: () async => submissions++,
      onFailure: (_) => fail('成功提交后不推断通话结果'),
    );
    await tester.pumpAndSettle();
    expect(find.byType(CallScene), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    await result;
    expect(submissions, 1);
    expect(find.byType(CallScene), findsNothing);
  });

  testWidgets('鸿蒙主叫在同一浮层由准备状态切到真实场次，迟到失败不覆盖通话', (tester) async {
    const channel = MethodChannel('tencent_calls_uikit/harmony_presentation');
    final messenger = tester.binding.defaultBinaryMessenger;
    var ready = false;
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => ready
          ? {
              'id': 'outgoing',
              'video': false,
              'accepted': false,
              'incoming': false,
              'duration': 0,
              'self': {
                'id': 'self',
                'name': '本人',
                'avatar': '',
                'camera': false,
              },
              'peer': {
                'id': 'peer',
                'name': '对端',
                'avatar': '',
                'camera': false,
              },
            }
          : null,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final preparation = OutgoingCallPreparation();
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) =>
            DefaultAssetBundle(bundle: RepositoryAssets(), child: child!),
        home: HarmonyCallOverlay(
          outgoing: preparation,
          child: const Text('聊天页'),
        ),
      ),
    );
    final submit = Completer<void>();
    final result = preparation.start(
      target: _target,
      isCurrent: () => true,
      authorize: () async => true,
      validate: () async {},
      submit: () => submit.future,
      onFailure: (_) => fail('接管后不重复提示'),
    );
    await tester.pumpAndSettle();
    expect(find.text('正在接入...'), findsOneWidget);
    expect(find.text('聊天页'), findsNothing);
    ready = true;
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('harmonyPresentationChanged', true),
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
    submit.completeError(StateError('迟到回包'));
    await result;
    await tester.pump();
    expect(find.byType(CallScene), findsOneWidget);
    expect(find.text('正在接入...'), findsNothing);
    expect(find.text('聊天页'), findsNothing);
    expect(find.bySemanticsIdentifier('call.end'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

/// 本人头像与对端头像使用不同地址，验证宫格没有错用发起人的资料。
const _selfPhoto = 'https://example.invalid/self.jpg';

/// 模拟聊天列表所在的账号资料作用域，群名片与个人头像分开提供。
Widget _withProfiles(Widget child, {String? peerPhoto}) => MaterialApp(
  home: DefaultAssetBundle(
    bundle: RepositoryAssets(),
    child: AppUserAvatarScope(
      accountId: 'self',
      requestUsers: null,
      profiles: {
        (userId: 'self', groupId: null): (
          realName: '本人',
          nickname: null,
          avatarUrl: _selfPhoto,
          sort: null,
          signature: null,
        ),
        (userId: 'peer', groupId: null): (
          realName: '王小明',
          nickname: null,
          avatarUrl: peerPhoto,
          sort: '1',
          signature: null,
        ),
        (userId: 'peer', groupId: 'group'): (
          realName: null,
          nickname: '群名片',
          avatarUrl: null,
          sort: null,
          signature: null,
        ),
      },
      child: child,
    ),
  ),
);

/// 使用真实通话路由和宿主导航器，确认准备期间没有额外页面入栈。
Future<
  ({
    NavigatorState navigator,
    CallPageRouter router,
    OutgoingCallPreparation preparation,
  })
>
_host(WidgetTester tester) async {
  final key = GlobalKey<NavigatorState>();
  final preparation = OutgoingCallPreparation();
  final router = CallPageRouter(
    navigatorGetter: () => key.currentState,
    outgoing: preparation,
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        navigatorKey: key,
        builder: (context, child) => DefaultAssetBundle(
          bundle: RepositoryAssets(),
          child: AppDialog.init()(context, child),
        ),
        home: const Scaffold(body: Text('原页面')),
      ),
    ),
  );
  return (
    navigator: key.currentState!,
    router: router,
    preparation: preparation,
  );
}

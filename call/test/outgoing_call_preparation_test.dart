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
    final scene = OutgoingCallScene(preview: (target: _target, cancel: () {}));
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
          OutgoingCallScene(preview: (target: target, cancel: () {})),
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
    await tester.pump(const Duration(seconds: 30));
    expect(preparation.preview, isNull);
    checking.complete();
    await tester.pumpAndSettle();
    await result;
    expect(cancel, findsNothing);
  });

  testWidgets('进房在 21.635 秒返回 -3307，原接入页保留到第 30 秒且不补拨', (tester) async {
    final preparation = (await _host(tester)).preparation;
    final reply = Completer<void>();
    final errors = <Object>[];
    var submissions = 0;
    final result = preparation.start(
      target: _target,
      isCurrent: () => true,
      authorize: () async => true,
      validate: () async {},
      submit: () {
        submissions++;
        return reply.future;
      },
      cancelSubmission: () => fail('SDK 已经失败，不得再发挂断'),
      onFailure: errors.add,
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    expect(find.text('对方可能正忙，正在等待接听'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    expect(find.text('对方可能正忙，正在等待接听'), findsNothing);
    await tester.pump(const Duration(milliseconds: 1635));
    reply.completeError(
      PlatformException(code: '-3307', message: '通话连接失败，请稍后重试'),
    );
    await tester.pump();
    expect(find.text('正在接入...'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 8364));
    expect(cancelButton(), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1));
    expect(preparation.preview, isNull);
    await result;
    await tester.pumpAndSettle();
    expect(cancelButton(), findsNothing);
    expect(errors, isEmpty);
    expect(submissions, 1);
    expect(preparation.cancelRevision, 0);
  });

  testWidgets('进房超时后可手动挂断，旧时限不能关闭重拨、来电或已接管页面', (tester) async {
    final preparation = (await _host(tester)).preparation;
    var submissions = 0;
    Future<void> dial() => preparation.start(
      target: (
        selfId: 'self',
        invitees: ['peer', 'other'],
        groupId: 'group',
        video: true,
      ),
      isCurrent: () => true,
      authorize: () async => true,
      validate: () async {},
      submit: () async {
        submissions++;
        throw PlatformException(code: '-3307');
      },
      cancelSubmission: () => fail('不能撤销已经失败的请求'),
      onFailure: (_) => fail('进房超时应静默等待'),
    );
    final first = dial();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 22));
    expect(find.byType(GroupCallScene), findsOneWidget);
    await tester.tap(cancelButton());
    await tester.pumpAndSettle();
    await first;
    for (final end in [
      preparation.invalidate,
      preparation.resetSession,
      preparation.handOff,
    ]) {
      final next = dial();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 9));
      expect(cancelButton(), findsOneWidget);
      end();
      await tester.pump();
      await next;
      expect(preparation.preview, isNull);
    }
    await tester.pump(const Duration(seconds: 31));
    expect(submissions, 4);
  });

  testWidgets('校验阶段同码、其他 SDK 错误及仅文案相同的失败仍立即提示', (tester) async {
    final preparation = (await _host(tester)).preparation;
    for (final (validation, error) in [
      (true, PlatformException(code: '-3307')),
      (false, PlatformException(code: '-3301', message: '通话连接失败，请稍后重试')),
      (false, PlatformException(code: '-1203')),
      (false, PlatformException(code: 'CALL_FAILED', message: '-3307')),
    ]) {
      final errors = <Object>[];
      final result = preparation.start(
        target: _target,
        isCurrent: () => true,
        authorize: () async => true,
        validate: () async {
          if (validation) throw error;
        },
        submit: () async => throw error,
        onFailure: errors.add,
      );
      await tester.pumpAndSettle();
      expect(preparation.preview, isNull);
      await result;
      expect(errors, [error]);
    }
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
      isNotNull,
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

  testWidgets('提交无回包时可立即挂断，重拨不受旧按钮与迟到失败影响', (tester) async {
    final preparation = (await _host(tester)).preparation;
    final reply = Completer<void>();
    var cancels = 0;
    var submissions = 0;
    Future<void> start() => preparation.start(
      target: _target,
      isCurrent: () => true,
      authorize: () async => true,
      validate: () async {},
      submit: () => reply.future,
      cancelSubmission: () {
        cancels++;
      },
      onFailure: (_) => fail('已挂断的呼叫不能提示错误'),
    );
    final first = start();
    await tester.pumpAndSettle();
    final stale = preparation.preview!.cancel;
    await tester.tap(cancelButton());
    await tester.pumpAndSettle();
    await first;
    expect(cancelButton(), findsNothing);
    expect(cancels, 1);

    await tester.pump(const Duration(seconds: 31));
    expect(cancels, 1);
    final second = preparation.start(
      target: (
        selfId: 'self',
        invitees: ['peer', 'other'],
        groupId: 'group',
        video: true,
      ),
      isCurrent: () => true,
      authorize: () async => true,
      validate: () async {},
      submit: () async => submissions++,
      cancelSubmission: () {
        cancels++;
      },
      onFailure: (_) => fail('重拨不受旧回执影响'),
    );
    await tester.pumpAndSettle();
    stale();
    expect(submissions, 0);
    expect(find.byType(GroupCallScene), findsOneWidget);
    reply.completeError(StateError('迟到的发起失败'));
    await tester.pump();
    expect(submissions, 1);
    expect(find.byType(GroupCallScene), findsOneWidget);
    expect(cancels, 1);
    await tester.tap(cancelButton());
    await tester.pumpAndSettle();
    await second;
    expect(cancels, 2);
    expect(cancelButton(), findsNothing);
  });

  testWidgets('等待撤销期间连续重拨和挂断，来电使最后一次重拨失效', (tester) async {
    final preparation = (await _host(tester)).preparation;
    final reply = Completer<void>();
    var checks = 0;
    var cancels = 0;
    Future<void> dial() => preparation.start(
      target: _target,
      isCurrent: () => true,
      authorize: () async => true,
      validate: () async => checks++,
      submit: () => reply.future,
      cancelSubmission: () {
        cancels++;
      },
      onFailure: (error) => fail('已取消的重拨不能报错：$error'),
    );
    for (var i = 0; i < 3; i++) {
      final call = dial();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      expect(cancelButton(), findsOneWidget);
      if (i == 2) {
        preparation.invalidate();
      } else {
        await tester.tap(cancelButton());
      }
      await tester.pumpAndSettle();
      await call;
      expect(cancelButton(), findsNothing);
    }
    reply.complete();
    await tester.pumpAndSettle();
    expect(checks, 1);
    expect(cancels, 1);
    expect(preparation.preview, isNull);
  });

  testWidgets('重登后不等旧回执，旧回执不能提前放行当前账号重拨', (tester) async {
    final preparation = (await _host(tester)).preparation;
    final old = Completer<void>();
    final current = Completer<void>();
    var submissions = 0;
    Future<void> dial(Completer<void> reply) => preparation.start(
      target: _target,
      isCurrent: () => true,
      authorize: () async => true,
      validate: () async {},
      submit: () {
        submissions++;
        return reply.future;
      },
      onFailure: (error) => fail('旧回执影响重拨：$error'),
    );
    final first = dial(old);
    await tester.pumpAndSettle();
    preparation.preview!.cancel();
    await first;
    preparation.resetSession();
    final second = dial(current);
    await tester.pumpAndSettle();
    expect(submissions, 2);
    preparation.preview!.cancel();
    await second;
    final third = dial(current);
    await tester.pumpAndSettle();
    old.complete();
    await tester.pumpAndSettle();
    expect(submissions, 2);
    current.complete();
    await tester.pumpAndSettle();
    expect(submissions, 3);
    preparation.handOff();
    await third;
  });

  testWidgets('过期返回手势不能中止提交，等待展示回调时仍可点击挂断', (tester) async {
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
      isNotNull,
    );
    expect(await router.handleBack(), isTrue);
    preparation.handOff();
    await tester.pumpAndSettle();
    await result;
    expect(find.byType(CallScene), findsNothing);
  });

  testWidgets('授权不计时，接入第 10 至 20 秒提示等待，满 30 秒静默退出', (tester) async {
    final (:preparation, :navigator, router: _) = await _host(tester);
    final hint = find.text('对方可能正忙，正在等待接听');
    final permission = Completer<bool>();
    final account = Completer<bool>();
    final errors = <String>[];
    late bool Function() current;
    final result = preparation.start(
      target: _target,
      toastContext: navigator.context,
      isCurrent: () => true,
      authorize: () => permission.future,
      prepareAccount: (isCurrent) {
        current = isCurrent;
        return account.future;
      },
      validate: () async => fail('超时后不得校验'),
      submit: () async => fail('超时后不得补拨'),
      cancelSubmission: () => fail('未提交时不得挂断其他通话'),
      onFailure: (error) => errors.add((error as StateError).message),
    );
    await tester.pump(const Duration(seconds: 40));
    expect(cancelButton(), findsNothing);
    expect(hint, findsNothing);
    permission.complete(true);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 9999));
    expect(hint, findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(hint, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 9999));
    expect(hint, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1));
    expect(hint, findsNothing);
    await tester.pump(const Duration(milliseconds: 9999));
    expect(cancelButton(), findsOneWidget);
    expect(current(), isTrue);
    expect(errors, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(current(), isFalse);
    await tester.pumpAndSettle();
    await result;
    expect(cancelButton(), findsNothing);
    expect(hint, findsNothing);
    expect(find.text('对方设备不在身边'), findsNothing);
    account.complete(true);
    await tester.pumpAndSettle(const Duration(seconds: 3));
    expect(errors, isEmpty);
  });

  testWidgets('等待提示随挂断、接管、来电和换号清除，旧计时不影响重拨', (tester) async {
    final preparation = (await _host(tester)).preparation;
    final hint = find.text('对方可能正忙，正在等待接听');
    var cancels = 0;
    for (final end in [
      () => preparation.preview!.cancel(),
      preparation.handOff,
      preparation.invalidate,
      preparation.resetSession,
    ]) {
      final result = preparation.start(
        target: _target,
        isCurrent: () => true,
        authorize: () async => true,
        validate: () async {},
        submit: () async {},
        cancelSubmission: () {
          cancels++;
        },
        onFailure: (_) => fail('结束接入后不得提示失败'),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(seconds: 11));
      expect(hint, findsOneWidget);
      expect(cancelButton(), findsOneWidget);
      end();
      await tester.pump();
      await result;
      expect(hint, findsNothing);
      expect(preparation.preview, isNull);
    }
    await tester.pump(const Duration(seconds: 31));
    expect(cancels, 1);
    expect(hint, findsNothing);
  });

  testWidgets('接入中切后台，跨过提示时段恢复前台不重播，30 秒仍静默取消', (tester) async {
    final preparation = (await _host(tester)).preparation;
    final reply = Completer<void>();
    var cancels = 0;
    final result = preparation.start(
      target: _target,
      isCurrent: () => true,
      authorize: () async => true,
      validate: () async {},
      submit: () => reply.future,
      cancelSubmission: () {
        cancels++;
      },
      onFailure: (_) => fail('超时应静默退出'),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 9));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    try {
      await tester.pump(const Duration(seconds: 12));
    } finally {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
    await tester.pump();
    expect(find.text('对方可能正忙，正在等待接听'), findsNothing);
    expect(cancelButton(), findsOneWidget);
    await tester.pump(const Duration(seconds: 9));
    await result;
    expect(preparation.preview, isNull);
    expect(cancels, 1);
    reply.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('等待期间群校验失败，原错误提示不会被接入提示的清理覆盖', (tester) async {
    final preparation = (await _host(tester)).preparation;
    final checking = Completer<void>();
    final result = preparation.start(
      target: (
        selfId: 'self',
        invitees: ['peer', 'other'],
        groupId: 'group',
        video: true,
      ),
      isCurrent: () => true,
      authorize: () async => true,
      validate: () => checking.future,
      submit: () async => fail('校验失败不得发邀请'),
      onFailure: (error) => AppToast.show(
        (error as StateError).message,
        semanticsIdentifier: 'tim.call.result',
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 10));
    expect(find.text('对方可能正忙，正在等待接听'), findsOneWidget);
    checking.completeError(StateError('群通话已结束'));
    await tester.pumpAndSettle();
    await result;
    expect(find.text('对方可能正忙，正在等待接听'), findsNothing);
    expect(find.text('群通话已结束'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 3));
  });

  testWidgets('等待旧撤销也计入重拨时限，超时不重复挂断，恢复网络只提交最新一通', (tester) async {
    final preparation = (await _host(tester)).preparation;
    final reply = Completer<void>();
    final errors = <String>[];
    var submissions = 0;
    var cancels = 0;
    Future<void> dial() => preparation.start(
      target: _target,
      isCurrent: () => true,
      authorize: () async => true,
      validate: () async {},
      submit: () {
        submissions++;
        return reply.future;
      },
      cancelSubmission: () {
        cancels++;
      },
      onFailure: (error) => errors.add((error as StateError).message),
    );
    for (var i = 0; i < 2; i++) {
      final result = dial();
      await tester.pump();
      await tester.pump();
      expect(cancelButton(), findsOneWidget);
      await tester.pump(const Duration(seconds: 30));
      await result;
      expect(preparation.preview, isNull);
      expect(submissions, 1);
      expect(cancels, 1);
      expect(preparation.cancelRevision, 1);
      expect(errors, isEmpty);
    }
    final latest = dial();
    await tester.pumpAndSettle();
    expect(submissions, 1);
    reply.complete();
    await tester.pump();
    expect(submissions, 2);
    preparation.handOff();
    await tester.pump(const Duration(seconds: 31));
    await latest;
    expect(cancels, 1);
    expect(errors, isEmpty);
  });

  testWidgets('群权限查询超时后迟到的错误不再提示，也不影响下一通', (tester) async {
    final preparation = (await _host(tester)).preparation;
    final checking = Completer<void>();
    final errors = <String>[];
    final result = preparation.start(
      target: (
        selfId: 'self',
        invitees: ['peer', 'other'],
        groupId: 'group',
        video: true,
      ),
      isCurrent: () => true,
      authorize: () async => true,
      validate: () => checking.future,
      submit: () async => fail('已过期的群通话不得发出'),
      onFailure: (error) => errors.add((error as StateError).message),
    );
    await tester.pumpAndSettle();
    expect(find.byType(GroupCallScene), findsOneWidget);
    await tester.pump(const Duration(seconds: 30));
    await result;
    final next = preparation.start(
      target: _target,
      isCurrent: () => true,
      authorize: () async => true,
      validate: () async {},
      submit: () async {},
      onFailure: (_) => fail('来电接管后不得提示'),
    );
    await tester.pumpAndSettle();
    checking.completeError(StateError('群校验失败'));
    await tester.pump();
    expect(cancelButton(), findsOneWidget);
    preparation.invalidate();
    await tester.pump(const Duration(seconds: 31));
    await next;
    expect(errors, isEmpty);
  });

  testWidgets('校验和提交成功后等展示快照仍共用首帧起的 30 秒，超时仅撤销一次', (tester) async {
    final preparation = (await _host(tester)).preparation;
    final checking = Completer<void>();
    final errors = <String>[];
    var submissions = 0;
    var cancels = 0;
    final result = preparation.start(
      target: _target,
      isCurrent: () => true,
      authorize: () async => true,
      validate: () => checking.future,
      submit: () async => submissions++,
      cancelSubmission: () {
        cancels++;
      },
      onFailure: (error) => errors.add((error as StateError).message),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 25));
    checking.complete();
    await tester.pump();
    final stale = preparation.preview!.cancel;
    await tester.pump(const Duration(seconds: 4));
    expect(find.byType(CallScene), findsOneWidget);
    expect(submissions, 1);
    expect(cancels, 0);
    await tester.pump(const Duration(seconds: 1));
    stale();
    await tester.pumpAndSettle();
    await result;
    expect(submissions, 1);
    expect(cancels, 1);
    expect(errors, isEmpty);
    expect(find.byType(CallScene), findsNothing);
  });

  testWidgets('鸿蒙准备页挂断后，已在读取的原生主叫快照不能重开页面', (tester) async {
    const channel = MethodChannel('tencent_calls_uikit/harmony_presentation');
    final messenger = tester.binding.defaultBinaryMessenger;
    final snapshot = Completer<Map<String, Object>>();
    messenger.setMockMethodCallHandler(channel, (_) => snapshot.future);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final preparation = OutgoingCallPreparation();
    await tester.pumpWidget(
      _withProfiles(
        HarmonyCallOverlay(outgoing: preparation, child: const Text('聊天页')),
      ),
    );
    final result = preparation.start(
      target: _target,
      isCurrent: () => true,
      authorize: () async => true,
      validate: () async {},
      submit: () async {},
      onFailure: (_) => fail('取消后不提示'),
    );
    await tester.pumpAndSettle();
    await tester.tap(cancelButton());
    await tester.pump();
    await result;
    snapshot.complete({
      'id': 'canceled',
      'video': false,
      'accepted': false,
      'incoming': false,
      'duration': 0,
      'self': {'id': 'self', 'name': '本人', 'avatar': '', 'camera': false},
      'peer': {'id': 'peer', 'name': '对端', 'avatar': '', 'camera': false},
    });
    await tester.pumpAndSettle();
    expect(find.text('聊天页'), findsOneWidget);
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
    await tester.pump(const Duration(seconds: 31));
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

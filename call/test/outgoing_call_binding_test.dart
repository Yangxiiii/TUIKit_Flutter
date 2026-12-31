import 'dart:async';

import 'package:app_core/app_core.dart';
import 'package:app_service/app_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/manager/call_manager.dart';
import 'package:tencent_calls_uikit/src/manager/outgoing_call_status.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart';
import 'package:tencent_calls_uikit/src/view/outgoing_call_preparation.dart';
import 'package:tuikit_atomic_x/atomicx.dart';

import 'support/call_fakes.dart';

/// 记录宿主检查和绑定请求，允许在检查期间插入来电或重拨。
final class _StatusProbe implements OutgoingCallStatus {
  /// 按提交顺序记录进入准备阶段的账号。
  final checks = <String>[];

  /// 每次绑定保留 SDK 场次和媒体房号，避免只核对调用次数。
  final reports = <(String, String, String)>[];

  /// 模拟当前通话查询尚未返回。
  Completer<void>? pending;

  /// 只有当前请求仍有效且本机空闲时才采用该结果。
  OutgoingCallDecision decision = OutgoingCallDecision.ready;

  /// 上报过程中仍须能识别本场结束和切换账号。
  bool Function()? bindingIsCurrent;

  @override
  Future<OutgoingCallDecision> prepare(
    String account,
    bool Function() isCurrent,
    Future<bool> Function() isIdle,
  ) async {
    checks.add(account);
    if (pending case final gate?) await gate.future;
    if (!isCurrent()) return OutgoingCallDecision.stop;
    return await isIdle() ? decision : OutgoingCallDecision.busy;
  }

  @override
  Future<void> bind(
    String account,
    String callId,
    String roomId,
    bool Function() isCurrent,
  ) async {
    reports.add((account, callId, roomId));
    bindingIsCurrent = isCurrent;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    group(platform.name, () {
      late FakeCallStore store;
      late CallManager manager;
      late _StatusProbe status;
      late String account;

      setUp(() async {
        final previous = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = previous);
        await AppServiceLocator.registerOrReplace(ActionGuard());
        GlobalState.instance.clearGroupCall();
        addTearDown(GlobalState.instance.clearGroupCall);
        account = 'self';
        store = FakeCallStore();
        status = _StatusProbe();
        manager = CallManager.testing(
          store: store,
          accountId: () => account,
          requestPermission: (_) async => null,
        );
        manager.outgoingBinding.service = status;
      });

      // iOS 提交前还要选择音频路由，以替身实际收到 calls 为准。
      Future<void> waitForSubmission(Completer<CompletionHandler> reply) {
        final started = Completer<void>();
        store.operation = () {
          if (!started.isCompleted) started.complete();
          return reply.future;
        };
        return started.future;
      }

      test('提交中取消，SDK 成功但场次尚为空也只挂断一次', () async {
        final reply = Completer<CompletionHandler>();
        final started = waitForSubmission(reply);
        final cancel = OutgoingCallCancellation();
        final result = manager.callsPrepared(
          ['peer'],
          CallMediaType.audio,
          CallParams(),
          cancellation: cancel,
        );
        await started;
        expect(store.starts, hasLength(1));
        cancel.cancel();
        expect(store.hangups, 0);
        manager.outgoingBinding.connected('self', 'late', '1');
        reply.complete(CompletionHandler());
        await result;
        cancel.cancel();
        // 挂断安排在 SDK 的状态写入完成后执行。
        await Future<void>.delayed(Duration.zero);
        expect(store.hangups, 1);
        expect(status.reports, isEmpty);
      });

      testWidgets('断网连续挂两次再拨，恢复网络后等腾讯撤销确认才发送第三通', (tester) async {
        final preparation = OutgoingCallPreparation();
        final reply = Completer<CompletionHandler>();
        final started = waitForSubmission(reply);
        final results = <int>[];
        Future<void> dial(String peer) {
          final cancel = OutgoingCallCancellation();
          return preparation.start(
            target: (selfId: account, invitees: [peer], groupId: '', video: true),
            authorize: () async => true,
            isCurrent: () => account == 'self',
            prepareAccount: (current) async =>
                await manager.prepareOutgoingStatus(account, current) ==
                OutgoingCallDecision.ready,
            validate: () async {},
            cancelSubmission: cancel.cancel,
            submit: () async {
              final result = await manager.callsPrepared(
                [peer],
                CallMediaType.video,
                CallParams(),
                cancellation: cancel,
              );
              if (!cancel.canceled) results.add(result.errorCode);
            },
            onFailure: (error) => fail('重拨失败：$error'),
          );
        }

        final first = dial('a');
        await tester.pumpAndSettle();
        await started;
        preparation.preview!.cancel();
        await first;
        final second = dial('b');
        await tester.pumpAndSettle();
        expect(preparation.preview!.target.invitees, ['b']);
        expect(status.checks, ['self']);
        expect(results, isEmpty);

        preparation.preview!.cancel();
        await second;
        final third = dial('c');
        await tester.pumpAndSettle();
        expect(preparation.preview!.target.invitees, ['c']);

        // 模拟恢复网络后旧邀请成功，挂断已发出但腾讯还没有确认撤销。
        final hangup = Completer<CompletionHandler>();
        store.operation = () => hangup.future;
        reply.complete(CompletionHandler());
        await tester.pumpAndSettle();
        expect(store.hangups, 1);
        await tester.pump(const Duration(milliseconds: 272));
        expect(preparation.preview!.target.invitees, ['c']);
        expect(store.starts, [['a']]);
        expect(status.checks, ['self']);
        expect(results, isEmpty);

        store.operation = null;
        hangup.complete(CompletionHandler());
        await tester.pumpAndSettle();
        expect(status.checks, ['self', 'self']);
        expect(store.starts, [['a'], ['c']]);
        expect(results, [0]);
        preparation.handOff();
        await third;
        // 组件测试会在外层分组清理前检查平台变量。
        debugDefaultTargetPlatformOverride = null;
      });

      test('等待挂断时取消或挂断失败均不放行，用户可再次手动拨号', () async {
        for (final canceled in [true, false]) {
          final hangup = Completer<CompletionHandler>();
          store.operation = () => hangup.future;
          store.state.selfInfo.value = FakeParticipant('self');
          expect(await manager.hangup(), isTrue);
          store.state.selfInfo.value = FakeParticipant(
            'self',
            status: CallParticipantStatus.none,
          );
          var current = true;
          final waiting = manager.prepareOutgoingStatus('self', () => current);
          current = !canceled;
          hangup.complete(CompletionHandler()..errorCode = canceled ? 0 : -1);
          if (canceled) {
            expect(await waiting, OutgoingCallDecision.stop);
          } else {
            await expectLater(waiting, throwsStateError);
          }
        }
        expect(status.checks, isEmpty);
        expect(store.hangups, 2);
        expect(await manager.prepareOutgoingStatus('self', () => true),
            OutgoingCallDecision.ready);
      });

      test('绕过准备页直接并发提交时保留底层忙线保护，结束后可重新发起', () async {
        final reply = Completer<CompletionHandler>();
        final started = waitForSubmission(reply);
        final cancel = OutgoingCallCancellation();
        Future<CompletionHandler> dial(OutgoingCallCancellation request) =>
            manager.callsPrepared(
              ['peer'],
              CallMediaType.video,
              CallParams(),
              cancellation: request,
            );
        final first = dial(cancel);
        await started;
        cancel.cancel();
        expect((await dial(OutgoingCallCancellation())).errorCode, -1203);
        expect(store.starts, hasLength(1));
        reply.complete(CompletionHandler());
        await first;
        await Future<void>.delayed(Duration.zero);
        expect(store.hangups, 1);
        expect((await dial(OutgoingCallCancellation())).errorCode, 0);
        cancel.cancel();
        expect(store.starts, hasLength(2));
        expect(store.hangups, 1);
      });

      test('主叫邀请先于回包时处理取消，晚到的成功不再挂断', () async {
        final reply = Completer<CompletionHandler>();
        final started = waitForSubmission(reply);
        final cancel = OutgoingCallCancellation();
        final result = manager.callsPrepared(
          ['peer'],
          CallMediaType.video,
          CallParams(),
          cancellation: cancel,
        );
        await started;
        cancel.cancel();
        expect(manager.confirmOutgoing(invitee: 'other'), isFalse);
        expect(manager.confirmOutgoing(invitee: 'peer'), isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(store.hangups, 1);
        reply.complete(CompletionHandler());
        await result;
        expect(store.hangups, 1);
      });

      test('发起失败、切号或新来电后不补挂，成功后等待页面时仍能取消', () async {
        for (final cause in ['失败', '切号', '来电', '成功']) {
          final reply = Completer<CompletionHandler>();
          final started = waitForSubmission(reply);
          final cancel = OutgoingCallCancellation();
          final result = manager.callsPrepared(
            ['peer'],
            CallMediaType.audio,
            CallParams(),
            cancellation: cancel,
          );
          await started;
          if (cause != '成功') cancel.cancel();
          if (cause == '切号') account = 'another';
          if (cause == '来电') {
            manager.invalidateDevicePreparation(incomingCallId: 'new');
          }
          reply.complete(
            CompletionHandler()..errorCode = cause == '失败' ? -1 : 0,
          );
          await result;
          account = 'self';
          cancel.cancel();
          await Future<void>.delayed(Duration.zero);
          expect(store.hangups, cause == '成功' ? 1 : 0, reason: cause);
        }
      });

      test('语音直拨连点只检查一次，等待清理完成再发邀请，重复接通只绑定一次', () async {
        final gate = status.pending = Completer<void>();
        final first = manager.calls(['peer'], CallMediaType.audio);
        final repeated = manager.calls(['peer'], CallMediaType.audio);
        await Future<void>.delayed(Duration.zero);
        expect(status.checks, ['self']);
        expect(store.starts, isEmpty);

        // SDK 只确认提交时尚无真实媒体房，不能提前使用发起参数绑定。
        gate.complete();
        expect((await first).errorCode, 0);
        expect((await repeated).errorCode, 0);
        expect(store.starts, hasLength(1));
        expect(status.reports, isEmpty);
        manager.outgoingBinding
          ..connected('other', 'foreign', '22')
          ..connected('self', 'call', '0012')
          ..connected('self', 'call', '0012');
        expect(status.reports, [('self', 'call', '0012')]);
        manager.outgoingBinding.end('older');
        expect(status.bindingIsCurrent!(), isTrue);
        manager.outgoingBinding.end('call');
        expect(status.bindingIsCurrent!(), isFalse);
      });

      test('准备页已经完成校验，提交时不再清理，早到的接通须等成功回执', () async {
        expect(
          await manager.prepareOutgoingStatus('self', () => true),
          OutgoingCallDecision.ready,
        );
        status.decision = OutgoingCallDecision.stop;
        final reply = Completer<CompletionHandler>();
        store.operation = () => reply.future;
        final call = manager.callsPrepared(
          ['peer'],
          CallMediaType.video,
          CallParams(),
        );
        await Future<void>.delayed(Duration.zero);
        expect(store.starts, hasLength(1));
        expect(status.checks, ['self']);

        // 原生接通可抢在发起回包之前到达，重复投递仍只消费本轮一次。
        manager.outgoingBinding.connected('self', 'video', 'room');
        expect(status.reports, isEmpty);
        reply.complete(CompletionHandler());
        expect((await call).errorCode, 0);
        manager.outgoingBinding.connected('self', 'video', 'room');
        expect(status.reports, [('self', 'video', 'room')]);
      });

      test('准备页提交返回进房超时原码，不绑定房间也不补发挂断', () async {
        final cancel = OutgoingCallCancellation();
        store.operation = () async => CompletionHandler()..errorCode = -3307;
        final result = await manager.callsPrepared(
          ['peer'],
          CallMediaType.audio,
          CallParams(),
          cancellation: cancel,
        );
        expect(result.errorCode, -3307);
        manager.outgoingBinding.connected('self', 'late', 'room');
        await cancel.cancel();
        expect(status.reports, isEmpty);
        expect(store.starts, hasLength(1));
        expect(store.hangups, 0);
      });

      test('SDK 发起失败时早到和迟到的接通都不能绑定', () async {
        store.operation = () async {
          manager.outgoingBinding.connected('self', 'failed', 'room');
          return CompletionHandler()..errorCode = -1203;
        };
        expect(
          (await manager.calls(['peer'], CallMediaType.video)).errorCode,
          -1203,
        );
        manager.outgoingBinding.connected('self', 'failed', 'room');
        expect(status.reports, isEmpty);
      });

      test('查询期间出现新来电或账号状态接口失败都不提交邀请', () async {
        final gate = status.pending = Completer<void>();
        final calling = manager.calls(['peer'], CallMediaType.video);
        await Future<void>.delayed(Duration.zero);
        expect(status.checks, ['self']);
        store.state.selfInfo.value = FakeParticipant('self');
        gate.complete();
        expect((await calling).errorCode, -1203);

        // 接口失败和明确忙线走不同的提示分支。
        store.state.selfInfo.value = FakeParticipant(
          'self',
          status: CallParticipantStatus.none,
        );
        status.decision = OutgoingCallDecision.stop;
        expect(
          await manager.calls(['peer'], CallMediaType.video),
          isA<SilentCallFailure>(),
        );
        expect(store.starts, isEmpty);
        expect(status.reports, isEmpty);
      });

      test('发起成功后换号或失效，旧场次迟到的接通不能绑定', () async {
        expect(
          (await manager.calls(['peer'], CallMediaType.video)).errorCode,
          0,
        );
        account = 'next';
        manager.outgoingBinding.connected('self', 'old', 'room');
        expect(status.reports, isEmpty);

        // 即使账号相同，后续来电也使前一次主叫失去绑定资格。
        expect(
          (await manager.calls(['peer'], CallMediaType.video)).errorCode,
          0,
        );
        manager.invalidateDevicePreparation(incomingCallId: 'incoming');
        manager.outgoingBinding.connected('next', 'outgoing', 'room');
        expect(status.reports, isEmpty);
      });

      test('重呼查询期间关闭结果页，不能清理或向 SDK 提交旧名单', () async {
        await manager.calls(['a', 'b'], CallMediaType.audio);
        GlobalState.instance.groupCallSession.end(
          'old',
          CallEndReason.noResponse,
          isCaller: true,
        );
        final gate = status.pending = Completer<void>();
        final retry = manager.retryGroupCall();
        await Future<void>.delayed(Duration.zero);
        expect(status.checks, hasLength(2));
        manager.dismissGroupCallResult();
        gate.complete();
        expect(await retry, isA<SilentCallFailure>());
        expect(store.starts, hasLength(1));
      });

      test('群视频全员未接后重呼重新检查，只有新场次可以绑定', () async {
        FakeCallGroupAttributes();
        final result = await manager.calls(
          ['a', 'b'],
          CallMediaType.video,
          CallParams(chatGroupId: 'group', roomId: 'old-room'),
        );
        expect(result.errorCode, 0);
        GlobalState.instance.groupCallSession.end(
          'old',
          CallEndReason.noResponse,
          isCaller: true,
        );
        manager.outgoingBinding.end('old');
        manager.outgoingBinding.connected('self', 'old', 'old-room');
        expect(status.reports, isEmpty);

        // 被其他设备占用时保留结果页，再次重呼要重新检查本人状态。
        status.decision = OutgoingCallDecision.busy;
        expect((await manager.retryGroupCall()).errorCode, -1203);
        expect(store.starts, hasLength(1));
        status.decision = OutgoingCallDecision.ready;
        expect((await manager.retryGroupCall()).errorCode, 0);
        expect(status.checks, ['self', 'self', 'self']);
        expect(store.starts, hasLength(2));
        expect(store.invitations, isEmpty);
        manager.outgoingBinding.connected('self', 'new', 'new-room');
        expect(status.reports, [('self', 'new', 'new-room')]);
      });
    });
  }
}

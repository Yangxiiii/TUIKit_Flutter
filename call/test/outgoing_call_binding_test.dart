import 'dart:async';

import 'package:app_core/app_core.dart';
import 'package:app_service/app_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/manager/call_manager.dart';
import 'package:tencent_calls_uikit/src/manager/outgoing_call_status.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart';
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

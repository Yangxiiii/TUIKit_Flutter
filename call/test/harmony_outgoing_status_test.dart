import 'dart:async';

import 'package:app_core/app_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tencent_calls_uikit/src/common/platform/harmony_call_bridge.dart';
import 'package:tencent_calls_uikit/src/manager/outgoing_call_status.dart';
import 'package:tencent_calls_uikit/src/tui_call_kit_impl.dart';
import 'package:tencent_calls_uikit/tencent_calls_uikit.dart';

import 'support/call_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('harmony_outgoing_status_test');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late HarmonyCallBridge bridge;
  late TUICallKitImpl kit;
  late _Status status;
  late List<MethodCall> requests;
  late bool idle;
  void Function()? beforeReply;
  Completer<void>? cancelReply;
  Completer<bool>? hangupReply;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    requests = [];
    idle = true;
    beforeReply = null;
    cancelReply = null;
    hangupReply = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'harmonyWaitForHangup') {
        return await hangupReply?.future ?? true;
      }
      if (call.method == 'harmonyAuthorizeOutgoingMedia') {
        requests.add(call);
        return idle;
      }
      if (call.method == 'harmonyCalls') {
        requests.add(call);
        beforeReply?.call();
      }
      if (call.method == 'harmonyCancelOutgoing') {
        requests.add(call);
        await cancelReply?.future;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    bridge = HarmonyCallBridge(
      _Logger(),
      guard: ActionGuard(),
      channel: channel,
    );
    kit = TUICallKitImpl(harmonyBridge: bridge);
    status = _Status();
    kit.setOutgoingCallStatus(status);
    expect((await kit.loginCallOnly(123, 'self', 'fixture')).isSuccess, isTrue);
    addTearDown(kit.logoutCallOnly);
  });

  void connected(String id, {String account = 'self', bool? caller = true}) {
    kit.handleHarmonyCallMessageState(
      account: account,
      callId: id,
      status: 'connected',
      userData: '',
      details: caller == null ? null : {'caller': caller, 'roomId': '00123'},
    );
  }

  test('鸿蒙重呼静默中止后保留名单，重试仅复核一次本机忙线再交原生呼叫', () async {
    final groups = FakeCallGroupAttributes();
    await bridge.callsPrepared(
      ['peer'],
      CallMediaType.video,
      CallParams(chatGroupId: 'group'),
    );
    expect(status.accounts, isEmpty);
    kit.handleHarmonyCallMessageState(
      account: 'self',
      callId: 'previous',
      status: 'ended',
      userData: '',
    );
    requests.clear();
    Future<void> retry() =>
        kit.retryHarmonyGroupCall('group', CallMediaType.video);

    // 结果页已关闭时不能继续触发原生检查或重拨。
    await kit.retryHarmonyGroupCall(
      'group',
      CallMediaType.video,
      isCurrent: () => false,
    );
    expect(requests, isEmpty);
    expect(status.accounts, isEmpty);

    // 状态查询失败时不触发原生权限、不查群属性，也不把异常抛给重呼页面。
    status.stop = true;
    await retry();
    expect(requests, isEmpty);
    expect(groups.queries, isEmpty);
    status.stop = false;
    idle = false;
    await expectLater(
      retry(),
      throwsA(isA<PlatformException>().having((e) => e.code, 'code', '-1203')),
    );
    expect(requests.single.arguments, {'checkOnly': true});
    expect(groups.queries, isEmpty);

    idle = true;
    requests.clear();
    await retry();
    expect(status.accounts, ['self', 'self', 'self']);
    expect(requests.map((r) => r.method), [
      'harmonyAuthorizeOutgoingMedia',
      'harmonyCalls',
    ]);
    expect(requests.first.arguments, {'checkOnly': true});
    expect((requests.last.arguments as Map)['userIds'], ['peer']);
    expect(groups.queries, hasLength(1));
    expect(status.bindings, isEmpty);
    connected('next');
    connected('next');
    expect(status.bindings, [('self', 'next', '00123')]);
  });

  test('鸿蒙准备页取消关联本次原生请求，不发布已取消场次的绑定', () async {
    final cancel = OutgoingCallCancellation();
    beforeReply = cancel.cancel;
    await bridge.callsPrepared(
      ['peer'],
      CallMediaType.audio,
      CallParams(),
      cancellation: cancel,
    );
    cancel.cancel();
    connected('late');
    expect(requests.map((r) => r.method), [
      'harmonyCalls',
      'harmonyCancelOutgoing',
    ]);
    final id = requests.first.arguments['requestId'];
    expect(id, isNotEmpty);
    expect(requests.last.arguments['requestId'], id);
    expect(status.bindings, isEmpty);
  });

  test('鸿蒙撤销失败不提交，旧插件缺少回执通道时保留忙线校验', () async {
    hangupReply = Completer<bool>()..complete(false);
    await expectLater(
      bridge.prepareOutgoingStatus('self', () => true),
      throwsA(isA<StateError>().having((e) => e.message, '提示', '上一通挂断未确认，请稍后重试')),
    );
    expect(status.accounts, isEmpty);
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'harmonyWaitForHangup') throw MissingPluginException();
      if (call.method == 'harmonyAuthorizeOutgoingMedia') return false;
      return null;
    });
    expect(
      await bridge.prepareOutgoingStatus('self', () => true),
      OutgoingCallDecision.busy,
    );
    expect(status.accounts, ['self']);
  });

  testWidgets('鸿蒙临时多人进房超时后保留准备页，到期不重拨或下发挂断', (tester) async {
    final preparation = kit.outgoingPreparation;
    final cancel = OutgoingCallCancellation();
    beforeReply = () => throw PlatformException(code: '-3307');
    final result = preparation.start(
      target: (selfId: 'self', invitees: ['a', 'b'], groupId: '', video: true),
      isCurrent: () => true,
      authorize: () async => true,
      validate: () async {},
      submit: () => bridge.callsPrepared(
        ['a', 'b'],
        CallMediaType.video,
        CallParams(),
        cancellation: cancel,
      ),
      cancelSubmission: cancel.cancel,
      onFailure: (error) => fail('进房超时不应提示：$error'),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 22));
    expect(preparation.preview, isNotNull);
    expect(requests.single.arguments['requestId'], isNotEmpty);
    await tester.pump(const Duration(seconds: 8));
    expect(preparation.preview, isNull);
    await result;
    expect(requests.single.method, 'harmonyCalls');
    expect(cancel.canceled, isFalse);
  });

  testWidgets('鸿蒙重拨等撤销指令和腾讯挂断回执都返回再提交新请求', (tester) async {
    final preparation = kit.outgoingPreparation;
    final gate = cancelReply = Completer<void>();
    Future<void> dial() {
      final cancel = OutgoingCallCancellation();
      return preparation.start(
        target: (selfId: 'self', invitees: ['a', 'b'], groupId: '', video: true),
        isCurrent: () => true,
        authorize: () async => true,
        prepareAccount: (current) async =>
            await bridge.prepareOutgoingStatus('self', current) ==
            OutgoingCallDecision.ready,
        validate: () async {},
        submit: () => bridge.callsPrepared(
          ['a', 'b'],
          CallMediaType.video,
          CallParams(),
          cancellation: cancel,
        ),
        cancelSubmission: cancel.cancel,
        onFailure: (error) => fail('临时多人重拨失败：$error'),
      );
    }

    final first = dial();
    await tester.pumpAndSettle();
    requests.clear();
    final hangup = hangupReply = Completer<bool>();
    preparation.preview!.cancel();
    await first;
    final next = dial();
    await tester.pumpAndSettle();
    expect(preparation.preview, isNotNull);
    expect(requests.single.method, 'harmonyCancelOutgoing');
    gate.complete();
    await tester.pumpAndSettle();
    expect(requests, hasLength(1));
    expect(preparation.preview, isNotNull);
    hangup.complete(true);
    await tester.pumpAndSettle();
    expect(requests, hasLength(3));
    expect(requests[1].method, 'harmonyAuthorizeOutgoingMedia');
    expect(requests.last.method, 'harmonyCalls');
    expect(
      requests.last.arguments['requestId'],
      isNot(requests.first.arguments['requestId']),
    );
    preparation.handOff();
    await next;
  });

  test('鸿蒙先接通再收到成功回执，只为本轮主叫绑定一次', () async {
    beforeReply = () {
      connected('current');
      expect(status.bindings, isEmpty);
    };
    final result = await kit.calls(['peer'], CallMediaType.audio);
    expect(result.isSuccess, isTrue);
    expect(status.bindings, [('self', 'current', '00123')]);
    connected('current');
    expect(status.bindings, hasLength(1));
  });

  test('鸿蒙旧接通事件和被叫仍更新聊天状态，旧账号和非主叫均不绑定', () async {
    await kit.calls(['peer'], CallMediaType.audio);
    connected('old', caller: null);
    expect(kit.callMessageDeviceState.value.connectedCallId, 'old');
    connected('incoming', caller: false);
    expect(kit.callMessageDeviceState.value.connectedCallId, 'incoming');
    connected('stale', account: 'other');
    expect(kit.callMessageDeviceState.value.connectedCallId, 'incoming');
    expect(status.bindings, isEmpty);
  });

  test('鸿蒙原生发起失败或已挂断时，先到和迟到的接通均不触发绑定', () async {
    beforeReply = () {
      connected('failed');
      throw PlatformException(code: 'CALL_FAILED');
    };
    expect((await kit.calls(['peer'], CallMediaType.video)).isSuccess, isFalse);
    connected('failed');
    expect(status.bindings, isEmpty);

    beforeReply = null;
    await kit.calls(['peer'], CallMediaType.video);
    kit.handleHarmonyCallMessageState(
      account: 'self',
      callId: 'ended',
      status: 'ended',
      userData: '',
    );
    connected('ended');
    expect(status.bindings, isEmpty);
  });
}

/// 模拟宿主的主叫状态接口，保留桥传入的账号、通话标识及媒体房间原值。
final class _Status implements OutgoingCallStatus {
  /// 模拟服务端查询失败，调用方应静默中止本轮。
  bool stop = false;

  /// 每次发起或重呼只允许查询一次当前账号。
  final accounts = <String>[];

  /// 记录请求次数以识别原生重复接通导致的重复上报。
  final bindings = <(String, String, String)>[];

  @override
  Future<OutgoingCallDecision> prepare(
    String account,
    bool Function() isCurrent,
    Future<bool> Function() isIdle,
  ) async {
    accounts.add(account);
    if (stop || !isCurrent()) return OutgoingCallDecision.stop;
    return await isIdle()
        ? OutgoingCallDecision.ready
        : OutgoingCallDecision.busy;
  }

  @override
  Future<void> bind(
    String account,
    String callId,
    String roomId,
    bool Function() isCurrent,
  ) async {
    expect(isCurrent(), isTrue);
    bindings.add((account, callId, roomId));
  }
}

final class _Logger extends Fake implements AppLogger {}

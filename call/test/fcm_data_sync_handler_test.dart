import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/bridge/voip/fcm_data_sync_handler.dart';
import 'package:tencent_calls_uikit/src/common/platform/call_kit_platform_interface.dart';
import 'package:tuikit_atomic_x/atomicx.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final platform = _RecordingPlatform();
  final originalPlatform = TUICallKitPlatform.instance;
  const first = (callId: 'call-1', userId: 'callee');
  const second = (callId: 'call-2', userId: 'callee');
  late AndroidIncomingCall? call;
  late Completer<({String name, String avatar})?> caller;
  late FcmDataSyncHandler handler;
  late List<String> actions;

  setUp(() {
    TUICallKitPlatform.instance = platform;
    platform.events.clear();
    call = _incoming(first);
    caller = Completer<({String name, String avatar})?>();
    actions = [];
    handler = FcmDataSyncHandler(
      readCall: () => call,
      loadCaller: (_) => caller.future,
      openCallPage: (id) => actions.add('open $id'),
      accept: () async {
        actions.add('accept');
        return true;
      },
      reject: () async {
        actions.add('reject');
        return true;
      },
      silenceIncomingRing: (id) => actions.add('silence $id'),
    );
  });

  tearDown(() => TUICallKitPlatform.instance = originalPlatform);

  test('联系人迟到前已显示通知，取消后迟到资料不能恢复旧通知', () async {
    handler.sync(foreground: false);
    expect(platform.events, ['show call-1 ']);
    handler.endCall(first.callId);
    caller.complete((name: '联系人', avatar: ''));
    await Future<void>.delayed(Duration.zero);
    expect(platform.events, ['show call-1 ', 'close call-1']);
  });

  test('通知接听只执行一次，恢复前台才提交给 Android 通话引擎', () {
    handler.sync(foreground: false);
    handler.handleAction('accept', first, foreground: false);
    handler.handleAction('accept', first, foreground: false);
    expect(actions, ['silence call-1', 'open call-1']);
    handler.sync(foreground: true);
    handler.sync(foreground: true);
    expect(actions, ['silence call-1', 'open call-1', 'accept']);
    expect(platform.events, ['show call-1 ', 'hide call-1']);
    handler.endCall(first.callId);
    expect(platform.events.last, 'close call-1');
  });

  test('下一场、换账号和旧通知都不能执行待处理的接听或拒接', () {
    handler.sync(foreground: false);
    handler.handleAction('accept', first, foreground: false);
    call = _incoming(second);
    handler.sync(foreground: false);
    handler.handleAction('reject', first, foreground: false);
    handler.handleAction('reject', (
      callId: 'call-2',
      userId: 'old',
    ), foreground: false);
    handler.sync(foreground: true);
    expect(actions, ['silence call-1', 'open call-1']);
    handler.handleAction('reject', second, foreground: false);
    handler.handleAction('reject', second, foreground: false);
    expect(actions, [
      'silence call-1',
      'open call-1',
      'silence call-2',
      'reject',
    ]);
  });
}

AndroidIncomingCall _incoming(AndroidCallIdentity identity) => (
  identity: identity,
  inviterId: 'caller',
  mediaType: CallMediaType.audio,
  waiting: true,
);

/// 记录通知通道，验证业务层对同场通知的操作顺序。
class _RecordingPlatform extends TUICallKitPlatform {
  final events = <String>[];

  @override
  void openAndroidNotificationView(
    String name,
    String avatar,
    CallMediaType mediaType, {
    required String callId,
    required String userId,
  }) {
    events.add('show $callId $name');
  }

  @override
  void closeAndroidNotificationView({String? callId, bool hideOnly = false}) {
    events.add('${hideOnly ? 'hide' : 'close'} $callId');
  }
}

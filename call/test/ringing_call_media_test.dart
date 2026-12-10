import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/common/utils/app_lifecycle.dart';
import 'package:tencent_calls_uikit/src/manager/call_manager.dart';
import 'package:tuikit_atomic_x/atomicx.dart';

import 'support/call_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const permissionChannel = MethodChannel('atomic_x/permission');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late FakeCallStore store;
  late _Devices devices;
  late CallManager manager;
  late Future<String> Function(String) check;
  late bool visible;

  setUp(() {
    final lifecycle = AppLifecycle.instance;
    final original = lifecycle.currentState.value;
    lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
    addTearDown(
      () => lifecycle.didChangeAppLifecycleState(
        original ?? AppLifecycleState.resumed,
      ),
    );
    visible = true;
    check = (_) async => 'granted';
    messenger.setMockMethodCallHandler(permissionChannel, (call) async {
      expect(call.method, 'checkPermissionStatus');
      return check(call.arguments['permission'] as String);
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(permissionChannel, null),
    );
    store = FakeCallStore();
    devices = _Devices();
    manager = CallManager.testing(
      store: store,
      accountId: () => 'self',
      ringingDevices: devices,
      setAudioRoute: (_) {},
    );
  });

  void openCall(CallMediaType media, String inviter) {
    store.state.activeCall.value = FakeCallInfo(
      callId: 'ringing',
      mediaType: media,
      inviterId: inviter,
      chatGroupId: 'group',
    );
    store.state.selfInfo.value = FakeParticipant('self');
  }

  Future<void> prepare() =>
      manager.prepareRingingDevices(isVisible: () => visible);

  for (final inviter in ['self', 'peer']) {
    for (final media in CallMediaType.values) {
      test('主被叫等待页按媒体类型初始化一次（$inviter/$media）', () async {
        openCall(media, inviter);
        await prepare();
        await prepare();
        expect(
          devices.operations,
          unorderedEquals([
            '开启麦克风',
            if (media == CallMediaType.video) '开启前置摄像头',
          ]),
        );
        expect(store.responses, isEmpty);
      });
    }
  }

  test('等待横幅、后台和未授权的摄像头不启动采集', () async {
    openCall(CallMediaType.video, 'peer');
    visible = false;
    await prepare();
    visible = true;
    AppLifecycle.instance.didChangeAppLifecycleState(AppLifecycleState.paused);
    await prepare();
    expect(devices.operations, isEmpty);
    AppLifecycle.instance.didChangeAppLifecycleState(AppLifecycleState.resumed);
    check = (name) async => name == 'camera' ? 'denied' : 'granted';
    await prepare();
    expect(devices.operations, ['开启麦克风']);
  });

  test('主叫等待没有通话 ID 时照常准备，补齐 ID 后复用原设备动作', () async {
    store.state.activeCall.value = FakeCallInfo(
      mediaType: CallMediaType.video,
      inviteeIds: ['peer'],
    );
    store.state.selfInfo.value = FakeParticipant('self');
    await prepare();
    store.state.activeCall.value = FakeCallInfo(
      callId: 'confirmed',
      mediaType: CallMediaType.video,
      inviteeIds: ['peer'],
    );
    await prepare();
    expect(devices.operations, unorderedEquals(['开启麦克风', '开启前置摄像头']));
  });

  test('等待页权限回包迟于接通时不再提交默认动作', () async {
    openCall(CallMediaType.video, 'peer');
    final grant = Completer<String>();
    check = (_) => grant.future;
    final pending = prepare();
    store.state.selfInfo.value = FakeParticipant(
      'self',
      status: CallParticipantStatus.accept,
    );
    grant.complete('granted');
    await pending;
    expect(devices.operations, isEmpty);
  });

  test('取消后到达的麦克风开启成功会清理旧采集', () async {
    openCall(CallMediaType.audio, 'peer');
    final acknowledged = Completer<void>();
    devices.microphoneAcknowledged = acknowledged.future;
    final pending = prepare();
    await Future<void>.delayed(Duration.zero);
    expect(devices.operations, ['开启麦克风']);
    manager.invalidateDevicePreparation();
    store.state.selfInfo.value = FakeParticipant(
      'self',
      status: CallParticipantStatus.none,
    );
    acknowledged.complete();
    await pending;
    expect(devices.operations, ['开启麦克风', '关闭麦克风']);
  });
}

final class _DeviceState extends Fake implements DeviceState {
  @override
  final ValueNotifier<DeviceStatus> microphoneStatus = ValueNotifier(
    DeviceStatus.off,
  );

  @override
  final ValueNotifier<DeviceStatus> cameraStatus = ValueNotifier(
    DeviceStatus.off,
  );
}

final class _Devices extends Fake implements DeviceStore {
  @override
  final _DeviceState state = _DeviceState();
  final operations = <String>[];

  /// 延迟 SDK 的麦克风回包，模拟用户在等待期间取消。
  Future<void>? microphoneAcknowledged;

  @override
  Future<CompletionHandler> openLocalMicrophone() async {
    operations.add('开启麦克风');
    await microphoneAcknowledged;
    state.microphoneStatus.value = DeviceStatus.on;
    return CompletionHandler()..errorCode = 0;
  }

  @override
  Future<CompletionHandler> openLocalCamera(bool isFront) async {
    operations.add(isFront ? '开启前置摄像头' : '开启后置摄像头');
    state.cameraStatus.value = DeviceStatus.on;
    return CompletionHandler()..errorCode = 0;
  }

  @override
  void closeLocalMicrophone() {
    operations.add('关闭麦克风');
    state.microphoneStatus.value = DeviceStatus.off;
  }
}

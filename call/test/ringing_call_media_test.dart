import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rtc_room_engine/rtc_room_engine.dart'
    show TUIActionCallback, TUIError;
import 'package:tencent_calls_uikit/src/common/utils/app_lifecycle.dart';
import 'package:tencent_calls_uikit/src/manager/call_manager.dart';
import 'package:tencent_calls_uikit/src/state/group_control_state.dart';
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
  late String requestResult;
  late bool visible;
  late List<int> blurLevels;
  late Future<TUIActionCallback> Function() blurReply;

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
    requestResult = 'denied';
    messenger.setMockMethodCallHandler(permissionChannel, (call) async {
      if (call.method == 'requestPermissions') {
        return {
          for (final permission in call.arguments['permissions'] as List)
            permission: requestResult,
        };
      }
      expect(call.method, 'checkPermissionStatus');
      return check(call.arguments['permission'] as String);
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(permissionChannel, null),
    );
    store = FakeCallStore();
    devices = _Devices();
    blurLevels = [];
    blurReply = () async => TUIActionCallback(code: TUIError.success, message: '');
    manager = CallManager.testing(
      store: store,
      accountId: () => 'self',
      ringingDevices: devices,
      setBlurBackground: (level) {
        blurLevels.add(level);
        return blurReply();
      },
      setAudioRoute: (_) {},
    );
    addTearDown(manager.invalidateDevicePreparation);
  });

  void openCall(
    CallMediaType media,
    String inviter, {
    String groupId = 'group',
  }) {
    store.state.activeCall.value = FakeCallInfo(
      callId: 'ringing',
      mediaType: media,
      inviterId: inviter,
      chatGroupId: groupId,
    );
    store.state.selfInfo.value = FakeParticipant('self');
  }

  Future<void> prepare() =>
      manager.prepareRingingDevices(isVisible: () => visible);

  void connect({bool sdkCameraOn = false}) {
    devices.state.cameraStatus.value = DeviceStatus.off;
    store.state.selfInfo.value = FakeParticipant(
      'self',
      status: CallParticipantStatus.accept,
      isCameraOpened: sdkCameraOn,
    );
  }

  Future<void> toggleBlur() =>
      manager.toggleBackgroundBlur('ringing', singleVideo: true);

  testWidgets('单聊视频等待时可预选虚化，接通和开关镜头均保留最后一次选择', (tester) async {
    openCall(CallMediaType.video, 'self', groupId: '');
    await toggleBlur();
    expect(manager.backgroundBlur.value, isTrue);
    expect(devices.operations, isEmpty);
    expect(blurLevels, isEmpty);
    devices.state.cameraStatus.value = DeviceStatus.on;
    expect(blurLevels, [2]);
    connect();
    expect(manager.backgroundBlur.value, isTrue);
    devices.state.cameraStatus.value = DeviceStatus.on;
    expect(blurLevels, [2, 2]);
    await manager.closeLocalCamera();
    await toggleBlur();
    expect(manager.backgroundBlur.value, isFalse);
    expect(blurLevels, [2, 2]);
    devices.state.cameraStatus.value = DeviceStatus.on;
    expect(blurLevels, [2, 2, 0]);
    await toggleBlur();
    await toggleBlur();
    expect(blurLevels, [2, 2, 0, 2, 0]);
    expect(manager.backgroundBlur.value, isFalse);
  }, variant: const TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  }));

  test('单聊被叫接通后才允许虚化，旧镜头失败回执不能覆盖关镜头后的预选', () async {
    openCall(CallMediaType.video, 'peer', groupId: '');
    await toggleBlur();
    expect(manager.backgroundBlur.value, isFalse);
    connect();
    devices.state.cameraStatus.value = DeviceStatus.on;
    final pending = Completer<TUIActionCallback>();
    blurReply = () => pending.future;
    await toggleBlur();
    await manager.closeLocalCamera();
    await toggleBlur();
    await toggleBlur();
    pending.complete(TUIActionCallback(code: TUIError.errFailed, message: '失败'));
    await Future<void>.delayed(Duration.zero);
    expect(manager.backgroundBlur.value, isTrue);
    expect(blurLevels, [2]);
    manager.invalidateDevicePreparation();
    expect(manager.backgroundBlur.value, isFalse);
    devices.state.cameraStatus.value = DeviceStatus.on;
    expect(blurLevels, [2, 0]);
  });

  test('单聊虚化不作用于语音和多人通话，未开镜头的预选在挂断后清空', () async {
    openCall(CallMediaType.audio, 'self', groupId: '');
    await toggleBlur();
    expect(manager.backgroundBlur.value, isFalse);
    openCall(CallMediaType.video, 'self');
    await toggleBlur();
    expect(manager.backgroundBlur.value, isFalse);
    openCall(CallMediaType.video, 'self', groupId: '');
    await toggleBlur();
    expect(manager.backgroundBlur.value, isTrue);
    manager.invalidateDevicePreparation();
    expect(manager.backgroundBlur.value, isFalse);
    devices.state.cameraStatus.value = DeviceStatus.on;
    expect(blurLevels, isEmpty);
  });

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

    test('语音等待可重开麦克风和手动开关摄像头（$inviter）', () async {
      openCall(CallMediaType.audio, inviter);
      await prepare();
      await manager.toggleMicrophone();
      await manager.toggleMicrophone();
      await manager.toggleCamera();
      await manager.toggleCamera();
      await manager.toggleCamera();
      expect(devices.operations, [
        '开启麦克风',
        '关闭麦克风',
        '开启麦克风',
        '开启前置摄像头',
        '关闭摄像头',
        '开启前置摄像头',
      ]);
      expect(manager.ringingDeviceChoices('ringing'), {
        GroupControlDevice.microphone: true,
        GroupControlDevice.camera: true,
      });
      expect(store.state.activeCall.value.mediaType, CallMediaType.audio);
      expect(store.responses, isEmpty);
    });

    test('语音接通时恢复已开的本机镜头，按钮下一次可关闭（$inviter）', () async {
      openCall(CallMediaType.audio, inviter, groupId: '');
      await prepare();
      await manager.toggleCamera();
      // 主叫收到本机流事件，被叫的回调可能尚未到达。
      connect(sdkCameraOn: inviter == 'self');
      expect(manager.localCameraOn, inviter == 'self');
      await Future.wait([
        manager.prepareConnectedCallDevices('ringing'),
        manager.prepareConnectedCallDevices('ringing'),
      ]);
      expect(devices.state.cameraStatus.value, DeviceStatus.on);
      expect(devices.operations, ['开启麦克风', '开启前置摄像头', '开启前置摄像头']);
      await manager.toggleCamera();
      expect(manager.localCameraOn, isFalse);
      expect(devices.operations.last, '关闭摄像头');
    });
  }

  test('被叫接听后晚到的关闭状态仍能恢复主叫的镜头', () async {
    openCall(CallMediaType.audio, 'self', groupId: '');
    await prepare();
    await manager.toggleCamera();
    store.state.selfInfo.value = FakeParticipant(
      'self',
      status: CallParticipantStatus.accept,
    );
    await manager.prepareConnectedCallDevices('ringing');
    expect(devices.operations, ['开启麦克风', '开启前置摄像头']);

    // 接通首个状态仍是开启，随后设备 Store 才回到关闭。
    devices.state.cameraStatus.value = DeviceStatus.off;
    expect(manager.localCameraOn, isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(devices.state.cameraStatus.value, DeviceStatus.on);
    expect(devices.operations, ['开启麦克风', '开启前置摄像头', '开启前置摄像头']);
    await manager.toggleCamera();
    expect(manager.localCameraOn, isFalse);
    expect(devices.operations.last, '关闭摄像头');
  });

  testWidgets('接通交接结束后的设备关闭不会触发自动开启', (tester) async {
    // 主叫准备时需要回读系统实际出音，模拟听筒已就绪后再推进摄像头交接计时。
    const audioChannel = MethodChannel('tencent_calls_uikit');
    messenger.setMockMethodCallHandler(audioChannel, (call) async {
      expect(call.method, 'getCallAudioOutputs');
      return {'current': 'earpiece'};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(audioChannel, null));

    openCall(CallMediaType.audio, 'self', groupId: '');
    await prepare();
    await manager.toggleCamera();
    store.state.selfInfo.value = FakeParticipant(
      'self',
      status: CallParticipantStatus.accept,
    );
    await manager.prepareConnectedCallDevices('ringing');
    expect(devices.state.cameraStatus.value, DeviceStatus.on);
    await tester.pump(const Duration(seconds: 2));
    devices.state.cameraStatus.value = DeviceStatus.off;
    await manager.prepareConnectedCallDevices('ringing');
    expect(manager.localCameraOn, isFalse);
    expect(devices.operations, ['开启麦克风', '开启前置摄像头']);
  });

  test('接通后立即关镜头，迟到的复核权限不会重新开启', () async {
    openCall(CallMediaType.audio, 'self', groupId: '');
    await prepare();
    await manager.toggleCamera();
    // 接手时设备位已关闭且本机流回调尚未到达，按钮仍应关闭等待页打开的设备。
    connect();
    final checking = Completer<void>();
    final permission = Completer<String>();
    check = (_) {
      checking.complete();
      return permission.future;
    };
    final reconciliation = manager.prepareConnectedCallDevices('ringing');
    await checking.future;
    final close = manager.toggleCamera();
    permission.complete('granted');
    await Future.wait([reconciliation, close]);
    expect(devices.operations, ['开启麦克风', '开启前置摄像头', '关闭摄像头']);
    expect(manager.localCameraOn, isFalse);
  });

  test('语音等待主动关闭摄像头后接通及多人会控不补开', () async {
    openCall(CallMediaType.audio, 'self', groupId: '');
    await prepare();
    await manager.toggleCamera();
    await manager.toggleCamera();
    connect(sdkCameraOn: true);
    await manager.prepareConnectedCallDevices('ringing');
    expect(manager.localCameraOn, isFalse);
    expect(devices.operations.last, '关闭摄像头');

    manager.invalidateDevicePreparation();
    openCall(CallMediaType.audio, 'self');
    await prepare();
    await manager.toggleCamera();
    connect();
    final operations = devices.operations.toList();
    await manager.prepareConnectedCallDevices('ringing');
    expect(devices.operations, operations);
    expect(devices.state.cameraStatus.value, DeviceStatus.off);
  });

  test('摄像头复核回包晚于换场时不启动旧镜头', () async {
    openCall(CallMediaType.audio, 'self', groupId: '');
    await prepare();
    await manager.toggleCamera();
    connect();
    final checking = Completer<void>();
    final permission = Completer<String>();
    check = (_) {
      checking.complete();
      return permission.future;
    };
    final reconciliation = manager.prepareConnectedCallDevices('ringing');
    await checking.future;
    manager.invalidateDevicePreparation();
    store.state.activeCall.value = FakeCallInfo(callId: 'new-call');
    permission.complete('granted');
    await reconciliation;
    expect(devices.operations, ['开启麦克风', '开启前置摄像头']);
    expect(manager.localCameraOn, isFalse);
  });

  test('手动开镜头拒绝后可重试，未确认前不覆盖关闭选择', () async {
    openCall(CallMediaType.video, 'peer');
    await prepare();
    await manager.toggleCamera();
    check = (name) async => name == 'camera' ? 'denied' : 'granted';
    await manager.toggleCamera();
    expect(devices.state.cameraStatus.value, DeviceStatus.off);
    expect(
      manager.ringingDeviceChoices('ringing')[GroupControlDevice.camera],
      false,
    );
    requestResult = 'granted';
    await manager.toggleCamera();
    expect(devices.state.cameraStatus.value, DeviceStatus.on);
    expect(
      manager.ringingDeviceChoices('ringing')[GroupControlDevice.camera],
      true,
    );
  });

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

  test('手动开启的权限回包迟于接通时不启动旧采集', () async {
    openCall(CallMediaType.audio, 'peer');
    await prepare();
    final grant = Completer<String>();
    final started = Completer<void>();
    check = (_) {
      started.complete();
      return grant.future;
    };
    final pending = manager.toggleCamera();
    await started.future;
    store.state.selfInfo.value = FakeParticipant(
      'self',
      status: CallParticipantStatus.accept,
    );
    grant.complete('granted');
    await manager.waitForRingingDevices('ringing');
    await pending;
    expect(devices.operations, ['开启麦克风']);
    expect(manager.ringingDeviceChoices('ringing'), isEmpty);
  });

  test('默认开麦尚未回包时点开启，不会在回包后反向关闭', () async {
    openCall(CallMediaType.audio, 'self');
    final acknowledged = Completer<void>();
    devices.microphoneAcknowledged = acknowledged.future;
    final preparing = prepare();
    await Future<void>.delayed(Duration.zero);
    final pending = manager.toggleMicrophone();
    acknowledged.complete();
    await preparing;
    await pending;
    expect(devices.operations, ['开启麦克风']);
    expect(
      manager.ringingDeviceChoices('ringing')[GroupControlDevice.microphone],
      true,
    );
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

  @override
  void closeLocalCamera() {
    operations.add('关闭摄像头');
    state.cameraStatus.value = DeviceStatus.off;
  }
}

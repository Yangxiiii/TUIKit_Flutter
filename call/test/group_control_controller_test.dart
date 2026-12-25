import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:app_core/app_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/control/group_control_media.dart';
import 'package:tencent_calls_uikit/src/control/group_control_message.dart';
import 'package:tencent_calls_uikit/src/control/group_control_transport.dart';
import 'package:tencent_calls_uikit/src/control/harmony_group_control_media.dart';
import 'package:tencent_calls_uikit/src/manager/call_duration_limit.dart';
import 'package:tencent_calls_uikit/src/manager/group_control_controller.dart';
import 'package:tencent_calls_uikit/src/manager/group_control_lifecycle.dart';
import 'package:tencent_calls_uikit/src/state/group_control_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Network network;
  late Map<String, GroupControlController> controls;
  late Map<String, _Media> media;
  late DateTime clock;
  late Map<String, Future<bool> Function(GroupControlDevice)> confirmations;
  var serial = 0;
  GroupControlController create(
    String id, {
    String? trustedHost,
    String groupId = 'group',
    int epoch = 0,
    bool video = true,
    int? connectedAtMs,
    Set<GroupControlDevice> disabledWhileRinging = const {},
  }) {
    final device = _Media();
    media[id] = device;
    final controller = GroupControlController(
      callId: 'call',
      selfId: id,
      inviterId: 'host',
      groupId: groupId,
      video: video,
      transport: network.transport(id),
      media: device,
      guard: ActionGuard(),
      confirmDeviceOpen: (device, _) async =>
          await confirmations[id]?.call(device) ?? true,
      trustedHostId: trustedHost,
      trustedHostEpoch: epoch,
      connectedAtMs: connectedAtMs,
      disabledWhileRinging: disabledWhileRinging,
      newId: () => '$id-${++serial}',
      random: Random(1),
      now: () => clock,
      ackTimeout: const Duration(milliseconds: 200),
    );
    controls[id] = controller;
    controller.updateMembers(['host', 'a', 'b']);
    return controller;
  }

  /// 修改线上载荷部分字段，保留 OA v1 外层供边界测试使用。
  String withPayload(GroupControlMessage packet, Map<String, Object?> changes) {
    final envelope = packet.toJson();
    return jsonEncode({
      ...envelope,
      'payload': {...envelope['payload'] as Map<String, dynamic>, ...changes},
    });
  }

  Future<void> flush() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> joinAll() async {
    for (final id in ['host', 'a', 'b']) {
      await create(id).start();
    }
    await flush();
  }

  setUp(() {
    network = _Network();
    controls = {};
    media = {};
    confirmations = {};
    serial = 0;
    clock = DateTime.utc(2026, 11, 17);
  });
  tearDown(() async {
    for (final controller in controls.values) {
      controller.dispose();
    }
    await network.dispose();
  });

  for (final group in ['group', '']) {
    test('未同步策略且原发起人不在场，成员直接互控并保留开启确认，群标识=$group', () async {
      final a = create('a', groupId: group)..updateMembers(['a', 'b']);
      final b = create('b', groupId: group)..updateMembers(['a', 'b']);
      await a.start();
      await b.start();
      expect(a.value.policyKnown || b.value.policyKnown, isFalse);
      network.sent.clear();
      expect(
        (await a.setMemberDevice(
          'b',
          GroupControlDevice.microphone,
          false,
        )).success,
        isTrue,
      );
      expect(media['b']!.microphoneOn, isFalse);
      confirmations['a'] = (_) async => false;
      expect(
        (await b.setMemberDevice(
          'a',
          GroupControlDevice.camera,
          true,
        )).outcomes['a']?.status,
        GroupControlStatus.denied,
      );
      expect(media['a']!.cameraOn, isFalse);
      confirmations['a'] = (_) async => true;
      expect(
        (await b.setMemberDevice('a', GroupControlDevice.camera, true)).success,
        isTrue,
      );
      expect(media['a']!.cameraOn, isTrue);
      expect(network.sent.any((e) => e.$2.targetUserId == 'host'), isFalse);
      expect(a.value.canManage || b.value.canManage, isFalse);
    });
  }

  test('原发起人未交接直接离场，已接通的成员互控不再经过原发起人', () async {
    await joinAll();
    controls.remove('host')!.dispose();
    for (final member in controls.values) {
      member.updateMembers(['a', 'b']);
      expect(member.value.policyKnown, isFalse);
    }
    network.sent.clear();
    final a = controls['a']!;
    final first = a.setMemberDevice('b', GroupControlDevice.camera, false);
    final duplicate = a.setMemberDevice('b', GroupControlDevice.camera, false);
    expect((await first).success && (await duplicate).success, isTrue);
    expect(media['b']!.cameraOn, isFalse);
    expect(network.sent.map((e) => e.$2.kind), [
      GroupControlMessageKind.peerHello,
      GroupControlMessageKind.peerReady,
      GroupControlMessageKind.peerCommand,
      GroupControlMessageKind.ack,
    ]);
    expect(network.sent.any((e) => e.$2.targetUserId == 'host'), isFalse);
  });

  test('旧端忽略直连握手时只转发一次，缺少可信转发人时明确失败', () async {
    await joinAll();
    network.legacyUsers.add('b');
    final a = controls['a']!;
    final result = await a.setMemberDevice(
      'b',
      GroupControlDevice.microphone,
      false,
    );
    expect(result.success, isTrue);
    expect(media['b']!.microphoneOn, isFalse);
    expect(
      network.sent.where(
        (e) => e.$2.kind == GroupControlMessageKind.memberRequest,
      ),
      hasLength(1),
    );
    expect(
      network.sent.where((e) => e.$2.kind == GroupControlMessageKind.command),
      hasLength(1),
    );
    expect(
      network.sent.where(
        (e) => e.$2.kind == GroupControlMessageKind.peerCommand,
      ),
      isEmpty,
    );
    a.updateMembers(['a', 'b']);
    final missing = await a.setMemberDevice(
      'b',
      GroupControlDevice.microphone,
      true,
    );
    expect(missing.outcomes['b']?.status, GroupControlStatus.unavailable);
    expect(a.value.pendingByUserId, isEmpty);
    expect(
      a.value.resultsByUserId['b']?.status,
      GroupControlStatus.unavailable,
    );
    expect(media['b']!.microphoneOn, isFalse);
  });

  test('直连回执丢失不转发，重复和跨场次指令均不再操作设备', () async {
    await joinAll();
    network.dropAckFrom = 'b';
    final result = await controls['a']!.setMemberDevice(
      'b',
      GroupControlDevice.microphone,
      false,
    );
    expect(result.outcomes['b']?.status, GroupControlStatus.timeout);
    expect(
      network.sent.any(
        (e) => e.$2.kind == GroupControlMessageKind.memberRequest,
      ),
      isFalse,
    );
    final command = network.sent
        .singleWhere((e) => e.$2.kind == GroupControlMessageKind.peerCommand)
        .$2;
    final count = media['b']!.operations.length;
    network.deliver('a', command);
    network.deliver('host', command);
    for (final change in <Map<String, Object?>>[
      {'callId': 'other'},
      {'groupId': ''},
      {'commandId': 'unsolicited', 'revision': 100},
      {'targetSessionId': 'stale'},
      {'senderSessionId': 'stale'},
      {'expiresAtMs': 1},
    ]) {
      network.deliverTo('b', 'a', withPayload(command, change));
    }
    await flush();
    expect(media['b']!.operations, hasLength(count));
    expect(
      GroupControlMessage.decode(
        withPayload(command, {'action': 'setAllowed', 'allowed': true}),
      ),
      isNull,
    );
    expect(
      GroupControlMessage.decode(withPayload(command, {'hostId': 'a'})),
      isNull,
    );
  });

  test('不同成员先后操作同一摄像头，新的关闭使先前的开启确认失效', () async {
    await joinAll();
    final b = controls['b']!;
    const camera = GroupControlDevice.camera;
    await b.setSelfDevice(camera, false);
    final consent = Completer<bool>();
    confirmations['b'] = (_) => consent.future;
    final opening = controls['a']!.setMemberDevice('b', camera, true);
    await flush();
    expect(b.value.isDevicePending('b', camera), isTrue);
    final closing = await controls['host']!.setMemberDevice('b', camera, false);
    expect(closing.success, isTrue);
    consent.complete(true);
    expect((await opening).outcomes['b']?.status, GroupControlStatus.expired);
    expect(media['b']!.cameraOn, isFalse);
    expect(b.value.pendingByUserId, isEmpty);
  });

  test('握手期间目标离场再入，旧操作不能回退给主持转发', () async {
    await joinAll();
    network.legacyUsers.add('b');
    final a = controls['a']!;
    final request = a.setMemberDevice('b', GroupControlDevice.microphone, false);
    await flush();
    expect(a.value.isDevicePending('b', GroupControlDevice.microphone), isTrue);
    a.updateMembers(['host', 'a']);
    a.updateMembers(['host', 'a', 'b']);
    expect((await request).outcomes['b']?.status, GroupControlStatus.expired);
    expect(
      network.sent.any((e) => e.$2.kind == GroupControlMessageKind.memberRequest),
      isFalse,
    );
    expect(media['b']!.microphoneOn, isTrue);
  });

  test('等待开启确认时请求人离开再入，旧确认不能启动设备', () async {
    await joinAll();
    final b = controls['b']!;
    await b.setSelfDevice(GroupControlDevice.camera, false);
    final consent = Completer<bool>();
    confirmations['b'] = (_) => consent.future;
    final request = controls['a']!.setMemberDevice(
      'b',
      GroupControlDevice.camera,
      true,
    );
    await flush();
    expect(b.value.isDevicePending('b', GroupControlDevice.camera), isTrue);
    b.updateMembers(['host', 'b']);
    b.updateMembers(['host', 'a', 'b']);
    consent.complete(true);
    expect((await request).outcomes['b']?.status, GroupControlStatus.expired);
    expect(media['b']!.cameraOn, isFalse);
  });

  test('鸿蒙重入缺少发起人仍可直连，等待和离场成员不能操作设备', () async {
    // 鸿蒙生命周期使用系统时间，对端须使用同一时钟验证消息有效期。
    clock = DateTime.now();
    final lifecycle = GroupControlLifecycle.harmony(ActionGuard());
    addTearDown(lifecycle.clear);
    lifecycle.setTransport(network.transport('a'));
    lifecycle.updateHarmony(
      callId: 'call',
      selfId: 'a',
      inviterId: '',
      groupId: 'group',
      video: false,
      connectedAtMs: 0,
      joinedIds: ['a', 'b'],
      media: _Media(),
      confirm: (_, _) async => true,
    );
    final a = lifecycle.controller!;
    final b = create('b')..updateMembers(['a', 'b']);
    await b.start();
    expect(a.value.policyKnown, isFalse);
    expect(
      (await a.setMemberDevice(
        'b',
        GroupControlDevice.microphone,
        false,
      )).success,
      isTrue,
    );
    expect(media['b']!.microphoneOn, isFalse);
    a.updateMembers(['a']);
    expect(
      (await a.setMemberDevice(
        'b',
        GroupControlDevice.microphone,
        true,
      )).success,
      isFalse,
    );
    expect(
      (await a.setMemberDevice(
        'waiting',
        GroupControlDevice.camera,
        true,
      )).success,
      isFalse,
    );
  });

  test('鸿蒙晚到的发起人资料恢复旧版策略同步，不重建入会或覆盖设备选择', () async {
    clock = DateTime.now();
    final lifecycle = GroupControlLifecycle.harmony(ActionGuard());
    addTearDown(lifecycle.clear);
    lifecycle.setTransport(network.transport('a'));
    final device = _Media();
    void update(String inviter) => lifecycle.updateHarmony(
      callId: 'call',
      selfId: 'a',
      inviterId: inviter,
      groupId: 'group',
      video: true,
      connectedAtMs: 0,
      joinedIds: ['host', 'a'],
      media: device,
      confirm: (_, _) async => true,
    );
    final host = create('host');
    await host.start();
    update('');
    final a = lifecycle.controller!;
    await a.setSelfDevice(GroupControlDevice.camera, false);
    update('host');
    await flush();
    expect(lifecycle.controller, same(a));
    expect(a.value.policyKnown, isTrue);
    expect(a.value.deadlineMs, host.value.deadlineMs);
    expect(device.cameraOn, isFalse);
  });

  test('普通成员可关闭主持和另一成员的设备，开启等待目标确认', () async {
    await joinAll();
    final member = controls['a']!;
    expect(member.value.canManage, isFalse);
    expect(
      (await member.setMemberDevice(
        'host',
        GroupControlDevice.microphone,
        false,
      )).success,
      isTrue,
    );
    expect(media['host']!.microphoneOn, isFalse);
    expect(
      (await member.setMemberDevice(
        'b',
        GroupControlDevice.camera,
        false,
      )).success,
      isTrue,
    );
    expect(media['b']!.cameraOn, isFalse);

    final consent = Completer<bool>();
    confirmations['b'] = (_) => consent.future;
    final opening = member.setMemberDevice(
      'b',
      GroupControlDevice.camera,
      true,
    );
    await flush();
    expect(media['b']!.cameraOn, isFalse);
    consent.complete(true);
    expect((await opening).success, isTrue);
    expect(media['b']!.cameraOn, isTrue);
    expect((await member.muteAll()).success, isFalse);
  });

  for (final video in [true, false]) {
    test('主叫入会时${video ? '视频默认开' : '语音默认关'}相机，不等待麦克风', () async {
      final host = create('host', video: video);
      final device = media['host']!;
      device.delay = Completer<void>();
      device.cameraDelay = Completer<void>()..complete();
      final joined = host.start();
      try {
        await flush();
        expect(host.value.microphoneOn, isFalse);
        expect(host.value.cameraOn, video);
        expect(device.operations, [(GroupControlDevice.camera, video)]);
      } finally {
        device.delay!.complete();
        await joined;
      }
    });
  }

  test('首次同步沿用视频入会默认值，收到禁止后关闭被叫已开的摄像头', () async {
    final host = create('host');
    await host.start();
    final first = create('a');
    await first.start();
    await flush();
    expect(first.value.cameraOn, isTrue);

    await host.updatePolicy(allowVideo: false);
    host.updateMembers(['host', 'a']);
    final lateMember = create('b');
    await lateMember.start();
    await flush();
    expect(lateMember.value.policyKnown, isFalse);
    expect(
      (await lateMember.setSelfDevice(GroupControlDevice.camera, true)).success,
      isTrue,
    );
    expect(lateMember.value.cameraOn, isTrue);

    // 允许先手动开启，收到明确禁止后关停并保留限制。
    host.updateMembers(['host', 'a', 'b']);
    await lateMember.requestSync().timeout(const Duration(seconds: 3));
    await flush();
    expect(lateMember.value.policyKnown, isTrue);
    expect(lateMember.value.cameraOn, isFalse);
    expect(lateMember.value.canOpenCamera, isFalse);
    lateMember.updateMembers(['a', 'b']);
    expect(lateMember.value.policyKnown, isFalse);
    expect(lateMember.value.canOpenCamera, isFalse);
    expect(
      (await lateMember.setSelfDevice(GroupControlDevice.camera, true)).status,
      GroupControlStatus.denied,
    );
  });

  test('接通和首次策略同步保留等待期间本人关闭的设备', () async {
    final host = create('host');
    await host.start();
    final member = create('a', disabledWhileRinging: {
      GroupControlDevice.microphone,
      GroupControlDevice.camera,
    });
    await member.start();
    await flush();
    expect(member.value.policyKnown, isTrue);
    expect(member.value.microphoneOn, isFalse);
    expect(member.value.cameraOn, isFalse);
    expect(media['a']!.operations.every((operation) => !operation.$2), isTrue);
  });

  test('语音等待主动开的摄像头只在可信策略允许后恢复', () async {
    final host = create('host', video: false);
    await host.start();
    final member = create('a', video: false);
    await member.start(ringingDeviceChoices: {GroupControlDevice.camera: true});
    await flush();
    expect(member.value.policyKnown, isTrue);
    expect(member.value.cameraOn, isTrue);
    await host.updatePolicy(allowVideo: false);
    await flush();
    expect(member.value.cameraOn, isFalse);
  });

  test('语音主叫接通后只恢复一次晚到的摄像头关闭', () async {
    final host = create('host', video: false);
    final device = media['host']!..camera = true;
    await host.start(ringingDeviceChoices: {GroupControlDevice.camera: true});
    expect(host.value.cameraOn, isTrue);
    expect(
      device.operations,
      isNot(contains((GroupControlDevice.camera, true))),
    );

    device.reportCamera(false);
    await flush();
    expect(host.value.cameraOn, isTrue);
    expect(
      device.operations.where((entry) => entry.$1 == GroupControlDevice.camera),
      [(GroupControlDevice.camera, true)],
    );
    device.reportCamera(false);
    await flush();
    expect(host.value.cameraOn, isFalse);
  });

  for (final stop in ['本人关闭', '主持关停', '交接到期', '离开通话']) {
    test('语音主叫$stop后不因旧回调恢复摄像头', () async {
      final host = create('host', video: false);
      final device = media['host']!..camera = true;
      await host.start(ringingDeviceChoices: {GroupControlDevice.camera: true});
      switch (stop) {
        case '本人关闭':
          await host.setSelfDevice(GroupControlDevice.camera, false);
        case '主持关停':
          host.updateMembers(['host']);
          await host.setAllCameras(false);
          await host.setAllCameras(true);
        case '交接到期':
          clock = clock.add(const Duration(seconds: 2));
        case '离开通话':
          controls.remove('host')!.dispose();
      }
      device.reportCamera(false);
      await flush();
      expect(
        device.operations,
        isNot(contains((GroupControlDevice.camera, true))),
      );
    });
  }

  test('本人关闭早于恢复权限回包，交接不能再次打开摄像头', () async {
    final host = create('host', video: false);
    final device = media['host']!..camera = true;
    await host.start(ringingDeviceChoices: {GroupControlDevice.camera: true});
    device.cameraDelay = Completer<void>();
    device.reportCamera(false);
    await flush();
    final close = host.setSelfDevice(GroupControlDevice.camera, false);
    device.cameraDelay!.complete();
    expect((await close).success, isTrue);
    expect(host.value.cameraOn, isFalse);
    expect(
      device.operations,
      isNot(contains((GroupControlDevice.camera, true))),
    );
  });

  test('首个握手早于主持端成员事件时重试，随后可控制两个设备', () async {
    final host = create('host')..updateMembers(['host']);
    await host.start();
    await host.updatePolicy(allowVideo: true);
    final member = create('a');
    await member.start();
    await flush();
    expect(member.value.policyKnown, isFalse);
    expect(member.value.canOpenMicrophone, isTrue);
    expect(member.value.microphoneOn, isTrue);
    expect(
      (await member.setSelfDevice(
        GroupControlDevice.microphone,
        false,
      )).success,
      isTrue,
    );

    expect(
      (await member.setSelfDevice(GroupControlDevice.camera, true)).success,
      isTrue,
    );
    final finishCameraClose = Completer<void>();
    media['a']!.cameraDelay = finishCameraClose;
    final close = member.setSelfDevice(GroupControlDevice.camera, false);
    await flush();

    final synced = Completer<void>();
    void onPolicy() {
      if (member.value.policyKnown && !synced.isCompleted) synced.complete();
    }

    member.addListener(onPolicy);
    try {
      host.updateMembers(['host', 'a']);
      await synced.future.timeout(const Duration(seconds: 3));
    } finally {
      member.removeListener(onPolicy);
      finishCameraClose.complete();
    }
    // 允许策略到达时保留仍在等待设备回执的手动关摄像头。
    expect(member.value.version, greaterThan(0));
    expect((await close).success, isTrue);
    await flush();
    expect(media['a']!.microphoneOn, isFalse);
    expect(media['a']!.cameraOn, isFalse);
    expect(
      (await host.setMemberDevice(
        'a',
        GroupControlDevice.camera,
        true,
      )).success,
      isTrue,
    );
    expect(media['a']!.cameraOn, isTrue);
    expect(
      (await member.setSelfDevice(GroupControlDevice.microphone, true)).success,
      isTrue,
    );
    for (final device in GroupControlDevice.values) {
      final result = await host.setMemberDevice('a', device, false);
      expect(result.success, isTrue, reason: device.name);
    }
    expect(media['a']!.microphoneOn, isFalse);
    expect(media['a']!.cameraOn, isFalse);
  });

  test('真实发送者同步策略，全员静音默认禁止自行开，授权不等于立即开麦', () async {
    await joinAll();
    final host = controls['host']!;
    final member = controls['a']!;
    expect(member.value.policyKnown, isTrue);
    expect(member.value.canManage, isFalse);
    expect((await host.muteAll()).success, isTrue);
    expect(member.value.allowSelfUnmute, isFalse);
    expect(media['host']!.microphoneOn, isTrue);
    expect(media['a']!.microphoneOn, isFalse);
    expect(media['b']!.microphoneOn, isFalse);
    final denied = await member.setMemberDevice(
      'a',
      GroupControlDevice.microphone,
      true,
    );
    expect(denied.success, isFalse);
    expect(
      member.value.resultsByUserId['a']!.status,
      GroupControlStatus.denied,
    );
    expect((await host.updatePolicy(allowSelfUnmute: true)).success, isTrue);
    expect(media['a']!.microphoneOn, isFalse);
    expect(
      (await member.setMemberDevice(
        'a',
        GroupControlDevice.microphone,
        true,
      )).success,
      isTrue,
    );
    expect((await host.unmuteAll()).success, isTrue);
    expect(media['a']!.microphoneOn, isTrue);
    expect(media['b']!.microphoneOn, isFalse);
  });

  test('伪造主持、非目标、旧session、乱序和重复命令不能重复执行设备', () async {
    await joinAll();
    final host = controls['host']!;
    await host.muteAll();
    final packet = network.sent
        .lastWhere(
          (entry) =>
              entry.$1 == 'host' &&
              entry.$2.kind == GroupControlMessageKind.command &&
              entry.$2.targetUserId == 'a',
        )
        .$2;
    final before = media['a']!.operations.length;
    network.deliver('b', packet);
    network.deliver('host', packet);
    for (final changes in <Map<String, Object?>>[
      {
        'commandId': 'wrong-session',
        'targetSessionId': 'old-session',
        'revision': 2,
      },
      {'commandId': 'wrong-user', 'targetUserId': 'b', 'revision': 2},
      {'commandId': 'wrong-group', 'groupId': 'other-group', 'revision': 2},
      {'commandId': 'old-version', 'revision': 0},
      {'commandId': 'expired', 'expiresAtMs': 1, 'revision': 2},
    ]) {
      network.deliverTo('a', 'host', withPayload(packet, changes));
    }
    await flush();
    expect(media['a']!.operations.length, before);
    expect(media['a']!.microphoneOn, isFalse);
  });

  test('旧session命令不能影响重入，新session按当前策略重置个人静音', () async {
    await joinAll();
    final host = controls['host']!;
    await host.setMemberDevice('a', GroupControlDevice.microphone, false);
    final old = network.sent
        .lastWhere(
          (e) =>
              e.$1 == 'host' &&
              e.$2.kind == GroupControlMessageKind.peerCommand &&
              e.$2.targetUserId == 'a',
        )
        .$2;
    controls.remove('a')!.dispose();
    host.updateMembers(['host', 'b']);
    host.updateMembers(['host', 'a', 'b']);
    final rejoined = create('a');
    await rejoined.start();
    await flush();
    expect(rejoined.sessionId, isNot(old.targetSessionId));
    expect(media['a']!.microphoneOn, isTrue);
    network.deliver('host', old);
    await flush();
    expect(media['a']!.microphoneOn, isTrue);
    await host.muteAll();
    controls.remove('a')!.dispose();
    host.updateMembers(['host', 'b']);
    host.updateMembers(['host', 'a', 'b']);
    final mutedMember = create('a');
    await mutedMember.start();
    await flush();
    expect(media['a']!.microphoneOn, isFalse);
    expect(mutedMember.value.canOpenMicrophone, isFalse);
    mutedMember.updateMembers(['a', 'b']);
    expect(mutedMember.value.policyKnown, isFalse);
    expect(mutedMember.value.canOpenMicrophone, isFalse);
  });

  test('主持交接使用可信管理员，原主持重入不能恢复旧权限', () async {
    await joinAll();
    network.admins = {'b'};
    final host = controls['host']!;
    expect((await host.prepareLeave()).success, isTrue);
    expect(controls.values.every((c) => c.value.hostId == 'b'), isTrue);
    expect(controls['b']!.value.canManage, isTrue);
    expect((await host.muteAll()).success, isFalse);
    controls.remove('host')!.dispose();
    for (final controller in controls.values) {
      controller.updateMembers(['a', 'b']);
    }
    for (final controller in controls.values) {
      controller.updateMembers(['a', 'b', 'host']);
    }
    final rejoined = create('host', trustedHost: 'b', epoch: 1);
    await rejoined.start();
    await flush();
    expect(rejoined.value.policyKnown, isTrue);
    expect(rejoined.value.canManage, isFalse);
    expect(rejoined.value.hostId, 'b');
  });

  test('首次主持固定截止，晚加入和交接继承同一一小时窗口', () async {
    final host = create('host');
    await host.start();
    final connectedAt = host.value.connectedAtMs!;
    final deadline = host.value.deadlineMs!;
    expect(deadline - connectedAt, 3600000);
    clock = clock.add(const Duration(minutes: 30));
    final late = create('a');
    await late.start();
    await flush();
    expect(late.value.connectedAtMs, connectedAt);
    expect(late.value.deadlineMs, deadline);
    clock = clock.add(const Duration(minutes: 20));
    final successor = create('b');
    await successor.start();
    await flush();
    network.admins = {'b'};
    expect((await host.prepareLeave()).success, isTrue);
    expect(successor.value.hostId, 'b');
    expect(successor.value.connectedAtMs, connectedAt);
    expect(successor.value.deadlineMs, deadline);
    expect(late.value.deadlineMs, deadline);
  });

  test('旧鸿蒙发送秒级接通时间，安卓接通后到真实截止才挂断', () async {
    const connectedAtSeconds = 1795096869;
    const connectedAtMs = connectedAtSeconds * 1000;
    clock = DateTime.fromMillisecondsSinceEpoch(connectedAtMs + 82);
    await create('host', connectedAtMs: connectedAtSeconds).start();
    final android = create('a');
    await android.start();
    await flush();
    expect(android.value.policyKnown, isTrue);
    expect(android.value.connectedAtMs, connectedAtMs);
    expect(android.value.deadlineMs, connectedAtMs + 3600000);

    var hangups = 0;
    final limit = CallDurationLimit(
      onLimit: () async => hangups++,
      now: () => clock,
    );
    Future<void> checkDeadline() => limit.update(
      callId: android.callId,
      seconds: 0,
      connected: true,
      deadlineMs: android.value.deadlineMs,
    );
    await checkDeadline();
    expect(hangups, 0);
    clock = DateTime.fromMillisecondsSinceEpoch(android.value.deadlineMs!);
    await checkDeadline();
    expect(hangups, 1);
  });

  test('丢失ACK和系统权限拒绝均不是成功，真实发送成功不提前更新结果', () async {
    await joinAll();
    network.dropAckFrom = 'a';
    final result = await controls['host']!.setMemberDevice(
      'a',
      GroupControlDevice.microphone,
      false,
    );
    expect(result.outcomes['a']!.status, GroupControlStatus.timeout);
    expect(media['a']!.microphoneOn, isFalse);
    network.dropAckFrom = null;
    media['a']!.denyOpen = true;
    final denied = await controls['host']!.setMemberDevice(
      'a',
      GroupControlDevice.microphone,
      true,
    );
    expect(denied.outcomes['a']!.status, GroupControlStatus.failed);
    expect(denied.success, isFalse);
  });

  test('未同步时麦克风和摄像头可自行开启，只有麦克风自动开启', () async {
    final member = create('a');
    await member.start();
    await flush();
    expect(member.value.policyKnown, isFalse);
    expect(member.value.microphoneOn, isTrue);
    expect(member.value.canManage, isFalse);
    expect(member.value.canOpenCamera, isTrue);
    expect(member.value.cameraOn, isFalse);
    expect(
      (await member.setSelfDevice(
        GroupControlDevice.microphone,
        false,
      )).success,
      isTrue,
    );
    final pending = Completer<void>();
    media['a']!.delay = pending;
    final open = member.setSelfDevice(GroupControlDevice.microphone, true);
    await Future<void>.delayed(Duration.zero);
    expect(member.value.pendingByUserId['a'], {GroupControlDevice.microphone});
    pending.complete();
    expect((await open).success, isTrue);
    expect(member.value.microphoneOn, isTrue);
    expect(member.value.pendingByUserId, isEmpty);
  });

  test('摄像头等待期间可独立控制麦克风，短操作完成不清除另一设备进度', () async {
    await joinAll();
    final host = controls['host']!;
    final cameraGate = Completer<void>();
    media['host']!.cameraDelay = cameraGate;
    final camera = host.setSelfDevice(GroupControlDevice.camera, true);
    await flush();
    expect(
      host.value.isDevicePending('host', GroupControlDevice.camera),
      isTrue,
    );
    expect(
      host.value.isDevicePending('host', GroupControlDevice.microphone),
      isFalse,
    );
    final microphone = await host.setSelfDevice(
      GroupControlDevice.microphone,
      false,
    );
    expect(microphone.success, isTrue);
    expect(
      host.value.isDevicePending('host', GroupControlDevice.camera),
      isTrue,
    );
    expect(
      host
          .value
          .resultsByDevice[('host', GroupControlDevice.microphone)]
          ?.success,
      isTrue,
    );
    cameraGate.complete();
    expect((await camera).success, isTrue);
    expect(host.value.pendingByUserId, isEmpty);
  });

  test('ACK 版本不符不能完成等待，成功 ACK 设备不一致仍显示未确认', () async {
    await joinAll();
    network.dropAckFrom = 'a';
    final pending = controls['host']!.setMemberDevice(
      'a',
      GroupControlDevice.microphone,
      false,
    );
    await flush();
    final ack = network.sent.lastWhere((entry) => entry.$1 == 'a').$2;
    network.deliverTo(
      'host',
      'a',
      withPayload(ack, {'revision': ack.version + 1}),
    );
    await flush();
    expect(controls['host']!.value.pendingByUserId.containsKey('a'), isTrue);
    network.deliverTo('host', 'a', withPayload(ack, {'deviceState': 'on'}));
    expect(
      (await pending).outcomes['a']!.status,
      GroupControlStatus.unconfirmed,
    );
  });

  test('重复全员命令合并，完成后允许再次执行', () async {
    await joinAll();
    final blocked = Completer<void>();
    media['a']!.delay = blocked;
    final host = controls['host']!;
    final first = host.muteAll();
    final repeated = host.muteAll();
    await flush();
    expect(
      network.sent
          .where(
            (entry) =>
                entry.$1 == 'host' &&
                entry.$2.kind == GroupControlMessageKind.command &&
                entry.$2.targetUserId == 'a',
          )
          .length,
      1,
    );
    blocked.complete();
    expect((await first).success, isTrue);
    expect(identical(await first, await repeated), isTrue);
    media['a']!.delay = null;
    expect((await host.unmuteAll()).success, isTrue);
    expect((await host.muteAll()).success, isTrue);
  });

  test('开启须本人确认，拒绝、等待和确认分别反映真实执行结果', () async {
    await joinAll();
    final host = controls['host']!;
    final member = media['a']!;
    await host.setMemberDevice('a', GroupControlDevice.camera, false);
    final decision = Completer<bool>();
    confirmations['a'] = (_) => decision.future;
    final open = host.setMemberDevice('a', GroupControlDevice.camera, true);
    await flush();
    expect(member.cameraOn, isFalse);
    expect(host.value.isDevicePending('a', GroupControlDevice.camera), isTrue);
    decision.complete(false);
    expect((await open).outcomes['a']!.status, GroupControlStatus.denied);
    expect(member.cameraOn, isFalse);

    confirmations['a'] = (_) async => true;
    expect(
      (await host.setMemberDevice(
        'a',
        GroupControlDevice.camera,
        true,
      )).success,
      isTrue,
    );
    expect(member.cameraOn, isTrue);
  });

  test('释放全员静音保留原有开麦限制，恢复权限仍保持关麦', () async {
    await joinAll();
    final host = controls['host']!;
    final member = controls['a']!;
    expect((await host.updatePolicy(allowSelfUnmute: false)).success, isTrue);
    expect((await host.muteAll()).success, isTrue);
    expect((await host.unmuteAll()).success, isTrue);
    expect(member.value.allowSelfUnmute, isFalse);
    expect((await host.updatePolicy(allowSelfUnmute: true)).success, isTrue);
    expect(member.value.allowSelfUnmute, isTrue);
    expect(media['a']!.microphoneOn, isFalse);
  });

  test('收到更高版本的同设备禁止后，迟到的本人确认不能开启', () async {
    await joinAll();
    // 模拟对端仅支持旧版主持命令，保留旧协议的乱序与确认覆盖回归。
    network.legacyUsers.add('a');
    final host = controls['host']!;
    final target = media['a']!;
    await host.setMemberDevice('a', GroupControlDevice.camera, false);
    final dialog = Completer<void>();
    final confirmation = Completer<bool>();
    confirmations['a'] = (_) {
      dialog.complete();
      return confirmation.future;
    };
    final requesting = host.setMemberDevice(
      'a',
      GroupControlDevice.camera,
      true,
    );
    await dialog.future.timeout(const Duration(seconds: 2));
    final packet = network.sent
        .lastWhere(
          (entry) =>
              entry.$1 == 'host' &&
              entry.$2.kind == GroupControlMessageKind.command,
        )
        .$2;
    network.deliverTo(
      'a',
      'host',
      withPayload(packet, {
        'commandId': 'deny-during-confirmation',
        'revision': packet.version + 1,
        'action': 'setAllowed',
        'allowed': false,
      }),
    );
    await flush();
    confirmation.complete(true);
    expect(
      (await requesting).outcomes['a']!.status,
      GroupControlStatus.expired,
    );
    expect(target.cameraOn, isFalse);
  });

  test('摄像头收到较新指令后，未处理的麦克风指令仍可执行', () async {
    await joinAll();
    network.legacyUsers.add('a');
    final host = controls['host']!;
    await host.setMemberDevice('a', GroupControlDevice.camera, false);
    final packet = network.sent
        .lastWhere(
          (entry) =>
              entry.$1 == 'host' &&
              entry.$2.kind == GroupControlMessageKind.command,
        )
        .$2;
    network.deliverTo(
      'a',
      'host',
      withPayload(packet, {
        'commandId': 'camera-newer',
        'revision': packet.version + 2,
      }),
    );
    network.deliverTo(
      'a',
      'host',
      withPayload(packet, {
        'commandId': 'microphone-earlier',
        'device': 'microphone',
        'revision': packet.version + 1,
      }),
    );
    await flush();
    expect(media['a']!.cameraOn, isFalse);
    expect(media['a']!.microphoneOn, isFalse);
  });

  test('鸿蒙多人语音主叫恢复摄像头后等待原生快照再更新按钮', () async {
    const channel = MethodChannel('test/harmony_audio_host');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final native = HarmonyGroupControlMedia(
      presentationId: 'native-view',
      callId: 'call',
      channel: channel,
    )..update(microphone: true, camera: true);
    final lifecycle = GroupControlLifecycle.harmony(ActionGuard());
    final actions = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'harmonyPresentationGroupDevice');
      final args = call.arguments as Map;
      expect(args['id'], 'native-view');
      expect(args['callId'], 'call');
      expect(args['device'], 'camera');
      actions.add(args['enabled']);
      return true;
    });
    addTearDown(() {
      lifecycle.clear(clearAuthority: true);
      native.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    });

    lifecycle.setTransport(network.transport('host'));
    lifecycle.updateHarmony(
      callId: 'call',
      selfId: 'host',
      inviterId: 'host',
      groupId: '',
      video: false,
      connectedAtMs: DateTime.now().millisecondsSinceEpoch,
      joinedIds: ['host', 'a'],
      media: native,
      confirm: (_, _) async => true,
      ringingDeviceChoices: {GroupControlDevice.camera: true},
    );
    final host = lifecycle.controller!;
    await flush();
    expect(host.value.cameraOn, isTrue);
    expect(actions, isEmpty);

    native.update(microphone: true, camera: false);
    await flush();
    expect(actions, [null, true]);
    expect(host.value.cameraOn, isFalse);
    native.update(microphone: true, camera: true);
    expect(host.value.cameraOn, isTrue);
    final close = host.setSelfDevice(GroupControlDevice.camera, false);
    await flush();
    expect(actions, [null, true, false]);
    native.update(microphone: true, camera: false);
    expect((await close).success, isTrue);
    expect(host.value.cameraOn, isFalse);
  });

  test('鸿蒙接收共用主持策略，设备快照确认后才回执', () async {
    const channel = MethodChannel('test/harmony_group_control');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final native = HarmonyGroupControlMedia(
      presentationId: 'native-view',
      callId: 'call',
      channel: channel,
    );
    final lifecycle = GroupControlLifecycle.harmony(ActionGuard());
    addTearDown(() {
      lifecycle.clear(clearAuthority: true);
      native.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    });

    clock = DateTime.now();
    final host = create('host');
    await host.start();
    final permissions = <GroupControlDevice>[];
    final requests = <GroupControlDevice>[];
    final actions = <(GroupControlDevice, bool)>[];
    var holdCameraClose = false;
    var consent = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'harmonyPresentationGroupDevice');
      final args = call.arguments as Map;
      expect(args['id'], 'native-view');
      expect(args['callId'], 'call');
      final device = GroupControlDevice.values.byName(args['device'] as String);
      final enabled = args['enabled'] as bool?;
      if (enabled == null) {
        permissions.add(device);
      } else {
        actions.add((device, enabled));
        if (!holdCameraClose ||
            device != GroupControlDevice.camera ||
            enabled) {
          native.update(
            microphone: device == GroupControlDevice.microphone
                ? enabled
                : native.microphoneOn,
            camera: device == GroupControlDevice.camera
                ? enabled
                : native.cameraOn,
          );
        }
      }
      return true;
    });

    lifecycle.setTransport(network.transport('a'));
    lifecycle.updateHarmony(
      callId: 'call',
      selfId: 'a',
      inviterId: 'host',
      groupId: 'group',
      video: true,
      connectedAtMs: 0,
      joinedIds: ['host', 'a'],
      media: native,
      confirm: (device, _) async {
        requests.add(device);
        return consent;
      },
    );
    expect(lifecycle.controller!.value.canOpenMicrophone, isTrue);
    await flush();
    expect(lifecycle.controller!.value.policyKnown, isTrue);
    expect(native.microphoneOn, isTrue);
    expect(native.cameraOn, isTrue);

    holdCameraClose = true;
    final closeCamera = host.setMemberDevice(
      'a',
      GroupControlDevice.camera,
      false,
    );
    await flush();
    expect(actions.last, (GroupControlDevice.camera, false));
    expect(native.cameraOn, isTrue);
    expect(
      network.sent.where(
        (entry) =>
            entry.$1 == 'a' && entry.$2.kind == GroupControlMessageKind.ack,
      ),
      isEmpty,
    );
    native.update(microphone: true, camera: false);
    expect((await closeCamera).outcomes['a']?.success, isTrue);

    consent = false;
    permissions.clear();
    final denied = await host.setMemberDevice(
      'a',
      GroupControlDevice.camera,
      true,
    );
    expect(denied.outcomes['a']?.status, GroupControlStatus.denied);
    expect(native.cameraOn, isFalse);
    expect(permissions, isEmpty);

    final closeMic = await host.setMemberDevice(
      'a',
      GroupControlDevice.microphone,
      false,
    );
    expect(closeMic.outcomes['a']?.success, isTrue);
    consent = true;
    final openMic = await host.setMemberDevice(
      'a',
      GroupControlDevice.microphone,
      true,
    );
    expect(openMic.outcomes['a']?.success, isTrue);
    final openCamera = await host.setMemberDevice(
      'a',
      GroupControlDevice.camera,
      true,
    );
    expect(openCamera.outcomes['a']?.success, isTrue);
    expect(requests, [
      GroupControlDevice.camera,
      GroupControlDevice.microphone,
      GroupControlDevice.camera,
    ]);
    expect(native.microphoneOn && native.cameraOn, isTrue);
  });

  test('协议生成器只接受 OA v1 外层和各消息类型的严格字段', () {
    expect(
      GroupControlMessage.decode('{"protocol":"zd.group-call.control.v1"}'),
      isNull,
    );
    const packet = GroupControlMessage(
      kind: GroupControlMessageKind.command,
      callId: 'call',
      groupId: 'group',
      commandId: 'id',
      senderSessionId: 's',
      targetUserId: 'member',
      targetSessionId: 'member-session',
      version: 0,
      hostEpoch: 0,
      expiresAtMs: 123,
      device: GroupControlDevice.microphone,
      action: GroupControlAction.close,
    );
    final wire = packet.toJson();
    expect(wire.keys, unorderedEquals(['businessID', 'version', 'payload']));
    expect(wire['businessID'], 'oa_group_call_control');
    expect(wire['payload']['revision'], 0);
    expect(
      GroupControlMessage.decode(jsonEncode(wire))?.action,
      GroupControlAction.close,
    );
    expect(
      GroupControlMessage.decode(jsonEncode({...wire, 'version': 2})),
      isNull,
    );
    for (final changes in <Map<String, Object?>>[
      {'revision': '1'},
      {'revision': 1.5},
      {'revision': 9007199254740992},
      {'unknown': true},
      {'callId': ''},
      {'device': null},
      {'allowed': true},
      {'action': 'setAllowed'},
    ]) {
      expect(GroupControlMessage.decode(withPayload(packet, changes)), isNull);
    }
  });
}

class _Media extends ChangeNotifier implements GroupControlMedia {
  bool microphone = false, camera = false, denyOpen = false;
  Completer<void>? delay, cameraDelay;
  final List<(GroupControlDevice, bool)> operations = [];
  @override
  Listenable get changes => this;
  @override
  bool get microphoneOn => microphone;
  @override
  bool get cameraOn => camera;

  /// 模拟设备已接通后迟到的本机采集状态通知。
  void reportCamera(bool enabled) {
    camera = enabled;
    notifyListeners();
  }

  @override
  Future<GroupControlOutcome> setDevice(
    GroupControlDevice device,
    bool enabled, {
    required bool Function() isCurrent,
  }) async {
    final blocked = device == GroupControlDevice.camera
        ? cameraDelay ?? delay
        : delay;
    if (blocked != null) await blocked.future;
    if (!isCurrent()) {
      return const GroupControlOutcome(GroupControlStatus.expired);
    }
    operations.add((device, enabled));
    if (enabled && denyOpen) {
      return const GroupControlOutcome(GroupControlStatus.failed);
    }
    if (device == GroupControlDevice.microphone) {
      microphone = enabled;
    } else {
      camera = enabled;
    }
    notifyListeners();
    return GroupControlOutcome(
      GroupControlStatus.success,
      microphoneOn: microphone,
      cameraOn: camera,
    );
  }
}

/// 模拟在线定向投递，可单独模拟旧端忽略新握手及真实回执丢失。
class _Network {
  /// 按账号区分各端的消息流。
  final Map<String, StreamController<GroupControlInbound>> streams = {};

  /// 按发送顺序保存消息，验证无重复转发和失效回执。
  final List<(String, GroupControlMessage)> sent = [];

  /// 模拟主持交接可选的管理员名单。
  Set<String> admins = {};

  /// 指定丢弃哪个账号的回执，保留实际设备操作。
  String? dropAckFrom;

  /// 未升级的接收端只识别旧版消息类型。
  final legacyUsers = <String>{};
  _Transport transport(String id) => _Transport(this, id);
  void deliver(String sender, GroupControlMessage packet) =>
      deliverTo(packet.targetUserId, sender, jsonEncode(packet.toJson()));
  void deliverTo(String target, String sender, String payload) =>
      streams[target]?.add(
        GroupControlInbound(senderId: sender, payload: payload),
      );
  Future<void> dispose() async {
    for (final stream in streams.values) {
      await stream.close();
    }
  }
}

/// 模拟已登录账号的在线私发通道，按接收端能力和回执丢失配置投递。
class _Transport implements GroupControlTransport {
  _Transport(this.network, this.self) {
    network.streams.putIfAbsent(
      self,
      () => StreamController.broadcast(sync: true),
    );
  }
  final _Network network;
  final String self;
  @override
  Stream<GroupControlInbound> get messages => network.streams[self]!.stream;
  @override
  Future<Set<String>> loadAdministrators(
    String groupId,
    List<String> memberIds,
  ) async => network.admins;
  @override
  Future<void> send(String targetUserId, String payload) async {
    final packet = GroupControlMessage.decode(payload)!;
    network.sent.add((self, packet));
    if (packet.kind == GroupControlMessageKind.peerHello &&
        network.legacyUsers.contains(targetUserId)) {
      return;
    }
    if (network.dropAckFrom == self &&
        packet.kind == GroupControlMessageKind.ack) {
      return;
    }
    network.deliverTo(targetUserId, self, payload);
  }
}

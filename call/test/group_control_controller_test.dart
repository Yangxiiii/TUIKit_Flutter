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

  /// 为同场每次入会创建独立控制器，可分别指定各端当时已收到的在席名单。
  GroupControlController create(
    String id, {
    String? trustedHost,
    String groupId = 'group',
    List<String> members = const ['host', 'a', 'b'],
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
    // 会控只接受 SDK 确认的在席成员，不能因收到握手消息放宽名单。
    controller.updateMembers(members);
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

  /// 真实计时用例清空异步队列，模拟计时用例只推进当前帧以保留超时边界。
  Future<void> joinAll([WidgetTester? tester]) async {
    for (final id in ['host', 'a', 'b']) {
      await create(id).start();
    }
    if (tester == null) {
      await flush();
    } else {
      await tester.pump();
    }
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

  // 逐人操作必须经过目标分配序号，任何阶段均不能向主持转发。
  const peerExchange = [
    GroupControlMessageKind.peerHello,
    GroupControlMessageKind.peerReady,
    GroupControlMessageKind.peerCommand,
    GroupControlMessageKind.ack,
  ];

  for (final group in ['group', '']) {
    test('未同步策略且原发起人不在场，成员直接互控并保留开启确认，群标识=$group', () async {
      final a = create('a', groupId: group, members: ['a', 'b']);
      final b = create('b', groupId: group, members: ['a', 'b']);
      await a.start();
      await b.start();
      await flush();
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
      // 拒绝后重试必须重新向目标申请序号，不能重用上一次的操作许可。
      expect(network.sent.map((e) => e.$2.kind), [
        for (var i = 0; i < 3; i++) ...peerExchange,
      ]);
      final commands = network.sent
          .map((e) => e.$2)
          .where((m) => m.kind == GroupControlMessageKind.peerCommand)
          .toList();
      final denied = commands[1];
      final retried = commands[2];
      expect(retried.commandId, isNot(denied.commandId));
      expect(retried.version, greaterThan(denied.version));
      expect(retried.senderSessionId, b.sessionId);
      expect(retried.targetSessionId, a.sessionId);
      expect(retried.hostEpoch, 0);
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
    expect(network.sent.map((e) => e.$2.kind), peerExchange);
    expect(network.sent.any((e) => e.$2.targetUserId == 'host'), isFalse);
  });

  test('入会和成员变化不广播逐人身份，首次点击直接向目标握手', () async {
    final a = create('a', members: ['a']);
    final b = create('b', members: ['a', 'b']);
    await a.start();
    await b.start();
    a.updateMembers(['a', 'b']);
    a.updateMembers(['b', 'a']);
    await flush();
    // 入会的主持策略同步独立保留，逐人通道不能靠名单事件提前交换身份。
    expect(
      network.sent.every((e) => e.$2.kind == GroupControlMessageKind.hello),
      isTrue,
    );
    expect(a.value.policyKnown || b.value.policyKnown, isFalse);
    network.sent.clear();
    final result = await a.setMemberDevice(
      'b',
      GroupControlDevice.microphone,
      false,
    );
    expect(result.success, isTrue);
    expect(network.sent.map((e) => e.$2.kind), peerExchange);
    final [hello, ready, command, ack] = network.sent.map((e) => e.$2).toList();
    expect(hello.targetSessionId, isEmpty);
    expect(hello.version, 0);
    expect(ready.senderSessionId, b.sessionId);
    expect(ready.targetSessionId, a.sessionId);
    expect(ready.version, greaterThan(0));
    expect(command.targetSessionId, b.sessionId);
    expect(command.version, ready.version);
    expect(ack.version, ready.version);
    expect(
      network.sent.every((e) => e.$2.commandId == hello.commandId),
      isTrue,
    );
  });

  testWidgets('主持在场也只等目标五秒，未收到有效握手仅返回会控失败且迟到不补发', (tester) async {
    await joinAll(tester);
    final a = controls['a']!;
    const mic = GroupControlDevice.microphone;
    expect(a.value.policyKnown, isTrue);
    network.sent.clear();
    network.dropReadyFrom = 'b';
    final result = a.setMemberDevice('b', mic, false);
    await tester.pump();
    final hello = network.sent.first.$2;
    final ready = network.sent.last.$2;
    expect(hello.expiresAtMs, clock.millisecondsSinceEpoch + 5000);
    expect(ready.expiresAtMs, clock.millisecondsSinceEpoch + 5000);
    // 伪造发送人、错误场次、错误设备或旧入会的回复，均不能提前结束握手。
    network.deliver('host', ready);
    for (final change in <Map<String, Object?>>[
      {'device': 'camera'},
      {'callId': 'other'},
      {'groupId': ''},
      {'targetSessionId': 'old'},
      {'commandId': 'other'},
      {'expiresAtMs': clock.millisecondsSinceEpoch},
    ]) {
      network.deliverTo('a', 'b', withPayload(ready, change));
    }
    const almost = Duration(milliseconds: 4900);
    clock = clock.add(almost);
    await tester.pump(almost);
    expect(a.value.isDevicePending('b', mic), isTrue);
    expect(media['b']!.microphoneOn, isTrue);
    // 握手限时独立于测试中 200 毫秒的设备回执等待时间。
    const rest = Duration(milliseconds: 100);
    clock = clock.add(rest);
    await tester.pump(rest);
    expect(a.value.pendingByUserId, isEmpty);
    final failure = (await result).outcomes['b']!;
    expect(failure.status, GroupControlStatus.failed);
    expect(failure.error, '会控失败');
    expect(a.value.resultsByDevice[('b', mic)]?.error, '会控失败');
    network.deliver('b', ready);
    await tester.pump();
    expect(network.sent.map((e) => e.$2.kind), peerExchange.take(2));
    expect(network.sent.any((e) => e.$2.targetUserId == 'host'), isFalse);
    expect(media['b']!.microphoneOn, isTrue);
    network.dropReadyFrom = null;
    expect((await a.setMemberDevice('b', mic, false)).success, isTrue);
    expect(media['b']!.microphoneOn, isFalse);
  });

  testWidgets('握手在 4.9 秒收到回复时仍执行，重复握手沿用同一序号且只执行一次', (tester) async {
    await joinAll(tester);
    final a = controls['a']!;
    const mic = GroupControlDevice.microphone;
    network.dropReadyFrom = 'b';
    network.sent.clear();
    final pending = a.setMemberDevice('b', mic, false);
    await tester.pump();
    final ready = network.sent.last.$2;
    // 同一请求重复投递时，后发的回复不能使首份回复失效。
    network.deliver('a', network.sent.first.$2);
    await tester.pump();
    final repeated = network.sent.last.$2;
    expect(repeated.version, ready.version);
    expect(repeated.commandId, ready.commandId);
    const delay = Duration(milliseconds: 4900);
    clock = clock.add(delay);
    await tester.pump(delay);
    expect(a.value.isDevicePending('b', mic), isTrue);
    expect(media['b']!.microphoneOn, isTrue);
    // 原请求对应的两份回复同时到达，实际指令重新计算回执期限。
    network.deliver('b', ready);
    network.deliver('b', repeated);
    await tester.pump();
    expect((await pending).success, isTrue);
    expect(network.sent.map((e) => e.$2.kind), [
      ...peerExchange.take(2),
      GroupControlMessageKind.peerReady,
      ...peerExchange.skip(2),
    ]);
    final command = network.sent[3].$2;
    expect(command.expiresAtMs, clock.millisecondsSinceEpoch + 200);
    expect(media['b']!.microphoneOn, isFalse);
    expect(a.value.pendingByUserId, isEmpty);
  });

  test('直连回执丢失不转发，重复和跨场次指令均不再操作设备', () async {
    await joinAll();
    network.dropAckFrom = 'b';
    network.sent.clear();
    final result = await controls['a']!.setMemberDevice(
      'b',
      GroupControlDevice.microphone,
      false,
    );
    expect(result.outcomes['b']?.status, GroupControlStatus.timeout);
    expect(result.outcomes['b']?.error, '未收到设备确认');
    expect(network.sent.map((e) => e.$2.kind), peerExchange);
    final command = network.sent
        .singleWhere((e) => e.$2.kind == GroupControlMessageKind.peerCommand)
        .$2;
    final count = media['b']!.operations.length;
    network.deliver('a', command);
    network.deliver('host', command);
    for (final change in <Map<String, Object?>>[
      {'callId': 'other'},
      {'groupId': ''},
      {'revision': command.version},
      {'targetSessionId': 'stale'},
      {'senderSessionId': 'stale'},
      {'expiresAtMs': 1},
    ]) {
      // 使用新标识避免只命中回执缓存，分别验证场次、入会、有效期和序号边界。
      network.deliverTo(
        'b',
        'a',
        withPayload(command, {
          'commandId': 'invalid-${change.keys.first}',
          'revision': command.version + 1,
          ...change,
        }),
      );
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

  test('握手期间目标离场再入，旧回复不能控制新一轮设备', () async {
    await joinAll();
    final a = controls['a']!;
    const mic = GroupControlDevice.microphone;
    network.dropReadyFrom = 'b';
    network.sent.clear();
    final pending = a.setMemberDevice('b', mic, false);
    await flush();
    final previous = network.sent.last.$2;
    expect(a.value.isDevicePending('b', mic), isTrue);
    controls.remove('b')!.dispose();
    a.updateMembers(['host', 'a']);
    a.updateMembers(['host', 'a', 'b']);
    expect((await pending).outcomes['b']?.status, GroupControlStatus.expired);
    expect(a.value.pendingByUserId, isEmpty);
    expect(network.sent.map((e) => e.$2.kind), peerExchange.take(2));
    // 同账号重新接通，只接受新一轮请求与入会标识匹配的回包。
    final replacement = create('b');
    await replacement.start();
    await flush();
    network.sent.clear();
    final retry = a.setMemberDevice('b', mic, false);
    await flush();
    final ready = network.sent.last.$2;
    expect(ready.commandId, isNot(previous.commandId));
    expect(ready.senderSessionId, replacement.sessionId);
    network.deliver('b', previous);
    await flush();
    expect(network.sent.map((e) => e.$2.kind), peerExchange.take(2));
    expect(media['b']!.microphoneOn, isTrue);
    network.deliver('b', ready);
    expect((await retry).success, isTrue);
    expect(network.sent.map((e) => e.$2.kind), peerExchange);
    expect(media['b']!.microphoneOn, isFalse);
  });

  test('漏掉对方离场时再次点击按新入会握手，旧指令不能影响重入设备', () async {
    await joinAll();
    final a = controls['a']!;
    const mic = GroupControlDevice.microphone;
    expect((await a.setMemberDevice('b', mic, false)).success, isTrue);
    final previous = network.sent
        .singleWhere((e) => e.$2.kind == GroupControlMessageKind.peerCommand)
        .$2;
    // 原账号换设备重新接通，操作方一直保留原名单，不能依赖成员变更来刷新身份。
    controls.remove('b')!.dispose();
    final replacement = create('b');
    await replacement.start();
    await flush();
    expect(replacement.sessionId, isNot(previous.targetSessionId));
    network.deliver('a', previous);
    await flush();
    expect(media['b']!.microphoneOn, isTrue);
    network.sent.clear();
    expect((await a.setMemberDevice('b', mic, false)).success, isTrue);
    expect(network.sent.map((e) => e.$2.kind), peerExchange);
    expect(network.sent[2].$2.targetSessionId, replacement.sessionId);
    expect(
      (await replacement.setMemberDevice('a', mic, false)).success,
      isTrue,
    );
    expect(media['b']!.microphoneOn, isFalse);
    expect(media['a']!.microphoneOn, isFalse);
  });

  testWidgets('实际指令投递失败不重试或转发，释放等待后允许重新操作', (tester) async {
    await joinAll(tester);
    final a = controls['a']!;
    const mic = GroupControlDevice.microphone;
    network.sent.clear();
    network.failedCommandTarget = 'b';
    final result = await a.setMemberDevice('b', mic, false);
    expect(result.outcomes['b']?.status, GroupControlStatus.failed);
    expect(
      a.value.resultsByDevice[('b', mic)]?.status,
      GroupControlStatus.failed,
    );
    expect(a.value.pendingByUserId, isEmpty);
    // IM 恢复后继续等待完整握手周期，不能在后台重投先前失败的指令。
    network.failedCommandTarget = null;
    const delay = Duration(seconds: 5);
    clock = clock.add(delay);
    await tester.pump(delay);
    expect(network.sent.map((e) => e.$2.kind), peerExchange.take(3));
    expect(network.sent.any((e) => e.$2.targetUserId == 'host'), isFalse);
    expect(media['b']!.microphoneOn, isTrue);
    network.sent.clear();
    expect((await a.setMemberDevice('b', mic, false)).success, isTrue);
    expect(network.sent.map((e) => e.$2.kind), peerExchange);
    expect(media['b']!.microphoneOn, isFalse);
  });

  test('目标分配的序号按设备生效，同设备的迟到指令不能覆盖另一成员的新操作', () async {
    await joinAll();
    final a = controls['a']!;
    final host = controls['host']!;
    const camera = GroupControlDevice.camera;
    const mic = GroupControlDevice.microphone;
    expect((await controls['b']!.setSelfDevice(camera, false)).success, isTrue);
    network.dropReadyFrom = 'b';
    network.sent.clear();
    // 由同一目标依次签发两种设备的操作序号，先交付最新的摄像头回复。
    final closing = a.setMemberDevice('b', camera, false);
    await flush();
    final earlier = a.setMemberDevice('b', mic, false);
    await flush();
    final opening = host.setMemberDevice('b', camera, true);
    await flush();
    final replies = network.sent
        .map((entry) => entry.$2)
        .where((packet) => packet.kind == GroupControlMessageKind.peerReady)
        .toList();
    expect(replies, hasLength(3));
    expect(replies[0].version, lessThan(replies[1].version));
    expect(replies[1].version, lessThan(replies[2].version));
    var prompts = 0;
    confirmations['b'] = (_) async {
      prompts++;
      return true;
    };
    network.deliver('b', replies[2]);
    expect((await opening).success, isTrue);
    // 麦克风独立完成，先前的摄像头关闭请求迟到也不能覆盖新操作。
    network.deliver('b', replies[1]);
    expect((await earlier).success, isTrue);
    network.deliver('b', replies[0]);
    expect((await closing).success, isFalse);
    expect(prompts, 1);
    expect(media['b']!.microphoneOn, isFalse);
    expect(media['b']!.cameraOn, isTrue);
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

  test('等待回执时目标离场再入，旧身份、指令和回执均不得复用', () async {
    await joinAll();
    final a = controls['a']!;
    const mic = GroupControlDevice.microphone;
    network.dropAckFrom = 'b';
    network.sent.clear();
    final request = a.setMemberDevice('b', mic, false);
    await flush();
    expect(a.value.isDevicePending('b', mic), isTrue);
    final oldCommand = network.sent
        .singleWhere((e) => e.$2.kind == GroupControlMessageKind.peerCommand)
        .$2;
    final oldAck = network.sent.last.$2;
    // 在回执丢失后撤下目标，原请求应立即结束，不能等到新一轮入会。
    controls.remove('b')!.dispose();
    a.updateMembers(['host', 'a']);
    expect(
      (await request).outcomes['b']?.status,
      GroupControlStatus.unavailable,
    );
    expect(a.value.isDevicePending('b', mic), isFalse);
    a.updateMembers(['host', 'a', 'b']);
    final b = create('b');
    await b.start();
    await flush();
    network.deliver('a', oldCommand);
    await flush();
    expect(media['b']!.microphoneOn, isTrue);
    // 当前用户相同，但新请求须绑定新设备返回的身份和同一条命令的回执。
    network.sent.clear();
    final retry = a.setMemberDevice('b', mic, false);
    await flush();
    final command = network.sent
        .singleWhere((e) => e.$2.kind == GroupControlMessageKind.peerCommand)
        .$2;
    final ack = network.sent.last.$2;
    expect(command.targetSessionId, b.sessionId);
    expect(command.targetSessionId, isNot(oldCommand.targetSessionId));
    network.deliver('b', oldAck);
    network.deliverTo(
      'a',
      'b',
      withPayload(ack, {'senderSessionId': oldCommand.targetSessionId}),
    );
    await flush();
    expect(a.value.isDevicePending('b', mic), isTrue);
    network.deliver('b', ack);
    expect((await retry).success, isTrue);
    expect(media['b']!.microphoneOn, isFalse);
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
    final b = create('b', members: ['a', 'b']);
    await b.start();
    await flush();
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

  test('鸿蒙晚到的发起人资料恢复主持策略同步，不重建入会或覆盖设备选择', () async {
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

  test('首次策略请求早于主持端成员事件时重试，随后可控制两个设备', () async {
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

  test('主持挂断按已确认的管理员交接，提交后立即销毁仍沿用原场次和截止时间', () async {
    network.admins = {'b'};
    await joinAll();
    expect(network.adminRequests, [
      ['a', 'b'],
    ]);
    final host = controls['host']!;
    final deadline = host.value.deadlineMs;
    network.sent.clear();
    // 不推进事件循环，确认退场同一帧已投递给全部成员，重复点击不再次交接。
    host.prepareImmediateLeave();
    host.prepareImmediateLeave();
    expect(host.value.canManage, isFalse);
    expect(host.value.policyKnown, isFalse);
    expect(host.value.hostId, 'b');
    expect(network.sent.map((entry) => entry.$2.targetUserId), ['a', 'b']);
    expect(
      network.sent.every(
        (entry) =>
            entry.$2.kind == GroupControlMessageKind.transfer &&
            entry.$2.hostEpoch == 1 &&
            entry.$2.deadlineMs == deadline,
      ),
      isTrue,
    );
    // 模拟本机先收到退出事件，接收端稍后才处理消息。
    controls.remove('host')!.dispose();
    await flush();
    expect(controls['a']!.value.hostId, 'b');
    expect(controls['b']!.value.canManage, isTrue);
    expect(controls['b']!.value.deadlineMs, deadline);
  });

  test('主持挂断不等待在途会控操作和管理员查询，迟到结果不再交接', () async {
    final roles = Completer<Set<String>>();
    network.pendingAdmins = roles;
    await joinAll();
    final host = controls['host']!;
    network.dropAckFrom = 'b';
    final mute = host.muteAll();
    await flush();
    expect(host.value.pendingByUserId.containsKey('b'), isTrue);
    // 会控队列仍在等静音回执，交接直接使用当前可确认的最早加入成员。
    network.sent.clear();
    host.prepareImmediateLeave();
    expect(network.sent.map((entry) => entry.$2.hostId), ['a', 'a']);
    controls.remove('host')!.dispose();
    roles.complete({'b'});
    await mute;
    await flush();
    expect(controls['a']!.value.canManage, isTrue);
    expect(controls['b']!.value.hostId, 'a');
    expect(
      network.sent.where(
        (entry) => entry.$2.kind == GroupControlMessageKind.transfer,
      ),
      hasLength(2),
    );
  });

  test('成员重入不复用旧入会的管理员结果，单个目标投递失败仍通知其余成员', () async {
    final old = Completer<Set<String>>();
    network.pendingAdmins = old;
    await joinAll();
    final host = controls['host']!;
    controls.remove('b')!.dispose();
    host.updateMembers(['host', 'a']);
    host.updateMembers(['host', 'a', 'b']);
    network.pendingAdmins = null;
    await create('b').start();
    await flush();
    // 第二次入会已经确认没有管理员身份，第一次的回包不得覆盖。
    old.complete({'b'});
    await flush();
    expect(network.adminRequests, [
      ['a', 'b'],
      ['b'],
    ]);
    network.sent.clear();
    network.failedTransferTarget = 'a';
    host.prepareImmediateLeave();
    expect(network.sent.map((entry) => entry.$2.hostId), ['a', 'a']);
    await flush();
    expect(controls['b']!.value.hostId, 'a');
  });

  for (final group in ['group', '']) {
    test('只交给已握手的在席成员，无需比较角色时不查询管理员，群标识=$group', () async {
      final host = create('host', groupId: group);
      await host.start();
      host.prepareImmediateLeave();
      expect(host.value.canManage, isTrue);
      final a = create('a', groupId: group);
      await a.start();
      if (group.isEmpty) await create('b', groupId: group).start();
      await flush();
      expect(network.adminRequests, isEmpty);
      network.sent.clear();
      a.prepareImmediateLeave();
      expect(network.sent, isEmpty);
      host.prepareImmediateLeave();
      expect(network.sent.map((entry) => entry.$2.targetUserId),
          ['a', if (group.isEmpty) 'b']);
      await flush();
      expect(a.value.canManage, isTrue);
    });
  }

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
    final ack = network.sent
        .lastWhere(
          (entry) =>
              entry.$1 == 'a' && entry.$2.kind == GroupControlMessageKind.ack,
        )
        .$2;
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

  test('成员请求开启后主持禁止同一设备，迟到的本人确认不能开启', () async {
    await joinAll();
    final host = controls['host']!;
    final target = media['a']!;
    await controls['a']!.setSelfDevice(GroupControlDevice.camera, false);
    final dialog = Completer<void>();
    final confirmation = Completer<bool>();
    confirmations['a'] = (_) {
      dialog.complete();
      return confirmation.future;
    };
    final requesting = controls['b']!.setMemberDevice(
      'a',
      GroupControlDevice.camera,
      true,
    );
    await dialog.future.timeout(const Duration(seconds: 2));
    // 逐人请求不能绕过主持发布的全员策略，即使本人已在确认弹窗中。
    expect((await host.updatePolicy(allowVideo: false)).success, isTrue);
    await flush();
    expect(controls['a']!.value.canOpenCamera, isFalse);
    confirmation.complete(true);
    expect(
      (await requesting).outcomes['a']!.status,
      GroupControlStatus.expired,
    );
    expect(target.cameraOn, isFalse);
  });

  test('主持禁止摄像头正在等待设备关闭时，成员请求开启不能取消关停', () async {
    await joinAll();
    const camera = GroupControlDevice.camera;
    final host = controls['host']!;
    final target = controls['a']!;
    final closing = Completer<void>();
    media['a']!.cameraDelay = closing;
    var prompts = 0;
    confirmations['a'] = (_) async {
      prompts++;
      return true;
    };
    // 先让策略生效，再延迟本机采集的关闭结果，复现两类消息交错到达。
    final policy = host.updatePolicy(allowVideo: false);
    await flush();
    expect(target.value.canOpenCamera, isFalse);
    expect(target.value.isDevicePending('a', camera), isTrue);
    final request = await controls['b']!.setMemberDevice('a', camera, true);
    expect(request.outcomes['a']!.status, GroupControlStatus.denied);
    expect(prompts, 0);
    expect(target.value.isDevicePending('a', camera), isTrue);
    closing.complete();
    expect((await policy).success, isTrue);
    expect(target.value.cameraOn, isFalse);
  });

  test('主持的摄像头指令先到，较早的麦克风指令仍可执行', () async {
    await joinAll();
    final host = controls['host']!;
    // 全员设备策略仍由主持发布，逐设备比较版本，不借用成员互控的序号。
    expect((await host.setAllCameras(false)).success, isTrue);
    final packet = network.sent
        .lastWhere(
          (entry) =>
              entry.$1 == 'host' &&
              entry.$2.targetUserId == 'a' &&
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
      // 握手消息不能携带设备动作，原主持转发协议也不得再进入控制器。
      {'kind': 'peerHello', 'targetSessionId': ''},
      {'kind': 'peerReady', 'revision': 1},
      {'kind': 'memberRequest', 'memberUserId': 'other'},
      {'memberUserId': 'other'},
      {'callId': ''},
      {'device': null},
      {'allowed': true},
      {'action': 'setAllowed'},
    ]) {
      expect(GroupControlMessage.decode(withPayload(packet, changes)), isNull);
    }
  });

  test('握手携带设备和有效期，只有回复能绑定目标入会及正序号', () {
    const hello = GroupControlMessage(
      kind: GroupControlMessageKind.peerHello,
      callId: 'call',
      groupId: '',
      commandId: 'id',
      senderSessionId: 'sender',
      targetUserId: 'member',
      targetSessionId: '',
      version: 0,
      hostEpoch: 0,
      expiresAtMs: 123,
      device: GroupControlDevice.camera,
    );
    expect(GroupControlMessage.decode(jsonEncode(hello.toJson()))?.version, 0);
    final ready = GroupControlMessage.decode(
      withPayload(hello, {
        'kind': 'peerReady',
        'targetSessionId': 'current',
        'revision': 1,
      }),
    );
    expect(ready?.version, 1);
    expect(ready?.targetSessionId, 'current');
    // 两个阶段都不能预先执行动作、夹带主持策略或省略入会身份。
    for (final packet in [hello, ready!]) {
      for (final changes in <Map<String, Object?>>[
        {'senderSessionId': ''},
        {'hostEpoch': 1},
        {'expiresAtMs': 0},
        {'device': null},
        {'action': 'close'},
        {'hostId': 'member'},
        {'status': 'applied'},
        {'revision': packet == hello ? 1 : 0},
        {'targetSessionId': packet == hello ? 'unexpected' : ''},
      ]) {
        expect(
          GroupControlMessage.decode(withPayload(packet, changes)),
          isNull,
        );
      }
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

/// 模拟在线定向投递，分别控制握手回复和真实设备回执的丢失。
class _Network {
  /// 按账号区分各端的消息流。
  final Map<String, StreamController<GroupControlInbound>> streams = {};

  /// 按发送顺序保存消息，用于核对握手与每次操作的指令和回执。
  final List<(String, GroupControlMessage)> sent = [];

  /// 模拟主持交接可选的管理员名单。
  Set<String> admins = {};

  /// 保留每批实际查询的成员，检查重复握手及重入时的查询边界。
  final List<List<String>> adminRequests = [];

  /// 可延后旧会话的管理员查询，复现挂断时网络尚未返回。
  Completer<Set<String>>? pendingAdmins;

  /// 指定交接消息投递失败的目标，其余接收方仍按原流程投递。
  String? failedTransferTarget;

  /// 模拟 IM 明确返回逐人指令发送失败，握手和策略消息仍可投递。
  String? failedCommandTarget;

  /// 指定丢弃哪个账号的回执，保留实际设备操作。
  String? dropAckFrom;

  /// 暂扣指定目标的握手回复，可手动模拟延迟或乱序到达。
  String? dropReadyFrom;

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

/// 模拟已登录账号的在线私发通道，按定向丢包配置投递。
class _Transport implements GroupControlTransport {
  _Transport(this.network, this.self) {
    network.streams.putIfAbsent(
      self,
      () => StreamController.broadcast(sync: true),
    );
  }
  /// 共享的测试网络，只向指定账号的在线消息流投递。
  final _Network network;

  /// 实际发送账号，独立于消息正文，供收件方核对。
  final String self;
  @override
  Stream<GroupControlInbound> get messages => network.streams[self]!.stream;
  @override
  Future<Set<String>> loadAdministrators(
    String groupId,
    List<String> memberIds,
  ) async {
    network.adminRequests.add(memberIds);
    return network.pendingAdmins?.future ?? network.admins;
  }

  @override
  Future<void> send(String targetUserId, String payload) async {
    // 发出时即按正式协议解码并登记，丢包只影响接收端，便于核对实际消息数量。
    final packet = GroupControlMessage.decode(payload)!;
    network.sent.add((self, packet));
    if (packet.kind == GroupControlMessageKind.transfer &&
        targetUserId == network.failedTransferTarget) {
      throw StateError('投递失败');
    }
    if (packet.kind == GroupControlMessageKind.peerCommand &&
        targetUserId == network.failedCommandTarget) {
      throw StateError('逐人指令投递失败');
    }
    if (packet.kind == GroupControlMessageKind.peerReady &&
        network.dropReadyFrom == self) {
      return;
    }
    if (network.dropAckFrom == self &&
        packet.kind == GroupControlMessageKind.ack) {
      return;
    }
    network.deliverTo(targetUserId, self, payload);
  }
}

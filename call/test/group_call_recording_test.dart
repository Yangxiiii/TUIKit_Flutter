import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/manager/group_call_recording.dart';

void main() {
  test('仅 SDK 确认的原发起人可在同一场重入恢复录制和首次接通时间', () async {
    final recording = GroupCallRecording();
    addTearDown(recording.dispose);
    recording.setHandler((_, _, _, _) async => 'record');

    // 初次等待时可用当前 SDK 身份显示预约，空场次不会被记为可重入。
    expect(recording.isInitiator('', 'caller', 'caller'), isTrue);
    recording.rememberInitiator('', 'caller', 'caller');
    expect(recording.isInitiator('', 'caller', ''), isFalse);
    recording.rememberInitiator('untrusted', 'host', 'caller');
    expect(recording.isInitiator('untrusted', 'host', ''), isFalse);

    recording.rememberInitiator('call', 'caller', 'caller');
    recording.rememberInitiator('call', 'caller', 'caller', connectedAtMs: 10);
    await recording.end('call');
    recording.rememberInitiator('call', 'caller', 'caller', connectedAtMs: 20);
    expect(recording.isInitiator('call', 'caller', ''), isTrue);
    expect(recording.isInitiator('call', 'host', ''), isFalse);
    expect(recording.isInitiator('other', 'caller', ''), isFalse);
    expect(recording.firstConnectedAtMs('call', 'caller'), 10);
    expect(recording.firstConnectedAtMs('call', 'host'), isNull);

    recording.setHandler(null);
    expect(recording.isInitiator('call', 'caller', ''), isFalse);
    expect(recording.firstConnectedAtMs('call', 'caller'), isNull);
  });

  test('没有 SDK 通话 ID 时可预约，接通后用真实标识从零秒录制', () async {
    final connectedAt = DateTime.utc(2026, 11, 18);
    var now = connectedAt.subtract(const Duration(seconds: 20));
    final recording = GroupCallRecording(now: () => now);
    addTearDown(recording.dispose);
    final started = Completer<String>();
    final requests = <(String, int, String?, String?)>[];
    recording.setHandler((callId, seconds, id, roomId) async {
      requests.add((callId, seconds, id, roomId));
      return id ?? await started.future;
    });
    Future<bool> schedule(String callId) =>
        recording.toggle(callId: callId, roomId: '', connectedAtMs: null);
    Future<void> connect(String callId, [String roomId = 'sdk-room']) =>
        recording.startScheduled(
          callId: callId,
          roomId: roomId,
          connectedAtMs: connectedAt.millisecondsSinceEpoch,
        );

    await schedule('cancelled');
    await schedule('cancelled');
    await connect('cancelled');
    await schedule('unanswered');
    await recording.end('unanswered');
    await connect('unanswered');

    const reservationKey = 'flutter:1';
    expect(recording.canToggle('', '', null), isFalse);
    expect(
      recording.canToggle('', '', null, reservationKey: reservationKey),
      isTrue,
    );
    await recording.toggle(
      callId: '',
      roomId: '',
      connectedAtMs: null,
      reservationKey: reservationKey,
    );
    // 上一场的结束回执迟到时不能清除本次还在等待的预约。
    await recording.end('', reservationKey: 'flutter:0');
    Future<void> observe(String callId, String roomId) =>
        recording.startScheduled(
          callId: callId,
          roomId: roomId,
          connectedAtMs: connectedAt.millisecondsSinceEpoch,
          reservationKey: reservationKey,
        );
    now = connectedAt.add(const Duration(seconds: 3));
    await observe('', 'sdk-room');
    await observe('active', '');
    expect(
      recording.isScheduled('active', reservationKey: reservationKey),
      isTrue,
    );
    expect(recording.isRecording('active'), isFalse);
    expect(requests, isEmpty);

    final pending = observe('active', 'sdk-room');
    await observe('active', 'sdk-room');
    expect(
      recording.isScheduled('active', reservationKey: reservationKey),
      isFalse,
    );
    expect(recording.isPending('active'), isTrue);
    expect(requests, [('active', 0, null, 'sdk-room')]);
    started.complete('record');
    await pending;
    expect(recording.isRecording('active'), isTrue);
    await recording.end('active');
    expect(requests.last, ('active', 3, 'record', null));
  });

  test('一次通话可保存多个片段，结束失败仍保留同一个片段 ID', () async {
    final start = DateTime.utc(2026, 11, 18);
    var now = start.add(const Duration(seconds: 80));
    final recording = GroupCallRecording(now: () => now);
    addTearDown(recording.dispose);
    final requests = <(String, int, String?, String?)>[];
    var fail = false;
    recording.setHandler((callId, seconds, id, roomId) async {
      requests.add((callId, seconds, id, roomId));
      if (fail) throw StateError('保存失败');
      return id ?? 'record-${requests.length}';
    });
    Future<bool> toggle({String roomId = 'sdk-room'}) => recording.toggle(
      callId: 'call',
      roomId: roomId,
      connectedAtMs: start.millisecondsSinceEpoch,
    );

    expect(await toggle(roomId: ''), isFalse);
    expect(requests, isEmpty);
    expect(await toggle(), isFalse);
    expect(recording.isRecording('call'), isTrue);
    now = start.add(const Duration(seconds: 225));
    fail = true;
    await expectLater(toggle(), throwsStateError);
    expect(recording.isRecording('call'), isTrue);
    fail = false;
    expect(await toggle(roomId: ''), isTrue);
    expect(recording.isRecording('call'), isFalse);
    now = start.add(const Duration(seconds: 250));
    await toggle();
    await recording.end('call');
    expect(requests, [
      ('call', 80, null, 'sdk-room'),
      ('call', 225, 'record-1', null),
      ('call', 225, 'record-1', null),
      ('call', 250, null, 'sdk-room'),
      ('call', 250, 'record-4', null),
    ]);
  });

  test('开始回包晚于挂断时按已锁定的结束秒数收尾', () async {
    final start = DateTime.utc(2026, 11, 18);
    var now = start.add(const Duration(seconds: 80));
    final started = Completer<String>();
    final recording = GroupCallRecording(now: () => now);
    addTearDown(recording.dispose);
    final requests = <(String, int, String?)>[];
    recording.setHandler((callId, seconds, id, _) async {
      requests.add((callId, seconds, id));
      return id ?? await started.future;
    });
    Future<bool> toggle() => recording.toggle(
      callId: 'old',
      roomId: 'old-room',
      connectedAtMs: start.millisecondsSinceEpoch,
    );
    final pending = toggle();
    expect(recording.isPending('old'), isTrue);
    expect(recording.isRecording('old'), isFalse);
    expect(await toggle(), isFalse);
    expect(requests, [('old', 80, null)]);
    now = start.add(const Duration(seconds: 82));
    await recording.end('old', callEnded: false);
    now = start.add(const Duration(seconds: 85));
    await recording.end('old');
    now = start.add(const Duration(seconds: 90));
    started.complete('saved');
    await pending;
    expect(recording.isRecording('old'), isFalse);
    expect(recording.isRecording('new'), isFalse);
    expect(requests, [('old', 80, null), ('old', 82, 'saved')]);
  });

  test('挂断前的停录失败时，仍在通话可以用原片段重试', () async {
    final start = DateTime.utc(2026, 11, 18);
    final recording = GroupCallRecording(now: () => start);
    addTearDown(recording.dispose);
    final stops = <String>[];
    recording.setHandler((_, _, recordId, _) async {
      if (recordId == null) return 'record';
      stops.add(recordId);
      if (stops.length == 1) throw StateError('停止失败');
      return recordId;
    });
    await recording.toggle(
      callId: 'call',
      roomId: 'room',
      connectedAtMs: start.millisecondsSinceEpoch,
    );

    await expectLater(
      recording.end('call', callEnded: false),
      throwsStateError,
    );
    expect(recording.isRecording('call'), isTrue);
    expect(recording.isPending('call'), isFalse);
    expect(
      await recording.toggle(callId: 'call', roomId: '', connectedAtMs: null),
      isTrue,
    );
    expect(recording.isRecording('call'), isFalse);
    expect(stops, ['record', 'record']);
  });
}

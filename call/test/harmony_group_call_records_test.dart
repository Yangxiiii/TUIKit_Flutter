import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/manager/call_message_device_tracker.dart';
import 'package:tencent_calls_uikit/src/manager/group_call_attendance_tracker.dart';
import 'package:tencent_calls_uikit/src/manager/group_call_result_tracker.dart';
import 'package:tencent_calls_uikit/src/manager/harmony_group_call_records.dart';
import 'package:tencent_calls_uikit/src/state/group_call_metadata.dart';
import 'package:tencent_calls_uikit/src/state/group_call_snapshot.dart';

void main() {
  const attempt = '0123456789abcdef0123456789abcdef';
  final data = GroupCallMetadata.withAttempt('', attempt);
  var account = 'peer';
  late ValueNotifier<String?> accepted;
  late List<GroupCallResultReport> reports;
  late List<GroupCallAttendanceReport> attendance;
  late CallMessageDeviceTracker device;
  late HarmonyGroupCallRecords records;

  setUp(() {
    account = 'peer';
    accepted = ValueNotifier(null);
    attendance = [];
    reports = [];
    device = CallMessageDeviceTracker();
    records = HarmonyGroupCallRecords(
      () => account,
      accepted,
      GroupCallAttendanceTracker(
        onError: (e, s) => Error.throwWithStackTrace(e, s),
      )..setHandler((report) async => attendance.add(report)),
      device,
    );
    records.results.setHandler((report) async => reports.add(report));
  });
  tearDown(() {
    records.clear();
    records.results.dispose();
    accepted.dispose();
    device.dispose();
  });

  Future<void> open(
    String group, {
    bool rejoin = false,
    bool video = true,
    String id = 'room-call',
    String? userData,
  }) => records.handle(account, id, 'groupBegin', userData ?? data, {
    'atMs': 1000,
    'caller': 'caller',
    'group': group,
    'invitees': ['peer', 'other'],
    'video': video,
    'rejoin': rejoin,
  });
  Future<void> progress(
    int second, {
    List<String> joined = const [],
    List<String> waiting = const [],
    String id = 'room-call',
  }) => records.handle(account, id, 'groupProgress', '', {
    'atMs': second * 1000,
    'joined': joined,
    'waiting': waiting,
    'connected': true,
    'room': 'sdk-room',
  });
  Future<void> finish(
    int second,
    int reason, {
    String id = 'room-call',
    String user = 'peer',
  }) => records.handle(account, id, 'groupResult', '', {
    'atMs': second * 1000,
    'reason': reason,
    'user': user,
  });

  test('鸿蒙临时多人只发布已入会的被叫，旧场次快照不覆盖当前记录', () async {
    account = 'caller';
    await open('');
    await progress(2);
    expect(device.value.outgoingMultiAcceptance?.peerIds, isEmpty);
    await progress(3, joined: ['peer']);
    final first = device.value.outgoingMultiAcceptance;
    expect((first?.accountId, first?.attemptId), ('caller', attempt));
    expect(first?.peerIds, {'peer'});
    await progress(4, joined: ['other'], id: 'old-call');
    expect(device.value.outgoingMultiAcceptance, same(first));
    // 第一人已经离场，第二人接听时仍保留第一人的接听事实供终态接管。
    await progress(5, joined: ['other']);
    expect(device.value.outgoingMultiAcceptance?.peerIds, {'peer', 'other'});
    await open('', id: 'next-call');
    expect(device.value.outgoingMultiAcceptance, isNull);
  });

  for (final reason in [0, 1, 9]) {
    test('鸿蒙群视频被叫未接听，结束码 $reason 缺少超时标记仍记为未接听', () async {
      await open('group');
      // 其他人已入会，本人仍在振铃，结束回调早于本地等待期限。
      await records.handle(account, 'room-call', 'groupProgress', '', {
        'atMs': 3000,
        'joined': ['caller', 'other'],
        'waiting': [account],
        'connected': false,
      });
      await records.handle(account, 'room-call', 'groupResult', '', {
        'atMs': 44900,
        'reason': reason,
        'missed': false,
        'user': '',
      });
      expect(reports.single.outcome, GroupCallResultOutcome.unanswered);
      expect(reports.single.durationSeconds, 0);
      expect(reports.single.joinedUserIds, isNot(contains(account)));
    });
  }

  test('鸿蒙群视频接通后同秒异常结束，保留零秒中断', () async {
    await open('group');
    await progress(3, joined: ['caller']);
    await finish(3, 9);
    expect(reports.single.outcome, GroupCallResultOutcome.interrupted);
    expect(reports.single.durationSeconds, 0);
  });

  test('鸿蒙群视频从横幅重新加入未成功，保留上次已接通的正常时长', () async {
    await open('group');
    await progress(2, joined: ['caller']);
    await finish(5, 1);
    await open('group', rejoin: true);
    await finish(8, 1);
    expect(reports, hasLength(2));
    expect(reports.last.outcome, GroupCallResultOutcome.completed);
    expect(reports.last.durationSeconds, 3);
  });

  test('鸿蒙群视频缺失或无法识别的结束码不能单独证明未接听', () async {
    await open('group');
    await records.handle(account, 'room-call', 'groupResult', '', {
      'atMs': 3000,
    });
    expect(reports.single.outcome, GroupCallResultOutcome.interrupted);
    await open('group', id: 'unknown');
    await finish(3, 99, id: 'unknown');
    expect(reports, hasLength(2));
    expect(reports.last.outcome, GroupCallResultOutcome.interrupted);
  });

  test('鸿蒙群视频主叫及群语音被叫的提前异常结束仍为中断', () async {
    await open('group', video: false);
    await finish(3, 0);
    expect(reports.single.outcome, GroupCallResultOutcome.interrupted);
    account = 'caller';
    await open('group', id: 'outgoing');
    await finish(4, 9, id: 'outgoing', user: account);
    expect(reports, hasLength(2));
    expect(reports.last.outcome, GroupCallResultOutcome.interrupted);
  });

  for (final group in ['group', '']) {
    for (final video in [false, true]) {
      test('鸿蒙追加邀请超时，群标识「$group」视频 $video 缺少请求标识和超时回执', () async {
        await open(group, userData: '', video: video);
        // 邀请进来时原成员已接通，结束回调先于本人的超时信令。
        await records.handle(account, 'room-call', 'groupProgress', '', {
          'atMs': 2000,
          'joined': ['caller', 'other'],
          'waiting': [account],
          'connected': false,
        });
        await finish(31, 9);
        expect(reports.single.outcome, GroupCallResultOutcome.unanswered);
        expect(reports.single.durationSeconds, 0);
        expect(reports.single.joinedUserIds, isNot(contains(account)));
      });
    }

    test('群标识「$group」本人等待到期与通用结束码合并为未接听', () async {
      await open(group);
      await finish(46, 9);
      expect(reports.single.outcome, GroupCallResultOutcome.unanswered);
      await open(group, id: 'legacy', userData: '');
      records.signals.onReceiveNewInvitation('signal', 'caller', group, [
        'peer',
      ], '{"businessID":"rtc_call","call_id":"legacy"}');
      records.signals.onInvitationTimeout('signal', ['peer']);
      await finish(8, 1, id: 'legacy');
      expect(reports.last.outcome, GroupCallResultOutcome.unanswered);
      await open(group, id: 'native-missed', userData: '');
      await records.handle(account, 'native-missed', 'groupResult', '', {
        'atMs': 9000, 'reason': 0, 'missed': true, 'user': account,
      });
      expect(reports.last.outcome, GroupCallResultOutcome.unanswered);
      // 用语音校验旧场超时不能影响本场仍需超时证据的判断。
      await open(group, id: 'early-error', video: false);
      records.signals.onInvitationTimeout('legacy', ['peer']);
      await finish(7, 9, id: 'early-error');
      expect(reports.last.outcome, GroupCallResultOutcome.interrupted);
      await open(group, id: 'cancelled');
      await finish(47, 6, id: 'cancelled');
      expect(reports.last.outcome, GroupCallResultOutcome.cancelled);
    });

    test('群标识「$group」使用同一个邀请和个人时长，离场期间不累计', () async {
      await open(group);
      expect(accepted.value, isNull);
      await progress(4);
      expect(accepted.value, attempt);
      await finish(7, 1);
      await finish(8, 1);
      expect(accepted.value, isNull);
      expect(reports.single.durationSeconds, 3);
      expect(reports.single.reporterId, account);
      expect(reports.single.groupId, group);
      expect(reports.single.outcome, GroupCallResultOutcome.completed);
      await open(group, rejoin: true, userData: '');
      await progress(12);
      await finish(15, 9);
      expect(reports.last.outcome, GroupCallResultOutcome.interrupted);
      expect(reports.last.durationSeconds, 6);
      expect(reports.last.revision, 2);
      expect(reports.last.attemptId, attempt);
    });

    test('群标识「$group」未接通的全部结束原因和跨设备接听', () async {
      for (final (reason, outcome) in [
        (2, GroupCallResultOutcome.rejected),
        (8, GroupCallResultOutcome.rejected),
        (3, GroupCallResultOutcome.unanswered),
        (4, GroupCallResultOutcome.unanswered),
        (5, GroupCallResultOutcome.busy),
        (6, GroupCallResultOutcome.cancelled),
        (0, group.isEmpty
            ? GroupCallResultOutcome.interrupted
            : GroupCallResultOutcome.unanswered),
      ]) {
        final id = 'call-$reason';
        await open(group, id: id, userData: '');
        await finish(2, reason, id: id);
        expect(reports.last.outcome, outcome);
        expect(reports.last.durationSeconds, 0);
        expect(reports.last.attemptId, isNull);
      }
      await open(group);
      await finish(2, 7);
      expect(reports, hasLength(7));
    });
  }

  test('无初始邀请的群成员中途加入只接收定向参会，旧场和换号不产生个人报告', () async {
    await open('group', rejoin: true);
    await progress(2);
    await finish(3, 1);
    expect(reports, isEmpty);
    await open('group');
    await progress(4, id: 'old');
    await finish(5, 6, id: 'old');
    expect(accepted.value, isNull);
    records.clear();
    account = 'another';
    await finish(7, 2);
    expect(reports, isEmpty);
  });

  test('主叫保留不同被叫的已知邀请结果，同成员旧场拒接不覆盖本场结果', () async {
    account = 'caller';
    await open('group');
    records.signals.onInviteeRejected(
      'different',
      'peer',
      '{"businessID":"rtc_call","line_busy":1}',
    );
    records.signals.onInviteeRejected(
      'room-call',
      'peer',
      '{"businessID":"rtc_call","line_busy":1}',
    );
    records.signals.onInviteeRejected(
      'old',
      'peer',
      '{"businessID":"rtc_call","call_id":"old"}',
    );
    await finish(3, 2, user: 'other');
    expect(
      reports.single.invitationResults['peer'],
      GroupCallMemberStatus.busy,
    );
    expect(
      reports.single.invitationResults['other'],
      GroupCallMemberStatus.rejected,
    );
  });

  test('鸿蒙同场离开再邀后拒接，重复等待快照不重开', () async {
    account = 'caller';
    await open('group');
    await progress(1, joined: ['peer', 'other']);
    await progress(2, joined: ['other']);
    await progress(3, joined: ['other'], waiting: ['peer']);
    const raw = '{"businessID":"rtc_call","call_id":"room-call"}';
    records.signals.onInviteeRejected('second', 'peer', raw);
    await progress(4, joined: ['other'], waiting: ['peer']);
    records.signals.onInvitationTimeout('second', ['peer']);
    await finish(5, 1, user: account);
    expect(reports.single.invitationResults['peer'], GroupCallMemberStatus.rejected);
  });

  test('鸿蒙再次邀请使用新信令，上一轮拒绝不能抢先覆盖本轮超时', () async {
    account = 'caller';
    await open('');
    const raw = '{"businessID":"rtc_call","call_id":"room-call"}';
    records.signals.onInviteeRejected('first', 'peer', raw);
    records.signals.onReceiveNewInvitation('second', 'caller', '', ['peer'], raw);
    records.signals.onInviteeRejected('first', 'peer', raw);
    records.signals.onInvitationTimeout('second', ['peer']);
    await finish(8, 1, user: account);
    expect(reports.single.invitationResults['peer'], GroupCallMemberStatus.noResponse);
  });

  test('鸿蒙名单确认再次邀请后，上次接听信令的超时不覆盖新拒绝', () async {
    account = 'caller';
    await open('group');
    const raw = '{"businessID":"rtc_call","call_id":"room-call"}';
    records.signals.onInviteeAccepted('first', 'peer', raw);
    await progress(2, joined: ['peer', 'other']);
    await progress(3, joined: ['other'], waiting: ['peer']);
    records.signals.onInvitationTimeout('first', ['peer']);
    records.signals.onInviteeRejected('second', 'peer', raw);
    await finish(6, 1, user: account);
    expect(reports.single.invitationResults['peer'], GroupCallMemberStatus.rejected);
  });

  test('原主叫正常挂断，中途成员重入累计的时长正常结算', () async {
    account = 'caller';
    await open('group');
    await progress(1, joined: ['peer', 'late']);
    await progress(2, joined: ['peer']);
    await progress(3, joined: ['peer', 'late']);
    await finish(4, 1, user: 'caller');
    expect(attendance.map((r) => r.attendeeId), everyElement('late'));
    expect(attendance.map((r) => r.revision), [1, 2, 3, 4]);
    expect(attendance.last.interrupted, isFalse);
    expect(attendance.last.elapsed.inSeconds, 2);
    expect(reports.single.durationSeconds, 3);
  });

  test('原主叫异常结束，中途成员仍保留中断和已观察时长', () async {
    account = 'caller';
    await open('group');
    await progress(1, joined: ['peer', 'late']);
    await finish(5, 0, user: 'caller');
    expect(attendance.last.interrupted, isTrue);
    expect(attendance.last.elapsed.inSeconds, 4);
  });

  test('同场回执可关联独立的邀请标识，迟到的超时不会覆盖已接通成员', () async {
    account = 'caller';
    await open('group');
    await progress(1, joined: ['peer']);
    records.signals.onInviteeAccepted(
      'invitation',
      'peer',
      '{"businessID":"rtc_call","data":{"room_id":"sdk-room"}}',
    );
    records.signals.onInvitationTimeout('invitation', ['peer', 'other']);
    await finish(4, 1, user: 'caller');
    expect(
      reports.single.invitationResults['peer'],
      GroupCallMemberStatus.joined,
    );
    expect(
      reports.single.invitationResults['other'],
      GroupCallMemberStatus.noResponse,
    );
  });

  for (final group in ['group', '']) {
    test('鸿蒙多人场次（群标识「$group」）仅剩主叫时邀请超时正常结算', () async {
      account = 'caller';
      final userData = group.isEmpty
          ? GroupCallMetadata.withAttempt(
              GroupCallMetadata.temporaryMultiUserData,
              attempt,
            )
          : data;
      await open(group, userData: userData);
      await progress(2, joined: ['peer']);
      await progress(10);
      await finish(46, 3, user: 'other');

      final report = reports.single;
      expect(report.outcome, GroupCallResultOutcome.completed);
      expect(report.invitationResults['peer'], GroupCallMemberStatus.left);
      expect(report.invitationResults['other'], GroupCallMemberStatus.noResponse);
    });
  }

  test('唯一被叫忙线时，SDK 返回空操作人仍能确定主叫看到的邀请结果', () async {
    account = 'caller';
    await records.handle(account, 'room-call', 'groupBegin', data, {
      'caller': account,
      'group': '',
      'invitees': ['peer'],
      'video': false,
    });
    await finish(3, 5, user: '');
    expect(
      reports.single.invitationResults['peer'],
      GroupCallMemberStatus.busy,
    );
  });
}

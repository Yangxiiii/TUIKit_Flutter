import 'dart:async';

import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/manager/group_call_attendance_tracker.dart';
import 'package:tencent_calls_uikit/src/manager/group_call_result_tracker.dart';
import 'package:tencent_calls_uikit/src/state/group_call_snapshot.dart';

void main() {
  for (final group in ['group', '']) {
    test('同场反复邀请按最后一轮结算，只累加实际接通时间，群标识「$group」', () async {
      final session = GroupCallSession();
      var now = DateTime.utc(2026);
      final reports = <GroupCallResultReport>[];
      final tracker = GroupCallResultTracker(
        session: session,
        accountId: () => 'peer',
        now: () => now,
        measureGroupOverlap: true,
      )..setHandler((report) async => reports.add(report));
      addTearDown(session.dispose);
      addTearDown(tracker.dispose);

      // 同一场内其他人一直在通话，本人等待和离场的时间均不计入。
      for (final (seconds, reason) in [
        (30, CallEndReason.hangup),
        (0, CallEndReason.reject),
        (0, CallEndReason.noResponse),
        (0, CallEndReason.lineBusy),
        (0, CallEndReason.canceled),
        (0, CallEndReason.unknown),
        (20, CallEndReason.hangup),
      ]) {
        session.begin(
          callId: 'call',
          groupId: group,
          groupName: '',
          inviterId: 'caller',
          mediaType: CallMediaType.audio,
          memberIds: ['caller', 'peer', 'other'],
        );
        session.updateMember('other', GroupCallMemberStatus.joined);
        now = now.add(const Duration(seconds: 5));
        if (seconds > 0) {
          session.updateMember('peer', GroupCallMemberStatus.joined);
          now = now.add(Duration(seconds: seconds));
        }
        session.end('call', reason, isCaller: false);
        await tracker.onEnded('call', reason, allowPendingInvite: true);
        await tracker.onEnded('call', reason);
      }
      expect(reports.map((r) => r.outcome), [
        GroupCallResultOutcome.completed,
        GroupCallResultOutcome.rejected,
        GroupCallResultOutcome.unanswered,
        GroupCallResultOutcome.busy,
        GroupCallResultOutcome.cancelled,
        GroupCallResultOutcome.unanswered,
        GroupCallResultOutcome.completed,
      ]);
      expect(reports.map((r) => r.durationSeconds), [30, 30, 30, 30, 30, 30, 50]);
      expect(reports.map((r) => r.revision), [1, 2, 3, 4, 5, 6, 7]);
    });

    for (final reason in [
      CallEndReason.unknown,
      CallEndReason.hangup,
      CallEndReason.endByServer,
    ]) {
      test('追加邀请未接听，群标识「$group」收到通用结束原因 $reason', () async {
        final session = GroupCallSession();
        final reports = <GroupCallResultReport>[];
        final tracker = GroupCallResultTracker(
          session: session,
          accountId: () => 'late',
        )..setHandler((report) async => reports.add(report));
        addTearDown(session.dispose);
        addTearDown(tracker.dispose);

        // 追加邀请没有初始请求标识，原成员已接通，本人始终在等待。
        session.begin(
          callId: 'call',
          groupId: group,
          groupName: '',
          inviterId: 'caller',
          mediaType: CallMediaType.audio,
          memberIds: ['caller', 'peer', 'late'],
        );
        session.updateMember('caller', GroupCallMemberStatus.joined);
        session.updateMember('peer', GroupCallMemberStatus.joined);
        session.end('call', reason, isCaller: false);
        await tracker.onEnded('call', reason, allowPendingInvite: true);

        expect(reports.single.outcome, GroupCallResultOutcome.unanswered);
        expect(reports.single.durationSeconds, 0);
        expect(reports.single.joinedUserIds, isNot(contains('late')));
        expect(reports.single.invitationResults['peer'],
            GroupCallMemberStatus.joined);
      });
    }
  }

  test('同场再邀只认本人的超时，接通后迟到的超时不改写零秒中断', () async {
    final session = GroupCallSession();
    final reports = <GroupCallResultReport>[];
    final tracker = GroupCallResultTracker(
      session: session,
      accountId: () => 'late',
      now: () => DateTime.utc(2026),
    )..setHandler((report) async => reports.add(report));
    addTearDown(session.dispose);
    addTearDown(tracker.dispose);

    // 同一场次复用通话标识，第一轮是他人超时，第二轮本人超时，最后一轮本人已接通。
    for (final (target, joined) in [
      ('other', false),
      ('late', false),
      ('late', true),
    ]) {
      session.begin(
        callId: 'call',
        groupId: 'group',
        groupName: '',
        inviterId: 'caller',
        mediaType: CallMediaType.video,
        memberIds: ['caller', 'other', 'late'],
      );
      if (joined) {
        session.updateMember('other', GroupCallMemberStatus.joined);
        session.updateMember('late', GroupCallMemberStatus.joined);
      }
      session.updateMember(target, GroupCallMemberStatus.noResponse);
      session.end('call', CallEndReason.unknown, isCaller: false);
      await tracker.onEnded('call', CallEndReason.unknown,
          allowPendingInvite: true);
    }
    expect(reports.map((report) => report.outcome), [
      GroupCallResultOutcome.interrupted,
      GroupCallResultOutcome.unanswered,
      GroupCallResultOutcome.interrupted,
    ]);
    expect(reports.last.durationSeconds, 0);
  });

  test('群语音原成员正常挂断，仍在场的中途成员各自按加入时刻结算一次', () {
    var now = DateTime.utc(2026);
    final reports = <GroupCallAttendanceReport>[];
    final tracker = GroupCallAttendanceTracker(
      now: () => now,
      onError: (error, stack) => Error.throwWithStackTrace(error, stack),
    )..setHandler((report) async => reports.add(report));

    /// 初始受邀人退出后，追加邀请名单不能覆盖首次接通时的受邀范围。
    void observe(List<String> joined) => tracker.observe(
      callId: 'call',
      groupId: 'group',
      callerId: 'caller',
      mediaType: CallMediaType.audio,
      inviteeIds: ['peer', ...joined],
      joinedIds: joined,
    );

    observe(['peer']);
    now = now.add(const Duration(seconds: 8));
    observe(['peer', 'late']);
    now = now.add(const Duration(seconds: 3));
    observe(['late', 'last']);
    now = now.add(const Duration(seconds: 9));
    tracker.finish('call', reason: CallEndReason.hangup);
    tracker.finish('call', reason: CallEndReason.offline);

    final ended = reports.where((report) => report.endedAt != null);
    expect(ended.map((report) => report.attendeeId), ['late', 'last']);
    expect(ended.map((report) => report.elapsed.inSeconds), [12, 9]);
    expect(ended.every((report) => !report.interrupted), isTrue);
  });

  test('主叫只为中途成员计时，重复快照不重复写，同场重入累加', () async {
    var now = DateTime.utc(2026);
    final reports = <GroupCallAttendanceReport>[];
    final tracker = GroupCallAttendanceTracker(
      now: () => now,
      onError: (error, stack) => Error.throwWithStackTrace(error, stack),
    )..setHandler((report) async => reports.add(report));

    /// 模拟主叫所见的当前 SDK 在席名单，初始受邀者保持独立的旧记录流程。
    void observe(List<String> joined) => tracker.observe(
      callId: 'call',
      groupId: 'group',
      callerId: 'caller',
      mediaType: CallMediaType.audio,
      inviteeIds: ['invited'],
      joinedIds: joined,
    );

    observe(['caller', 'invited']);
    expect(reports, isEmpty);
    observe(['invited', 'late']);
    observe(['late', 'invited']);
    now = now.add(const Duration(seconds: 7));
    observe(['invited']);
    observe(['invited']);
    now = now.add(const Duration(seconds: 30));
    observe(['late', 'invited']);
    now = now.add(const Duration(seconds: 4));
    tracker.finish('wrong-call');
    tracker.finish('call');
    tracker.finish('call');

    expect(reports.map((report) => report.attendeeId), everyElement('late'));
    expect(reports.map((report) => report.revision), [1, 2, 3, 4]);
    expect(reports.map((report) => report.elapsed.inSeconds), [0, 7, 7, 11]);
    expect(reports[0].endedAt, isNull);
    expect(reports[1].interrupted, isFalse);
    expect(reports[2].endedAt, isNull);
    expect(reports[3].interrupted, isTrue);
  });

  test('横幅加入且没有原始邀请时，加入端挂断不发布个人记录', () async {
    final session = GroupCallSession();
    final reports = <GroupCallResultReport>[];
    final tracker =
        GroupCallResultTracker(session: session, accountId: () => 'joiner')
          ..setHandler((report) async => reports.add(report));
    addTearDown(session.dispose);
    addTearDown(tracker.dispose);
    session.begin(
      callId: 'active-call',
      groupId: 'group',
      groupName: '',
      inviterId: '',
      mediaType: CallMediaType.audio,
      memberIds: ['joiner', 'peer'],
    );
    session.updateMember('joiner', GroupCallMemberStatus.joined);
    session.end('active-call', CallEndReason.hangup, isCaller: false);
    await tracker.onEnded('active-call', CallEndReason.hangup);
    expect(reports, isEmpty);
  });

  test('本人迟到接通、离开重入累计本人区间，重复结束不重复发布', () async {
    final session = GroupCallSession();
    var now = DateTime.utc(2026);
    final reports = <GroupCallResultReport>[];
    final tracker = GroupCallResultTracker(
      session: session,
      accountId: () => 'peer',
      now: () => now,
    )..setHandler((report) async => reports.add(report));
    void begin({String? attemptId}) => session.begin(
        callId: 'call',
        attemptId: attemptId,
        groupId: '',
        groupName: '',
        inviterId: 'caller',
        mediaType: CallMediaType.audio,
        memberIds: ['caller', 'peer', 'other']);
    begin(attemptId: 'attempt');
    session.updateMember('other', GroupCallMemberStatus.joined);
    now = now.add(const Duration(seconds: 20));
    session.updateMember('peer', GroupCallMemberStatus.joined);
    now = now.add(const Duration(seconds: 12));
    session.end('call', CallEndReason.hangup, isCaller: false);
    await tracker.onEnded('call', CallEndReason.hangup);
    await tracker.onEnded('call', CallEndReason.hangup);
    expect(reports.single.durationSeconds, 12);
    expect(reports.single.outcome, GroupCallResultOutcome.completed);
    now = now.add(const Duration(seconds: 50));
    begin();
    session.updateMember('peer', GroupCallMemberStatus.joined);
    now = now.add(const Duration(seconds: 8));
    session.end('call', CallEndReason.hangup, isCaller: false);
    await tracker.onEnded('call', CallEndReason.hangup);
    expect(reports.last.durationSeconds, 20);
    expect(reports.last.revision, 2);
    expect(reports.last.reporterId, 'peer');
    expect(reports.last.attemptId, 'attempt');
    tracker.dispose();
    session.dispose();
  });

  test('主叫等待不计时，首位被叫接通后累计，拒绝结果保持真实', () async {
    final session = GroupCallSession();
    var now = DateTime.utc(2026);
    final reports = <GroupCallResultReport>[];
    final tracker = GroupCallResultTracker(
      session: session,
      accountId: () => 'caller',
      now: () => now,
    )..setHandler((report) async => reports.add(report));
    session.begin(
        callId: 'call',
        groupId: 'group',
        groupName: '',
        inviterId: 'caller',
        mediaType: CallMediaType.video,
        memberIds: ['caller', 'peer', 'rejected']);
    now = now.add(const Duration(seconds: 40));
    session.updateMember('rejected', GroupCallMemberStatus.rejected);
    session.updateMember('peer', GroupCallMemberStatus.joined);
    now = now.add(const Duration(seconds: 15));
    session.end('call', CallEndReason.hangup, isCaller: true);
    await tracker.onEnded('call', CallEndReason.hangup);
    expect(reports.single.durationSeconds, 15);
    expect(reports.single.invitationResults['rejected'],
        GroupCallMemberStatus.rejected);
    expect(() => reports.single.participantIds.add('outsider'),
        throwsUnsupportedError);
    tracker.dispose();
    session.dispose();
  });

  test('群通话时长只累计本人和其他成员同场的时间', () async {
    final session = GroupCallSession();
    var now = DateTime.utc(2026);
    final reports = <GroupCallResultReport>[];
    final tracker = GroupCallResultTracker(
      session: session,
      accountId: () => 'caller',
      now: () => now,
      measureGroupOverlap: true,
    )..setHandler((report) async => reports.add(report));
    addTearDown(session.dispose);
    addTearDown(tracker.dispose);
    session.begin(
      callId: 'call',
      groupId: 'group',
      groupName: '',
      inviterId: 'caller',
      mediaType: CallMediaType.audio,
      memberIds: ['caller', 'peer', 'other'],
    );
    session.updateMember('caller', GroupCallMemberStatus.joined);
    now = now.add(const Duration(seconds: 5));
    session.updateMember('peer', GroupCallMemberStatus.joined);
    now = now.add(const Duration(seconds: 12));
    session.updateMember('peer', GroupCallMemberStatus.left);
    now = now.add(const Duration(seconds: 20));
    session.updateMember('peer', GroupCallMemberStatus.joined);
    now = now.add(const Duration(seconds: 7));
    session.end('call', CallEndReason.hangup, isCaller: true);
    await tracker.onEnded('call', CallEndReason.hangup);

    expect(reports.single.durationSeconds, 19);
    expect(reports.single.outcome, GroupCallResultOutcome.completed);
  });

  for (final (name, groupId, reporter, peerStatus, reason, expected) in [
    (
      '最后留下的主叫',
      'group',
      'caller',
      GroupCallMemberStatus.left,
      CallEndReason.noResponse,
      GroupCallResultOutcome.completed,
    ),
    (
      '最后留下的被叫',
      'group',
      'peer',
      GroupCallMemberStatus.left,
      CallEndReason.noResponse,
      GroupCallResultOutcome.completed,
    ),
    (
      '仍有对端接通',
      'group',
      'caller',
      GroupCallMemberStatus.joined,
      CallEndReason.noResponse,
      GroupCallResultOutcome.interrupted,
    ),
    (
      '缺少对端接通及离场证据',
      'group',
      'caller',
      GroupCallMemberStatus.waiting,
      CallEndReason.noResponse,
      GroupCallResultOutcome.interrupted,
    ),
    (
      '收到离线而非邀请超时',
      'group',
      'caller',
      GroupCallMemberStatus.left,
      CallEndReason.offline,
      GroupCallResultOutcome.interrupted,
    ),
    (
      '临时多人最后留下的主叫',
      '',
      'caller',
      GroupCallMemberStatus.left,
      CallEndReason.noResponse,
      GroupCallResultOutcome.completed,
    ),
    (
      '临时多人最后留下的被叫',
      '',
      'peer',
      GroupCallMemberStatus.left,
      CallEndReason.noResponse,
      GroupCallResultOutcome.completed,
    ),
  ]) {
    test('接通后收到结束回调，按同场离场和邀请结果结算（$name）', () async {
      final session = GroupCallSession();
      var now = DateTime.utc(2026);
      final reports = <GroupCallResultReport>[];
      final tracker = GroupCallResultTracker(
        session: session,
        accountId: () => reporter,
        now: () => now,
        measureGroupOverlap: true,
      )..setHandler((report) async => reports.add(report));
      addTearDown(session.dispose);
      addTearDown(tracker.dispose);
      final other = reporter == 'caller' ? 'peer' : 'caller';
      final hasPeerEvidence = peerStatus != GroupCallMemberStatus.waiting;
      session.begin(
        callId: 'call',
        groupId: groupId,
        groupName: '',
        inviterId: 'caller',
        mediaType: CallMediaType.audio,
        memberIds: ['caller', 'peer', 'waiting'],
      );
      session.updateMember(reporter, GroupCallMemberStatus.joined);
      if (hasPeerEvidence) {
        session.updateMember(other, GroupCallMemberStatus.joined);
      }
      now = now.add(const Duration(seconds: 8));
      session.updateMember(other, peerStatus);
      now = now.add(const Duration(seconds: 30));
      session.end('call', reason, isCaller: reporter == 'caller');
      await tracker.onEnded('call', reason);

      expect(reports.single.outcome, expected);
      if (expected == GroupCallResultOutcome.completed) {
        // 群聊只记共同通话区间，临时多人维持原有的本人在场计时。
        expect(reports.single.durationSeconds, groupId.isEmpty ? 38 : 8);
        expect(
          reports.single.invitationResults['waiting'],
          GroupCallMemberStatus.noResponse,
        );
      }
    });
  }

  for (final confirmed in [true, false]) {
    test('服务端结束先回调，按本人请求确认决定通话结果（$confirmed）', () async {
      final session = GroupCallSession();
      final confirmation = Completer<bool>();
      final reports = <GroupCallResultReport>[];
      final tracker = GroupCallResultTracker(
        session: session,
        accountId: () => 'caller',
      )..setHandler((report) async => reports.add(report));
      addTearDown(session.dispose);
      addTearDown(tracker.dispose);
      session.begin(
        callId: 'old-call',
        groupId: 'group',
        groupName: '',
        inviterId: 'caller',
        mediaType: CallMediaType.audio,
        memberIds: ['caller', 'peer'],
      );
      session.updateMember('peer', GroupCallMemberStatus.joined);
      session.end('old-call', CallEndReason.endByServer, isCaller: true);
      final publish = tracker.onEnded(
        'old-call',
        CallEndReason.endByServer,
        groupEndConfirmation: confirmation.future,
      );
      expect(reports, isEmpty);
      confirmation.complete(confirmed);
      await publish;
      expect(
        reports.single.outcome,
        confirmed
            ? GroupCallResultOutcome.completed
            : GroupCallResultOutcome.interrupted,
      );
    });
  }

  test('未接通按SDK原因记录，切号后旧场次不能以新账号发布', () async {
    final session = GroupCallSession();
    var account = 'caller';
    final reports = <GroupCallResultReport>[];
    final tracker =
        GroupCallResultTracker(session: session, accountId: () => account)
          ..setHandler((report) async => reports.add(report));
    session.begin(
        callId: 'call',
        groupId: '',
        groupName: '',
        inviterId: 'caller',
        mediaType: CallMediaType.audio,
        memberIds: ['caller', 'peer']);
    session.end('call', CallEndReason.noResponse, isCaller: true);
    await tracker.onEnded('call', CallEndReason.noResponse);
    expect(reports.single.durationSeconds, 0);
    expect(reports.single.outcome, GroupCallResultOutcome.unanswered);
    account = 'peer';
    await tracker.onEnded('call', CallEndReason.noResponse);
    expect(reports, hasLength(1));
    account = 'caller';
    await tracker.onEnded('call', CallEndReason.noResponse);
    expect(reports, hasLength(1));
    session.begin(
        callId: 'new-call',
        groupId: '',
        groupName: '',
        inviterId: 'caller',
        mediaType: CallMediaType.audio,
        memberIds: ['caller', 'peer']);
    session.end('new-call', CallEndReason.noResponse, isCaller: true);
    await tracker.onEnded('new-call', CallEndReason.noResponse);
    expect(reports, hasLength(2));
    tracker.dispose();
    session.dispose();
  });

  test('其他设备接听不发布记录，本端随后实际加入仍上报自己的结果', () async {
    final session = GroupCallSession();
    final reports = <GroupCallResultReport>[];
    final tracker =
        GroupCallResultTracker(session: session, accountId: () => 'peer')
          ..setHandler((report) async => reports.add(report));
    addTearDown(session.dispose);
    addTearDown(tracker.dispose);

    /// 两次进入属于同一 SDK 场次，第一次只收到跨端接听事件。
    void begin() => session.begin(
        callId: 'call',
        groupId: 'group',
        groupName: '',
        inviterId: 'caller',
        mediaType: CallMediaType.audio,
        memberIds: ['caller', 'peer']);

    begin();
    session.end('call', CallEndReason.otherDeviceAccepted, isCaller: false);
    await tracker.onEnded('call', CallEndReason.otherDeviceAccepted);
    await tracker.onEnded('call', CallEndReason.otherDeviceAccepted);
    expect(reports, isEmpty);

    begin();
    session.updateMember('peer', GroupCallMemberStatus.joined);
    session.end('call', CallEndReason.hangup, isCaller: false);
    await tracker.onEnded('call', CallEndReason.hangup);
    expect(reports.single.outcome, GroupCallResultOutcome.completed);
    expect(reports.single.revision, 1);
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/state/group_call_snapshot.dart';
import 'package:tuikit_atomic_x/atomicx.dart';
import 'support/call_fakes.dart';

void main() {
  late GroupCallSession session;
  setUp(() {
    session = GroupCallSession()
      ..begin(
          callId: 'first',
          groupId: 'group',
          groupName: '研发',
          inviterId: 'self',
          mediaType: CallMediaType.audio,
          memberIds: ['self', 'a', 'b', 'a', '']);
  });
  tearDown(() => session.dispose());

  test('再邀后拒绝不被旧离场覆盖，重新接通后也不接受迟到的超时', () {
    GroupCallMemberStatus status() =>
        session.value!.members.singleWhere((m) => m.id == 'a').status;
    session.updateMember('a', GroupCallMemberStatus.joined);
    session.updateMember('a', GroupCallMemberStatus.left);
    session.updateMember('a', GroupCallMemberStatus.waiting);
    session.updateMember('a', GroupCallMemberStatus.rejected);
    session.updateMember('a', GroupCallMemberStatus.left);
    expect(status(), GroupCallMemberStatus.rejected);
    session.updateMember('a', GroupCallMemberStatus.waiting);
    session.updateMember('a', GroupCallMemberStatus.joined);
    session.updateMember('a', GroupCallMemberStatus.noResponse);
    expect(status(), GroupCallMemberStatus.joined);
    expect(session.joinedIdsFromSdkEvents('first'), ['a']);
  });

  test('成员拒绝或离开后保留资料；重复邀请只恢复该成员的等待状态', () {
    session
        .sync(FakeCallInfo(callId: 'first', mediaType: CallMediaType.audio), [
      FakeParticipant('a',
          name: '成员甲', avatarURL: 'https://example.test/a.png'),
    ]);
    session.updateMember('a', GroupCallMemberStatus.rejected);
    session.sync(
        FakeCallInfo(callId: 'first', mediaType: CallMediaType.audio), []);
    expect(session.value!.members.length, 3);
    final member =
        session.value!.members.singleWhere((member) => member.id == 'a');
    expect(member.status, GroupCallMemberStatus.rejected);
    expect(member.name, '成员甲');
    session.updateMember('a', GroupCallMemberStatus.waiting);
    expect(
        session.value!.members.singleWhere((member) => member.id == 'a').status,
        GroupCallMemberStatus.waiting);
  });

  test('加入序号只由真实事件递增，资料列表、重复事件及重入保持正确边界', () {
    final call = FakeCallInfo(callId: 'first', mediaType: CallMediaType.audio);
    final accepted = [
      FakeParticipant('a', status: CallParticipantStatus.accept),
    ];
    GroupCallMember memberA() =>
        session.value!.members.singleWhere((member) => member.id == 'a');
    session.sync(call, accepted);
    expect(memberA().status, GroupCallMemberStatus.joined);
    expect(memberA().joinOrder, 0);
    expect(session.joinedIdsFromSdkEvents('first'), isEmpty);
    session.updateMember('a', GroupCallMemberStatus.joined);
    session.updateMember('a', GroupCallMemberStatus.joined);
    expect(memberA().joinOrder, 1);
    session.updateMember('b', GroupCallMemberStatus.joined);
    session.updateMember('a', GroupCallMemberStatus.left);
    session.sync(call, accepted);
    expect(memberA().status, GroupCallMemberStatus.left);
    expect(session.joinedIdsFromSdkEvents('first'), ['b']);
    expect(session.joinedIdsFromSdkEvents('other'), isEmpty);
    session.updateMember('a', GroupCallMemberStatus.waiting);
    session.sync(call, accepted);
    expect(memberA().status, GroupCallMemberStatus.waiting);
    expect(session.joinedIdsFromSdkEvents('first'), ['b']);
    session.updateMember('a', GroupCallMemberStatus.joined);
    expect(memberA().status, GroupCallMemberStatus.joined);
    expect(memberA().joinOrder, 3);
    expect(session.joinedIdsFromSdkEvents('first'), ['b', 'a']);
    session.end('first', CallEndReason.noResponse, isCaller: true);
    expect(session.joinedIdsFromSdkEvents('first'), isEmpty);
    expect(session.value!.canRetry, isFalse);
  });

  test('最后一位远端离场后等待引擎结束，迟到名单不能恢复已结束场次', () {
    const two = '{"business_type":"callkit","group_id":"group","call_id":"first",'
        '"time":1,"user_list":[{"userid":"self"},{"userid":"b"}]}';
    const onlySelf = '{"business_type":"callkit","group_id":"group","call_id":"first",'
        '"time":2,"user_list":[{"userid":"self"}]}';
    session.updateMember('a', GroupCallMemberStatus.joined);
    session.updateMember('b', GroupCallMemberStatus.joined);
    session.updateMember('a', GroupCallMemberStatus.left);
    session.applyGroupRoster('group', 'self', two);
    session.updateMember('a', GroupCallMemberStatus.joined);
    expect(session.hasPendingRejoin, isTrue);

    // 单人名单不能替代引擎挂断，已离场两人的旧接听资料也不能继续授予会控权限。
    session.applyGroupRoster('group', 'self', onlySelf);
    expect(session.joinedIdsFromSdkEvents('first'), ['b']);
    session.updateMember('b', GroupCallMemberStatus.left);
    expect(session.controlMemberIds('first', ['self', 'a', 'b']), {'self'});
    expect(session.value!.ended, isFalse);
    session.end('first', CallEndReason.hangup, isCaller: true);
    final ended = session.value;
    expect(ended!.ended, isTrue);
    expect(session.hasPendingRejoin, isFalse);
    expect(session.applyGroupRoster('group', 'self', two), isFalse);
    expect(session.value, same(ended));
  });

  test('SDK 全员未接结束后冻结快照，只允许原主叫重新发起', () {
    session.end('first', CallEndReason.noResponse, isCaller: true);
    expect(session.value!.ended, isTrue);
    expect(session.value!.canRetry, isTrue);
    expect(
        session.value!.members
            .where((m) => m.status == GroupCallMemberStatus.noResponse)
            .length,
        2);
    final frozen = session.value;
    session.updateMember('a', GroupCallMemberStatus.joined);
    session.sync(
        FakeCallInfo(
            callId: 'first', mediaType: CallMediaType.audio, startTime: 123),
        []);
    expect(session.value, same(frozen));
  });

  test('接通过、非主叫和其他场次的结束都不能生成重呼结果', () {
    session.end('old', CallEndReason.noResponse, isCaller: true);
    expect(session.value!.ended, isFalse);
    session.sync(
        FakeCallInfo(
            callId: 'first', mediaType: CallMediaType.audio, startTime: 123),
        []);
    session.end('first', CallEndReason.noResponse, isCaller: true);
    expect(session.value!.canRetry, isFalse);
    session.begin(
        callId: 'next',
        groupId: '',
        groupName: '',
        inviterId: 'other',
        mediaType: CallMediaType.video,
        memberIds: ['self', 'other']);
    session.end('next', CallEndReason.noResponse, isCaller: false);
    expect(session.value!.canRetry, isFalse);
  });

  test('旧场资料及空 SDK 状态不能污染新场次，清理后不再接受旧成员事件', () {
    final initial = session.value;
    session.sync(FakeCallInfo(callId: 'old', mediaType: CallMediaType.video),
        [FakeParticipant('stranger')]);
    session.sync(FakeCallInfo(), []);
    expect(session.value, same(initial));
    session.clear();
    session.updateMember('a', GroupCallMemberStatus.joined);
    expect(session.value, isNull);
  });
}

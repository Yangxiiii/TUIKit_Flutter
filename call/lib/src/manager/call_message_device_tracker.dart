import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart'
    show
        CallMessageDeviceState,
        OutgoingMultiCallAcceptance,
        LocalGroupCallBanner,
        DirectCallRinging,
        DirectCallDeviceResult,
        DirectCallHandoff;

import 'group_call_participation_store.dart';

/// 将 SDK 事件投影为本机气泡状态，仅持久化实际群参会事实，不改写 IM 正文。
final class CallMessageDeviceTracker
    extends ValueNotifier<CallMessageDeviceState> {
  CallMessageDeviceTracker() : super(const CallMessageDeviceState());

  /// 按 SDK 场次保存邀请、单聊被叫身份及本机处理结果，迟到回调只影响同场。
  final _invitations =
      <
        String,
        ({
          String account,
          String? attemptId,
          DirectCallRinging? directIncoming,
          bool connectedHere,
          DirectCallHandoff? handoff,
        })
      >{};

  /// 仅保留近期邀请，参会记录另按本机存储容量裁剪。
  static const _maxRecentCalls = 64;

  /// 保留本次振铃的首次观测时间，SDK 补齐场次标识时沿用。
  DirectCallRinging? _directRinging;

  /// 仅保留本机当前的群通话快照，供群属性尚未到达时显示横幅。
  LocalGroupCallBanner? _localGroupBanner;

  /// 按场次合并同账号已保存的群参会事实与本次登录期间的真实接通。
  final _joinedGroupCalls = <String, ({String groupId, String accountId})>{};

  /// 冷启动恢复的超时记录只供气泡和摘要使用，不参与群横幅和权限判断。
  final _pastGroupCalls = <String, ({String groupId, String accountId})>{};

  /// 每次登录使用独立实例，换号、登出和同账号重登都会使旧读取失效。
  GroupCallParticipationStore? _participation;

  /// 串行处理本机读写，确保快速重入或登出时最后一次操作生效。
  Future<void> _pending = Future.value();

  /// 通话登录成功后恢复原场次，异步读取期间的新接通优先于旧记录。
  Future<void> restoreGroupCalls(GroupCallParticipationStore store) {
    final previous = _participation;
    if (previous != null &&
        (previous.accountId != store.accountId ||
            previous.sdkAppId != store.sdkAppId)) {
      clear(forgetParticipation: false);
    }
    _participation = store;
    return _enqueue(() async {
      final saved = await store.readSnapshot();
      if (_participation != store) return;
      // 同一场次若在读取期间重新接通，只采用本次接通的群和账号。
      _pastGroupCalls.clear();
      for (final entry in saved.history.entries) {
        if (!_joinedGroupCalls.containsKey(entry.key)) {
          _pastGroupCalls[entry.key] = (
            groupId: entry.value,
            accountId: store.accountId,
          );
        }
      }
      // 保持从旧到新的顺序，不让迟到读取覆盖当前会话已观察到的新接通。
      final current = Map.of(_joinedGroupCalls);
      _joinedGroupCalls.clear();
      for (final entry in saved.recent.entries) {
        if (!current.containsKey(entry.key)) {
          _joinedGroupCalls[entry.key] = (
            groupId: entry.value,
            accountId: store.accountId,
          );
        }
      }
      _joinedGroupCalls.addAll(current);
      _trimGroupCalls();
      _publish(value.connectedCallId);
    });
  }

  /// 存储异常只影响冷启动恢复，不能阻止登录、接通或下一次写入。
  Future<void> _enqueue(Future<void> Function() action) {
    return _pending = _pending.then((_) => action()).catchError((Object error) {
      debugPrint('群参会记录本地读写失败（${error.runtimeType}）');
    });
  }

  /// 合并恢复结果后仍只保留最近的场次。
  void _trimGroupCalls() {
    // 两类记录共用容量，优先淘汰只能用于历史文案的旧场次。
    while (_pastGroupCalls.isNotEmpty &&
        _pastGroupCalls.length + _joinedGroupCalls.length >
            GroupCallParticipationStore.limit) {
      _pastGroupCalls.remove(_pastGroupCalls.keys.first);
    }
    while (_joinedGroupCalls.length > GroupCallParticipationStore.limit) {
      _joinedGroupCalls.remove(_joinedGroupCalls.keys.first);
    }
  }

  /// 更新当前横幅；离场只撤下本机快照，群是否仍可加入由 SDK 群属性决定。
  void setLocalGroupBanner(LocalGroupCallBanner? banner) {
    if (_localGroupBanner == banner) return;
    final store = _participation;
    // 切号后迟到的接通不能替换当前账号的本机快照或写入其存储。
    if (banner != null &&
        store != null &&
        banner.accountId != store.accountId) {
      return;
    }
    _localGroupBanner = banner;
    if (banner != null &&
        banner.joined &&
        banner.accountId.isNotEmpty &&
        banner.groupId.isNotEmpty &&
        banner.callId.isNotEmpty &&
        banner.callId.trim() == banner.callId &&
        banner.groupId.trim() == banner.groupId) {
      _pastGroupCalls.remove(banner.callId);
      _joinedGroupCalls.remove(banner.callId);
      _joinedGroupCalls[banner.callId] = (
        groupId: banner.groupId,
        accountId: banner.accountId,
      );
      _trimGroupCalls();
      // 主叫和被叫走同一条接通路径，振铃和未取得场次号的快照不能写入。
      if (store != null) {
        unawaited(_enqueue(() => store.record(banner.groupId, banner.callId)));
      }
    }
    _publish(value.connectedCallId);
  }

  /// 只接收已确认的单聊振铃，避免权限等待、失败或未就绪时出现气泡。
  void ringDirect({
    required String callId,
    required String accountId,
    required String peerId,
    required bool isCaller,
    required bool isVideo,
  }) {
    if (accountId.isEmpty || peerId.isEmpty || peerId == accountId) return;
    final previous = _directRinging;
    final sameCall =
        previous != null &&
        previous.accountId == accountId &&
        previous.peerId == peerId &&
        previous.isCaller == isCaller &&
        (previous.callId.isEmpty ||
            callId.isEmpty ||
            previous.callId == callId);
    _directRinging = (
      callId: sameCall && callId.isEmpty ? previous.callId : callId,
      accountId: accountId,
      peerId: peerId,
      isCaller: isCaller,
      isVideo: isVideo,
      startedAtSeconds: sameCall
          ? previous.startedAtSeconds
          : DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
    final sdkId = _directRinging!.callId;
    if (!isCaller && sdkId.isNotEmpty) {
      final invitation = _invitations.remove(sdkId);
      final sameAccount = invitation?.account == accountId;
      // 空闲回调可以先撤下气泡，保留来电身份供同场结束原因使用。
      _invitations[sdkId] = (
        account: accountId,
        attemptId: sameAccount ? invitation?.attemptId : null,
        directIncoming: _directRinging,
        connectedHere: sameAccount && invitation?.connectedHere == true,
        handoff: sameAccount ? invitation?.handoff : null,
      );
      _trimInvitations();
    }
    _publish(value.connectedCallId);
  }

  /// 本机离开振铃时撤掉临时气泡，迟到的其他场次回调不能清理当前通话。
  void clearDirectRinging({String? callId}) {
    final ringing = _directRinging;
    if (ringing == null ||
        (callId != null &&
            ringing.callId.isNotEmpty &&
            ringing.callId != callId)) {
      return;
    }
    _directRinging = null;
    _publish(value.connectedCallId);
  }

  /// 同场重新邀请时清除上一次接听投影，等待本次 SDK 回调。
  void invited(String callId, String? attemptId, {required String account}) {
    if (callId.isEmpty || account.isEmpty) return;
    final old = _invitations.remove(callId);
    _invitations[callId] = (
      account: account,
      attemptId: attemptId ?? (old?.account == account ? old?.attemptId : null),
      directIncoming: old?.account == account ? old?.directIncoming : null,
      connectedHere: value.connectedCallId == callId,
      handoff: null,
    );
    _trimInvitations();
    _publish(value.connectedCallId);
  }

  /// 仅保留近期场次，避免长连接累积已结束邀请。
  void _trimInvitations() {
    if (_invitations.length > _maxRecentCalls) {
      _invitations.remove(_invitations.keys.first);
    }
  }

  /// 本机入会可更新参会消息；临时多人主叫可以同时补齐对应被叫的接听事实。
  void connected(String callId, {OutgoingMultiCallAcceptance? outgoingMulti}) {
    if (callId.isEmpty) return;
    clearDirectRinging(callId: callId);
    if (_invitations[callId] case final invitation?) {
      _invitations[callId] = (
        account: invitation.account,
        attemptId: invitation.attemptId,
        directIncoming: invitation.directIncoming,
        connectedHere: true,
        handoff: null,
      );
    }
    _publish(callId, outgoingMulti: outgoingMulti);
  }

  /// SDK 确认由同账号另一端处理，只更新对应的邀请且不覆盖本机接通。
  void handledElsewhere(String callId, DirectCallHandoff handoff) {
    final invitation = _invitations[callId];
    if (invitation == null ||
        invitation.connectedHere ||
        invitation.handoff != null ||
        value.connectedCallId == callId) {
      return;
    }
    // 按实际处理顺序移动记录，便于选出最新的接通预览。
    _invitations.remove(callId);
    _invitations[callId] = (
      account: invitation.account,
      attemptId: invitation.attemptId,
      directIncoming: invitation.directIncoming,
      connectedHere: false,
      handoff: handoff,
    );
    _publish(value.connectedCallId);
  }

  /// 清理对应的本机接通状态，旧场次的结束回调不会影响新场次。
  void ended(String callId) {
    if (_localGroupBanner?.callId == callId) setLocalGroupBanner(null);
    clearDirectRinging(callId: callId);
    if (value.connectedCallId == callId) _publish(null);
  }

  /// 注销时删除账号的参会缓存，重新绑定引擎时仅撤销内存状态和在途读取。
  void clear({bool forgetParticipation = true}) {
    final store = _participation;
    _participation = null;
    if (forgetParticipation && store != null) unawaited(_enqueue(store.remove));
    _invitations.clear();
    _joinedGroupCalls.clear();
    _pastGroupCalls.clear();
    _directRinging = null;
    _localGroupBanner = null;
    _publish(null);
  }

  @override
  void dispose() {
    // 释放监听不等于主动退出账号，允许已提交的保存完成。
    _participation = null;
    super.dispose();
  }

  /// 仅把已确认跨端接听的邀请交给聊天展示，不暴露等待和本机接听的内部记录。
  Set<String> get _elsewhereAttempts => {
    for (final entry in _invitations.values)
      if (entry.handoff == DirectCallHandoff.accepted &&
          entry.attemptId != null)
        entry.attemptId!,
  };

  /// 已接听的成员离场后保留事实，直到个人终态接管气泡或本机结束场次。
  OutgoingMultiCallAcceptance? _mergeOutgoingMulti(
    String? connectedCallId,
    OutgoingMultiCallAcceptance? incoming,
  ) {
    final previous = connectedCallId == value.connectedCallId
        ? value.outgoingMultiAcceptance
        : null;
    if (incoming == null) return previous;
    if (previous != null &&
        previous.accountId == incoming.accountId &&
        previous.attemptId == incoming.attemptId) {
      if (previous.peerIds.containsAll(incoming.peerIds)) return previous;
      return (
        accountId: incoming.accountId,
        attemptId: incoming.attemptId,
        peerIds: Set.unmodifiable({...previous.peerIds, ...incoming.peerIds}),
      );
    }
    return (
      accountId: incoming.accountId,
      attemptId: incoming.attemptId,
      peerIds: Set.unmodifiable(incoming.peerIds),
    );
  }

  /// 忽略重复 SDK 状态，避免聊天窗口和摘要无意义刷新。
  void _publish(
    String? connectedCallId, {
    OutgoingMultiCallAcceptance? outgoingMulti,
  }) {
    final elsewhere = _elsewhereAttempts;
    final acceptedElsewhere = <String, String>{};
    final invitations = {
      for (final e in _invitations.entries) e.key: e.value.account,
    };
    final directResults = <String, DirectCallDeviceResult>{};
    DirectCallRinging? directAccepted;
    for (final entry in _invitations.entries) {
      final invitation = entry.value;
      final incoming = invitation.directIncoming;
      final handoff = invitation.handoff;
      if (handoff == DirectCallHandoff.accepted && incoming == null) {
        acceptedElsewhere[entry.key] = invitation.account;
      }
      if (incoming != null && handoff != null) {
        directResults[entry.key] = (
          accountId: invitation.account,
          peerId: incoming.peerId,
          handoff: handoff,
        );
        if (handoff == DirectCallHandoff.accepted) directAccepted = incoming;
      }
    }
    final attempt = _invitations[connectedCallId]?.attemptId;
    final accepted = _mergeOutgoingMulti(connectedCallId, outgoingMulti);
    if (value.connectedCallId == connectedCallId &&
        value.directRinging == _directRinging &&
        value.directAccepted == directAccepted &&
        value.connectedAttempt == attempt &&
        value.outgoingMultiAcceptance == accepted &&
        value.localGroupBanner == _localGroupBanner &&
        mapEquals(value.joinedGroupCalls, _joinedGroupCalls) &&
        mapEquals(value.pastGroupCalls, _pastGroupCalls) &&
        mapEquals(value.groupAcceptedElsewhere, acceptedElsewhere) &&
        mapEquals(value.invitedAccounts, invitations) &&
        mapEquals(value.directResults, directResults) &&
        setEquals(value.acceptedElsewhereAttempts, elsewhere)) {
      return;
    }
    value = CallMessageDeviceState(
      connectedCallId: connectedCallId,
      directRinging: _directRinging,
      connectedAttempt: attempt,
      outgoingMultiAcceptance: accepted,
      localGroupBanner: _localGroupBanner,
      joinedGroupCalls: Map.unmodifiable(_joinedGroupCalls),
      pastGroupCalls: Map.unmodifiable(_pastGroupCalls),
      groupAcceptedElsewhere: Map.unmodifiable(acceptedElsewhere),
      invitedAccounts: Map.unmodifiable(invitations),
      acceptedElsewhereAttempts: Set.unmodifiable(elsewhere),
      directResults: Map.unmodifiable(directResults),
      directAccepted: directAccepted,
    );
  }
}

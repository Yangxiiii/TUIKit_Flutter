import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:tencent_cloud_chat_sdk/enum/V2TimAdvancedMsgListener.dart';
import 'package:tencent_cloud_chat_sdk/enum/V2TimSignalingListener.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_message_manager.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_signaling_manager.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_message.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart'
    show
        CallMessageDeviceState,
        OutgoingMultiCallAcceptance,
        LocalGroupCallBanner,
        DirectCallRinging,
        DirectCallDeviceResult,
        DirectCallHandoff;

import 'group_call_participation_store.dart';

/// 宿主按登录会话提供只读查询，交接完成时可复用已核验的空闲结果。
abstract interface class RemoteCallOccupancy
    implements ValueListenable<CallMessageDeviceState> {
  /// 返回本轮查询的解绑函数，旧登录释放时不能覆盖新登录。
  VoidCallback bindRemoteIdleCheck(
    Future<bool?> Function(String account) check,
  );

  /// 只解除匹配的占用，聊天摘要和同场重入仍保留原接听代次。
  bool confirmRemoteIdle(
    ({String account, String callId, int revision}) remote,
  );
}

/// 按登录会话跟踪本机展示和异端通话占用，仅持久化本机实际群参会事实。
final class CallMessageDeviceTracker
    extends ValueNotifier<CallMessageDeviceState>
    implements RemoteCallOccupancy {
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

  /// 新邀请和本机接通撤销当前限制，历史接听记录仍由邀请表单独维护。
  ({String account, String callId, int revision})? _remoteAcceptance;

  /// 仅本轮异端接听占用账号，结束后保留接听代次供同场重入及历史展示。
  ({String? groupId, Duration Function() elapsed})? _remoteBusy;

  /// 只在用户主动尝试加入另一场时查询本人，不触发清理或挂断。
  Future<bool?> Function(String account)? _checkIdle;

  @override
  VoidCallback bindRemoteIdleCheck(
    Future<bool?> Function(String account) check,
  ) {
    _checkIdle = check;
    return () {
      if (identical(_checkIdle, check)) _checkIdle = null;
    };
  }

  /// 弱网下旧会话或上一轮接听的回包不得解除新占用。
  Future<bool?> _recheckRemoteIdle(
    ({String account, String callId, int revision}) remote,
  ) async {
    final check = _checkIdle;
    final busy = _remoteBusy;
    if (check == null || remote != _remoteAcceptance || busy == null) {
      return null;
    }
    final idle = await check(remote.account);
    if (!identical(check, _checkIdle) ||
        remote != _remoteAcceptance ||
        busy != _remoteBusy ||
        value.connectedCallId != null) {
      return null;
    }
    if (idle != true) return idle;
    return confirmRemoteIdle(remote);
  }

  @override
  bool confirmRemoteIdle(
    ({String account, String callId, int revision}) remote,
  ) {
    if (_remoteAcceptance != remote || value.connectedCallId != null) {
      return false;
    }
    if (_remoteBusy != null) {
      _remoteBusy = null;
      _publish(null);
    }
    return true;
  }

  /// 本机可能先撤铃再收到异端接听，只保留最近一次群来电来源，不计为参会。
  ({String account, String callId, String groupId})? _incomingGroup;

  /// 当前登录独占的结束信令订阅，换号或销毁时只移除自己的监听。
  ({V2TIMSignalingManager manager, V2TimSignalingListener listener})? _signals;

  /// 仅监听在线新消息，挂断未分发到信令监听时也能解除本轮占用。
  ({V2TIMMessageManager manager, V2TimAdvancedMsgListener listener})? _messages;

  /// 跨登录递增，避免旧页面的离场确认命中同账号同场的新邀请。
  int _acceptanceRevision = 0;

  /// 保留本次振铃的首次观测时间，SDK 补齐场次标识时沿用。
  DirectCallRinging? _directRinging;

  /// 普通单聊接通后仅保留当前场次的展示资料，不写入历史或群参会记录。
  DirectCallRinging? _directConnected;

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

  /// 通话登录成功后先绑定当前账号的挂断信令和实时消息，再恢复本机参会记录。
  Future<void> restoreGroupCalls(
    GroupCallParticipationStore store, {
    V2TIMSignalingManager? signals,
    V2TIMMessageManager? messages,
  }) {
    final previous = _participation;
    if (previous != null &&
        (previous.accountId != store.accountId ||
            previous.sdkAppId != store.sdkAppId)) {
      clear(forgetParticipation: false);
    }
    _participation = store;
    _unbindEndListeners();
    if (signals != null) {
      final listener = V2TimSignalingListener(
        onReceiveNewInvitation: (id, inviter, group, users, raw) {
          // 同账号重登也会更换存储实例，迟到的旧回调不能释放新会话。
          if (_participation != store || _remoteBusy == null) return;
          _handleRemoteEnd(store.accountId, id, inviter, group, users, raw);
        },
      );
      _signals = (manager: signals, listener: listener);
      unawaited(
        _updateListener(() => signals.addSignalingListener(listener: listener)),
      );
    }
    if (messages != null) {
      final listener = V2TimAdvancedMsgListener(
        onRecvNewMessage: (message) {
          if (_participation != store || _remoteBusy == null) return;
          _handleEndMessage(store.accountId, message);
        },
      );
      _messages = (manager: messages, listener: listener);
      unawaited(
        _updateListener(
          () => messages.addAdvancedMsgListener(listener: listener),
        ),
      );
    }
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

  /// IM 监听注册失败时保留接听保护，不能中断通话登录或登出。
  Future<void> _updateListener(Future<void> Function() update) async {
    try {
      await update();
    } on Object catch (error) {
      debugPrint('异端通话结束监听更新失败（${error.runtimeType}）');
    }
  }

  /// 仅注销当前账号的两个监听，保留群结果记录等其他业务的订阅。
  void _unbindEndListeners() {
    final messages = _messages;
    _messages = null;
    if (messages != null) {
      unawaited(
        _updateListener(
          () => messages.manager.removeAdvancedMsgListener(
            listener: messages.listener,
          ),
        ),
      );
    }
    final signals = _signals;
    _signals = null;
    if (signals == null) return;
    unawaited(
      _updateListener(
        () =>
            signals.manager.removeSignalingListener(listener: signals.listener),
      ),
    );
  }

  /// 只处理实时通话消息，以 SDK 发送者和会话核对身份，避免仅凭正文解除占用。
  void _handleEndMessage(String account, V2TimMessage message) {
    final raw = message.customElem?.data;
    final sender = message.sender;
    if (raw == null || raw.isEmpty || sender == null || sender.isEmpty) return;
    final group = message.groupID ?? '';
    final peer =
        _invitations[_remoteAcceptance?.callId]?.directIncoming?.peerId;
    final conversation = message.userID;
    // 本人另一端同步的消息可由本人发送，对端发来的单聊必须属于该对端会话。
    if (message.isSelf == true && sender != account) return;
    final expectedPeer = sender == account ? peer : sender;
    if (group.isEmpty &&
        expectedPeer != null &&
        conversation != null &&
        conversation.isNotEmpty &&
        conversation != expectedPeer) {
      return;
    }
    if (group.isNotEmpty && group != value.remoteGroupId) return;
    try {
      final envelope = jsonDecode(raw);
      if (envelope is! Map || envelope['actionType'] != 1) return;
      final id = envelope['inviteID'];
      final users = envelope['inviteeList'];
      final inviter = envelope['inviter'];
      // 本人从 PC 挂断时，兼容邀请人仍为原来电方的同步消息。
      final selfHangup = sender == account && peer != null && inviter == peer;
      if (id is! String ||
          id.trim().isEmpty ||
          (users != null && users is! List) ||
          (envelope['groupID'] ?? '') != group ||
          (inviter != sender && !selfHangup)) {
        return;
      }
      _handleRemoteEnd(
        account,
        id,
        sender,
        group,
        users ?? const [],
        envelope['data'],
      );
    } on FormatException {
      // 其他业务的自定义消息不一定是 JSON。
      return;
    }
  }

  /// 信令回调与实时消息共用同场校验，任一路先到都只释放一次，保留接听历史。
  void _handleRemoteEnd(
    String account,
    String inviteId,
    String inviter,
    String group,
    List<Object?> users,
    Object? raw,
  ) {
    final remote = _remoteAcceptance;
    if (remote == null || remote.account != account || inviter.isEmpty) return;
    final peer = _invitations[remote.callId]?.directIncoming?.peerId;
    // 安卓视频挂断会带仅含空格的受邀者列表。只忽略空占位，明确指向别人的记录不能解锁。
    var hasRecipient = false;
    for (final id in users) {
      if (id is! String) return;
      if (id.trim().isNotEmpty) hasRecipient = true;
    }
    // 群内其他成员挂断不能证明本人离场，仍由原群名单判断。
    if (inviter != account &&
        (group.isNotEmpty ||
            (peer != null && inviter != peer) ||
            (hasRecipient && !users.contains(account)))) {
      return;
    }
    try {
      // 信令回调给内层文本，实时消息的 data 兼容 JSON 字符串和对象。
      final signal = raw is String ? jsonDecode(raw) : raw;
      if (signal is! Map ||
          (signal['businessID'] != 'rtc_call' &&
              signal['businessID'] != 'av_call')) {
        return;
      }
      final data = signal['data'];
      if (data != null && data is! Map) return;
      final command = data?['cmd'];
      final seconds = signal['call_end'];
      // 旧端可以只给时长，零秒也有效。切换媒体、普通邀请和畸形回执不能解锁。
      if (command != 'hangup' &&
          (command != null || seconds is! int || seconds < 0)) {
        return;
      }
      // 与聊天气泡沿用相同的场次优先级，旧端缺少业务场次时使用腾讯原始邀请标识。
      final callId =
          [
                signal['call_id'],
                signal['callId'],
                data?['call_id'],
                data?['callId'],
              ]
              .whereType<String>()
              .where((id) => id.trim().isNotEmpty)
              .firstOrNull ??
          inviteId;
      if (callId != remote.callId) return;
    } on FormatException {
      return;
    }
    _remoteBusy = null;
    _publish(value.connectedCallId);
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
        !banner.joined &&
        banner.callerId != banner.accountId &&
        banner.callId.isNotEmpty &&
        banner.groupId.isNotEmpty) {
      _incomingGroup = (
        account: banner.accountId,
        callId: banner.callId,
        groupId: banner.groupId,
      );
    }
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
    // 引擎接通可能早于等待快照，重复等待不能把已接通的气泡退回振铃。
    final connected = _directConnected;
    if (connected != null &&
        connected.accountId == accountId &&
        connected.peerId == peerId &&
        connected.isCaller == isCaller &&
        (connected.callId.isEmpty ||
            connected.callId == callId ||
            callId.isEmpty)) {
      // 主叫先接通后拿到正式标识时，只补标识，保留接通状态和原时间。
      if (connected.callId.isEmpty && callId.isNotEmpty) acceptDirect(callId);
      return;
    }
    _directConnected = null;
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
    // 鸿蒙的聊天通道可能先收到接通事件，等带场次的单聊资料到齐后直接展示接听。
    if (sdkId.isNotEmpty && sdkId == value.connectedCallId) {
      _connectDirect(sdkId);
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
    if (_remoteAcceptance?.callId == callId &&
        _remoteAcceptance?.account == account) {
      _remoteAcceptance = null;
      _remoteBusy = null;
    }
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

  /// 本人状态可先于引擎接通通知到达，只更新单聊展示，不提前触发参会副作用。
  void acceptDirect(String callId) {
    if (_directRinging == null &&
        (_directConnected?.callId != '' || callId.isEmpty)) {
      return;
    }
    _connectDirect(callId);
    _publish(value.connectedCallId);
  }

  /// 同场振铃和接通只发布一次，避免列表先清空再插回。主叫可稍后补齐场次。
  void _connectDirect(String callId) {
    final call = _directRinging ?? _directConnected;
    if (call == null ||
        (call.callId.isNotEmpty &&
            callId.isNotEmpty &&
            call.callId != callId)) {
      return;
    }
    _directRinging = null;
    _directConnected = call.callId == callId || callId.isEmpty
        ? call
        : (
            accountId: call.accountId,
            peerId: call.peerId,
            callId: callId,
            isCaller: call.isCaller,
            isVideo: call.isVideo,
            startedAtSeconds: call.startedAtSeconds,
          );
  }

  /// 本机入会可更新参会消息；临时多人主叫可以同时补齐对应被叫的接听事实。
  void connected(String callId, {OutgoingMultiCallAcceptance? outgoingMulti}) {
    if (callId.isEmpty) return;
    if (_remoteAcceptance?.callId == callId) {
      _remoteAcceptance = null;
      _remoteBusy = null;
    }
    _connectDirect(callId);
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

  /// 仅更新对应邀请的历史。即使邀请缺失，也保留引擎已确认的同账号加入限制。
  void handledElsewhere(
    String callId,
    DirectCallHandoff handoff, {
    String? account,
    int? nativeRevision,
  }) {
    final invitation = _invitations[callId];
    if (callId.isEmpty ||
        invitation?.connectedHere == true ||
        _directConnected?.callId == callId ||
        invitation?.handoff != null ||
        value.connectedCallId == callId) {
      return;
    }
    // 鸿蒙代次由原生生成，加入时交回同一引擎核对，避免桥接期间换场。
    final owner = account ?? invitation?.account;
    if ((invitation != null && owner != invitation.account) ||
        (_participation != null && owner != _participation?.accountId)) {
      return;
    }
    if (handoff == DirectCallHandoff.accepted &&
        owner != null &&
        owner.isNotEmpty) {
      // 缺失邀请时也要去重，重复结束回调不能重置已确认的离场。
      if (_remoteAcceptance?.account == owner &&
          _remoteAcceptance?.callId == callId &&
          (nativeRevision == null ||
              _remoteAcceptance?.revision == nativeRevision)) {
        return;
      }
      _remoteAcceptance = (
        account: owner,
        callId: callId,
        revision: nativeRevision ?? ++_acceptanceRevision,
      );
      final group = _incomingGroup;
      final clock = Stopwatch()..start();
      _remoteBusy = (
        groupId: group?.account == owner && group?.callId == callId
            ? group?.groupId
            : null,
        elapsed: () => clock.elapsed,
      );
    }
    if (invitation == null) {
      _publish(value.connectedCallId);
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

  /// 本机因异端接听撤铃也会触发结束，不能在此释放异端占用。
  void ended(String callId) {
    if (_localGroupBanner?.callId == callId) setLocalGroupBanner(null);
    clearDirectRinging(callId: callId);
    // 本机状态先于引擎接通回调时也需要回收，旧场次不能撤下新气泡。
    if (_directConnected?.callId == callId || _directConnected?.callId == '') {
      _directConnected = null;
    }
    _publish(value.connectedCallId == callId ? null : value.connectedCallId);
  }

  /// 注销时删除账号的参会缓存，重新绑定引擎时仅撤销内存状态和在途读取。
  void clear({bool forgetParticipation = true}) {
    final store = _participation;
    _participation = null;
    _unbindEndListeners();
    if (forgetParticipation && store != null) unawaited(_enqueue(store.remove));
    _invitations.clear();
    _remoteAcceptance = null;
    _remoteBusy = null;
    _incomingGroup = null;
    _joinedGroupCalls.clear();
    _pastGroupCalls.clear();
    _directRinging = null;
    _directConnected = null;
    _localGroupBanner = null;
    _publish(null);
  }

  @override
  void dispose() {
    // 释放监听不等于主动退出账号，允许已提交的保存完成。
    _checkIdle = null;
    _participation = null;
    _unbindEndListeners();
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
        value.remoteAcceptance == _remoteAcceptance &&
        value.remoteBusy == _remoteBusy &&
        value.directRinging == _directRinging &&
        value.directConnected == _directConnected &&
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
    final remote = _remoteAcceptance;
    value = CallMessageDeviceState(
      remoteAcceptance: remote,
      remoteBusy: _remoteBusy,
      recheckRemoteIdle: remote == null || _remoteBusy == null
          ? null
          : () => _recheckRemoteIdle(remote),
      connectedCallId: connectedCallId,
      directRinging: _directRinging,
      directConnected: _directConnected,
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

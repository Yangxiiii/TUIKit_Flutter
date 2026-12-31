import 'dart:async';
import 'dart:convert';

import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';

/// 安卓真实群来电收不到结束事件时，按邀请隔离两次名单复核。计时本身不能判定未接。
final class AndroidGroupInviteCheck {
  AndroidGroupInviteCheck({
    required this.groupId,
    required this.callId,
    required this.account,
    required bool Function() stillWaiting,
    required bool Function() expire,
  }) : _stillWaiting = stillWaiting,
       _expire = expire {
    restartWindow();
  }

  /// 原始群号，禁止用会话编号或其他群的属性确认结束。
  final String groupId;

  /// 收邀时的场次，仅在当前本地邀请代次内有效。
  final String callId;

  /// 等待接听的本人，仍在名单时不能清场。
  final String account;

  /// 每次跨过异步边界都复核登录、场次和本人状态。
  final bool Function() _stillWaiting;

  /// 由引擎桥最后核对是否已接通或仍有操作在途。
  final bool Function() _expire;

  /// 沿用 OA 首次邀请的等待窗口，其他端的实际有效期仍需通过名单核实。
  static const _initialWait = Duration(seconds: 45);

  /// 避开群属性更新的短暂空档，两次主动读取必须分开完成。
  static const _confirmDelay = Duration(seconds: 3);

  /// 各次回查间隔与群聊横幅一致，连续失败后只在新事件到达时再查。
  static const _retryDelay = Duration(seconds: 15);

  /// 当前振铃窗口或下一次名单复核，离场和换轮时立即取消。
  Timer? _timer;

  /// 信令成功后额外等待接通事件，接近振铃窗口末尾点击也要保留完整等待时间。
  Timer? _answerGrace;

  /// 收到更新或按钮操作后，在途的旧回查不得再决定当前邀请的去留。
  int _revision = 0;

  /// 是否已经过正常振铃窗口。
  bool _due = false;

  /// 接听授权、信令和拒接期间不根据名单结束邀请。
  bool _acting = false;

  /// 旧版可能重复投递相同标识。重新观察一整个窗口，但保留正在处理的按钮操作。
  void restartWindow() {
    _cancel();
    _due = false;
    _timer = Timer(_initialWait, () {
      _due = true;
      refresh();
    });
  }

  /// 接听或拒接优先于后台复核。成功回执后也要留出真实接通通知的时间。
  void actionChanged({required bool pending, bool succeeded = false}) {
    _answerGrace?.cancel();
    _answerGrace = null;
    _acting = pending;
    if (_due) _cancel();
    if (pending) return;
    if (succeeded) {
      _answerGrace = Timer(_retryDelay, () {
        _answerGrace = null;
        refresh();
      });
      return;
    }
    refresh();
  }

  /// 属性推送只作重新查询的触发条件，不能用迟到推送直接确认本轮已失效。
  void refresh() {
    if (!_due || _acting || _answerGrace != null) return;
    _cancel();
    unawaited(_check(_revision, retries: 2));
  }

  /// 异常、缺失或不匹配的回包均不能证明本场结束，允许后续恢复时再次确认。
  Future<void> _check(
    int revision, {
    required int retries,
    bool confirming = false,
  }) async {
    bool current() => revision == _revision && _stillWaiting();
    if (!current()) return;
    var ended = false;
    try {
      final result = await TencentImSDKPlugin.v2TIMManager
          .getGroupManager()
          .getGroupAttributes(
            groupID: groupId,
            keys: const ['inner_attr_kit_info'],
          )
          .timeout(const Duration(seconds: 5));
      ended =
          result.code == 0 && _endedRoster(result.data?['inner_attr_kit_info']);
    } on Object {
      // 断网或解析失败时保留原邀请，不能沿用上次单人名单。
      ended = false;
    }
    if (!current()) return;
    // 两次查询必须属于同一轮且都证明本人缺席。任一次异常都要从头确认。
    if (ended && !confirming) {
      _timer = Timer(
        _confirmDelay,
        () => _check(revision, retries: retries, confirming: true),
      );
      return;
    }
    if (ended && _expire()) return;
    if (retries > 0 && current()) {
      _timer = Timer(_retryDelay, () => _check(revision, retries: retries - 1));
    }
  }

  /// 腾讯动态属性允许省略群号，查询本身已限定原群。明确的跨群、旧场和损坏的名单一律跳过。
  bool _endedRoster(String? raw) {
    if (raw == null || raw.isEmpty) return false;
    final data = jsonDecode(raw);
    if (data is! Map<String, dynamic> ||
        data['business_type'] != 'callkit' ||
        data['call_id'] != callId ||
        (data.containsKey('group_id') && data['group_id'] != groupId)) {
      return false;
    }
    final users = data['user_list'];
    if (users is! List || users.length > 1) return false;
    if (users.isEmpty) return true;
    final user = users.single;
    if (user is! Map<String, dynamic>) return false;
    final id = user['userid'];
    return id is String && id.isNotEmpty && id.trim() == id && id != account;
  }

  /// 作废已发出但尚未返回的查询，并撤销下一次定时任务。
  void _cancel() {
    _revision++;
    _timer?.cancel();
    _timer = null;
  }

  /// 接通、离场、重邀或切号后，即使旧操作完成也不能重启复核。
  void dispose() {
    _due = false;
    _answerGrace?.cancel();
    _cancel();
  }
}

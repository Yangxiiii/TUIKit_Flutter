import 'package:tencent_calls_uikit/src/state/group_control_state.dart';

/// 将真实执行结果转换为界面说明，不把消息发送成功当成设备成功。
String groupControlOutcomeText(GroupControlOutcome outcome) =>
    switch (outcome.status) {
      GroupControlStatus.success => '设备状态已确认',
      GroupControlStatus.timeout => '等待设备确认超时',
      GroupControlStatus.expired => '操作已过期',
      GroupControlStatus.unconfirmed => '设备状态尚未确认',
      GroupControlStatus.denied => outcome.error ?? '设备权限未允许',
      GroupControlStatus.unavailable => outcome.error ?? '设备暂不可用',
      GroupControlStatus.failed => outcome.error ?? '设备执行失败',
    };

/// 显示对应设备的失败，等待策略同步时成员仍可自行开启设备。
String? groupDeviceHint(
    GroupControlState? state, String userId, GroupControlDevice device) {
  if (state == null) return null;
  final result = state.resultsByDevice[(userId, device)];
  return result != null && !result.success
      ? groupControlOutcomeText(result)
      : null;
}

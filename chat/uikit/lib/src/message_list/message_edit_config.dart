import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/foundation.dart';

/// 宿主提供编辑权限与SDK保存能力，UIKit仅协调输入和展示，不自行维护成功次数。
class ChatMessageEditConfig {
  const ChatMessageEditConfig({
    required this.canEdit,
    required this.prepare,
    required this.save,
    this.saveRich,
    required this.onMessageWindowChanged,
    this.editedMessageIds = const {},
    this.isArchivedMessageEdited,
  });

  /// 同步决定菜单资格；提交前宿主仍须从SDK复核所有权、时限与次数。
  final bool Function(MessageInfo message) canEdit;

  /// 返回同一版本的原文和提及扩展，失败时不进入编辑状态。
  final Future<
          ({
            String? text,
            String? richData,
            String? cloudCustomData,
            String? error
          })>
      Function(String messageId) prepare;

  /// 原消息正文与提及位置一并保存，不发送新消息。失败时返回文案并保留输入。
  final Future<String?> Function(
      String messageId, String text, List<Map<String, Object>> mentions) save;

  /// 提交同一条图文的最终载荷、提及和开始编辑时的原始载荷，供宿主复核版本。
  final Future<String?> Function(String messageId, String data,
      List<Map<String, Object>> mentions, String originalRichData)? saveRich;

  /// 当前窗口的稳定消息标识，用于宿主批量派生SDK附加数据。
  final ValueChanged<List<String>> onMessageWindowChanged;

  /// SDK已确认编辑成功的消息集合；仅控制标签，不写入正文。
  final Set<String> editedMessageIds;

  /// 归档消息可能不在 SDK 缓存中，由宿主根据接口快照判定编辑标签。
  final bool Function(MessageInfo message)? isArchivedMessageEdited;
}

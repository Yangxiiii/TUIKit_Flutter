import 'package:app_ui/app_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_message.dart';

/// 仅供 Flutter 消费的发送超时结果，不作为腾讯 IM 请求参数。
abstract final class ChatSendTimeout {
  /// 消息已提交，等待 IM 回包超时。
  static const message = -70001;

  /// IM 传输本机附件时长时间没有新进度。
  static const upload = -70002;

  /// 标记本机暂判超时的消息副本，重发前需要先查询真实状态。
  static final _unconfirmed = Expando<bool>();

  /// 本地重载的超时副本也需保留重发前核对行为。
  static V2TimMessage markUnconfirmed(V2TimMessage snapshot) {
    _unconfirmed[snapshot] = true;
    return snapshot;
  }

  /// SDK 明确失败的消息可沿用普通重发流程。
  static bool needsReconciliation(V2TimMessage? snapshot) =>
      snapshot != null && _unconfirmed[snapshot] == true;

  /// 迟到成功时也更新旧快照的标记，已打开的重发确认框可据此退出。
  static void markConfirmed(V2TimMessage? snapshot) {
    if (needsReconciliation(snapshot)) _unconfirmed[snapshot!] = false;
  }

  /// 查询在途时也可能确认送达，优先采纳该结果。
  static bool wasConfirmed(V2TimMessage? snapshot) =>
      snapshot != null && _unconfirmed[snapshot] == false;

  /// 从发送失败事件中识别客户端超时。
  static bool contains(int? code) => code == message || code == upload;

  /// 使用与发送阶段对应的超时反馈。
  static String description(BuildContext context, int? code) => code == upload
      ? AppLocalization.text(
          context,
          LocaleKeys.chat_uikit_uploadTimeout,
          '文件上传超时，请重试',
        )
      : AppLocalization.text(
          context,
          LocaleKeys.chat_uikit_sendTimeout,
          '消息发送超时，请重试',
        );
}

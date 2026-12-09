import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/material.dart';
import 'package:tencent_chat_uikit/src/message_list/message_list_config.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/calling_message_data_provider.dart';

import 'system_message_widget.dart';
import 'text_message_widget.dart';

/// 展示通话记录，按原媒体类型回拨单聊或交给宿主打开群选人页。
class CallMessageWidget extends StatelessWidget {
  const CallMessageWidget({
    super.key,
    required this.message,
    required this.isSelf,
    required this.maxWidth,
    required this.config,
    this.bubbleKey,
    this.backgroundBuilder,
    this.onResendTap,
    this.isInMergedDetailView = false,
    this.allowCallActions = true,
    this.directPeerId,
    this.onCallMessageClick,
    this.viewerId,
  });

  /// 已有通话记录，当前会话缺省时只允许从普通单聊收发方解析对端。
  final MessageInfo message;

  /// 展示方向由外层提供，可与通话信令的实际发送方不同。
  final bool isSelf;

  /// 外层消息项分配的最大宽度，单位为逻辑像素。
  final double maxWidth;

  /// 聊天列表的气泡圆角、时间与回执配置。
  final MessageListConfigProtocol config;

  /// 供外层定位气泡正文的稳定锚点。
  final GlobalKey? bubbleKey;

  /// 由外层协调普通背景、引用及高亮。
  final BackgroundBuilder? backgroundBuilder;

  /// 由调用方处理失败消息重发。
  final VoidCallback? onResendTap;

  /// 合并详情中使用只读消息展示配置。
  final bool isInMergedDetailView;

  /// 消息多选时关闭回拨和群选人，点击由外部消息行处理。
  final bool allowCallActions;

  /// 当前单聊的对端账号，临时多人记录需要此身份才能直接呼叫。
  final String? directPeerId;

  /// 点击单聊记录时传递对端用户标识及原媒体类型，缺省时仅展示记录。
  final void Function(String userID, bool isVideoCall)? onCallMessageClick;

  /// 离线预览可显式提供查看账号；生产默认读取当前登录账号。
  final String? viewerId;

  @override
  Widget build(BuildContext context) {
    final provider =
        CallingMessageDataProvider(message, context, viewerId: viewerId);
    if (!provider.isCallingSignal || provider.content.isEmpty) {
      return Container();
    }

    final group = provider.participantType == CallParticipantType.group;
    final media = switch (provider.streamMediaType) {
      CallStreamMediaType.audio => CallMediaType.audio,
      CallStreamMediaType.video => CallMediaType.video,
      CallStreamMediaType.unknown => null,
    };
    final onTap = _callAction(context, provider, media);
    final identifier = 'tim.message.call.${message.msgID}';
    // 腾讯原生群提示沿用系统样式，业务发起与个人结果使用普通气泡。
    if (group && provider.personalRecord == null && !provider.isCallStart) {
      return Semantics(
        identifier: identifier,
        child: InkWell(
          onTap: onTap,
          child: SystemMessageWidget(customContent: provider.content),
        ),
      );
    }

    final isVideo = media == CallMediaType.video;
    final invitationEnded = const [
      CallProtocolType.cancel,
      CallProtocolType.reject,
      CallProtocolType.timeout,
      CallProtocolType.lineBusy
    ].contains(provider.protocolType);
    final accepted = config.acceptedCallAttempt;
    final device = config.callMessageDeviceState;
    return Semantics(
      identifier: identifier,
      child: TextMessageWidget(
        message: message,
        isSelf: isSelf,
        maxWidth: maxWidth,
        config: config,
        bubbleKey: bubbleKey,
        backgroundBuilder: backgroundBuilder,
        onResendTap: onResendTap,
        isInMergedDetailView: isInMergedDetailView,
        onTap: onTap,
        contentBuilder: (style) => Row(
          mainAxisSize: MainAxisSize.min,
          textDirection:
              isSelf ? TextDirection.rtl : Directionality.of(context),
          children: [
            Icon(
                isVideo
                    ? AppIcons.cameraOn
                    : (invitationEnded ? AppIcons.phone2 : AppIcons.phone3),
                size: 20,
                color: style.color),
            const SizedBox(width: 8),
            Flexible(
              // 接听相关气泡可用同场本机状态修正文案，通话时长等终态仍直接显示。
              child: !provider.usesDeviceState ||
                      (accepted == null && device == null)
                  ? Text(provider.content, style: style)
                  : AnimatedBuilder(
                      animation: Listenable.merge([accepted, device]),
                      builder: (_, __) => Text(
                        provider.contentForAcceptedAttempt(
                          accepted?.value,
                          deviceState: device?.value,
                        ),
                        style: style,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// 只在会话允许操作时路由通话；临时多人气泡以当前单聊对端为准。
  VoidCallback? _callAction(BuildContext context,
      CallingMessageDataProvider provider, CallMediaType? mediaType) {
    if (!allowCallActions || isInMergedDetailView) return null;
    if (provider.participantType == CallParticipantType.group) {
      final open = config.onGroupCallBubbleTap;
      return open == null ? null : () => open(context, mediaType);
    }

    final redial = onCallMessageClick;
    if (redial == null ||
        (provider.isTemporaryMultiParty && directPeerId == null)) {
      return null;
    }
    final peerId = directPeerId ??
        (message.isSentBySelf ? message.to : message.from.userID);
    if (peerId.isEmpty) return null;
    return () {
      // 旧记录缺少媒体时不能把视频误拨成语音。
      if (mediaType == null) {
        AppToast.show('无法识别这条通话记录的类型', context: context);
        return;
      }
      redial(peerId, mediaType == CallMediaType.video);
    };
  }
}

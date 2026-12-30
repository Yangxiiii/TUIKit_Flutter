import 'dart:async';

import 'package:app_core/app_core.dart';
import 'package:flutter/foundation.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:atomic_x_core/impl/message/message_input_store_impl.dart';
import 'package:atomic_x_core/impl/message/message_list_store_impl.dart';
import 'package:atomic_x_core/impl/message/message_action_store_impl.dart';

import 'chat_media_sender.dart';
import 'message_input_config.dart';
import 'rich_content_attachment_upload.dart';
import 'rich_content_draft.dart';

part 'rich_content_outbox.dart';

/// 群提及通过宿主代发，回查真实消息后交接本地占位。
typedef RichMentionDelivery = Future<CompletionHandler> Function(
  CustomMessagePayload payload,
  ValueChanged<MessageInfo> handOff,
);

/// 本地气泡持有完整发送任务，上传与 SDK 发送共用发送态；收起或销毁输入框不丢失任务。
/// 本地路径只保存在内存草稿，继承的 customData 始终为空，不能作为远端消息发送。
/// 同一登录期间重建消息窗口仍能接回任务，退出账号时清除。
final class PendingRichContentMessage extends CustomMessagePayload {
  PendingRichContentMessage({
    required RichContentDraft draft,
    required String conversationID,
    required SendMessageOption option,
    required ActionGuard guard,
    required MessageInputStore store,
    RichContentAttachmentUploader? uploader,
    ChatMediaSender? mediaSender,
    bool Function()? canSend,
    RichMentionDelivery? sendMention,
    String? searchText,
  })  : _draft = draft,
        _conversationID = conversationID,
        _option = option,
        _guard = guard,
        _store = store,
        _uploader = uploader,
        _mediaSender = mediaSender,
        _canSend = canSend,
        _sendMention = sendMention,
        _searchText = searchText {
    final group = ChatUtil.getGroupID(conversationID);
    final user = LoginStore.shared.loginState.loginUserInfo;
    _accountID = user?.userID ?? '';
    message = MessageInfo(
      msgID:
          'oa_rich_${DateTime.now().microsecondsSinceEpoch}_${identityHashCode(this)}',
      status: MessageStatus.sending,
      timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      isSentBySelf: true,
      conversationType:
          group.isNotEmpty ? ConversationType.group : ConversationType.c2c,
      to: group.isNotEmpty ? group : ChatUtil.getUserID(conversationID),
      from: MessageSenderInfo(
        userID: _accountID,
        nickname: user?.nickname ?? '',
        avatarURL: user?.avatarURL ?? '',
      ),
      messageType: MessageType.custom,
      messagePayload: this,
      atUserList: option.atUserList ?? const [],
      needReadReceipt: option.needReadReceipt,
      quoteInfo: option.quotedMessage == null
          ? null
          : MessageQuoteInfo(
              msgID: option.quotedMessage!.msgID,
              timestamp: option.quotedMessage!.timestamp ?? 0,
              sequence: option.quotedMessage!.sequence ?? 0,
              sender: option.quotedMessage!.from,
              messageType: option.quotedMessage!.messageType,
              messagePayload: option.quotedMessage!.messagePayload,
            ),
    );
  }

  /// 最新上传结果保留在任务中，失败重试不重复上传已成功的媒体或封面。
  RichContentDraft _draft;

  /// 本地展示数据；只有上传后的 toMessage 结果可以进入 SDK。
  RichContentDraft get draft => _draft;

  /// 占位与重试共用同一消息 ID，SDK 创建真实消息后才删除这一行。
  late final MessageInfo message;

  /// 发送绑定创建任务时的账号，切换账号后禁止继续发送旧草稿。
  late final String _accountID;

  /// 发送及重试均绑定首次提交的会话。
  final String _conversationID;

  /// 从主列表或详情重试时始终使用原会话。
  String get conversationID => _conversationID;

  /// 登录切换立即终止旧任务，防止相同账号重新进入时接收旧回包。
  bool _expired = false;

  /// SDK 接管后主列表使用真实行，详情沿用原占位直到正式回执。
  MessageInfo? _sdkMessage;

  /// 详情重发也必须对账并删除已交给 SDK 的失败行。
  MessageInfo? get sdkMessage => _sdkMessage;

  /// 供上传位置和详情按真实消息标识合并，群提及代发不保证保留扩展字段。
  String? get sdkMessageId => _sdkMessage?.msgID;

  /// 引用、回执、提及及推送均固定为点击发送时的选项。
  final SendMessageOption _option;
  final ActionGuard _guard;
  final MessageInputStore _store;
  final RichContentAttachmentUploader? _uploader;
  final ChatMediaSender? _mediaSender;

  /// 等待期间会话可能变为只读，交给 SDK 或代发前须再次校验。
  final bool Function()? _canSend;

  /// 带群提及的图文只走提交时确定的业务代发，不能回落到普通 SDK 发送。
  final RichMentionDelivery? _sendMention;

  /// 搜索正文与通知文案分开，不能把本地路径或媒体索引词拼进推送。
  final String? _searchText;

  /// 立即发布本地气泡，后台执行上传与发送；失败保留气泡供用户重试。
  void start() {
    unawaited(send());
  }

  /// 上传全部完成后只发送一份远端自定义消息；已有本机失败行时只移交正式气泡。
  Future<CompletionHandler> send({
    bool showLocalMessage = true,
    void Function()? onHandedOff,
  }) =>
      _guard.singleFlight(
        'tim.rich-send:${message.msgID}',
        () async {
          if (_sdkMessage != null ||
              _expired ||
              message.status == MessageStatus.sendSuccess) {
            return CompletionHandler()..errorCode = -1;
          }
          // 主列表在 SDK 创建消息时即交接，详情页要等到回执才更新计数。
          void handOff(MessageInfo actual) {
            if (_sdkMessage != null || _expired) return;
            _sdkMessage = actual;
            onHandedOff?.call();
            if (showLocalMessage) {
              _removePlaceholder();
              RichContentOutbox._instance._publish(this);
            }
          }

          try {
            _checkAccount();
            message.status = MessageStatus.sending;
            if (showLocalMessage) {
              RichContentOutbox._instance._publish(this);
              _notify(MessageSendNotifyKey.messageSendBegin, message);
            }
            // 先让列表接收本地气泡，再启动上传，避免同步抛错时找不到待更新的行。
            await Future<void>.value();
            _checkAccount();
            if (!_draft.canSubmit) throw StateError('消息内容或媒体尺寸尚未就绪');
            // 按正文顺序上传；重发只补缺失的地址，不重复上传成功的图片或视频封面。
            for (var i = 0; i < _draft.blocks.length; i++) {
              final block = _draft.blocks[i];
              if (block is! RichContentDraftAttachmentBlock ||
                  block.isReadyToSend) {
                continue;
              }
              await _upload(i, block);
              _checkAccount();
            }
            final result = await _submit(handOff);
            if (_expired) return result;
            if (!result.isSuccess &&
                _sdkMessage?.status != MessageStatus.sendSuccess) {
              _fail(showLocalMessage);
              return result;
            }
            message.status = MessageStatus.sendSuccess;
            if (showLocalMessage) {
              if (_sdkMessage == null) _removePlaceholder();
              RichContentOutbox._instance._finish(this);
            }
            return result.isSuccess ? result : CompletionHandler();
          } on Object {
            if (!_expired) _fail(showLocalMessage);
            // 不把文件路径、上传凭证或原始接口异常写入聊天和提示。
            return CompletionHandler()..errorCode = -1;
          }
        },
      );

  /// SDK 真实失败行由原通知维护；未交接的本地气泡则直接显示失败图标。
  void _fail(bool showLocalMessage) {
    message.status = MessageStatus.sendFail;
    if (!showLocalMessage) return;
    final actual = _sdkMessage;
    if (actual == null || actual.status == MessageStatus.sending) {
      final failed = actual ?? message;
      failed.status = MessageStatus.sendFail;
      _notify(MessageSendNotifyKey.messageSendFailed, failed);
    }
    RichContentOutbox._instance._publish(this);
  }

  /// 主列表和详情可能同时确认重发。对账、删除和重新提交共用一个守卫，
  /// 只在原消息仍失败且确认可删后才重置交接状态。
  Future<void> retrySubmitted(
          String id, Future<bool> Function() removeFailed) =>
      _guard.singleFlight<void>('tim.rich-retry:${message.msgID}', () async {
        if (_expired ||
            sdkMessageId != id ||
            message.status != MessageStatus.sendFail) {
          return;
        }
        _checkAccount();
        if (!await removeFailed() ||
            _expired ||
            sdkMessageId != id ||
            message.status != MessageStatus.sendFail) {
          return;
        }
        _sdkMessage = null;
        await send();
      });

  /// SDK 在超时后确认送达时终止重试，避免详情残留已送达的失败行。
  void confirmSubmitted(String id) {
    if (_expired ||
        sdkMessageId != id ||
        message.status != MessageStatus.sendFail) {
      return;
    }
    message.status = MessageStatus.sendSuccess;
    RichContentOutbox._instance._finish(this);
  }

  /// 用完整远端地址重新校验字节限制，兼容历史无尺寸媒体，不能发送本地预览。
  Future<CompletionHandler> _submit(ValueChanged<MessageInfo> handOff) {
    if (_draft.isOverByteLimit) throw StateError('输入内容过长');
    final content = _draft.toMessage();
    if (content == null) throw StateError('消息内容尚未就绪');
    final actual = CustomMessagePayload(
      customData: content.toCustomData(preserveLegacyDimensions: true),
      description: content.searchDescription(
        content.plainTextPreview.isEmpty
            ? null
            : _searchText ?? _option.offlinePushInfo?.description,
      ),
      extensionInfo: message.msgID,
    );
    final mention = _sendMention;
    if (mention != null) return mention(actual, handOff);
    return sendChatMedia(
      message:
          MessageInfo(messageType: MessageType.custom, messagePayload: actual),
      payload: CustomSendMessagePayload(
        customData: actual.customData,
        description: actual.description,
        extensionInfo: actual.extensionInfo,
      ),
      option: _option,
      conversationID: _conversationID,
      store: _store,
      sender: _mediaSender,
      canStart: () => !_expired && (_canSend?.call() ?? true),
      onMessageCreated: handOff,
    );
  }

  /// 视频先传封面再传本体；每次成功都更新快照，重试只处理缺少的远端地址。
  Future<void> _upload(int index, RichContentDraftAttachmentBlock block) async {
    final uploader = _uploader;
    if (uploader == null) throw StateError('媒体上传服务不可用');
    await uploadRichContentAttachment(
      block,
      uploader,
      onProgress: (result) => _replaceBlock(index, result),
      checkCurrent: _checkAccount,
    );
  }

  /// 每个成功阶段替换不可变草稿，失败重试继续使用同一份进度。
  void _replaceBlock(int index, RichContentDraftAttachmentBlock block) {
    final blocks = [..._draft.blocks];
    blocks[index] = block;
    _draft = RichContentDraft(
        title: _draft.title, blocks: List.unmodifiable(blocks));
  }

  /// 异步边界重新校验账号，禁止切换账号后继续发送之前选中的附件。
  void _checkAccount() {
    if (_expired ||
        (LoginStore.shared.loginState.loginUserInfo?.userID ?? '') !=
            _accountID) {
      _expired = true;
      throw StateError('发送账号已变更');
    }
    if (_canSend?.call() == false) throw StateError('当前会话不可发送');
  }

  void _notify(String key, MessageInfo value) => notificationCenter.post(key,
      MessageSendEventData(conversationID: _conversationID, message: value));

  /// 仅删除本地占位行，SDK 消息仍由原有消息列表状态维护。
  void _removePlaceholder() => notificationCenter.post(
      MessageActionNotifyKey.messageDelete,
      MessageDeleteEventData(messageIDList: [message.msgID]));
}

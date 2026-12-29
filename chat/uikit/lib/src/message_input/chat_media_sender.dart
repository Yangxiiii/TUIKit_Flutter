import 'dart:async';
import 'dart:io';

import 'package:app_core/app_core.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:atomic_x_core/impl/message/message_action_store_impl.dart';
import 'package:atomic_x_core/impl/message/message_input_store_impl.dart';
import 'package:atomic_x_core/impl/message/message_list_store_impl.dart';
import 'package:flutter/widgets.dart';
import '../conversation_list/conversation_push_preview.dart';
import '../message_list/utils/big_file_message.dart';

/// 批量附件从提交到发送结果共用名额，字节传输另有队列，也接收非批量任务。
final _pickedMediaSends = FileUploadQueue();

/// 将已使用原生 SDK 发送成功的同会话消息同步给打开的聊天列表。
void publishSentChatMessage(String conversationId, MessageInfo message) {
  notificationCenter.post(
    MessageSendNotifyKey.messageSendBegin,
    MessageSendEventData(conversationID: conversationId, message: message),
  );
}

/// 由宿主统一处理媒体分流，SDK原生发送能力通过请求对象提供。
typedef ChatMediaSender = Future<CompletionHandler> Function(
    ChatMediaSendRequest request);

/// 选择器交还待逐条转发的 SDK 历史消息，以及待上传的本机文件消息。
typedef ChatFileSelector = Future<List<MessageInfo>> Function(
    BuildContext context);

/// 文件类型图片由宿主提供，UIKit不反向依赖业务资源包。
typedef ChatFileIconBuilder = Widget Function(
    BuildContext context, String fileName);

/// 宿主把业务文件下载到当前账号的托管目录，再交还可打开的本地路径。
typedef ChatFileDownloader = Future<String> Function(BigFileMessage file);

/// 当前传输的累计字节数和总字节数；缓存命中不会报告进度。
typedef ChatFileProgress = void Function(int transferred, int total);

/// 聊天卡片下载并接收字节进度；file 为空表示使用 SDK 下载原消息文件。
typedef ChatFileCardDownloader = Future<String?> Function(
    MessageInfo message, BigFileMessage? file, ChatFileProgress onProgress);

/// 只检查当前账号的视频缓存；未命中或失效时返回空路径，不能发起下载。
typedef ChatCachedVideoLookup = Future<String?> Function(BigFileMessage file);

/// 仅可靠的404/410资源失效结果使用此错误，权限失败和断网不进入失效终态。
final class ChatFileExpiredException implements Exception {
  const ChatFileExpiredException();
}

/// 用消息类型确定传输通道，扩展名只参与图标和MIME展示。
enum ChatMediaKind {
  image('IMAGE', 28 * 1024 * 1024),
  audio('SOUND', 28 * 1024 * 1024),
  video('VIDEO', 100 * 1024 * 1024),
  file('FILE', 100 * 1024 * 1024);

  const ChatMediaKind(this.fileType, this.nativeLimitBytes);

  /// 后端直传接口的文件类型值。
  final String fileType;

  /// 腾讯原生消息允许的字节上限，等于上限仍走原生API。
  final int nativeLimitBytes;
}

/// 校验后的本地上传源，只在发送边界从实际文件读取大小。
final class ChatLocalMedia {
  const ChatLocalMedia(
      {required this.kind,
      required this.path,
      required this.name,
      required this.size});

  /// 按待发送消息确定的类型，不能由文件扩展名改写。
  final ChatMediaKind kind;

  /// 当前账号可读的本地文件路径，不进入自定义消息。
  final String path;

  /// 原始文件名，优先使用普通文件负载提供的名称。
  final String name;

  /// 发送前stat得到的实际字节数。
  final int size;

  /// 后端直传统一业务上限；服务端仍保留最终校验。
  static const maxBytes = 10 * 1024 * 1024 * 1024;
  bool get needsDirectUpload => size > kind.nativeLimitBytes;

  /// 选择页预检与发送前实测共用单文件上限；恰好 10 GiB 可以发送。
  static void validateSize(int bytes) {
    if (bytes > maxBytes) throw const FileSystemException('文件超过10G，无法发送。');
  }

  /// 文本和其他自定义消息不参与媒体分流；媒体必须是可读的普通文件。
  static Future<ChatLocalMedia?> read(MessagePayload? payload) async {
    final (kind, path, name) = switch (payload) {
      ImageMessagePayload p => (ChatMediaKind.image, p.originalImagePath, null),
      AudioMessagePayload p => (ChatMediaKind.audio, p.audioPath, null),
      VideoMessagePayload p => (ChatMediaKind.video, p.videoPath, null),
      FileMessagePayload p => (ChatMediaKind.file, p.filePath, p.fileName),
      _ => (null, null, null),
    };
    if (kind == null) return null;
    if (path == null || path.isEmpty) throw const FileSystemException('文件不可用');
    final stat = await FileStat.stat(path);
    if (stat.type == FileSystemEntityType.directory) {
      throw const FileSystemException('不支持发送文件夹，请先压缩。');
    }
    if (stat.type != FileSystemEntityType.file) {
      throw const FileSystemException('文件不可用');
    }
    validateSize(stat.size);
    return ChatLocalMedia(
        kind: kind,
        path: path,
        name: name?.trim().isNotEmpty == true
            ? name!
            : File(path).uri.pathSegments.last,
        size: stat.size);
  }
}

/// 实际发给SDK时可观察生成的真实消息，用于原子替换本地上传占位。
typedef ChatPayloadSender = Future<CompletionHandler> Function(
    SendMessagePayload payload,
    {void Function(MessageInfo message)? onCreated});

/// 承载一条已排队媒体的本地气泡，供列表在原位接管和重试尚未创建的消息。
final class QueuedMediaMessage extends MessageInfo {
  QueuedMediaMessage(MessageInfo message, {required SendMessageOption option})
      : super(
          msgID:
              'oa_upload_media_${DateTime.now().microsecondsSinceEpoch}_${_nextId++}',
          status: MessageStatus.sending,
          timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
          isSentBySelf: true,
          messageType: message.messageType,
          messagePayload: message.messagePayload,
          quoteInfo: message.quoteInfo,
          needReadReceipt: option.needReadReceipt,
        ) {
    final user = LoginStore.shared.loginState.loginUserInfo;
    from = MessageSenderInfo(
      userID: user?.userID ?? '',
      nickname: user?.nickname,
      avatarURL: user?.avatarURL,
    );
  }

  /// 补齐同一时钟刻度内的占位身份，避免一批媒体共用气泡。
  static int _nextId = 0;

  /// SDK 创建真实消息后绑定一次，列表据此保留占位时的位置。
  String? get sdkMessageId => _sdkMessageId;

  /// 原生回调会在真实发送结束前提供这个 ID。
  String? _sdkMessageId;

  /// 只有 SDK 或直传任务尚未接管时，才由本地气泡重试原发送。
  Future<void> Function()? _retry;

  /// 只重试失败的当前媒体，重复点击由发送中的状态拦截。
  Future<void> retry() async {
    if (status == MessageStatus.sendFail) await _retry?.call();
  }
}

/// 保存发送参数与列表通知回调，宿主无需引用AtomicX内部通知实现。
final class ChatMediaSendRequest {
  const ChatMediaSendRequest(
      {required this.message,
      required this.payload,
      required this.option,
      required this.send,
      required this.showLocalMessage,
      required this.removeLocalMessage,
      this.albumUploadPlaceholder,
      this.queuedMediaPlaceholder,
      this.onRetryFailure});

  /// 原始待发消息，用于区分图片、语音、视频与普通文件。
  final MessageInfo message;

  /// 未超限时原样交还腾讯SDK的负载。
  final SendMessagePayload payload;

  /// 引用、回执与推送配置，上传完成后仍须保留。
  final SendMessageOption option;

  /// 使用相同会话和选项发送实际负载。
  final ChatPayloadSender send;

  /// 重试失败后的单次UI反馈，由当前输入页检查mounted后执行。
  final VoidCallback? onRetryFailure;

  /// 插入或更新仅本地可见的上传占位消息。
  final void Function(MessageInfo message) showLocalMessage;

  /// 上传消息交接给SDK真实消息时删除占位，避免重复行。
  final void Function(String messageId) removeLocalMessage;

  /// 已判定走直传的相册占位，上传接管同一行。原件导出变小也保持直传。
  final MessageInfo? albumUploadPlaceholder;

  /// 已入列的独立媒体，若文件超过原生上限则由宿主接管这一行。
  final QueuedMediaMessage? queuedMediaPlaceholder;
}

/// 会话Controller提供的不可变上传视图，进度与重试不由消息Widget单独保存。
final class ChatFileTransferView {
  const ChatFileTransferView(
      {this.progress,
      this.uploadedBytes,
      this.failed = false,
      this.interrupted = false,
      this.failureMessage,
      this.placeholder,
      this.retry});

  /// 上传进度，0到1；申请凭证或登记时为null。
  final double? progress;

  /// COS 已上传的累计字节数；非字节传输阶段为 null。
  final int? uploadedBytes;

  /// 失败卡片可通过retry恢复原任务。
  final bool failed;

  /// 会话清理等主动中断区别于普通失败。
  final bool interrupted;

  /// 可直接展示的失败原因，空值沿用文件卡片的通用文案。
  final String? failureMessage;

  /// 会话重新打开时用于恢复未发送完成的本地气泡，SDK接管后由宿主移除。
  final MessageInfo? placeholder;

  /// 重试同一上传任务，已登记对象不会重复上传。
  final Future<CompletionHandler> Function()? retry;
}

/// 普通发送与失败重发共用宿主分流入口，原生通知只在 UIKit 边界使用。
/// onMessageCreated 在 SDK 发布对应消息时回调，用于交接上传气泡或自动录音浮层。
/// albumUploadPlaceholder 仅由相册确认阶段创建，用于固定直传通道及占位身份。
/// onAlbumFileFallback 在宿主接管相册附件并发布文件卡片时反馈实际分流结果。
/// beforeSend 在申请原生上传名额前执行发送所需的前置操作。
/// beforeSubmit 在实际提交前执行，供重发清理旧行。
/// queuedMediaPlaceholder 在取得发送名额前显示，之后交给 SDK 或宿主。
/// 历史附件传入 forward 代替本机 payload，仍使用相同的气泡和批量发送名额。
/// canStart 在批量任务取得名额后复核仍可发送，离开页面时可由宿主允许后台继续。
/// beforeSubmit 返回 false 时表示原消息已处理，当前任务直接结束。
Future<CompletionHandler> sendChatMedia(
    {required MessageInfo message,
    required SendMessagePayload? payload,
    required SendMessageOption option,
    required String conversationID,
    ChatMediaSender? sender,
    MessageInputStore? store,
    MessageInfo? albumUploadPlaceholder,
    VoidCallback? onAlbumFileFallback,
    QueuedMediaMessage? queuedMediaPlaceholder,
    Future<CompletionHandler> Function()? forward,
    bool Function()? canStart,
    Future<void> Function()? beforeSend,
    Future<bool> Function()? beforeSubmit,
    void Function(MessageInfo message)? onMessageCreated,
    VoidCallback? onTransferAccepted,
    VoidCallback? onRetryFailure}) {
  assert((payload == null) == (forward != null));
  final input =
      store ?? MessageInputStore.create(conversationID: conversationID);
  final queued = queuedMediaPlaceholder;
  // 宿主复用占位 ID 后，发送状态与重试均交给它的上传任务。
  var uploadOwnsPlaceholder = false;
  final account = LoginStore.shared.loginState.loginUserInfo?.userID;

  // 所有列表事件都固定到提交时的会话，输入框销毁后可继续交接。
  void showLocalMessage(MessageInfo local) => notificationCenter.post(
      MessageSendNotifyKey.messageSendBegin,
      MessageSendEventData(conversationID: conversationID, message: local));
  void removeLocalMessage(String id) => notificationCenter.post(
      MessageActionNotifyKey.messageDelete,
      MessageDeleteEventData(messageIDList: [id]));

  /// 账号或发送权限在等待名额和上传过程中可能变化，提交前复核。
  void checkCanSend() {
    if (LoginStore.shared.loginState.loginUserInfo?.userID != account ||
        canStart?.call() == false) {
      throw StateError('发送已中断');
    }
  }

  /// 原生媒体与 COS 共用字节传输名额，纯消息和直传链接无需占用。
  Future<CompletionHandler> sendToSdk(
      SendMessagePayload next, Future<CompletionHandler> Function() submit) {
    if (next is! FileSendMessagePayload &&
        next is! ImageSendMessagePayload &&
        next is! AudioSendMessagePayload &&
        next is! VideoSendMessagePayload) {
      if (queued != null || canStart != null) checkCanSend();
      return submit();
    }
    return FileUploadQueue.shared.run(() {
      checkCanSend();
      return submit();
    });
  }

  /// 只在实际提交期间观察 SDK 创建气泡，避免等待名额时接管其他消息。
  Future<CompletionHandler> observeSdkSend(SendMessagePayload? next,
      void Function(MessageInfo message)? onCreated) async {
    final subscription = notificationCenter.addListener<MessageSendEventData>(
        MessageSendNotifyKey.messageSendBegin, (event) {
      if (event.conversationID != conversationID) return;
      // SDK 保留本次推送选项的实例，据此区分同一路径或同一历史原件的并发发送。
      if ((queued != null || next == null || onTransferAccepted != null) &&
          !identical(event.message.offlinePushInfo, option.offlinePushInfo)) {
        return;
      }
      final matches = switch ((next, event.message.messagePayload)) {
        (null, _) => true,
        (TextSendMessagePayload sent, TextMessagePayload created) =>
          created.text == sent.text,
        (FaceSendMessagePayload sent, FaceMessagePayload created) =>
          created.faceData == sent.data && created.faceIndex == sent.index,
        (CustomSendMessagePayload sent, CustomMessagePayload created) =>
          created.customData == sent.customData &&
              created.extensionInfo == sent.extensionInfo,
        (AudioSendMessagePayload sent, AudioMessagePayload created) =>
          created.audioPath == sent.audioFilePath,
        (ImageSendMessagePayload sent, ImageMessagePayload created) =>
          created.originalImagePath == sent.imagePath,
        (VideoSendMessagePayload sent, VideoMessagePayload created) =>
          created.videoPath == sent.videoFilePath,
        (FileSendMessagePayload sent, FileMessagePayload created) =>
          created.filePath == sent.filePath,
        _ => false,
      };
      if (matches) onCreated?.call(event.message);
    });
    try {
      return await (next == null
          ? forward!()
          : input.sendMessage(payload: next, option: option));
    } finally {
      // 取消订阅立即停止接收通知，后续消息无需等待流的清理 Future。
      unawaited(subscription.cancel());
    }
  }

  /// 前置操作完成并取得名额后才清理失败旧行、开始实际发送。
  Future<CompletionHandler> observedSend(SendMessagePayload next,
      void Function(MessageInfo message)? onCreated) async {
    if (beforeSend != null) await beforeSend();
    return sendToSdk(next, () async {
      if (beforeSubmit != null && !await beforeSubmit()) {
        return CompletionHandler();
      }
      if (onCreated == null && onMessageCreated == null) {
        return input.sendMessage(payload: next, option: option);
      }
      return observeSdkSend(next, onCreated);
    });
  }

  /// 删除占位前绑定真实 ID，保留选择时的本地气泡顺序。
  void handoff(MessageInfo message) {
    if (queued != null &&
        queued.sdkMessageId == null &&
        message.msgID.isNotEmpty) {
      queued._sdkMessageId = message.msgID;
      queued._retry = null;
      if (!uploadOwnsPlaceholder) removeLocalMessage(queued.msgID);
    }
    onMessageCreated?.call(message);
  }

  Future<CompletionHandler> send(SendMessagePayload next,
      {void Function(MessageInfo message)? onCreated}) {
    // 切换大文件传输后补齐实际文件名，保留隐藏详情和调用方指定的正文。
    final push = option.offlinePushInfo;
    if (next is CustomSendMessagePayload && push != null) {
      final file = BigFileMessage.tryParse(next.customData);
      if (file != null) {
        push.description =
            filePushDescription(push.description, file.name) ?? push.description;
      }
    }
    // 无前置动作的发送不注册观察者，只有文件字节传输需要排队。
    if (queued == null &&
        beforeSend == null &&
        beforeSubmit == null &&
        onCreated == null &&
        onMessageCreated == null) {
      return sendToSdk(
          next, () => input.sendMessage(payload: next, option: option));
    }
    return observedSend(
      next,
      queued == null && onCreated == null && onMessageCreated == null
          ? null
          : (message) {
              handoff(message);
              onCreated?.call(message);
            },
    );
  }

  /// 历史附件通过 SDK 发送副本，手机附件仍由宿主决定传输方式。
  Future<CompletionHandler> dispatch() {
    if (forward != null) return observeSdkSend(null, handoff);
    final next = payload!;
    if (sender == null) return send(next);
    return sender(ChatMediaSendRequest(
      message: message,
      payload: next,
      option: option,
      send: send,
      albumUploadPlaceholder: albumUploadPlaceholder,
      queuedMediaPlaceholder: queued,
      onRetryFailure: onRetryFailure,
      showLocalMessage: (local) {
        if (queued != null && local.msgID == queued.msgID) {
          uploadOwnsPlaceholder = true;
          queued._retry = null;
        }
        showLocalMessage(local);
        // 手动重发的失败行由上传占位接管，不同时保留两张失败卡。
        onTransferAccepted?.call();
        // 相册的临时文件占位也可能用于压缩准备，只有宿主接管才说明实际转文件。
        if (local.messageType == MessageType.file) onAlbumFileFallback?.call();
      },
      removeLocalMessage: removeLocalMessage,
    ));
  }

  if (queued == null) return dispatch();

  /// 发送完成后由正式气泡接管；接管前失败时保留原发送参数供用户重试。
  Future<CompletionHandler> sendQueued() async {
    CompletionHandler result;
    try {
      result = await _pickedMediaSends.run(() {
        checkCanSend();
        return dispatch();
      });
    } on Object catch (error) {
      debugPrint('聊天媒体发送异常: $error');
      result = CompletionHandler()..errorCode = -1;
    }
    if (!uploadOwnsPlaceholder && queued.sdkMessageId == null) {
      if (result.isSuccess) {
        queued._retry = null;
        removeLocalMessage(queued.msgID);
      } else {
        _publishQueuedMediaFailure(conversationID, queued, result);
      }
    }
    return result;
  }

  queued._retry = () async {
    if (LoginStore.shared.loginState.loginUserInfo?.userID != account) return;
    queued.status = MessageStatus.sending;
    showLocalMessage(queued);
    if (!(await sendQueued()).isSuccess) onRetryFailure?.call();
  };
  showLocalMessage(queued);
  // 先让通知流派发整批占位，再在下一轮事件循环申请发送名额。
  return Future(sendQueued);
}

/// SDK 未生成正式消息时，用既有失败通知保留本地气泡的位置和重试入口。
void _publishQueuedMediaFailure(
    String conversationID, QueuedMediaMessage queued, CompletionHandler result) {
  queued.status = MessageStatus.sendFail;
  notificationCenter.post(
    MessageSendNotifyKey.messageSendFailed,
    MessageSendEventData(
      conversationID: conversationID,
      message: queued,
      code: result.errorCode,
      desc: result.errorMessage,
    ),
  );
}

import 'package:flutter/widgets.dart' show BuildContext, VoidCallback, Widget;
import 'package:atomic_x_core/atomicxcore.dart';
import 'mention/mention_info.dart';
import 'package:app_core/app_core.dart';
import 'package:flutter/painting.dart';
import 'package:tuikit_atomic_x/base_component/utils/app_builder.dart';
import '../message_list/utils/oa_sticker_message.dart';
import 'chat_media_sender.dart';

/// 宿主提供的单张图片表情，展示资源和原生发送原件使用相同业务标识。
final class ChatImageSticker {
  const ChatImageSticker({
    required this.id,
    required this.label,
    required this.image,
    this.thumbnail,
  });

  /// 批内唯一的稳定标识，用于发送节流及无障碍定位。
  final String id;

  /// 同时用作网格名称及读屏标签。
  final String label;

  /// 面板用的透明图片；资源归宿主管理。
  final ImageProvider image;

  /// 动画首帧到达前或动画加载失败时显示，旧资源无需提供。
  final ImageProvider? thumbnail;
}

/// 一份可见分组，改名或调整顺序不影响分类选中态。
final class ChatImageStickerGroup {
  const ChatImageStickerGroup({
    required this.id,
    required this.label,
    required this.cover,
    required this.stickers,
  });

  /// 跨刷新保持稳定的分组标识。
  final String id;

  /// 分组名称兼作读屏标签。
  final String label;

  /// 底部分类栏的小图标。
  final ImageProvider cover;

  /// 只包含当前可用的图片。
  final List<ChatImageSticker> stickers;
}

/// 宿主负责目录生命周期，面板只接收当前可见分组。
typedef ChatStickerCatalogBuilder = Widget Function(
    BuildContext context, Widget Function(List<ChatImageStickerGroup>) render);

/// 聊天输入的图片目录，保留原有固定单组构造方式。
final class ChatImageStickerPack {
  const ChatImageStickerPack({
    required this.label,
    required this.cover,
    required this.stickers,
    required this.prepareImage,
    this.defaultEmojiCover,
  })  : catalogBuilder = null,
        prepareSticker = null;

  /// 动态来源加载失败时只展示默认表情，不使用旧资源。
  const ChatImageStickerPack.catalog({
    required ImageProvider defaultCover,
    required ChatStickerCatalogBuilder builder,
    required this.prepareImage,
    this.prepareSticker,
  })  : catalogBuilder = builder,
        defaultEmojiCover = defaultCover,
        label = '',
        cover = defaultCover,
        stickers = const [];

  /// 启用跨端协议后，点选时同步冻结素材，校验失败不能降级为另一条图片消息。
  final OaStickerMessage Function(String id)? prepareSticker;

  /// 面板展示时挂载，关闭时随选择器释放。
  final ChatStickerCatalogBuilder? catalogBuilder;

  /// 分类标签供读屏和自动化识别。
  final String label;

  /// 底部分类入口展示的 24 逻辑像素透明图。
  final ImageProvider cover;

  /// 默认表情分类的 24 逻辑像素封面，缺省时使用 UIKit 表情字形。
  final ImageProvider? defaultEmojiCover;

  /// 按面板展示顺序提供，外部不得在面板打开时修改列表。
  final List<ChatImageSticker> stickers;

  /// 根据 ID 取得本地原图，携带实际像素宽高以复用原生图片发送。
  final Future<ImageMessagePayload> Function(String id) prepareImage;
}

/// 群成员选择由宿主按当前群权限和分页数据展示。
typedef ChatMentionPicker = Future<List<MentionInfo>?> Function(
    BuildContext context);

/// 宿主接管通话流程；媒体为空时先选择语音或视频，再执行选人及权限校验。
typedef ChatCallLauncher = Future<void> Function(
    BuildContext context, CallMediaType? mediaType);

/// 在原会话中发送独立自定义消息；重试须传入同一个消息对象。
typedef ChatMoreMessageSender = Future<bool> Function(MessageInfo message);

/// 宿主提供更多面板的完整单屏内容，UIKit 转交当前会话的发送及关闭操作。
typedef ChatMorePanelBuilder = Widget Function(
  BuildContext context,
  ChatMoreMessageSender send,
  VoidCallback close,
);

/// 业务代发返回 SDK 中实际存在的消息，供原会话列表按消息 ID 合并。
typedef ChatRichMentionSender = Future<MessageInfo> Function(
    CustomMessagePayload payload,
    List<Map<String, Object>> mentions,
    MessageInfo? quotedMessage);

/// 富文本编辑器支持插入的本地附件类型。
enum RichContentAttachmentType { image, file }

/// 交给宿主业务上传的本地附件信息。
final class RichContentLocalAttachment {
  /// 附件类型，用于选择对应的业务上传策略。
  final RichContentAttachmentType type;

  /// 选择器返回的本地文件绝对路径。
  final String localPath;

  /// 展示和上传时使用的原始文件名。
  final String fileName;

  /// 文件大小，单位为字节。
  final int fileSize;

  /// 文件 MIME 类型；选择器无法确定时使用 `application/octet-stream`。
  final String mimeType;

  /// 相册提供的视频首帧封面本地路径；图片和普通文件不设置。
  final String? thumbnailPath;

  /// 视频源或原消息提供的时长，单位为毫秒；未知时可以缺省。
  final int? durationMs;

  /// 视频沿用文件协议，通过 MIME 区分，不新增消息块类型。
  bool get isVideo =>
      type == RichContentAttachmentType.file && mimeType.startsWith('video/');

  /// 图片和视频均作为正文中的原子元素编辑；旧普通文件仍使用附件卡片。
  bool get isInlineMedia => type == RichContentAttachmentType.image || isVideo;

  /// 图片或视频预览宽度，单位为像素；远端视频校正后记录实际横竖方向的宽度。
  final int? width;

  /// 图片或视频预览高度，单位为像素；普通文件附件为 null。
  final int? height;

  /// 校正尺寸与时长前的附件，用于识别发送期间同一文件的预览更新。
  final RichContentLocalAttachment? _beforeMetadataRefresh;

  /// 图片及视频须在本地处理完成后取得正整数宽高，普通文件不要求尺寸。
  bool get hasRequiredDimensions =>
      !isInlineMedia || ((width ?? 0) > 0 && (height ?? 0) > 0);

  const RichContentLocalAttachment({
    required this.type,
    required this.localPath,
    required this.fileName,
    required this.fileSize,
    required this.mimeType,
    this.thumbnailPath,
    this.durationMs,
    this.width,
    this.height,
  }) : _beforeMetadataRefresh = null;

  /// 更新视频信息，同时保留原附件的身份及上传数据。
  RichContentLocalAttachment.withVideoMetadata(
    RichContentLocalAttachment original, {
    required this.width,
    required this.height,
    required this.durationMs,
  })  : type = original.type,
        localPath = original.localPath,
        fileName = original.fileName,
        fileSize = original.fileSize,
        mimeType = original.mimeType,
        thumbnailPath = original.thumbnailPath,
        _beforeMetadataRefresh = original._beforeMetadataRefresh ?? original;

  /// 只有同一附件的元数据校正才视为同一文件，用户重新选择的文件仍独立。
  bool hasSameIdentityAs(RichContentLocalAttachment other) => identical(
      _beforeMetadataRefresh ?? this, other._beforeMetadataRefresh ?? other);
}

/// 宿主业务上传附件并返回可公开访问的 HTTP(S) URL。
typedef RichContentAttachmentUploader = Future<String> Function(
    RichContentLocalAttachment attachment);

/// 定义 MessageInput 的可见能力和宿主业务扩展入口。
abstract class MessageInputConfigProtocol {
  /// 宿主提供的视频播放图标；缺省时使用 UIKit 字体图标。
  ImageProvider? get videoPlayIcon;

  /// 图片导出或预览图加载期间使用的宿主占位图。
  ImageProvider? get imageLoadingPlaceholder;

  /// 视频导出及封面加载期间使用的宿主占位图。
  ImageProvider? get videoLoadingPlaceholder;

  /// 宿主统一媒体大小分流；为空时保留UIKit原生发送。
  ChatMediaSender? get mediaSender;

  /// 宿主显式配置后，普通表情面板才显示可以直接发送图片的分类。
  ChatImageStickerPack? get imageStickerPack;

  /// 宿主文件选择页；为空时使用UIKit原生文件选择器。
  ChatFileSelector? get fileSelector;

  /// 宿主注册的全局异步操作守卫；未注入时输入组件使用独立的同类型守卫。
  ActionGuard? get actionGuard;

  /// 群通话使用宿主目录和权限；缺省时保留 UIKit 的原有入口。
  ChatCallLauncher? get callLauncher;

  /// 群聊快捷栏直达名片选人页，发送回调绑定打开时的账号和群。
  Future<void> Function(ChatMoreMessageSender send)? get onPersonalCard;

  /// 配置后在普通输入工具栏展示更多入口，打开时使用宿主单屏内容。
  ChatMorePanelBuilder? get morePanelBuilder;

  bool get isShowAudioRecorder;
  bool get isShowMore;
  bool get enableReadReceipt;
  bool get enableMention;

  /// 群聊可用的宿主选人入口，未提供时保留 UIKit 选择器。
  ChatMentionPicker? get mentionPicker;

  /// 组合 @ 的业务发送入口，未提供时不使用业务代发。
  ChatRichMentionSender? get richMentionSender;

  /// 普通单聊独立发送抖一抖，未配置时不显示入口。
  Future<void> Function()? get onWindowShake;
  bool get enableVoiceToTextOnRecord;

  /// 开启后提前松手进入识别预览并支持续录；累计达到60秒时自动发送原音。
  bool get previewVoiceBeforeSend;

  /// More panel items (order matches the more panel UI)
  ///
  /// 更多面板项（顺序与更多面板 UI 一致）
  bool get isShowAlbum;
  bool get isShowPhotoTaker;
  bool get isShowVideoRecorder;
  bool get isShowFile;
  bool get isShowVideoCall;
  bool get isShowAudioCall;

  /// 本地富文本附件准备完成后调用此入口取得远端地址；未配置时本地附件不能发送。
  RichContentAttachmentUploader? get richContentAttachmentUploader;
}

/// 提供聊天输入区的默认配置，并允许宿主按会话覆盖单项能力。
class ChatMessageInputConfig implements MessageInputConfigProtocol {
  @override
  final ImageProvider? videoPlayIcon;
  @override
  final ImageProvider? imageLoadingPlaceholder;
  @override
  final ImageProvider? videoLoadingPlaceholder;
  @override
  final ChatMediaSender? mediaSender;

  /// 单聊、群聊共用的可选图片分类，缺省时仍只展示普通表情。
  @override
  final ChatImageStickerPack? imageStickerPack;
  @override
  final ChatFileSelector? fileSelector;

  /// 保持与宿主其他文字发送入口共用同一并发边界。
  @override
  final ActionGuard? actionGuard;

  @override
  final ChatCallLauncher? callLauncher;

  /// 仅普通群聊提供，未配置时沿用原有的更多面板策略。
  @override
  final Future<void> Function(ChatMoreMessageSender send)? onPersonalCard;

  /// 替换当前会话的更多面板，独立发送动作不消费正在编辑的草稿。
  @override
  final ChatMorePanelBuilder? morePanelBuilder;

  /// 仅由宿主对本次语音预览范围开启，避免改变其他会话的发送行为。
  @override
  final bool previewVoiceBeforeSend;

  /// 宿主选择成员后只向打开选人页的输入区回填。
  @override
  final ChatMentionPicker? mentionPicker;

  /// 组合正文的业务发送适配，成功时返回真实 SDK 消息。
  @override
  final ChatRichMentionSender? richMentionSender;

  /// 宿主负责校验在线身份、发送自定义消息和反馈失败。
  @override
  final Future<void> Function()? onWindowShake;

  final bool? _userIsShowAudioRecorder;
  final bool? _userIsShowMore;
  final bool? _userEnableReadReceipt;
  final bool? _userEnableMention;
  final bool? _userEnableVoiceToTextOnRecord;
  final bool? _userIsShowAlbum;
  final bool? _userIsShowPhotoTaker;
  final bool? _userIsShowVideoRecorder;
  final bool? _userIsShowFile;
  final bool? _userIsShowVideoCall;
  final bool? _userIsShowAudioCall;
  final RichContentAttachmentUploader? _richContentAttachmentUploader;

  @override
  bool get isShowAudioRecorder => _userIsShowAudioRecorder ?? true;

  @override
  bool get isShowMore => _userIsShowMore ?? true;

  @override
  bool get enableReadReceipt {
    if (_userEnableReadReceipt != null) {
      return _userEnableReadReceipt;
    } else {
      return AppBuilder.getInstance().messageListConfig.enableReadReceipt;
    }
  }

  @override
  bool get enableMention => _userEnableMention ?? true;

  @override
  bool get enableVoiceToTextOnRecord => _userEnableVoiceToTextOnRecord ?? true;

  @override
  bool get isShowAlbum => _userIsShowAlbum ?? true;

  @override
  bool get isShowPhotoTaker => _userIsShowPhotoTaker ?? true;

  @override
  bool get isShowVideoRecorder => _userIsShowVideoRecorder ?? true;

  @override
  bool get isShowFile => _userIsShowFile ?? true;

  @override
  bool get isShowVideoCall => _userIsShowVideoCall ?? false;

  @override
  bool get isShowAudioCall => _userIsShowAudioCall ?? false;

  @override
  RichContentAttachmentUploader? get richContentAttachmentUploader =>
      _richContentAttachmentUploader;

  const ChatMessageInputConfig({
    this.videoPlayIcon,
    this.imageLoadingPlaceholder,
    this.videoLoadingPlaceholder,
    this.mediaSender,
    this.imageStickerPack,
    this.fileSelector,
    this.actionGuard,
    this.callLauncher,
    this.onPersonalCard,
    this.morePanelBuilder,
    this.previewVoiceBeforeSend = false,
    this.mentionPicker,
    this.richMentionSender,
    this.onWindowShake,
    bool? isShowAudioRecorder,
    bool? isShowMore,
    bool? enableReadReceipt,
    bool? enableMention,
    bool? enableVoiceToTextOnRecord,
    bool? isShowAlbum,
    bool? isShowPhotoTaker,
    bool? isShowVideoRecorder,
    bool? isShowFile,
    bool? isShowVideoCall,
    bool? isShowAudioCall,
    RichContentAttachmentUploader? richContentAttachmentUploader,
  })  : _userIsShowAudioRecorder = isShowAudioRecorder,
        _userIsShowMore = isShowMore,
        _userEnableReadReceipt = enableReadReceipt,
        _userEnableMention = enableMention,
        _userEnableVoiceToTextOnRecord = enableVoiceToTextOnRecord,
        _userIsShowAlbum = isShowAlbum,
        _userIsShowPhotoTaker = isShowPhotoTaker,
        _userIsShowVideoRecorder = isShowVideoRecorder,
        _userIsShowFile = isShowFile,
        _userIsShowVideoCall = isShowVideoCall,
        _userIsShowAudioCall = isShowAudioCall,
        _richContentAttachmentUploader = richContentAttachmentUploader;
}

import 'package:tuikit_atomic_x/base_component/utils/app_builder.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import '../message_input/chat_media_sender.dart';
import 'chat_link_preview.dart';
import 'message_forward_config.dart';
import 'message_reply_config.dart';
import 'utils/calling_message_data_provider.dart' show CallMessageDeviceState;
import 'utils/group_announcement_message.dart';
import 'utils/conversation_notice.dart';
import '../image_viewer/image_element.dart';
export 'message_forward_config.dart';

/// 下载的累计接收字节数和总字节数，总数为零表示尚未收到有效进度。
typedef ChatFileDownloadProgress = ({int received, int total});

/// 宿主为当前预览的图片或视频提供操作栏，富文本使用原消息中的正文块序号。
typedef ChatImagePreviewToolbarBuilder = Widget? Function(
  BuildContext context,
  ImageElement image,
  MessageInfo message,
  int? richBlockIndex,
  VoidCallback? locate,
);

/// 宿主可修正记录摘要的显示。返回空或用空值调用 render 时，沿用原包摘要。
typedef ChatMergedSummaryBuilder = Widget? Function(
  MessageInfo message,
  Widget Function(List<String>? summary) render,
);

/// 宿主接管表情写入和条目渲染，UIKit 继续管理既有表情选择入口。
final class ChatMessageReactionConfig {
  const ChatMessageReactionConfig({
    required this.select,
    required this.buildBar,
  });

  /// 接收当前消息与跨端表情编码，提交后由宿主发布确认状态。
  final Future<void> Function(MessageInfo message, String code) select;

  /// 用当前表情条组装气泡；无可见条目时传空，避免改变正文尺寸和背景。
  final Widget Function(
    BuildContext context,
    MessageInfo message,
    bool isLeft, {
    VoidCallback? showNativeDetails,
    Widget Function(Widget? reactionBar)? buildBubble,
  }) buildBar;
}

/// 支持由宿主按消息保留位置并禁用的菜单动作。
enum ChatMessageMenuAction { reply, multiSelect, copy }

/// 覆盖单条消息的长按行为，其他动作仍按会话配置决定。
final class ChatMessageMenuPolicy {
  const ChatMessageMenuPolicy({
    this.hideMenu = false,
    this.hideReactionPicker = false,
    this.disabledActions = const {},
  });

  /// 隐藏菜单时，触摸与无障碍长按均不可打开菜单。
  final bool hideMenu;

  /// 仅隐藏长按菜单的快捷表情和更多入口，消息上已有的回应仍可展示。
  final bool hideReactionPicker;

  /// 在线菜单保留这些动作的位置、图标和文案，但不执行动作。
  final Set<ChatMessageMenuAction> disabledActions;
}

/// 约定消息列表的外观和可操作能力，具体默认值由聊天配置提供。
abstract class MessageListConfigProtocol {
  /// 允许浏览正文和媒体，关闭长按菜单、重发及写操作。
  bool get previewOnly;

  /// 宿主可渲染已识别的自定义正文；返回空值时继续用原有气泡。
  Widget? Function(BuildContext, MessageInfo, double)? get customContentBuilder;

  /// 当前聊天窗口的网页资料读取入口，返回空值时只展示原链接。
  Future<ChatLinkPreview?> Function(Uri)? get loadLinkPreview;

  /// 正文网址与预览卡片共用的跳转入口，缺省时保持已有链接行为。
  void Function(BuildContext, Uri)? get onOpenTextLink;

  /// 双侧布局中，匹配的卡片保留发送侧头像，省略昵称和对侧头像留白。
  /// 发送侧头像沿用普通消息的位置和间距。
  bool Function(MessageInfo)? get useStandaloneCardLayout;

  /// 返回空值时，该消息沿用既有会话菜单规则。
  ChatMessageMenuPolicy? Function(MessageInfo)? get messageMenuPolicy;

  /// 宿主可在真实消息正文外观察视口，不能借此替代普通消息已读回执。
  Widget Function(BuildContext, MessageInfo, Widget)? get messageContentWrapper;

  /// 宿主为消息昵称增加业务标记，默认沿用原有昵称布局。
  Widget Function(BuildContext, MessageInfo, Widget)? get senderNameWrapper;

  /// 宿主接管云端表情提交和对应展示，缺省时继续使用原生回应。
  ChatMessageReactionConfig? get reactionConfig;

  /// 建群、群资料变更及群消息撤回通知中的个人名片由宿主打开。
  void Function(BuildContext, String)? get onGroupInfoOperatorTap;

  /// 点击手机号查看通知的姓名时，交给宿主按载荷中的用户 ID 打开名片。
  void Function(BuildContext context, String userId)? get onPhoneViewPersonTap;

  /// 置顶和取消置顶通知仅将已确认的操作人 ID 交给宿主打开名片。
  void Function(BuildContext, String)? get onStickyNoticePersonTap;

  /// 成员进退群及管理员变更通知共用宿主的姓名样式和名片入口。
  Widget Function(BuildContext, ConversationNotice)?
      get groupMemberNoticeBuilder;

  /// 宿主统一转发入口；为空时保留UIKit默认流程。
  ChatForwardHandler? get forwardHandler;

  /// 只替换卡片摘要的显示内容，不改写消息负载。
  ChatMergedSummaryBuilder? get mergedSummaryBuilder;

  /// 合并记录使用同一回复投影，但解析范围只限包内消息。
  Map<String, MessageQuoteInfo> Function(List<MessageInfo>)?
      get mergedReplyQuotes;

  /// 宿主只删除当前用户本地记录，不借用会删除云端漫游的SDK批量接口。
  ChatLocalDeleteHandler? get localDeleteHandler;

  /// 由宿主复核群权限后按提及 ID 打开名片。
  void Function(BuildContext context, String userId)? get onMentionTap;

  /// 宿主接管群消息头像点击，目标为头像所代表的本人或其他成员。
  void Function(BuildContext context, String userId)?
      get onGroupSenderAvatarTap;

  /// 宿主接管单聊消息头像点击，目标为头像所代表的本人或对方。
  void Function(BuildContext context, String userId)?
      get onDirectSenderAvatarTap;

  /// 宿主为消息中的单个提及成员提供行内回执指示。
  Widget? Function(MessageInfo message, String userId)?
      get mentionReceiptBuilder;

  /// 点击已校验当前群的公告卡片时，交给宿主打开详情。
  void Function(BuildContext, GroupAnnouncementMessage)?
      get onGroupAnnouncementTap;

  /// 公告业务 ID 用于请求详情，原消息 ID 用于成功后同步该卡片的阅读状态。
  void Function(BuildContext, String id, String messageId)?
      get onOaAnnouncementTap;

  /// 消息未标记时由宿主补充本次运行的阅读状态，缺少回调时保留未知状态。
  bool? Function(String id)? get oaAnnouncementReadStatus;

  /// 宿主已识别的公告会话，用于显示缺少原载荷的公告撤回提示。
  bool get isAnnouncementConversation;

  /// 本账号已确认的本机删除标识，阻止SDK窗口与进程快照重新呈现旧记录。
  Set<String> get hiddenMessageIDs;

  /// 当前 SDK 接通的多人呼叫标识，供匹配的发起气泡刷新正文。
  ValueListenable<String?>? get acceptedCallAttempt;

  /// 当前设备的通话接听事实，供跨设备状态和中途参会记录刷新正文。
  ValueListenable<CallMessageDeviceState>? get callMessageDeviceState;

  /// 点击已校验的群通话气泡时传递原媒体类型；旧记录缺少媒体时传空值。
  void Function(BuildContext, CallMediaType?)? get onGroupCallBubbleTap;

  /// 宿主提供的视频播放图标；缺省时使用 UIKit 字体图标。
  ImageProvider? get videoPlayIcon;

  /// 会话媒体可复用宿主的转发、保存及定位操作，缺省时只显示媒体。
  ChatImagePreviewToolbarBuilder? get imagePreviewToolbar;

  /// 图片资源尚未取得或首帧尚未解码时使用的宿主占位图。
  ImageProvider? get imageLoadingPlaceholder;

  /// 宿主识别需优先展示透明原图的原生图片，返回其正方形边长，单位为逻辑像素。
  double? Function(MessageInfo)? get stickerImageExtent;

  /// 视频封面加载期间使用的宿主占位图，不替代播放按钮。
  ImageProvider? get videoLoadingPlaceholder;

  /// 普通失败消息的重发也必须通过同一媒体大小分流入口。
  ChatMediaSender? get mediaSender;

  /// 上传占位的不可变状态，由宿主Controller维护。
  Map<String, ChatFileTransferView> get fileTransfers;

  /// 用户提供的文件类型真实图片构建入口。
  ChatFileIconBuilder? get fileIconBuilder;

  /// 大文件下载由宿主提供账号隔离存储与资源失效判定。
  ChatFileDownloader? get fileDownloader;

  /// 独立文件卡片的下载进度入口；缺省时沿用原下载方式。
  ChatFileCardDownloader? get fileCardDownloader;

  /// 重建卡片时读取原任务的最新进度，监听值变为空表示下载已结束。
  ValueListenable<ChatFileDownloadProgress?>? Function(String messageId)?
      get activeFileDownload;

  /// 视频预览打开时按当前账号检查已下载文件。
  ChatCachedVideoLookup? get findCachedVideo;
  double get textBubbleCornerRadius;
  String get alignment;
  bool get isShowTimeMessage;
  bool get isShowLeftAvatar;
  bool get isShowLeftNickname;
  bool get isShowRightAvatar;
  bool get isShowRightNickname;
  bool get isShowTimeInBubble;

  /// 同一时间组内消息项的间隔，单位为逻辑像素；新时间组独立留出分组间隔。
  double get cellSpacing;
  bool get isShowSystemMessage;
  bool get isShowUnsupportMessage;
  double get horizontalPadding;
  double get avatarSpacing;
  bool get isSupportCopy;
  bool get isSupportDelete;
  bool get isSupportRecall;
  bool get enableReadReceipt;

  /// 由群聊宿主提供气泡标题；空回调时使用 UIKit 的发送者名称。
  String Function(MessageInfo)? get groupSenderName;

  /// 使用消息行自己的上下文读取资料，资料回填无需重建整个聊天页。
  String Function(BuildContext, MessageInfo)? get groupSenderNameBuilder;

  /// 当前群已确认可长按头像提及的成员 ID。空集合关闭入口。
  Set<String> get avatarMentionMemberIds;

  /// 按当前头像对应的成员缓存判断长按资格，未设置时使用成员 ID 集合。
  bool Function(BuildContext, String)? get canMentionGroupAvatar;

  /// 宿主可替换群回执的展示与导航，默认沿用 UIKit。
  Widget? Function(BuildContext, MessageInfo, MessageListStore)?
      get groupReadReceiptBuilder;
  bool get isSupportForward;
  bool get isSupportMultiSelect;
  bool get isSupportReaction;
  bool get isSupportTranslate;
  bool get isSupportTongue;

  /// 当前账号已确认阅读的群提及序号，用于移除其他设备已处理的提醒。
  Set<int> get groupMentionReadSequences;

  /// 按原消息序号通知宿主确认可见或已撤回的提及。
  ValueChanged<Set<int>>? get onGroupMentionsRead;

  /// 宿主在 SDK 整会话清零前保留的提及，以原消息序号定位。
  List<GroupAtInfo> get retainedGroupMentions;

  /// 宿主接管普通未读上报，待看提及需在整会话清零前交给宿主。
  Future<bool> Function(List<GroupAtInfo>)? get onClearOrdinaryUnread;
  bool get isSupportQuote;
}

/// 识别并构建宿主卡片，将可选回应区放进卡片边框内部。
typedef ChatMessageCardBuilder = Widget? Function(
  BuildContext context,
  MessageInfo message,
  double maxWidth,
  Widget? reactionFooter,
);

/// 提供消息列表默认外观，并保留宿主显式传入的单项覆盖。
class ChatMessageListConfig implements MessageListConfigProtocol {
  /// 只读会话仍使用正常媒体加载和历史分页。
  @override
  final bool previewOnly;

  /// 仅在宿主配置时为会话媒体挂载底部工具栏。
  @override
  final ChatImagePreviewToolbarBuilder? imagePreviewToolbar;

  /// 已发送合并包的附件来自包内快照，宿主可提供对应快照的媒体操作。
  final ChatImagePreviewToolbarBuilder? mergedImagePreviewToolbar;

  /// 自定义正文仍由原消息行承载头像、菜单、状态和高亮。
  @override
  final Widget? Function(BuildContext, MessageInfo, double)?
      customContentBuilder;

  /// 构建可承载内嵌回应的业务卡片，未识别时返回空值以继续渲染原正文。
  final ChatMessageCardBuilder? customCardBuilder;

  /// 由宿主匹配适用独立消息行的卡片正文。
  @override
  final bool Function(MessageInfo)? useStandaloneCardLayout;

  /// 用当前气泡消息计算长按菜单和动作的可用性。
  @override
  final ChatMessageMenuPolicy? Function(MessageInfo)? messageMenuPolicy;

  /// 仅包裹气泡正文，避免把头像、时间分组和整行空白误算为正文可见区域。
  @override
  final Widget Function(BuildContext, MessageInfo, Widget)?
      messageContentWrapper;

  /// 包装现有昵称内容，宿主负责标记语义与剩余宽度分配。
  @override
  final Widget Function(BuildContext, MessageInfo, Widget)? senderNameWrapper;

  /// 宿主负责已收到的成员变动通知的姓名格式和名片动作。
  @override
  final Widget Function(BuildContext, ConversationNotice)?
      groupMemberNoticeBuilder;

  /// 按当前群的名称策略生成发送者标题。
  @override
  final String Function(MessageInfo)? groupSenderName;

  /// 消息行按需订阅发言者资料，优先于只接收消息的名称回调。
  @override
  final String Function(BuildContext, MessageInfo)? groupSenderNameBuilder;

  /// 由宿主从当前群成员名单提供，成员资料未确认时保持为空。
  @override
  final Set<String> avatarMentionMemberIds;

  /// 允许宿主按当前群的定向查询结果确认此头像可提及。
  @override
  final bool Function(BuildContext, String)? canMentionGroupAvatar;

  /// 仅在消息满足群回执条件且有实时列表时调用。
  @override
  final Widget? Function(BuildContext, MessageInfo, MessageListStore)?
      groupReadReceiptBuilder;

  /// 宿主提供的云表情回复写入及展示适配。
  @override
  final ChatMessageReactionConfig? reactionConfig;

  /// 按建群、群资料变更或群消息撤回通知中的用户 ID 打开名片。
  @override
  final void Function(BuildContext, String)? onGroupInfoOperatorTap;

  /// 公告会话可以隐藏普通头像，手机号查看通知仍独立使用此名片入口。
  @override
  final void Function(BuildContext context, String userId)?
      onPhoneViewPersonTap;

  /// 单聊和群聊的置顶通知共用名片入口，缺少操作人身份时仅展示姓名。
  @override
  final void Function(BuildContext, String)? onStickyNoticePersonTap;

  @override
  final ChatForwardHandler? forwardHandler;

  /// 未接入时直接展示合并包已有摘要，不额外加载子消息。
  @override
  final ChatMergedSummaryBuilder? mergedSummaryBuilder;

  /// 合并转发或预览复用聊天的回复投影，仅传入当前记录内的消息。
  @override
  final Map<String, MessageQuoteInfo> Function(List<MessageInfo>)?
      mergedReplyQuotes;

  /// 只读窗口按当前消息和撤回记录还原摘要与数量，不提供发送或打开详情的权限。
  final ChatMessageReplyView Function(List<MessageInfo>, bool Function(String))?
      readOnlyReplies;
  @override
  final ChatLocalDeleteHandler? localDeleteHandler;

  /// 只在提及位置合法且绑定个人身份时交给宿主处理。
  @override
  final void Function(BuildContext context, String userId)? onMentionTap;

  /// 缺省时保留 UIKit 原有的头像点击行为。
  @override
  final void Function(BuildContext context, String userId)?
      onGroupSenderAvatarTap;

  /// 缺省时保留 UIKit 单聊头像的原有点击行为。
  @override
  final void Function(BuildContext context, String userId)?
      onDirectSenderAvatarTap;

  /// 缺省时正文只展示提及文字，不占用行内回执空间。
  @override
  final Widget? Function(MessageInfo message, String userId)?
      mentionReceiptBuilder;

  /// 空回调时卡片仅提供摘要展示。
  @override
  final void Function(BuildContext, GroupAnnouncementMessage)?
      onGroupAnnouncementTap;

  /// 接口未就绪时宿主可只展示暂不可用反馈，不能伪造详情请求成功。
  @override
  final void Function(BuildContext, String id, String messageId)?
      onOaAnnouncementTap;

  /// 仅消费宿主已获取的阅读状态，UIKit 不发起业务请求或保存第二份状态。
  @override
  final bool? Function(String id)? oaAnnouncementReadStatus;

  /// 仅在公告窗口对缺少原载荷的撤回记录应用公告文案。
  @override
  final bool isAnnouncementConversation;

  @override
  final Set<String> hiddenMessageIDs;

  /// 未注入时，离线气泡按消息记录展示。
  @override
  final ValueListenable<String?>? acceptedCallAttempt;

  /// 由宿主提供通话 SDK 状态，缺省时使用 IM 消息正文。
  @override
  final ValueListenable<CallMessageDeviceState>? callMessageDeviceState;

  /// 宿主使用气泡的媒体类型打开群选人；未配置回调时气泡只展示状态。
  @override
  final void Function(BuildContext, CallMediaType?)? onGroupCallBubbleTap;
  @override
  final ImageProvider? videoPlayIcon;
  @override
  final ImageProvider? imageLoadingPlaceholder;

  /// 缺省或返回空值时沿用普通图片布局及缩略图优先级。
  @override
  final double? Function(MessageInfo)? stickerImageExtent;

  @override
  final ImageProvider? videoLoadingPlaceholder;
  @override
  final ChatMediaSender? mediaSender;
  @override
  final Map<String, ChatFileTransferView> fileTransfers;
  @override
  final ChatFileIconBuilder? fileIconBuilder;
  @override
  final ChatFileDownloader? fileDownloader;

  /// 仅独立文件卡片消费进度，不改变媒体预览的下载入口。
  @override
  final ChatFileCardDownloader? fileCardDownloader;

  /// 未提供时仅展示当前卡片发起的下载。
  @override
  final ValueListenable<ChatFileDownloadProgress?>? Function(String messageId)?
      activeFileDownload;

  /// 仅用于预览进入时查询本地视频，未提供时保留手动下载。
  @override
  final ChatCachedVideoLookup? findCachedVideo;

  /// 仅普通聊天由宿主提供链接解析，其他消息展示入口保持原行为。
  @override
  final Future<ChatLinkPreview?> Function(Uri)? loadLinkPreview;

  /// 宿主统一处理外部打开、节流和失败提示。
  @override
  final void Function(BuildContext, Uri)? onOpenTextLink;
  final double? _userTextBubbleCornerRadius;
  final String? _userAlignment;
  final bool? _userIsShowTimeMessage;
  final bool? _userIsShowLeftAvatar;
  final bool? _userIsShowLeftNickname;
  final bool? _userIsShowRightAvatar;
  final bool? _userIsShowRightNickname;
  final bool? _userIsShowTimeInBubble;

  /// 宿主指定的组内间距；为空时使用设计中的16逻辑像素。
  final double? _userCellSpacing;
  final bool? _userIsShowSystemMessage;
  final bool? _userIsShowUnsupportMessage;
  final bool? _userIsSupportCopy;
  final bool? _userIsSupportDelete;
  final bool? _userIsSupportRecall;
  final double? _userHorizontalPadding;
  final double? _userAvatarSpacing;
  final bool? _userEnableReadReceipt;
  final bool _isSupportForward;
  final bool _isSupportMultiSelect;
  final bool _isSupportReaction;
  final bool _isSupportTranslate;
  final bool _isSupportTongue;
  final bool _isSupportQuote;

  @override
  double get textBubbleCornerRadius => _userTextBubbleCornerRadius ?? 18.0;

  @override
  String get alignment {
    if (_userAlignment != null) {
      return _userAlignment;
    } else {
      final config = AppBuilder.getInstance();
      return config.messageListConfig.alignment;
    }
  }

  @override
  bool get isShowTimeMessage => _userIsShowTimeMessage ?? true;

  @override
  bool get isShowLeftAvatar => _userIsShowLeftAvatar ?? true;

  @override
  bool get isShowLeftNickname => _userIsShowLeftNickname ?? false;

  @override
  bool get isShowRightAvatar => _userIsShowRightAvatar ?? false;

  @override
  bool get isShowRightNickname => _userIsShowRightNickname ?? false;

  @override
  bool get isShowTimeInBubble => _userIsShowTimeInBubble ?? false;

  @override
  double get cellSpacing => _userCellSpacing ?? 16;

  @override
  bool get isShowSystemMessage => _userIsShowSystemMessage ?? true;

  @override
  bool get isShowUnsupportMessage => _userIsShowUnsupportMessage ?? true;

  @override
  bool get isSupportCopy {
    if (_userIsSupportCopy != null) {
      return _userIsSupportCopy;
    } else {
      final config = AppBuilder.getInstance();
      return config.messageListConfig.messageActionList
          .contains(AppBuilder.MESSAGE_ACTION_COPY);
    }
  }

  @override
  bool get isSupportDelete {
    if (_userIsSupportDelete != null) {
      return _userIsSupportDelete;
    } else {
      final config = AppBuilder.getInstance();
      return config.messageListConfig.messageActionList
          .contains(AppBuilder.MESSAGE_ACTION_DELETE);
    }
  }

  @override
  bool get isSupportRecall {
    if (_userIsSupportRecall != null) {
      return _userIsSupportRecall;
    } else {
      final config = AppBuilder.getInstance();
      return config.messageListConfig.messageActionList
          .contains(AppBuilder.MESSAGE_ACTION_RECALL);
    }
  }

  @override
  double get horizontalPadding => _userHorizontalPadding ?? 16.0;

  @override
  double get avatarSpacing => _userAvatarSpacing ?? 8.0;

  @override
  bool get enableReadReceipt {
    if (_userEnableReadReceipt != null) {
      return _userEnableReadReceipt;
    } else {
      return AppBuilder.getInstance().messageListConfig.enableReadReceipt;
    }
  }

  @override
  bool get isSupportForward => _isSupportForward;

  @override
  bool get isSupportMultiSelect => _isSupportMultiSelect;

  @override
  bool get isSupportReaction => _isSupportReaction;

  @override
  bool get isSupportTranslate => _isSupportTranslate;

  @override
  bool get isSupportTongue => _isSupportTongue;

  @override
  final Set<int> groupMentionReadSequences;

  @override
  final ValueChanged<Set<int>>? onGroupMentionsRead;

  /// 清普通未读后仍需逐条查看的群消息。
  @override
  final List<GroupAtInfo> retainedGroupMentions;

  /// 有宿主处理器时，进场和实时消息均走同一清零入口。
  @override
  final Future<bool> Function(List<GroupAtInfo>)? onClearOrdinaryUnread;

  @override
  bool get isSupportQuote => _isSupportQuote;

  const ChatMessageListConfig({
    this.previewOnly = false,
    this.imagePreviewToolbar,
    this.mergedImagePreviewToolbar,
    this.messageContentWrapper,
    this.customContentBuilder,
    this.customCardBuilder,
    this.useStandaloneCardLayout,
    this.messageMenuPolicy,
    this.senderNameWrapper,
    this.groupMemberNoticeBuilder,
    this.groupSenderName,
    this.groupSenderNameBuilder,
    this.avatarMentionMemberIds = const {},
    this.canMentionGroupAvatar,
    this.groupReadReceiptBuilder,
    this.reactionConfig,
    this.onGroupInfoOperatorTap,
    this.onPhoneViewPersonTap,
    this.onStickyNoticePersonTap,
    this.forwardHandler,
    this.mergedSummaryBuilder,
    this.mergedReplyQuotes,
    this.readOnlyReplies,
    this.localDeleteHandler,
    this.onMentionTap,
    this.onGroupSenderAvatarTap,
    this.onDirectSenderAvatarTap,
    this.mentionReceiptBuilder,
    this.onGroupAnnouncementTap,
    this.acceptedCallAttempt,
    this.callMessageDeviceState,
    this.onGroupCallBubbleTap,
    this.onOaAnnouncementTap,
    this.oaAnnouncementReadStatus,
    this.isAnnouncementConversation = false,
    this.hiddenMessageIDs = const {},
    this.videoPlayIcon,
    this.imageLoadingPlaceholder,
    this.stickerImageExtent,
    this.videoLoadingPlaceholder,
    this.mediaSender,
    this.fileTransfers = const {},
    this.fileIconBuilder,
    this.fileDownloader,
    this.fileCardDownloader,
    this.activeFileDownload,
    this.findCachedVideo,
    this.loadLinkPreview,
    this.onOpenTextLink,
    double? textBubbleCornerRadius,
    String? alignment,
    bool? isShowTimeMessage,
    bool? isShowLeftAvatar,
    bool? isShowLeftNickname,
    bool? isShowRightAvatar,
    bool? isShowRightNickname,
    bool? isShowTimeInBubble,
    double? cellSpacing,
    bool? isShowSystemMessage,
    bool? isShowUnsupportMessage,
    bool? isSupportCopy,
    bool? isSupportDelete,
    bool? isSupportRecall,
    double? horizontalPadding,
    double? avatarSpacing,
    bool? enableReadReceipt,
    bool isSupportForward = true,
    bool isSupportMultiSelect = true,
    bool isSupportReaction = true,
    bool isSupportTranslate = true,
    bool isSupportTongue = true,
    this.groupMentionReadSequences = const {},
    this.onGroupMentionsRead,
    this.retainedGroupMentions = const [],
    this.onClearOrdinaryUnread,
    bool isSupportQuote = true,
  })  : _userTextBubbleCornerRadius = textBubbleCornerRadius,
        _userAlignment = alignment,
        _userIsShowTimeMessage = isShowTimeMessage,
        _userIsShowLeftAvatar = isShowLeftAvatar,
        _userIsShowLeftNickname = isShowLeftNickname,
        _userIsShowRightAvatar = isShowRightAvatar,
        _userIsShowRightNickname = isShowRightNickname,
        _userIsShowTimeInBubble = isShowTimeInBubble,
        _userCellSpacing = cellSpacing,
        _userIsShowSystemMessage = isShowSystemMessage,
        _userIsShowUnsupportMessage = isShowUnsupportMessage,
        _userIsSupportCopy = isSupportCopy,
        _userIsSupportDelete = isSupportDelete,
        _userIsSupportRecall = isSupportRecall,
        _userHorizontalPadding = horizontalPadding,
        _userAvatarSpacing = avatarSpacing,
        _userEnableReadReceipt = enableReadReceipt,
        _isSupportForward = isSupportForward,
        _isSupportMultiSelect = isSupportMultiSelect,
        _isSupportReaction = isSupportReaction,
        _isSupportTranslate = isSupportTranslate,
        _isSupportTongue = isSupportTongue,
        _isSupportQuote = isSupportQuote;
}

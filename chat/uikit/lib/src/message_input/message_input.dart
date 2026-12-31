import '../conversation_list/conversation_push_preview.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_message.dart';
import 'package:tencent_cloud_chat_sdk/enum/message_status.dart' as sdk_status;
import 'mention/message_mentions.dart';
import 'mention/mention_text_editing_controller.dart';
import 'chat_media_sender.dart';
import 'chat_send_timeout.dart';
import 'rich_content_album_picker.dart';
import 'rich_message_edit.dart';
import 'rich_content_media_preparation.dart';
import 'widget/call_selection_sheet.dart';
import '../message_list/message_reply_config.dart';
import 'rich_content_selection_format.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'package:app_core/app_core.dart';
import 'package:app_ui/app_ui.dart'
    show AppIcons, AppDialog, AppColorBuildContext, AppToast;
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:atomic_x_core/impl/message/message_input_store_impl.dart';
import 'package:atomic_x_core/impl/message/message_list_store_impl.dart';
import 'package:atomic_x_core/impl/message/message_action_store_impl.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide IconButton;
import 'package:flutter/material.dart' as material;
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:tuikit_atomic_x/album_picker/album_picker.dart';
import 'package:tencent_chat_uikit/src/common/utils/uikit_util.dart';
import 'package:tencent_chat_uikit/src/message_input/album_picker_media_send_manager.dart';
import 'package:tencent_chat_uikit/src/message_input/utils/image_size_reader.dart';
import 'package:tencent_chat_uikit/src/audio_recoder/audio_recorder.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart'
    hide AlertDialog;
import 'package:tuikit_atomic_x/base_component/utils/tui_event_bus.dart';
import 'package:tencent_chat_uikit/src/chat_setting/pages/group_member_picker.dart';
import 'package:tencent_chat_uikit/src/emoji_picker/emoji_manager.dart';
import 'package:tencent_chat_uikit/src/emoji_picker/emoji_picker.dart';
import 'package:tencent_chat_uikit/src/file_picker/file_picker.dart';
import 'package:tencent_chat_uikit/src/message_input/src/record_pointer_up_action.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_draft.dart';
import 'package:tencent_chat_uikit/src/message_input/widget/rich_content_editor_sheet.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';
import 'package:tencent_chat_uikit/src/navigation/chat_uikit_navigation.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text_field/extended_text_field.dart';
import 'package:tencent_chat_uikit/src/audio_player/audio_player.dart'
    as voice_audio;
import 'package:tuikit_atomic_x/permission/permission.dart';
import 'package:tencent_chat_uikit/src/user_picker/user_picker.dart';
import 'package:tencent_chat_uikit/src/video_recorder/video_recorder.dart';

import 'mention/mention_info.dart';
import 'mention/mention_member_picker.dart';
import 'message_input_config.dart';
import 'message_clipboard.dart';
import 'widget/message_clipboard_menu.dart';
import 'message_text.dart';
import 'input_keyboard_panel.dart';
import 'offline_failed_message.dart';
import 'pending_rich_content_message.dart';
import 'widget/audio_record_overlay.dart';
import 'widget/voice_record_preview.dart';
import 'widget/quote_preview_bar.dart';
import '../message_list/utils/oa_sticker_message.dart';
import '../message_list/message_recall_config.dart';

export 'mention/mention_info.dart';
export 'message_input_config.dart';

export '../conversation_list/conversation_push_preview.dart'
    show emojiPushDescription;

/// 仅在有回复目标时识别发送或索引回写的上限错误，普通消息沿用原提示。
bool isReplyLimitCode(int? code) => code == 8001 || code == 93000;

/// 沿用原有推送和搜索字段的长度限制，调用方分别传入展示文案和原始正文。
String _trimPushDescription(String text, {int maxLength = 50}) {
  final normalized = text.trim().replaceAll('\n', ' ').replaceAll('\r', ' ');
  if (normalized.length <= maxLength) return normalized;
  return normalized.substring(0, maxLength);
}

/// Three-state input mode for the message input bar.
/// - [idle]: Default state on chat entry. Shows hint "发消息或按住说话...", mic icon, keyboard not shown.
/// - [text]: Text input active. Keyboard shown, mic icon on left.
/// - [voice]: Voice recording mode. Shows "Hold to talk" button, keyboard icon on left.
///
/// 消息输入栏的三态输入模式。
///
/// - [文本]: 文本输入激活。显示键盘，左侧为麦克风图标。- [语音]: 语音录制模式。显示“按住说话”按钮，左侧为键盘图标。
enum _InputMode { idle, text, voice }

/// 深色占位使用三级灰，输入框的展开图标仍使用二级灰。
Color _chatInputHintColor(BuildContext context) {
  final colors = context.appColors;
  return Theme.of(context).brightness == Brightness.dark
      ? colors.textTertiary
      : colors.textSecondary;
}

/// 聊天页消息输入组件，统一协调文字、富文本、媒体和语音入口。
class MessageInput extends StatefulWidget {
  /// 原地编辑只使用独立初稿、保存回调和编辑按钮，不接入普通消息的草稿或发送队列。
  final ({
    RichContentDraft draft,
    Future<void> Function(RichContentDraft) save,
    Widget Function(VoidCallback?) actions,
    bool saving,
  })? edit;

  /// 当前输入和草稿所属的稳定会话标识。
  final String conversationID;

  /// 与导航共享的宿主姓名及昵称；未提供时使用 SDK 会话标题。
  final String? conversationDisplayName;

  /// 详情页固定回复原消息，独立于聊天页可取消的引用，不预填提及或接入会话草稿。
  final MessageInfo? fixedReplyTarget;

  /// 当前原消息已确认的直接回复数，批量发送还需计入正在提交的条数。
  final int fixedReplyCount;

  /// 详情页接收带正式标识、正文和原文引用的成功回执，普通聊天页仍负责登记本机撤回凭据。
  final ValueChanged<MessageInfo>? onFixedReplySent;

  /// 覆盖空闲、聚焦和展开正文的完整占位文案，不进入消息和离线推送。
  final String? placeholder;

  /// 宿主配置的可见能力、附件上传器和统一操作守卫。
  final MessageInputConfigProtocol config;

  /// 文件预览沿用消息列表提供的类型图标。
  final ChatFileIconBuilder? fileIconBuilder;

  /// 只读历史只渲染输入栏，不初始化输入或草稿状态。
  final bool readOnly;

  /// 未连接时，本机提交可生成失败行，但不能交给 SDK 发送。
  final bool connectionUnavailable;

  /// 冷启动缓存窗口可能尚未登录 SDK，此时不读写 SDK 草稿。
  final bool sdkAvailable;

  /// 宿主当前账号，未提供时保留原有的离线禁用行为。
  final String? offlineAccountId;

  /// 本机接收断网发送并展示失败行。
  final ValueChanged<OfflineFailedMessage>? onOfflineFailure;

  /// SDK 接管一次用户手动重发后移除本机失败行。
  final ValueChanged<String>? onOfflineFailureHandedOff;

  /// 宿主确认当前成员被禁言，期间保留输入草稿并关闭全部底部发送入口。
  final bool sendMuted;

  /// 单聊或群聊在导航栏提供通话入口时，输入区不再重复展示。
  final bool callInNavigationBar;

  /// 单聊和群聊的回复失败使用宿主提供的文案，普通发送沿用 SDK 提示。
  final ChatMessageReplyConfig? replyConfig;

  /// 仅当前输入流程的本机成功发送事件，用于宿主证明原发送设备。
  final ValueChanged<MessageInfo>? onLocalMessageSent;

  /// 展开富文本编辑器时通知宿主，同一次展开只触发一次。
  final VoidCallback? onRichContentEditorOpened;

  /// 系统输入法修改正文时通知宿主；程序恢复草稿不会触发。
  final VoidCallback? onPlatformInput;

  const MessageInput({
    super.key,
    required this.conversationID,
    this.edit,
    this.conversationDisplayName,
    this.fixedReplyTarget,
    this.fixedReplyCount = 0,
    this.onFixedReplySent,
    this.placeholder,
    this.config = const ChatMessageInputConfig(),
    this.fileIconBuilder,
    this.readOnly = false,
    this.connectionUnavailable = false,
    this.sdkAvailable = true,
    this.offlineAccountId,
    this.onOfflineFailure,
    this.onOfflineFailureHandedOff,
    this.sendMuted = false,
    this.callInNavigationBar = false,
    this.onLocalMessageSent,
    this.onRichContentEditorOpened,
    this.onPlatformInput,
    this.replyConfig,
  });

  @override
  State<MessageInput> createState() => MessageInputState();
}

/// 管理当前会话的输入模式、草稿、焦点和消息发送顺序。
class MessageInputState extends State<MessageInput>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  /// Group conversation ID prefix
  ///
  /// 群聊 ID 前缀。
  static const String _groupConversationIDPrefix = 'group_';

  /// 原生文本提及一次最多提醒的不同成员数，自动预填与发送校验共用。
  static const _mentionTargetLimit = 30;

  late MessageInputStore _messageInputStore;

  /// 冷启动离线时只编辑本机输入，登录成功后再接入会话草稿。
  ConversationListStore? _conversationListStore;
  late MentionTextEditingController _textEditingController;
  final FocusNode _textEditingFocusNode = FocusNode();

  /// 普通输入区持有标题原文，提交时和正文一起生成富文本草稿。
  final _titleController = TextEditingController();

  /// 标题独立保留光标，正文操作读取自己的选区。
  final _titleFocusNode = FocusNode();

  /// 普通输入区的标题和正文共用连接交接范围。
  final _keyboardFocusGroup = ExtendedKeyboardFocusGroup();

  /// 当前普通输入的键盘归属，切换标题和正文时两者视为同一输入区。
  FocusNode? get _focusedInlineField => _titleFocusNode.hasFocus
      ? _titleFocusNode
      : _textEditingFocusNode.hasFocus
          ? _textEditingFocusNode
          : null;

  /// 普通输入框创建后才会获得焦点，构建时按面板状态判断是否使用系统键盘。
  bool get _canUseInlineKeyboard =>
      !_isRichContentEditorOpen && !_showEmojiPanel && !_showMorePanel;

  /// 仅普通输入接收系统键盘时为真，展开编辑器或自定义面板各自处理布局。
  bool get hasSystemInputFocus =>
      _focusedInlineField != null && _canUseInlineKeyboard;

  /// 供独立挂载使用的表情面板，由输入工具栏统一发送。
  Widget stickerWidget = Container();

  late AppLocalizedText atomicLocale;

  /// 按下后等待100毫秒再插入覆盖层，期间仍由原输入按钮接收抬手。
  Timer? _recordingStarter;

  /// 权限和启动等待尚未结束；取消、离开或后台都会使等待失效。
  bool _isWaitingToStartRecord = false;

  /// 当前输入内容的校验结果；发送任务的忙碌状态另行限制按钮。
  bool _showSendButton = false;

  /// 仅驱动发送按钮忙碌态，实际并发由ActionGuard统一保护。
  bool _isSendingText = false;

  /// 宿主注入全局守卫；独立使用UIKit时也复用同一种防重复实现。
  late final ActionGuard _textSendGuard =
      widget.config.actionGuard ?? ActionGuard();

  /// 只在本次投递完成前拦截重复点击，成功或失败后均可立即再发。
  Future<void>? _windowShakeTask;

  /// 每次正文或展开草稿实际变化时递增，阻止迟到的旧草稿覆盖新编辑。
  int _draftRevision = 0;

  /// 上次观察到的输入快照，用于推进草稿版本和判断何时从光标同步格式。
  TextEditingValue _lastObservedEditingValue = TextEditingValue.empty;

  /// 当前校验结果，用于识别附件就绪导致的超限，并在显示提示前确认仍超限。
  bool _isOverTextLimit = false;
  bool _showEmojiPanel = false;
  bool _showMorePanel = false;

  /// 普通输入区是否显示 Markdown 文字格式工具栏。
  bool _showTextFormattingToolbar = false;

  /// 普通输入内容是否需要按富文本自定义消息发送。
  bool _inlineRichContentEnabled = false;

  /// 普通正文选区的剪贴板操作，随当前输入栏保留写入状态。
  final _clipboardSelection = MessageClipboardSelection();

  /// 普通输入区格式栏中处于选中状态的 Markdown 标记。
  final Set<String> _activeInlineFormats = {};

  late final TextInputFormatter _inlineFormatInputFormatter =
      activeMarkdownFormatInputFormatter(() => _activeInlineFormats);

  /// 普通输入截断正文，富文本仍按完整序列化结果校验发送资格。
  late final TextInputFormatter _messageInputFormatter =
      TextInputFormatter.withFunction((before, next) {
    // 附件完整性要先于格式计算和草稿清理，避免把截断的令牌当作普通文字保存。
    if (widget.edit != null) next = protectRichEditAttachments(before, next);
    final formatted = _inlineRichContentEnabled
        ? _inlineFormatInputFormatter.formatEditUpdate(before, next)
        : next;
    final limited = _inlineRichContentEnabled
        ? limitRichContentInput(
            before,
            formatted,
            (text) => _buildInlineRichContentDraft(body: text).byteCount,
          )
        : limitMessageText(formatted);
    if (limited != formatted) _scheduleTextLimitToast();
    return limited;
  });

  /// 输入格式器可能在正文重建期间调用，提示等输入视图完成布局再显示。
  void _scheduleTextLimitToast() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _showTextLimitToast();
    });
  }

  /// 只记录默认更多面板的页码，用于绘制分页指示。
  int _morePanelPageIndex = 0;
  final GlobalKey<AudioRecordOverlayState> _recordOverlayKey = GlobalKey();
  final GlobalKey<VoiceRecordPreviewState> _voicePreviewKey = GlobalKey();

  /// 录音手势控制预览显示，预览随当前聊天输入区释放。
  final _voicePreviewPortal = OverlayPortalController();

  /// 与启动等待状态分离，避免首帧尚未创建浮层时松手后仍启动采音。
  bool _recordPointerHeld = false;
  OverlayEntry? _recordOverlayEntry;

  /// When `true`, the next [AudioRecordOverlay.onRecordFinish] callback should
  /// be routed to the overlay's voice-to-text state machine instead of being
  /// sent as a voice message. Set to `true` by [_onStopRecording] when the
  /// user released on the convert-to-text button, and reset back to `false`
  /// inside the overlay callback or when the overlay is cancelled.
  ///
  /// 当为 `true` 时，下一次 [AudioRecordOverlay.onRecordFinish] 回调应路由到覆盖层的语音转文本状态机，而不是作为语音消息发送。当用户在转换为文本按钮上释放时，由
  /// [_onStopRecording] 设置为 `true`，并在覆盖层回调或取消覆盖层时重置为 `false`。
  bool _pendingConvertRecord = false;

  double _bottomPadding = 0.0;

  /// 当前窗口的键盘区域过渡，普通输入持有，展开编辑器使用自己的同类实例。
  InputKeyboardPanel? _keyboardPanel;

  /// Flag to indicate we are actively switching to emoji/more panel.
  /// When true, _onFocusChanged should NOT collapse panels.
  ///
  /// 标志，用于指示我们正在主动切换到表情/更多面板。当为 true 时，_onFocusChanged 不应收起面板。
  bool _isSwitchingPanel = false;

  final GlobalKey<TooltipState> _micTooltipKey = GlobalKey<TooltipState>();

  /// Current input mode: idle (default), text (keyboard shown), or voice (hold-to-talk).
  ///
  /// 当前输入模式：空闲（默认），文本（显示键盘），或语音（按住说话）。
  _InputMode _inputMode = _InputMode.idle;

  // Draft related state
  //
  // 草稿相关状态
  /// 合并连续输入的草稿写入，离开页面时取消并立即补存。
  Timer? _draftSaveTimer;

  /// 首次草稿读取期间，未编辑的空输入不能反向清除尚未读出的草稿。
  bool _isLoadingDraft = false;

  /// 只有成功读取后才能把未编辑的空输入当作空草稿；读取失败不等于草稿为空。
  bool _hasLoadedDraft = false;

  /// 用户停止输入800毫秒后保存，避免每次按键都调用SDK。
  static const _draftSaveDelay = Duration(milliseconds: 800);

  // @ mention related state
  //
  // @ 提及相关状态
  String? _groupID;
  int _previousTextLength = 0;

  /// 当前会话内收起后保留的富文本标题、正文顺序和附件上传状态。
  RichContentDraft _richContentDraft = const RichContentDraft();

  /// 相册处理回调跟随会话，输入框释放后仍可完成已选媒体的准备。
  /// 登录后允许相册结果跨页面交接，未登录时仅回填当前编辑器。
  RichContentMediaPreparation? _mediaPreparation;

  /// 普通输入框内附件令牌对应的富文本草稿块。
  final Map<int, RichContentDraftAttachmentBlock>
      _inlineRichContentAttachments = {};
  final GlobalKey<RichContentEditorSheetState> _richContentEditorKey =
      GlobalKey<RichContentEditorSheetState>();

  /// 保留普通输入区中的工具条几何位置，供顶层工具条视图精确覆盖。
  final GlobalKey _sharedToolbarAnchorKey = GlobalKey();

  /// 编辑器覆盖当前聊天路由，让新打开的选人等模态仍可绘制在上方。
  final _richContentEditorPortal = OverlayPortalController();

  /// 保留单次展开时的选区、键盘和草稿初始值，收起时丢弃。
  WidgetBuilder? _richContentEditorBuilder;

  /// 工具条完成布局后单独重建覆盖层，避免让输入区重复触发布局。
  final _richContentEditorLayout = ValueNotifier(0);
  bool _isRichContentEditorOpen = false;

  /// 从已聚焦的系统键盘进入时，原输入行继续占位，聊天列表沿用展开前的布局。
  bool _keepNormalInputLayout = false;

  /// 选人页临时接管焦点时，保留原有编辑模式和表情面板占位。
  bool _isMentionPickerShowing = false;

  // Conversation info for offline push
  //
  // 离线推送的会话信息
  ConversationInfo? _conversationInfo;

  late final _AlbumPickerMediaSendListenerImpl _albumPickerListener;

  /// 持有本输入实例的成功通知订阅；销毁时只取消自身，不清空全局通知。
  StreamSubscription<MessageSendEventData>? _localSendSubscription;

  /// 群图文代发只有回查结果，没有 SDK 成功通知。重新进入详情也要接到本次回复。
  static final _richReplies = StreamController<
      ({String account, String conversation, MessageInfo message})>.broadcast();

  /// 详情销毁时移除订阅，回查结果只交给当前账号和对应原文。
  StreamSubscription<
          ({String account, String conversation, MessageInfo message})>?
      _richReplySubscription;

  /// 原生提及由本次发送的最终回包登记。弱关联只过滤同一对象的广播，不影响失败重发。
  static final _directMentionReceipts = Expando<bool>();

  /// 当前引用的原消息，发送时按此对象判断回包是否仍属于本次回复。
  MessageInfo? _quotedMessage;

  /// 尚未收到结果的详情发送占用回复名额，避免批量附件同时通过最后一个名额的校验。
  int _pendingFixedReplies = 0;

  /// 已成功但详情尚未刷新时仍占用名额，串行发送多张名片也不能复用最后一个名额。
  int _unreflectedReplies = 0;

  /// 普通窗口按会话显示提示，详情窗口始终由宿主按原消息作者生成提示。
  String get _placeholder =>
      widget.placeholder ??
      '发送给 ${widget.conversationDisplayName ?? _conversationInfo?.title ?? widget.conversationID}';

  /// 仅标识本次回复自动插入的提及，手动提及和历史草稿均不参与清理。
  Object? _replyMentionToken;

  /// 草稿尚未返回时暂存最后一次回复对象，避免自动输入覆盖用户上次保存的内容。
  ({String userID, String displayName})? _pendingReplySender;

  @override
  void initState() {
    super.initState();
    _textEditingController = MentionTextEditingController();
    // 只读布局无需注册 SDK 事件、加载草稿或恢复上传占位。
    if (widget.readOnly) return;
    WidgetsBinding.instance.addObserver(this);
    _textEditingController.addListener(_onTextChanged);
    _textEditingFocusNode.addListener(_onFocusChanged);
    _titleFocusNode.addListener(_onTitleFocusChanged);
    _extractGroupID();
    // 普通输入框仍在后台维护会话草稿。编辑实例只恢复已发送内容，不接管其监听和占位。
    if (widget.edit case final edit?) {
      _inlineRichContentEnabled = true;
      _inputMode = _InputMode.text;
      _restoreInlineRichContentDraft(edit.draft);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _textEditingFocusNode.requestFocus();
      });
      return;
    }
    _messageInputStore = MessageInputStore.create(
      conversationID: widget.conversationID,
    );
    _albumPickerListener = _AlbumPickerMediaSendListenerImpl(this);
    // 相册导出按会话接回监听，详情页不能接管聊天页尚未完成的选择。
    if (widget.fixedReplyTarget == null) {
      AlbumPickerMediaSendManager.shared.restorePlaceholders(
        conversationID: widget.conversationID,
        listener: _albumPickerListener,
      );
    }
    if (widget.sdkAvailable) _connectDraftStore();
    if (widget.fixedReplyTarget != null) {
      _richReplySubscription = _richReplies.stream.listen((receipt) {
        if (!mounted ||
            widget.conversationID != receipt.conversation ||
            LoginStore.shared.loginState.loginUserInfo?.userID !=
                receipt.account) {
          return;
        }
        final target = widget.fixedReplyTarget;
        if (target != null) {
          _notifyFixedReply(receipt.message, target,
              richMentionAccount: receipt.account);
        }
      });
    }
    _localSendSubscription =
        notificationCenter.addListener<MessageSendEventData>(
      MessageSendNotifyKey.messageSendSuccess,
      (event) {
        final message = event.message;
        if (mounted &&
            event.conversationID == widget.conversationID &&
            message is MessageInfo &&
            _directMentionReceipts[message] != true) {
          final target = widget.fixedReplyTarget;
          if (target == null) {
            widget.onLocalMessageSent?.call(message);
          } else {
            _notifyFixedReply(message, target);
          }
        }
      },
    );
  }

  /// 复用宿主的跨端引用解析，仅将当前原文的成功回复交给详情页。
  void _notifyFixedReply(MessageInfo message, MessageInfo target,
      {String? richMentionAccount}) {
    if (widget.onFixedReplySent == null) return;
    // 聊天页也会接收同一对象，不能在共享消息上覆盖同步标识和引用。
    final receipt = _sentReceipt(message, widget.conversationID,
        mentionAccount: richMentionAccount);
    if (receipt == null) return;
    // 部分成功回包只携带云引用，宿主已有解析规则，不能按会话推断回复归属。
    final quote = widget.replyConfig
            ?.project([receipt], (_) => false).quotes[receipt.msgID] ??
        receipt.quoteInfo;
    if (quote?.msgID != target.msgID) return;
    receipt.quoteInfo = quote;
    widget.onFixedReplySent?.call(receipt);
  }

  /// 保留离线启动后已编辑的正文，SDK 草稿到达时不能覆盖它。
  void _connectDraftStore() {
    if (widget.fixedReplyTarget != null || _conversationListStore != null) {
      return;
    }
    final store = ConversationListStore.create();
    _conversationListStore = store;
    final conversationId = widget.conversationID;
    final (preparation, resumedDraft) = RichContentMediaPreparation.attach(
      conversationId,
      store,
      (original, result) {
        if (widget.conversationID == conversationId) {
          _acceptPreparedRichContentMedia(original, result);
        }
      },
    );
    _mediaPreparation = preparation;
    unawaited(_loadDraft(_draftRevision == 0 ? resumedDraft : null));
  }

  /// 未登录时直接接收已准备好的本地相册文件，不调用 SDK 草稿服务。
  void _publishPreparedMedia(RichContentDraftAttachmentBlock original,
      RichContentDraftAttachmentBlock result) {
    if (_mediaPreparation case final preparation?) {
      preparation.publish(original, result);
    } else if (mounted) {
      _acceptPreparedRichContentMedia(original, result);
    }
  }

  /// Extract groupID from conversationID for group chats
  ///
  /// 从 conversationID 中提取 groupID 用于群聊
  void _extractGroupID() {
    String groupID = ChatUtil.getGroupID(widget.conversationID);
    _groupID = groupID.isEmpty ? null : groupID;
  }

  bool get _isGroupChat => _groupID != null;

  /// 将系统键盘的实际编辑上报宿主，再尝试还原本次粘贴的富文本。
  void _onPlatformTextChanged(TextEditingValue before,
      TextEditingValue submitted, TextEditingValue applied) {
    widget.onPlatformInput?.call();
    // 替换选区输入 @ 时总长度不一定增加，按系统提交的选区补充检测。
    final replaced = before.selection;
    if (_isGroupChat &&
        widget.config.enableMention &&
        replaced.isValid &&
        !replaced.isCollapsed &&
        (!applied.composing.isValid || applied.composing.isCollapsed)) {
      final trigger = MentionTextEditingController.triggerSelection(
          applied, before.text.length - (replaced.end - replaced.start));
      if (trigger?.start == replaced.start) _showMentionPicker();
    }
    final preview =
        MessageClipboard.richPreviewSelection(before, submitted, applied);
    if (preview != null) unawaited(_restoreCopiedMessage(selection: preview));
  }

  /// 使用当前会话的草稿附件复制或剪切正文，展开编辑或切换会话后停止写回。
  Future<void> _writeClipboardSelection(
    ExtendedEditableTextState editor, {
    required bool cut,
  }) {
    final conversation = widget.conversationID;
    return _clipboardSelection.write(
      editor,
      attachments: _inlineRichContentAttachments,
      conversation: conversation,
      cut: cut,
      isActive: () =>
          mounted &&
          !_isRichContentEditorOpen &&
          widget.conversationID == conversation,
    );
  }

  /// 校验系统剪贴板条目后，替换当前选区或系统键盘刚插入的预览文字。
  Future<void> _restoreCopiedMessage({
    ExtendedEditableTextState? editor,
    TextSelection? selection,
  }) async {
    final original = _textEditingController.value;
    final conversation = widget.conversationID;
    final copied = await MessageClipboard.read(conversation);
    if (!_canApplyClipboardPaste(editor, original, conversation)) return;
    if (copied == null) {
      await editor?.pasteText(SelectionChangedCause.toolbar);
      return;
    }

    // 等待群资料期间用户可能继续输入或换会话，校验两次以免覆盖新草稿。
    final message = copied.message;
    final names = copied.sameConversation &&
            widget.config.enableMention &&
            widget.config.mentionPicker == null
        ? await _resolveClipboardMentionNames(message)
        : const <String, Set<String>>{};
    if (!_canApplyClipboardPaste(editor, original, conversation)) return;
    _insertCopiedMessage(message, names, selection: selection);
    editor?.hideToolbar();
  }

  /// 异步粘贴只允许写回仍在焦点中的原会话和原选区。
  bool _canApplyClipboardPaste(ExtendedEditableTextState? editor,
          TextEditingValue original, String conversation) =>
      mounted &&
      (editor?.mounted ?? true) &&
      _textEditingFocusNode.hasFocus &&
      !_isRichContentEditorOpen &&
      widget.conversationID == conversation &&
      _textEditingController.value == original;

  /// SDK 提供提及 ID 但没有文本范围，按原群成员名称校验后才还原提及。
  Future<Map<String, Set<String>>> _resolveClipboardMentionNames(
      CopiedChatMessage message) async {
    final group = _groupID;
    if (group == null || message.atUserIds.isEmpty) return {};
    final all = MentionInfo.atAllUserID;
    final currentUser = LoginStore.shared.loginState.loginUserInfo?.userID;
    final userIds = message.atUserIds.toSet()
      ..remove(all)
      ..remove(currentUser);
    final names = <String, Set<String>>{
      if (message.atUserIds.contains(all))
        all: {atomicLocale.messageInputAllMembers},
    };
    // 已退群、已改名或查询失败时保留原文，避免误通知其他成员。
    if (userIds.isNotEmpty) {
      try {
        final result = await GroupMemberStore.create(groupID: group)
            .getMemberInfo(userIDList: userIds.toList());
        for (final member in result.memberInfoList) {
          if (userIds.contains(member.userID)) {
            names[member.userID] = {
              member.userID,
              if (member.nameCard case final String name) name,
              if (member.nickname case final String name) name,
              if (member.friendRemark case final String name) name,
            };
          }
        }
      } on Exception {
        // 纯文本粘贴仍可继续。
      }
    }
    return names;
  }

  /// 按替换后的媒体名额登记令牌，再一次性提交选区变化。
  void _insertCopiedMessage(
      CopiedChatMessage message, Map<String, Set<String>> mentionNames,
      {TextSelection? selection}) {
    final controller = _textEditingController;
    final current = controller.value;
    final hasKeyboardPreview = selection != null;
    selection ??= current.selection.isValid
        ? current.selection
        : TextSelection.collapsed(offset: current.text.length);
    if (selection.end > current.text.length) return;
    final rich = message.richDraft;
    var insertion = message.text.isEmpty ? message.preview : message.text;
    if (rich != null) {
      // 被新内容替换的媒体不再占用名额；系统键盘的预览文字也不计入草稿。
      final retainedBody =
          current.text.replaceRange(selection.start, selection.end, '');
      var nextId = _inlineRichContentAttachments.keys
          .fold<int>(0, (max, id) => id > max ? id : max);
      insertion = richContentClipboardFragment(
        rich,
        () => ++nextId,
        _inlineRichContentAttachments,
        remainingMediaCount: _buildInlineRichContentDraft(body: retainedBody)
            .remainingMediaCount,
        onMediaLimit: () => showMessageClipboardMediaLimit(context),
      );
      // 菜单粘贴没有可插入内容时保留原选区，系统键盘则需要清掉已插入的预览。
      if (insertion.isEmpty && !hasKeyboardPreview) return;
      setState(() => _inlineRichContentEnabled = true);
    }
    final mentions = matchCopiedMentions(insertion, mentionNames);
    // SDK 发出正文会裁掉末尾空格；恢复提及的完整选区需要补回这个分隔符。
    if (mentions.any((mention) => mention.endIndex == insertion.length + 1)) {
      insertion += ' ';
    }
    if (_inlineRichContentEnabled) {
      final submitted = current.replaced(selection, insertion);
      final limited = limitRichContentInput(current, submitted,
          (body) => _buildInlineRichContentDraft(body: body).byteCount);
      if (limited.text != submitted.text) {
        _scheduleTextLimitToast();
        final trailingLength = current.text.length - selection.end;
        final end = limited.text.length - trailingLength;
        if (end < selection.start ||
            !limited.text.endsWith(current.text.substring(selection.end))) {
          _inlineRichContentAttachments.removeWhere(
            (id, _) => !current.text.contains(richContentAttachmentToken(id)),
          );
          return;
        }
        insertion = limited.text.substring(selection.start, end);
      }
    }
    _previousTextLength = current.text.length -
        (selection.end - selection.start) +
        insertion.length;
    controller.insertClipboardText(
      selection,
      insertion,
      mentions
          .where((mention) => mention.endIndex <= insertion.length)
          .toList(),
    );
    if (rich != null) {
      // 粘贴立即生效，媒体信息返回后通过现有草稿流程更新仍在正文中的附件。
      refreshPastedVideoMetadata(
          insertion, _inlineRichContentAttachments, _publishPreparedMedia);
    }
  }

  /// 将撤回原文加入普通草稿；已有内容保留在前，避免静默覆盖用户输入。
  void restoreRecalledDraft(ChatMessageRecallDraft recalled) {
    // 先确认原文可以恢复，再操作焦点与现有草稿，未知协议不能清空用户输入。
    final rich = recalled.toRichDraft();
    if (rich == null && recalled.text == null) return;
    collapseAllPanels();
    if (rich == null && !_inlineRichContentEnabled) {
      // 纯文本原样追加；保留已有提及，并按草稿前缀偏移本次恢复的提及。
      final existing = _textEditingController.text;
      final prefix = existing.isEmpty ? '' : '$existing\n';
      final value = '$prefix${recalled.text!}';
      for (final mention in recalled.textMentions) {
        _textEditingController.addMention(
            mention.copyWith(startIndex: prefix.length + mention.startIndex));
      }
      _textEditingController.isInternalUpdate = true;
      _textEditingController.value = TextEditingValue(
        text: value,
        selection: TextSelection.collapsed(offset: value.length),
      );
      _textEditingController.isInternalUpdate = false;
    } else {
      final existing = _buildInlineRichContentDraft();
      final incoming = rich ??
          RichContentDraft(
            blocks: [
              RichContentDraftTextBlock(0, recalled.text!,
                  mentions: recalled.textMentions),
            ],
          );
      final hasDraftTitle = existing.title.trim().isNotEmpty;
      final combined = [
        ...existing.blocks,
        if (existing.blocks.isNotEmpty)
          const RichContentDraftTextBlock(0, '\n'),
        // 草稿有标题时保留它，并把撤回消息的标题作为该消息正文的首行。
        if (hasDraftTitle && incoming.title.isNotEmpty)
          RichContentDraftTextBlock(0, '${incoming.title}\n'),
        ...incoming.blocks,
      ];
      // 旧草稿和撤回原文各自的块ID可能重叠，回填时重编为同一输入实例的唯一ID。
      final blocks = <RichContentDraftBlock>[];
      for (var i = 0; i < combined.length; i++) {
        final block = combined[i];
        blocks.add(switch (block) {
          RichContentDraftTextBlock b =>
            RichContentDraftTextBlock(i, b.text, mentions: b.mentions),
          RichContentDraftAttachmentBlock b => RichContentDraftAttachmentBlock(
              i,
              attachment: b.attachment,
              remoteUrl: b.remoteUrl,
              status: b.status,
            ),
        });
      }
      _inlineRichContentEnabled = true;
      _restoreInlineRichContentDraft(
        RichContentDraft(
          title: hasDraftTitle ? existing.title : incoming.title,
          blocks: blocks,
        ),
      );
    }
    // 原文回填推进草稿版本，迟到的加载结果不得覆盖；后续发送继续创建新消息。
    _onTextChanged();
    setState(() => _inputMode = _InputMode.text);
    _textEditingFocusNode.requestFocus();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.readOnly) return;
    _keyboardPanel ??= InputKeyboardPanel(
        view: View.of(context),
        onChanged: () {
          if (mounted) setState(() {});
        });
  }

  @override
  void didUpdateWidget(MessageInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 编辑实例没有注册会话草稿或发送回执，不能在登录状态变化时接管它们。
    if (widget.edit != null) return;
    if (!widget.readOnly && widget.sdkAvailable && !oldWidget.sdkAvailable) {
      _connectDraftStore();
    }
    // 详情刷新确认新回复后，释放本机尚未计入列表的名额。
    final confirmed = widget.fixedReplyCount - oldWidget.fixedReplyCount;
    if (confirmed > 0) {
      _unreflectedReplies = math.max(0, _unreflectedReplies - confirmed);
    }
    if (oldWidget.conversationID != widget.conversationID) {
      _recordingStarter?.cancel();
      _recordPointerHeld = false;
      _isWaitingToStartRecord = false;
      _voicePreviewKey.currentState?.cancel();
    }
    if (oldWidget.conversationDisplayName != widget.conversationDisplayName ||
        oldWidget.placeholder != widget.placeholder) {
      // 资料异步返回时，已展开的富文本浮层也要使用与导航相同的名称。
      _refreshRichContentEditorLayout();
    }
    if (widget.sendMuted && !oldWidget.sendMuted && !widget.readOnly) {
      // 面板可能位于顶层覆盖层，等本帧重建后统一收起并保留草稿。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.sendMuted) _closeMutedInputPanels();
      });
    }
  }

  /// 禁言生效时结束录音并将展开编辑器的草稿交回普通输入区。
  void _closeMutedInputPanels() {
    _recordingStarter?.cancel();
    _recordPointerHeld = false;
    _isWaitingToStartRecord = false;
    _voicePreviewKey.currentState?.cancel();
    _recordOverlayKey.currentState?.cancelRecord();
    _removeRecordOverlay();
    if (_isRichContentEditorOpen) {
      _closeRichContentEditor(
        RichContentEditorResult(draft: _richContentDraft, sent: false),
      );
    }
    collapseAllPanels();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 尚未创建录音浮层时也必须取消等待，不能在返回前台后补启动旧按压。
    if (widget.config.previewVoiceBeforeSend &&
        state != AppLifecycleState.resumed) {
      _recordPointerHeld = false;
      _recordingStarter?.cancel();
      if (_isWaitingToStartRecord) {
        _isWaitingToStartRecord = false;
        _removeRecordOverlay();
      }
    }
  }

  /// 输入区整体失焦才收起面板，字段间切换保留现有编辑模式。
  void _onFocusChanged() {
    if (_focusedInlineField == null) {
      // 选人路由只暂时遮住表情面板，清除占位会让它返回时只剩安全区高度。
      if (_isMentionPickerShowing && _showEmojiPanel) return;
      _keyboardPanel?.clear();
      // If we are actively switching to emoji/more panel, do NOT collapse panels.
      if (_isSwitchingPanel) {
        _isSwitchingPanel = false;
        return;
      }
      // 选人期间即使正文为空也保留文本模式，避免切换输入框时丢失选区。
      if (_isMentionPickerShowing) {
        return;
      }
      // When focus is truly lost (e.g., tapping outside), collapse emoji and more panels.
      // Only fall back to idle when the input is empty; if the user has typed
      // anything (including @ mentions), keep text mode so the entered content
      // remains visible after the keyboard collapses.
      //
      // 当焦点真正丢失时（例如，点击外部区域），收起表情和更多面板。仅在输入为空时回到空闲状态；如果用户已经输入了内容（包括@提及），保持文本模式，以便键盘收起后已输入的内容仍可见。
      bool needsRebuild = false;
      if (_showEmojiPanel || _showMorePanel) {
        _showEmojiPanel = false;
        _showMorePanel = false;
        needsRebuild = true;
      }
      if (_inputMode == _InputMode.text &&
          _textEditingController.text.isEmpty &&
          _titleController.text.trim().isEmpty) {
        _inputMode = _InputMode.idle;
        needsRebuild = true;
      }
      if (needsRebuild) {
        setState(() {});
      }
    }
  }

  /// 刷新标题的占位和正文工具条，再沿用输入区整体的失焦处理。
  void _onTitleFocusChanged() {
    setState(() {});
    _onFocusChanged();
  }

  /// Collapse all panels (emoji, more). Called externally when user taps blank area.
  /// In text mode, dismisses the keyboard. Only falls back to idle when the input
  /// is empty, so any already-entered text (including @ mentions) stays visible
  /// after the keyboard collapses. Voice mode is unaffected.
  ///
  /// 收起所有面板（表情、更多）。用户点击空白区域时会从外部调用。在文本模式下，会收起键盘。只有在输入为空时才回到空闲状态，因此已输入的文字（包括@提及）在键盘收起后仍然可见。语音模式不受影响。
  void collapseAllPanels() {
    bool needsRebuild = false;
    if (_showEmojiPanel) {
      _showEmojiPanel = false;
      needsRebuild = true;
    }
    if (_showMorePanel) {
      _showMorePanel = false;
      needsRebuild = true;
    }
    if (_inputMode == _InputMode.text) {
      _focusedInlineField?.unfocus();
      if (_textEditingController.text.isEmpty &&
          _titleController.text.trim().isEmpty) {
        _inputMode = _InputMode.idle;
      }
      needsRebuild = true;
    }
    if (needsRebuild) {
      setState(() {});
    }
  }

  /// 将长按头像选中的成员插入群聊草稿，并保留发送所需的成员身份。
  void insertMention({required String userID, required String displayName}) {
    if (!_canInsertMention(userID)) return;
    _insertMember(userID, displayName);
    _focusTextInput();
  }

  /// 头像和回复均只向当前可写群聊插入提及，不允许提及登录人。
  bool _canInsertMention(String userID) =>
      _isGroupChat &&
      widget.config.enableMention &&
      !widget.readOnly &&
      !widget.sendMuted &&
      (!widget.connectionUnavailable || widget.offlineAccountId != null) &&
      !_isRichContentEditorOpen &&
      userID.trim().isNotEmpty &&
      userID != LoginStore.shared.loginState.loginUserInfo?.userID;

  /// 在选区末端插入成员，不替换用户已选中的草稿，也不拆分既有提及。
  void _insertMember(String userID, String displayName, {Object? replyToken}) {
    final selection = _textEditingController.selection;
    final cursor =
        selection.isValid ? selection.end : _textEditingController.text.length;
    final existing = _textEditingController.getMentionContaining(cursor);
    // 历史草稿最后一个提及可能没有分隔空格，改在它之前插入，避免越界或覆盖旧身份。
    final offset = existing == null
        ? cursor
        : existing.endIndex <= _textEditingController.text.length
            ? existing.endIndex
            : existing.startIndex;
    _textEditingController.insertMentions(
      TextSelection.collapsed(offset: offset),
      [
        MentionInfo(
          userID: userID,
          displayName: displayName.isEmpty ? userID : displayName,
          startIndex: 0,
          replyToken: replyToken,
        ),
      ],
    );
  }

  /// 收起表情和更多面板后再聚焦正文，避免面板滞留在键盘下层。
  void _focusTextInput() {
    setState(() {
      _inputMode = _InputMode.text;
      _showEmojiPanel = false;
      _showMorePanel = false;
    });
    _textEditingFocusNode.requestFocus();
  }

  /// 显示引用并聚焦正文，仅对聊天页已确认在群的发送者预填提及。
  void setQuotedMessage(MessageInfo message,
      {({String userID, String displayName})? sender}) {
    if (widget.fixedReplyTarget != null ||
        widget.readOnly ||
        widget.sendMuted ||
        _isRichContentEditorOpen) {
      return;
    }
    _removeReplyMention();
    _quotedMessage = message;
    _pendingReplySender = sender;
    // 首次聚焦不应抢在草稿回填前推进编辑版本。
    if (!_isLoadingDraft || _draftRevision != 0) _insertReplyMention();
    _focusTextInput();
  }

  /// 按真实成员身份去重，已手动提及或达到原生提及上限时仍允许普通引用。
  void _insertReplyMention() {
    final sender = _pendingReplySender;
    _pendingReplySender = null;
    if (sender == null ||
        sender.userID == MentionInfo.atAllUserID ||
        !_canInsertMention(sender.userID)) {
      return;
    }
    final controller = _textEditingController;
    final targets = controller.mentionList
        .where((member) => member.matches(controller.text))
        .map((member) => member.userID)
        .toSet();
    if (targets.contains(sender.userID) ||
        targets.length >= _mentionTargetLimit) {
      return;
    }
    _replyMentionToken = Object();
    _insertMember(sender.userID, sender.displayName,
        replyToken: _replyMentionToken);
  }

  /// 取消或切换时只修改当前可见的编辑区，收起后由展开编辑器交回完整草稿。
  void _removeReplyMention() {
    final token = _replyMentionToken;
    _replyMentionToken = null;
    if (token == null) return;
    if (_isRichContentEditorOpen) {
      _richContentEditorKey.currentState?.removeReplyMention(token);
    } else {
      _textEditingController.removeReplyMention(token);
    }
  }

  /// 用户取消或独立附件消耗引用时移除自动提及，正文提交则按发送快照清稿。
  void clearQuotedMessage({bool submittedBody = false}) {
    if (!submittedBody) _removeReplyMention();
    setState(() {
      _quotedMessage = null;
      _pendingReplySender = null;
      _replyMentionToken = null;
    });
    _refreshRichContentEditorLayout();
  }

  /// 原文撤回后保留引用身份，清除正文和原生引用载荷后仍可发送回复。
  void invalidateRecalledQuote(List<MessageInfo> messages) {
    final target = _quotedMessage;
    if (target != null &&
        messages.any(
          (message) =>
              message.msgID == target.msgID &&
              message.status == MessageStatus.revoked,
        )) {
      setState(() {
        _quotedMessage = MessageInfo(
          msgID: target.msgID,
          timestamp: target.timestamp,
          sequence: target.sequence,
          from: target.from,
          status: MessageStatus.revoked,
          messageType: target.messageType,
        );
      });
    }
  }

  /// 键盘或窗口尺寸变化后重测覆盖层锚点，不能依赖已被Scaffold消费的底部Insets。
  @override
  void didChangeMetrics() {
    if (_richContentEditorBuilder == null) return;
    // 系统先通知尺寸变化，等Scaffold完成本帧避让后才能读取工具条的新坐标。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refreshRichContentEditorLayout();
    });
  }

  @override
  void dispose() {
    _richContentEditorLayout.dispose();
    _titleFocusNode.removeListener(_onTitleFocusChanged);
    if (widget.readOnly) {
      _titleController.dispose();
      _titleFocusNode.dispose();
      _textEditingController.dispose();
      _textEditingFocusNode.dispose();
      super.dispose();
      return;
    }
    WidgetsBinding.instance.removeObserver(this);
    _recordingStarter?.cancel();
    _recordPointerHeld = false;
    _isWaitingToStartRecord = false;
    _keyboardPanel?.dispose();
    unawaited(_localSendSubscription?.cancel());
    unawaited(_richReplySubscription?.cancel());
    _removeRecordOverlay();
    _textEditingController.removeListener(_onTextChanged);
    _textEditingFocusNode.removeListener(_onFocusChanged);
    _draftSaveTimer?.cancel();
    // 离开时补存草稿，并将仍在导出的附件与同一份快照交给会话处理回调。
    final draft = _currentRichContentDraft;
    _mediaPreparation?.detach(
        widget.conversationID, draft, _saveDraftImmediately(draft));
    _titleController.dispose();
    _titleFocusNode.dispose();
    _textEditingController.dispose();
    _textEditingFocusNode.dispose();
    super.dispose();
  }

  /// 优先接回仍在处理的草稿；旧的 SDK 占位快照不能覆盖它或用户的新输入。
  Future<void> _loadDraft(RichContentDraft? resumedDraft) async {
    _isLoadingDraft = resumedDraft == null;
    if (resumedDraft != null) {
      _hasLoadedDraft = true;
      _setDraftToInput('', resumedDraft: resumedDraft);
    }
    final initialRevision = _draftRevision;
    try {
      final result = await _conversationListStore!.getConversationInfo(
        conversationID: widget.conversationID,
      );
      // 退出页面后控制器可能已销毁；用户已编辑时也不能再回填旧正文。
      if (!mounted || !result.isSuccess || result.conversationInfo == null) {
        return;
      }
      _hasLoadedDraft = true;
      _conversationInfo = result.conversationInfo;
      final draft = _conversationInfo!.draft;
      if (resumedDraft == null &&
          initialRevision == 0 &&
          _draftRevision == initialRevision &&
          draft != null &&
          draft.isNotEmpty) {
        _setDraftToInput(draft);
      } else {
        setState(() {});
      }
    } on Object catch (error) {
      // 读取失败保留当前输入，不能把失败解释成没有草稿并清空内容。
      debugPrint('加载聊天草稿失败: $error');
    } finally {
      _isLoadingDraft = false;
      // 读取失败也可继续回复，取消、换人或离页后不能补入上一次的提及。
      if (mounted && _pendingReplySender != null) _insertReplyMention();
      // 加载期间的用户编辑暂未保存，读取结束后恢复原有防抖保存流程。
      if (mounted &&
          (_draftRevision != initialRevision || initialRevision > 0)) {
        _scheduleDraftSave();
      }
    }
  }

  /// 恢复临时接回的富文本草稿，或从 SDK 草稿恢复普通文本和历史附件。
  void _setDraftToInput(String draft, {RichContentDraft? resumedDraft}) {
    final richDraft = resumedDraft ?? RichContentDraft.tryParsePersisted(draft);
    if (richDraft != null) {
      _restoreInlineRichContentDraft(richDraft);
      _inlineRichContentEnabled = true;
    } else if (!RichContentDraft.isPersistedString(draft)) {
      _textEditingController.text = draft;
    }
    final inputLength = _textEditingController.text.length;
    // 恢复正文和末尾选区，但只有用户主动点击时才建立键盘焦点。
    _textEditingController.selection = TextSelection.fromPosition(
      TextPosition(offset: inputLength),
    );
    _onTextChanged();
    setState(() => _inputMode = _InputMode.text);
  }

  /// Save draft with debounce
  ///
  /// 防抖保存草稿
  void _scheduleDraftSave() {
    if (_conversationListStore == null ||
        !widget.sdkAvailable ||
        _isLoadingDraft) {
      return;
    }

    _draftSaveTimer?.cancel();
    _draftSaveTimer = Timer(_draftSaveDelay, () {
      _saveDraftImmediately();
    });
  }

  /// 展开和收起各自从正在编辑的一侧取得当前草稿。
  RichContentDraft get _currentRichContentDraft => _isRichContentEditorOpen
      ? _richContentDraft
      : _buildInlineRichContentDraft();

  /// 立即保存草稿；退出时返回写入结果，供相册完成态按顺序写回。
  Future<CompletionHandler>? _saveDraftImmediately(
      [RichContentDraft? snapshot]) {
    // 未成功读取且没有用户编辑时，空输入并不代表用户删除了草稿。
    final store = _conversationListStore;
    if (!widget.sdkAvailable ||
        store == null ||
        (!_hasLoadedDraft && _draftRevision == 0)) return null;
    final richDraft = snapshot ?? _currentRichContentDraft;
    final hasRichContent = _inlineRichContentEnabled ||
        richDraft.messageMentions.isNotEmpty ||
        richDraft.title.isNotEmpty ||
        richDraft.blocks
            .whereType<RichContentDraftAttachmentBlock>()
            .isNotEmpty;
    final draftText = hasRichContent
        ? (richDraft.hasContent ? richDraft.toPersistedString() : '')
        : _textEditingController.text;
    return store.setConversationDraft(
      conversationID: widget.conversationID,
      draft: draftText.isEmpty ? null : draftText,
    );
  }

  /// Clear draft (called before sending message)
  ///
  /// 清除草稿（发送消息前调用）
  void _clearDraft() {
    _draftSaveTimer?.cancel();
    if (!widget.sdkAvailable) return;
    _conversationListStore?.setConversationDraft(
      conversationID: widget.conversationID,
      draft: null,
    );
  }

  /// 同步格式、输入校验与草稿版本，所有实际文字变化均走相同的保存与禁发规则。
  void _onTextChanged({bool fromEditorHandoff = false}) {
    // 展开时以编辑器回传的草稿为准，底层输入框不参与计数或上传。
    if (_isRichContentEditorOpen) return;
    // 选区移动不推进编辑版本，避免仅聚焦就阻止旧草稿正常恢复。
    final value = _textEditingController.value;
    final text = value.text;
    final textChanged = text != _lastObservedEditingValue.text;
    // 草稿回填和编辑器交接已有各自的格式状态，用户退格才按新光标重新派生。
    if (_inlineRichContentEnabled &&
        !fromEditorHandoff &&
        !_textEditingController.isInternalUpdate &&
        shouldSyncRichContentSelectionFormats(
            _lastObservedEditingValue, value)) {
      final formats = richContentSelectionFormats(value,
          mentionEnds: _textEditingController.mentionEnds);
      if (_activeInlineFormats.length != formats.length ||
          !_activeInlineFormats.containsAll(formats)) {
        setState(() {
          _activeInlineFormats
            ..clear()
            ..addAll(formats);
        });
      }
    }
    _lastObservedEditingValue = value;
    if (textChanged) {
      _draftRevision++;
    }
    // 清理已从正文删除的附件，再从当前原文生成同一份富文本快照。
    _inlineRichContentAttachments.removeWhere(
      (id, _) => !_textEditingController.text.contains(
        richContentAttachmentToken(id),
      ),
    );
    if (_inlineRichContentEnabled ||
        _inlineRichContentAttachments.isNotEmpty ||
        _titleController.text.isNotEmpty) {
      _richContentDraft = _buildInlineRichContentDraft();
    }
    // 输入阶段仍限制编辑内容的体积，正文首尾空白行在提交消息时过滤。
    final hasText = text.trim().isNotEmpty;
    final exceeded = _inlineRichContentEnabled
        ? _richContentDraft.isOverByteLimit
        : hasText && messageTextByteCount(text) > messageTextByteLimit;
    _updateTextLimitFeedback(exceeded,
        edited: textChanged && !fromEditorHandoff);
    final canSend = _inlineRichContentEnabled
        ? _canSubmitRichContentDraft(_richContentDraft)
        : hasText && !exceeded;
    if (canSend != _showSendButton) {
      setState(() {
        _showSendButton = canSend;
      });
    }
    // 正文同步后再保存并检测提及，避免监听到过期的编辑位置。
    _scheduleDraftSave();

    _handleMentionDetection();
  }

  /// 每次编辑后仍超限都提示；附件就绪等非编辑事件只在进入超限时提示。
  void _updateTextLimitFeedback(bool exceeded, {bool edited = false}) {
    final shouldNotify = exceeded && (edited || !_isOverTextLimit);
    _isOverTextLimit = exceeded;
    if (!shouldNotify) return;
    // 草稿恢复也可能触发校验，等当前帧结束后再展示覆盖层。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _isOverTextLimit) {
        _showTextLimitToast();
      }
    });
  }

  /// 使用应用通用提示浮层，引用回复沿用配置文案和胶囊样式。
  void _showTextLimitToast() {
    final reply = (widget.fixedReplyTarget ?? _quotedMessage) == null
        ? null
        : widget.replyConfig;
    AppToast.show(
      reply?.contentTooLongMessage ?? atomicLocale.messageTextLimitExceeded,
      semanticsIdentifier:
          reply == null ? 'tim.input.text_limit' : 'tim.reply.error',
    );
  }

  /// 仅在输入法提交单个 @ 后打开群选人，合成中的字符继续由输入法处理。
  void _handleMentionDetection() {
    if (!widget.config.enableMention) return;
    if (_isMentionPickerShowing) return;
    final value = _textEditingController.value;
    final composing = value.composing;
    if (composing.isValid && !composing.isCollapsed) return;
    if (_isGroupChat &&
        MentionTextEditingController.triggerSelection(
                value, _previousTextLength) !=
            null) {
      _showMentionPicker();
    }
    _previousTextLength = value.text.length;
  }

  /// Show the mention member picker
  ///
  /// 显示提及成员选择器
  void _showMentionPicker() {
    if (_groupID == null || _isMentionPickerShowing) return;
    final picker = widget.config.mentionPicker;
    if (picker != null) {
      unawaited(_pickInlineMentions(picker, replaceTrigger: true));
      return;
    }
    _isMentionPickerShowing = true;

    context
        .pushChatUIKitPage(
      MentionMemberPicker(
        groupID: _groupID!,
        onMembersSelected: _onMembersSelected,
        onCancel: () {
          _isMentionPickerShowing = false;
          // Keep the '@' character when cancelled (per spec requirement)
          // No action needed - '@' remains in input
          //
          // 取消时保留 '@' 字符（根据规范要求）无需操作 - '@' 保留在输入框中
        },
      ),
    )
        .then((_) {
      _isMentionPickerShowing = false;
      // After the picker route pops (whether by selecting members or by
      // cancelling), restore the input state so the typed text is visible
      // and the keyboard pops back up for continued editing.
      //
      // 在选择器弹出后（无论是通过选择成员还是取消），恢复输入状态，使已输入的文字可见，并弹出键盘以继续编辑。
      if (!mounted) return;
      if (_textEditingController.text.isNotEmpty &&
          _inputMode != _InputMode.voice) {
        if (_inputMode != _InputMode.text) {
          setState(() {
            _inputMode = _InputMode.text;
          });
        }
        _textEditingFocusNode.requestFocus();
      }
    });
  }

  /// 仅回填打开选择器时的输入版本，取消后保持原有草稿。
  Future<void> _pickInlineMentions(ChatMentionPicker picker,
      {bool replaceTrigger = false}) async {
    if (_isMentionPickerShowing) return;
    final before = _textEditingController.value;
    if (before.composing.isValid && !before.composing.isCollapsed) return;
    final end =
        before.selection.isValid ? before.selection.end : before.text.length;
    final start = replaceTrigger
        ? end - 1
        : before.selection.isValid
            ? before.selection.start
            : end;
    if (start < 0) return;
    final conversation = widget.conversationID;
    _isMentionPickerShowing = true;
    try {
      // 工具栏选人前先退出系统输入，避免路由返回时自动恢复焦点和键盘。
      if (!replaceTrigger && !_showEmojiPanel) {
        _keyboardPanel?.clear();
        _focusedInlineField?.unfocus();
      }
      final members = await picker(context);
      // 选择页打开期间的会话切换或新草稿会使原输入范围失效。
      if (!mounted ||
          conversation != widget.conversationID ||
          _textEditingController.text != before.text) {
        return;
      }
      if (members != null && members.isNotEmpty) {
        _textEditingController.insertMentions(
            TextSelection(baseOffset: start, extentOffset: end), members);
        setState(() => _inputMode = _InputMode.text);
      }
      // 键入 @ 后继续输入，表情模式恢复自定义输入连接，其他情况等待用户点击。
      if (_inputMode == _InputMode.text &&
          (replaceTrigger || _showEmojiPanel)) {
        _textEditingFocusNode.requestFocus();
      }
    } finally {
      _isMentionPickerShowing = false;
    }
  }

  /// Handle selected members from picker
  ///
  /// 处理从选择器中选中的成员
  void _onMembersSelected(List<MentionInfo> mentions) {
    Navigator.of(context).pop();
    _isMentionPickerShowing = false;

    if (mentions.isEmpty) {
      // Keep the '@' character when no member selected (per spec requirement)
      //
      // 未选择成员时保留 '@' 字符（根据规范要求）
      return;
    }

    final text = _textEditingController.text;
    final cursorPos = _textEditingController.selection.baseOffset;

    // Find the position of the '@' or '＠' that triggered the picker
    //
    // 查找触发选择器的 '@' 或 '＠' 的位置
    int atPos = cursorPos - 1;
    bool isAtSymbol(String char) => char == '@' || char == '＠';

    if (atPos < 0 || !isAtSymbol(text[atPos])) {
      // '@' not found at expected position, try to find it
      //
      // 在预期位置未找到 '@'，尝试查找它
      for (int i = cursorPos - 1; i >= 0; i--) {
        if (isAtSymbol(text[i])) {
          atPos = i;
          break;
        }
      }
    }

    // Remove the triggering '@' character - use atPos + 1 to skip the '@'
    //
    // 删除触发的 '@' 字符 - 使用 atPos + 1 跳过 '@'
    final beforeAt = text.substring(0, atPos);
    final afterAt = text.substring(
      atPos + 1,
    ); // Skip the '@' that triggered the picker

    // Build the mention text to insert (each mention includes its own '@')
    //
    // 构建要插入的提及文本（每个提及都包含自己的 '@'）
    final StringBuffer mentionBuffer = StringBuffer();
    int currentPos = atPos;

    for (int i = 0; i < mentions.length; i++) {
      final mention = mentions[i];
      final mentionText = mention.mentionText; // "@displayName "
      mentionBuffer.write(mentionText);

      // Update mention with correct position and add to controller
      //
      // 更新提及的正确位置并添加到控制器
      final updatedMention = mention.copyWith(startIndex: currentPos);
      _textEditingController.addMention(updatedMention);
      currentPos += mentionText.length;
    }

    final newText = '$beforeAt$mentionBuffer$afterAt';

    // Temporarily disable listener and mark as internal update to prevent
    // the value setter from incorrectly adjusting mention positions
    //
    // 临时禁用监听器并标记为内部更新，以防值设置器错误调整提及位置
    _textEditingController.removeListener(_onTextChanged);
    _textEditingController.isInternalUpdate = true;
    _textEditingController.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: currentPos),
    );
    _textEditingController.isInternalUpdate = false;
    _previousTextLength = newText.length;
    _textEditingController.addListener(_onTextChanged);

    // Explicitly switch back to text mode so the input field renders the
    // mention text instead of the idle hint. Defensive: even if focus state
    // gets out of sync, the UI will still show the typed content.
    //
    // 显式切回文本模式，这样输入框会显示提及的文本而不是空闲提示。防御性处理：即使焦点状态不同步，界面仍会显示已输入的内容。
    setState(() {
      _inputMode = _InputMode.text;
    });
    // 成员选择回填不能用“非空”绕过消息字节上限。
    _onTextChanged();
    _textEditingFocusNode.requestFocus();
  }

  /// 共用键盘仅修改当前活动输入区，展开编辑器时不能写入隐藏的普通草稿。
  void _onEmojiClicked(Map<String, dynamic> data) {
    if (_isRichContentEditorOpen) {
      _richContentEditorKey.currentState?.insertEmoji(data['name'] as String);
      return;
    }
    if (data['eventType'] != 'stickClick' || data['type'] != 0) return;
    final code = data['name'] as String;
    if (EmojiManager.getEmoji(code) == null) return;
    final current = _textEditingController.value;
    final selection = current.selection.isValid
        ? current.selection
        : TextSelection.collapsed(offset: current.text.length);
    final inserted = TextEditingValue(
      text: current.text.replaceRange(selection.start, selection.end, code),
      selection: TextSelection.collapsed(offset: selection.start + code.length),
    );
    _textEditingController.value = inserted;

    // 面板直接写入草稿不会触发系统键盘的光标跟随。等表情换行排版后，
    // 由编辑器将表情编码映射到可见位置，只滚动到本次插入后的光标。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _isRichContentEditorOpen ||
          !_textEditingFocusNode.hasFocus ||
          _textEditingController.value != inserted) {
        return;
      }
      _textEditingFocusNode.context
          ?.findAncestorStateOfType<ExtendedEditableTextState>()
          ?.bringIntoView(inserted.selection.extent);
    });
  }

  /// 点选时固定账号和目标会话，保留面板和当前分类以便连续发送。
  Future<void> _sendImageSticker(ChatImageSticker sticker) async {
    final pack = widget.config.imageStickerPack;
    final account = widget.offlineAccountId ??
        LoginStore.shared.loginState.loginUserInfo?.userID;
    final conversation = widget.conversationID;
    if (pack == null ||
        account == null ||
        account.isEmpty ||
        !_canSendImageSticker) {
      return;
    }

    await _textSendGuard.throttleAsync<void>(
      ('tim.emoji.sticker.send', account, conversation, sticker.id),
      () async {
        try {
          final submittedOffline = _offlineSubmission;
          final prepare = pack.prepareSticker;
          if (prepare != null) {
            // 每次点选都从当前目录取得不可变快照，发送不等待原图下载。
            final payload = prepare(sticker.id).toPayload();
            await _sendMessage(
              MessageInfo(
                  messageType: MessageType.custom, messagePayload: payload),
              includeQuote: false,
              submittedOffline: submittedOffline,
            );
            return;
          }
          final image = await pack.prepareImage(sticker.id);
          // 文件落盘期间可能切换会话、退出账号或收到新的禁言状态。
          if (!mounted ||
              widget.conversationID != conversation ||
              (widget.offlineAccountId ??
                      LoginStore.shared.loginState.loginUserInfo?.userID) !=
                  account ||
              !_canSendImageSticker) {
            return;
          }
          await _sendMessage(
            MessageInfo(
              messageType: MessageType.image,
              messagePayload: image,
            ),
            includeQuote: false,
            showQueuedMedia: true,
            submittedOffline: submittedOffline,
          );
        } on Object {
          // 准备失败时还没有可重发的消息，提示后保留用户输入和面板。
          if (mounted &&
              widget.conversationID == conversation &&
              LoginStore.shared.loginState.loginUserInfo?.userID == account) {
            Toast.error(context, atomicLocale.sendMessageFail);
          }
        }
      },
    );
  }

  /// 校验入口展示和异步落盘后的发送权限。
  bool get _canSendImageSticker =>
      !widget.readOnly &&
      !widget.sendMuted &&
      (!widget.connectionUnavailable || widget.offlineAccountId != null);

  /// 在普通分类内退格，保留表情和富文本附件令牌的原子性。
  void _deleteEmojiPanelText() {
    final current = _textEditingController.value;
    final selection = current.selection.isValid
        ? current.selection
        : TextSelection.collapsed(offset: current.text.length);
    final range = selection.isCollapsed
        ? TextRange(start: math.max(0, selection.start - 1), end: selection.end)
        : selection;
    var start = range.start;
    var end = range.end;
    // 同一个附件或业务表情只允许整块删除，正文退格仍按可见字素。
    for (final pattern in [
      EmojiManager.tokenPattern,
      richContentAttachmentTokenPattern,
    ]) {
      for (final token in pattern.allMatches(current.text)) {
        if (token.start < end && token.end > start) {
          start = math.min(start, token.start);
          end = math.max(end, token.end);
        }
      }
    }
    _textEditingController.value = selection.isCollapsed &&
            start == range.start &&
            end == range.end
        ? deleteMessageCharacterBefore(current.copyWith(selection: selection))
        : current.copyWith(
            text: current.text.replaceRange(start, end, ''),
            selection: TextSelection.collapsed(offset: start),
            composing: TextRange.empty,
          );
  }

  /// 纯业务表情使用SDK表情消息，混合正文保留文字消息；表情令牌作为自定义数据透传。
  MessageInfo _createTextOrFaceMessage(String text) {
    final isFace = EmojiManager.isOnlyEmojis(text);
    return MessageInfo(
      messageType: isFace ? MessageType.face : MessageType.text,
      messagePayload: isFace
          ? FaceMessagePayload(faceData: text)
          : TextMessagePayload(text: text),
    );
  }

  /// 过滤首尾空白行后，在统一并发边界内发送文字、提及或纯表情。
  Future<void> _handleTextSendMessagePayload() async {
    await _runTextSend(() async {
      final value = _textEditingController.value;
      if (value.composing.isValid && !value.composing.isCollapsed) return false;
      final outgoing = stripOuterBlankMessageLines(value.text,
          mentions: _textEditingController.mentionsIn(0, value.text.length));
      final text = outgoing.text;
      if (text.isEmpty || messageTextByteCount(text) > messageTextByteLimit) {
        return false;
      }
      // 提及必须按过滤后的正文校验，编辑器仍使用原草稿坐标。
      final mentions = MessageMentions.encode(text, outgoing.mentions, 0);
      final messageInfo = _createTextOrFaceMessage(text)
        ..atUserList = MessageMentions.targets(mentions);
      // 提及或详情回复失败时保留原始输入，普通聊天消息沿用发送前清理。
      if (mentions.isNotEmpty || widget.fixedReplyTarget != null) {
        final result = await _sendMessage(messageInfo,
            mentions: mentions, submittedDraft: _buildInlineRichContentDraft());
        return result.isSuccess;
      }
      _textEditingController.clearMentions();
      _textEditingController.isInternalUpdate = true;
      _textEditingController.clear();
      _textEditingController.isInternalUpdate = false;
      _clearDraft();
      final result = await _sendMessage(messageInfo);
      return result.isSuccess;
    });
  }

  /// 收起和展开使用同一发送校验，只有图文消息依赖富文本上传器。
  bool _canSubmitRichContentDraft(RichContentDraft draft) =>
      (_offlineSubmission && draft.canSubmit) ||
      draft.canSendFromEditor(
          canUploadAttachments:
              widget.config.richContentAttachmentUploader != null);

  /// 发送当前活动编辑区的草稿；展开编辑器继续负责校验和发送后的关闭行为。
  Future<void> _handleInputSend() async {
    if (widget.readOnly ||
        widget.sendMuted ||
        (widget.connectionUnavailable && widget.offlineAccountId == null)) {
      return;
    }
    if (_isRichContentEditorOpen) {
      await _richContentEditorKey.currentState?.send();
      return;
    }
    // 标题和正文的候选词都提交后，才可发送完整草稿。
    final composing = _textEditingController.value.composing;
    final titleComposing = _titleController.value.composing;
    if ((composing.isValid && !composing.isCollapsed) ||
        (titleComposing.isValid && !titleComposing.isCollapsed)) {
      return;
    }
    // 删除正文后即使只剩图片，也不能触发普通发送的媒体拆分。
    if (widget.edit case final edit?) {
      if (!edit.saving) await edit.save(_buildInlineRichContentDraft());
      return;
    }
    // 用户可能在首次草稿读取完成前就已输入并发送，提交前应包含当前回复对象。
    _insertReplyMention();
    if (!_inlineRichContentEnabled) {
      await _handleTextSendMessagePayload();
      return;
    }
    await _sendRichContentDraft(_buildInlineRichContentDraft());
  }

  /// 成功发送后只清理对应的普通草稿，新输入和新打开的编辑器继续保留。
  void _clearSentRichContentDraft(RichContentDraft sent) {
    if (!mounted ||
        _isRichContentEditorOpen ||
        !sent.hasSameContentAs(_buildInlineRichContentDraft())) {
      return;
    }
    // 确认内容仍一致后，一起清理输入、附件和持久化草稿；失败重试交给气泡任务。
    _textEditingController.clearMentions();
    _inlineRichContentAttachments.clear();
    _richContentDraft = const RichContentDraft();
    if (_titleFocusNode.hasFocus) _textEditingFocusNode.requestFocus();
    _titleController.clear();
    _textEditingController.isInternalUpdate = true;
    _textEditingController.clear();
    _textEditingController.isInternalUpdate = false;
    _clearDraft();
    setState(() {
      _inlineRichContentEnabled = false;
      _showSendButton = false;
      _showTextFormattingToolbar = false;
      _activeInlineFormats.clear();
    });
  }

  /// 在共享工具条上方展开富文本编辑器，并通知宿主同步调整消息列表。
  void _openRichContentEditor() {
    if (_isRichContentEditorOpen || _richContentEditorBuilder != null) return;
    // 展开后由独立正文控制器接管，先把待插入的成员合入交接快照。
    _insertReplyMention();
    // 捕获展开前的选区和面板状态；只有 iOS 系统键盘已显示时才交接原生输入连接。
    final keepEmoji = _showEmojiPanel;
    final keyboardHeight = _keyboardPanel?.height;
    final selection = _textEditingController.selection;
    final hasSystemKeyboard = View.of(context).viewInsets.bottom > 0;
    final isIOS = !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
    final focusedField = _focusedInlineField;
    final keepNormalInputLayout = !keepEmoji &&
        focusedField?.hasPrimaryFocus == true &&
        hasSystemKeyboard;
    final initialFocusSource =
        isIOS && keepNormalInputLayout ? focusedField : null;
    // 正文接管焦点时，普通输入框的失焦回调应保留当前编辑模式。
    if (focusedField != null) _isSwitchingPanel = true;
    setState(() {
      // 展开时沿用当前正文作为比较基准，首帧同步不算一次新编辑。
      _richContentDraft = _buildInlineRichContentDraft();
      _showMorePanel = false;
      _isRichContentEditorOpen = true;
      _keepNormalInputLayout = keepNormalInputLayout;
    });
    // 展开可能沿用已显示的键盘，直接通知宿主在本次布局后回到最新消息。
    widget.onRichContentEditorOpened?.call();
    // 工具条完成本帧布局后再建立覆盖层，确保编辑器底部精确贴合工具条顶部。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_isRichContentEditorOpen) return;
      final overlay = Overlay.of(context);
      // 首次构建时才读取草稿，纳入等待挂载期间完成的媒体处理结果。
      RichContentDraft? initialDraft;
      _richContentEditorBuilder = (overlayContext) {
        final overlayBox = overlay.context.findRenderObject() as RenderBox?;
        final toolbarBox = _sharedToolbarAnchorKey.currentContext
            ?.findRenderObject() as RenderBox?;
        final overlayHeight = MediaQuery.sizeOf(overlayContext).height;
        final toolbarOffset = overlayBox == null || toolbarBox == null
            ? Offset(0, overlayHeight - 38)
            : toolbarBox.localToGlobal(Offset.zero, ancestor: overlayBox);
        final toolbarSize =
            toolbarBox?.size ?? Size(overlayBox?.size.width ?? 0, 38);
        final toolbarRect = toolbarOffset & toolbarSize;
        final toolbarTop = toolbarRect.top;
        final editorBottom = toolbarTop.clamp(58.0, overlayHeight).toDouble();
        // 编辑器先绘制、共享工具条后绘制，确保动画层级不会压住工具条。
        return RichContentEditorOverlayLayout(
          editorBottom: editorBottom,
          toolbarRect: toolbarRect,
          editor: RichContentEditorSheet(
            key: _richContentEditorKey,
            conversationName: widget.conversationDisplayName ??
                _conversationInfo?.title ??
                widget.conversationID,
            placeholder: widget.placeholder,
            initialDraft: initialDraft ??= _buildInlineRichContentDraft(),
            canUploadAttachments:
                widget.config.richContentAttachmentUploader != null,
            canSubmitOffline: () => _offlineSubmission,
            videoPlayIcon: widget.config.videoPlayIcon,
            imageLoadingPlaceholder: widget.config.imageLoadingPlaceholder,
            videoLoadingPlaceholder: widget.config.videoLoadingPlaceholder,
            fileIconBuilder: widget.fileIconBuilder,
            editingMessage: widget.edit != null,
            onSend:
                widget.edit == null ? _sendRichContentDraft : _saveExpandedEdit,
            // 正文键入与工具栏遵守同一群聊提及开关。
            mentionPicker: _isGroupChat && widget.config.enableMention
                ? widget.config.mentionPicker
                : null,
            onClose: _closeRichContentEditor,
            onToolbarChanged: _refreshSharedToolbar,
            onDraftChanged: _rememberRichContentDraft,
            onInputLimit: _scheduleTextLimitToast,
            quotePreview: _quotedMessage == null
                ? null
                : _buildQuoteBlock(_quotedMessage!),
            onMediaPrepared: _publishPreparedMedia,
            showToolbar: false,
            initialShowFormatting: _showTextFormattingToolbar,
            initialActiveFormats: _activeInlineFormats,
            initialShowEmojiPanel: keepEmoji,
            initialKeyboardHeight: keyboardHeight,
            initialSelection: selection,
            initialFocusSource: initialFocusSource,
            focusAfterEntrance: isIOS && !keepEmoji && !hasSystemKeyboard,
            animateClose: keepNormalInputLayout,
          ),
          toolbar: AbsorbPointer(
            absorbing: _richContentEditorKey.currentState?.isClosing == true,
            child: Material(
              type: MaterialType.transparency,
              child: _buildSharedToolbar(
                key: const Key('rich_content_overlay_toolbar'),
              ),
            ),
          ),
        );
      };
      _richContentEditorPortal.show();
    });
  }

  /// 编辑成功时聊天页整体移除编辑框。展开面板不能执行普通发送的清空和收起流程。
  Future<bool> _saveExpandedEdit(RichContentDraft draft) async {
    final edit = widget.edit;
    if (edit != null && !edit.saving) await edit.save(draft);
    return false;
  }

  /// 缓存展开编辑器的最新草稿，并沿用输入区现有防抖保存策略。
  void _rememberRichContentDraft(RichContentDraft draft) {
    if (!_isRichContentEditorOpen) return;
    final edited = !draft.hasSameContentAs(_richContentDraft);
    if (edited) {
      _draftRevision++;
    }
    _richContentDraft = draft;
    _updateTextLimitFeedback(draft.isOverByteLimit, edited: edited);
    _scheduleDraftSave();
  }

  /// 合并本地处理结果，收起或重开编辑器时仍保留用户的编辑。
  void _acceptPreparedRichContentMedia(RichContentDraftAttachmentBlock original,
      RichContentDraftAttachmentBlock result) {
    if (!mounted) return;
    final editor =
        _isRichContentEditorOpen ? _richContentEditorKey.currentState : null;
    if (editor != null) {
      editor.applyPreparedMedia(original, result);
      return;
    }
    // 块 ID 可被新草稿复用，只有同一附件且令牌仍在正文时才接受结果。
    if (!identical(_inlineRichContentAttachments[original.id]?.attachment,
            original.attachment) ||
        !_textEditingController.text
            .contains(richContentAttachmentToken(original.id))) {
      return;
    }
    setState(() {
      _inlineRichContentAttachments[original.id] = result;
      _richContentDraft = _buildInlineRichContentDraft();
      _showSendButton = _canSubmitRichContentDraft(_richContentDraft);
    });
    _updateTextLimitFeedback(_richContentDraft.isOverByteLimit);
    _scheduleDraftSave();
  }

  /// 收起时向普通输入交接草稿和选区，iOS 系统键盘已显示时同时交接焦点。
  void _closeRichContentEditor(RichContentEditorResult result) {
    if (!mounted || !_isRichContentEditorOpen) return;
    // 只交接当前编辑器内仍在使用的系统输入连接，避免收起时主动唤起键盘。
    final editor = _richContentEditorKey.currentState;
    final keepEmoji =
        !widget.sendMuted && !result.sent && (editor?.showEmojiPanel ?? false);
    final keyboardHeight = editor?.keyboardPanel?.height;
    final selection = result.sent ? null : editor?.inlineSelection;
    final focusedField = FocusManager.instance.primaryFocus;
    final focusContext = focusedField?.context;
    final editorOwnsFocus = editor != null &&
        focusContext?.findAncestorStateOfType<RichContentEditorSheetState>() ==
            editor;
    final systemEditable = !widget.sendMuted &&
            !result.sent &&
            !keepEmoji &&
            defaultTargetPlatform == TargetPlatform.iOS &&
            View.of(context).viewInsets.bottom > 0 &&
            editorOwnsFocus
        ? focusContext?.findAncestorStateOfType<ExtendedEditableTextState>()
        : null;
    // 先回填正文、选区和格式。普通输入即使为空，也要挂载文本框来接收焦点。
    if (editor != null) {
      _showTextFormattingToolbar = editor.showFormatting;
      _activeInlineFormats
        ..clear()
        ..addAll(editor.activeFormats);
    }
    _restoreInlineRichContentDraft(result.draft, selection: selection);
    if (result.sent) _clearDraft();
    setState(() {
      _isRichContentEditorOpen = false;
      _keepNormalInputLayout = false;
      _showEmojiPanel = keepEmoji;
      _inputMode = !result.sent &&
              (result.draft.hasContent || keepEmoji || systemEditable != null)
          ? _InputMode.text
          : _inputMode;
      _inlineRichContentEnabled = !result.sent &&
          (result.draft.hasContent || _inlineRichContentEnabled);
    });
    _onTextChanged(fromEditorHandoff: true);
    if (systemEditable != null) {
      // 普通输入完成布局后先请求接管焦点。移除覆盖层将在下一帧生效。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (focusedField?.hasPrimaryFocus == true) {
          systemEditable.transferKeyboardFocusTo(_textEditingFocusNode);
        }
        _removeRichContentEditorOverlay();
      });
      return;
    }
    _removeRichContentEditorOverlay();
    if (keepEmoji) {
      // 接收方先按custom模式重建，再交接焦点，收起编辑器不能触发系统键盘。
      _keyboardPanel!
          .showEmoji(_textEditingFocusNode, previousHeight: keyboardHeight);
    }
  }

  /// 收起编辑器时释放覆盖层；退出聊天时由所属路由销毁。
  void _removeRichContentEditorOverlay() {
    if (_richContentEditorPortal.isShowing) _richContentEditorPortal.hide();
    _richContentEditorBuilder = null;
  }

  /// 工具条坐标变动后只重建编辑器及共享工具条视图。
  void _refreshRichContentEditorLayout() {
    if (_richContentEditorBuilder != null) _richContentEditorLayout.value++;
  }

  /// 从普通标题、正文和附件令牌生成有序草稿，也允许试算当前输入的预算。
  RichContentDraft _buildInlineRichContentDraft({String? body, String? title}) {
    final blocks = <RichContentDraftBlock>[];
    final text = body ?? _textEditingController.text;
    var nextId = _inlineRichContentAttachments.values.fold<int>(
          0,
          (largest, block) => block.id > largest ? block.id : largest,
        ) +
        1;
    var offset = 0;
    // 令牌位置就是块顺序，拆分时保留其前后的 Markdown 原文。
    for (final match in richContentAttachmentTokenPattern.allMatches(text)) {
      final leading = text.substring(offset, match.start);
      if (leading.isNotEmpty) {
        blocks.add(RichContentDraftTextBlock(nextId++, leading,
            mentions: _textEditingController.mentionsIn(offset, match.start)));
      }
      final attachment =
          _inlineRichContentAttachments[int.parse(match.group(1)!)];
      if (attachment != null) blocks.add(attachment);
      offset = match.end;
    }
    final trailing = text.substring(offset);
    if (trailing.isNotEmpty) {
      blocks.add(RichContentDraftTextBlock(nextId, trailing,
          mentions: _textEditingController.mentionsIn(offset, text.length)));
    }
    return RichContentDraft(
        title: title ?? _titleController.text, blocks: blocks);
  }

  /// 回填标题和正文，附件转换为可在普通输入框内编辑的令牌。
  void _restoreInlineRichContentDraft(RichContentDraft draft,
      {TextSelection? selection}) {
    _richContentDraft = draft;
    // 同一标题沿用现有选区，展开和收起无需重新设置控制器。
    if (_titleController.text != draft.title) {
      _titleController.text = draft.title;
    }
    _inlineRichContentAttachments.clear();
    final text = StringBuffer();
    _textEditingController.clearMentions();
    // 文字原样写入，附件改写为可逆令牌，不另外维护一份排序。
    for (final block in draft.blocks) {
      switch (block) {
        case RichContentDraftTextBlock block:
          for (final mention in block.mentions) {
            _textEditingController.addMention(
                mention.copyWith(startIndex: mention.startIndex + text.length));
          }
          text.write(block.text);
        case RichContentDraftAttachmentBlock block:
          _inlineRichContentAttachments[block.id] = block;
          text.write(richContentAttachmentToken(block.id));
      }
    }
    // 一次替换控制器值，避免中间态让草稿监听器丢失附件。
    final value = text.toString();
    _textEditingController.isInternalUpdate = true;
    _textEditingController.value = TextEditingValue(
      text: value,
      // 草稿转换后校验选区边界，保留反向选区和光标位置，未提供时沿用末尾回填。
      selection: selection?.isValid == true
          ? selection!.copyWith(
              baseOffset: selection.baseOffset.clamp(0, value.length),
              extentOffset: selection.extentOffset.clamp(0, value.length))
          : TextSelection.collapsed(offset: value.length),
    );
    _textEditingController.isInternalUpdate = false;
  }

  /// 把编辑器中的工具条模式同步回共享状态，避免展开和收起时回落默认值。
  void _refreshSharedToolbar() {
    if (!mounted || !_isRichContentEditorOpen) return;
    final editor = _richContentEditorKey.currentState;
    setState(() {
      if (editor == null) return;
      _showTextFormattingToolbar = editor.showFormatting;
      _activeInlineFormats
        ..clear()
        ..addAll(editor.activeFormats);
    });
    // 父级工具条完成本帧布局后再重建覆盖层，避免读取切换前的顶部坐标。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _refreshRichContentEditorLayout();
    });
  }

  /// 纯媒体逐条发送，含本地附件的图文由一个气泡接管整份草稿。
  Future<bool> _sendRichContentDraft(RichContentDraft draft) =>
      _runTextSend(() async {
        if (widget.sendMuted ||
            widget.readOnly ||
            (widget.connectionUnavailable && !_offlineSubmission)) {
          return false;
        }
        final outgoing = draft.withoutOuterBlankLinesForSend();
        if (!_canSubmitRichContentDraft(outgoing)) return false;
        if (outgoing.isMediaOnly) {
          return _queueSeparateRichContentMedia(draft);
        }
        // 本地准备及长度校验通过后即可提交，上传和 SDK 投递均不占用输入框。
        if (!outgoing.canSend) {
          return _queueRichContent(outgoing, draft);
        }
        // 表情与富文本分别使用实际计数时选定的消息体。
        final mentions = outgoing.messageMentions;
        final MessageInfo message;
        final nativeText =
            mentions.isNotEmpty ? outgoing.nativeMentionText : null;
        if (nativeText != null) {
          message = _createTextOrFaceMessage(nativeText);
        } else if (outgoing.faceText case final String text) {
          message = _createTextOrFaceMessage(text);
        } else {
          final content = outgoing.toMessage();
          if (content == null) return false;
          message = _createRichContentMessage(content);
        }
        message.atUserList = MessageMentions.targets(mentions);
        final result = await _sendMessage(message,
            mentions: mentions, submittedDraft: draft);
        return result.isSuccess;
      });

  /// 冻结本次提交的正文、提及、引用和推送。只有成功登记本地行才能清理这份输入。
  bool _queueRichContent(RichContentDraft outgoing, RichContentDraft original) {
    if (!outgoing.canSubmit || !_canSubmitReplies(1)) return false;
    final quote = widget.fixedReplyTarget ?? _quotedMessage;
    final mentions = outgoing.messageMentions;
    final conversation = widget.conversationID;
    final owner = WeakReference(this);
    // 此时还没有远端地址，通知只使用可见摘要，不能用本地路径拼接自定义载荷。
    final option = _createSendOption(
      MessageInfo(
        messageType: MessageType.text,
        messagePayload: TextMessagePayload(text: outgoing.plainTextPreview),
        atUserList: MessageMentions.targets(mentions),
      ),
      quotedMessage: quote,
    );

    PendingRichContentMessage createTask() {
      final sendMention = _isGroupChat && mentions.isNotEmpty
          ? _richMentionDelivery(mentions, option)
          : null;
      return PendingRichContentMessage(
        draft: outgoing,
        conversationID: conversation,
        option: option,
        guard: _textSendGuard,
        store: _messageInputStore,
        uploader: widget.config.richContentAttachmentUploader,
        mediaSender: widget.config.mediaSender,
        searchText:
            _trimPushDescription(outgoing.localPreview.plainTextPreview),
        sendMention: sendMention,
        canSend: () {
          final input = owner.target;
          if (input == null || !input.mounted) return true;
          return input.widget.conversationID == conversation &&
              input.widget.sdkAvailable &&
              !input.widget.sendMuted &&
              !input.widget.readOnly &&
              !input.widget.connectionUnavailable;
        },
      );
    }

    if (_offlineSubmission) {
      // 已知离线时只登记失败行，用户确认重发才读取恢复后的上传及群提及配置。
      PendingRichContentMessage? onlineTask;
      final recorded =
          _recordOfflineFailure(createTask().message, (handOff) async {
        final result = await (onlineTask ??= createTask()).send(
          showLocalMessage: false,
          onHandedOff: handOff,
        );
        return result.isSuccess;
      });
      if (!recorded) return false;
    } else {
      if (!widget.sdkAvailable ||
          widget.config.richContentAttachmentUploader == null) {
        return false;
      }
      final task = createTask();
      // 已通过固定回复资格校验，名额持续占用到投递结束，失败不增加回复数。
      unawaited(_trackReply(task.send));
    }
    _clearSentRichContentDraft(original);
    if (quote != null && identical(_quotedMessage, quote)) {
      clearQuotedMessage(submittedBody: true);
    }
    return true;
  }

  /// 按正文顺序收集独立媒体；整批登记后即可清空编辑器，上传在后台继续。
  bool _queueSeparateRichContentMedia(RichContentDraft draft) {
    final messages = <MessageInfo>[];
    for (final block
        in draft.blocks.whereType<RichContentDraftAttachmentBlock>()) {
      final attachment = block.attachment;
      if (!block.hasPreparedLocalMedia) {
        // 历史复制的附件可能只有远端地址，保留该媒体为自己的富文本气泡，避免重新下载上传。
        final content = RichContentDraft(blocks: [block]).toMessage();
        if (content == null) return false;
        messages.add(_createRichContentMessage(content));
        continue;
      }
      // 本地文件直接交给普通媒体发送，沿用原生消息及超限直传的分流。
      if (attachment.isVideo) {
        final extension = attachment.fileName.split('.');
        final type = extension.length > 1 ? extension.last : '';
        messages.add(MessageInfo(
          messageType: MessageType.video,
          messagePayload: VideoMessagePayload(
            videoPath: attachment.localPath,
            videoSnapshotPath: attachment.thumbnailPath,
            videoSnapshotWidth: attachment.width!,
            videoSnapshotHeight: attachment.height!,
            videoDuration: ((attachment.durationMs ?? 0) / 1000).round(),
            videoType: type.isEmpty || type.length > 5 ? 'mp4' : type,
          ),
        ));
      } else {
        messages.add(MessageInfo(
          messageType: MessageType.image,
          messagePayload: ImageMessagePayload(
            originalImagePath: attachment.localPath,
            originalImageWidth: attachment.width!,
            originalImageHeight: attachment.height!,
          ),
        ));
      }
    }
    // 纯媒体清空编辑区前整批校验，名额不足时保留原稿，用户可减少附件再发。
    if (messages.length > 1 && !_canSubmitReplies(messages.length)) {
      return false;
    }
    unawaited(_sendPickedFiles(messages));
    _clearSentRichContentDraft(draft);
    if (_quotedMessage != null) clearQuotedMessage(submittedBody: true);
    return true;
  }

  /// 兼容历史远端媒体缺少尺寸，并沿用富文本搜索和离线推送摘要。
  MessageInfo _createRichContentMessage(RichContentMessage content) =>
      MessageInfo(
        messageType: MessageType.custom,
        messagePayload: CustomMessagePayload(
          customData: content.toCustomData(preserveLegacyDimensions: true),
          description: content.searchDescription(
            _trimPushDescription(content.plainTextPreview),
          ),
        ),
      );

  /// 合并同会话的文字发送，确保提示、状态清理和外部调用各执行一次。
  Future<bool> _runTextSend(Future<bool> Function() action) =>
      _textSendGuard.singleFlight<bool>(
        'tim.text-send:${widget.conversationID}',
        () async {
          if (!mounted) return false;
          setState(() => _isSendingText = true);
          try {
            return await action();
          } on Object catch (error) {
            // SDK抛出异常也必须恢复交互，不能让发送按钮永久停留在忙碌态。
            if (mounted) Toast.error(context, atomicLocale.sendMessageFail);
            debugPrint('聊天文字发送异常: $error');
            return false;
          } finally {
            if (mounted) setState(() => _isSendingText = false);
          }
        },
      );

  /// 富文本相册插入草稿，普通输入的相册继续发送独立媒体消息。
  void _onPickAlbum() async {
    if (!kIsWeb &&
        defaultTargetPlatform == TargetPlatform.ohos &&
        View.of(context).viewInsets.bottom > 0) {
      // 先让当前编辑器释放系统输入连接，再打开鸿蒙原生相册，避免键盘仍盖在相册上。
      FocusManager.instance.primaryFocus?.unfocus();
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    // 点击时重新判断模式，避免切换帧内残留的普通回调把图片作为独立消息发送。
    if (_isRichContentEditorOpen) {
      await _richContentEditorKey.currentState?.pickAlbumMedia();
      return;
    }
    if (_inlineRichContentEnabled) {
      try {
        await _pickInlineRichContentAlbum();
      } on Exception {
        if (mounted) Toast.error(context, atomicLocale.sendMessageFail);
      }
      return;
    }
    final albumConversation = widget.conversationID;
    // 原生聊天相册需要读取照片库，系统允许后才打开选择器。
    if (!await Permission.checkAndRequest(
      context,
      [PermissionType.photos],
      isCurrent: () => widget.conversationID == albumConversation,
    )) {
      return;
    }
    if (!mounted || widget.conversationID != albumConversation) return;
    final locale = Localizations.localeOf(context);
    final canUploadLargeFiles = widget.config.mediaSender != null;

    AlbumPickerConfig config = AlbumPickerConfig(
      mediaFilter: AlbumPickerMediaFilter.imageAndVideo,
      maxSelectionCount: 9,
      itemsPerRow: 3,
      // 鸿蒙原生相册和 Android 一样支持将拍照结果作为选中的图片返回。
      showsCameraItem: defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android ||
          (!kIsWeb && Platform.operatingSystem == 'ohos'),
      cameraPermissionPrompt: Permission.albumCameraPrompt(context),
      // 保留腾讯相册界面，确认时读取原件大小供占位和发送分流。
      includeSourceMetadata: canUploadLargeFiles,
      originalPreflightLimitBytes:
          canUploadLargeFiles ? ChatMediaKind.video.nativeLimitBytes : null,
      iosInitialAlbum: AlbumPickerIosInitialAlbum.smartAlbumRecentlyAdded,
      maxOutputFileSizeInMB: canUploadLargeFiles
          ? AlbumPickerConfig.unrestrictedOutputFileSizeInMB
          : null,
      style: AlbumPickerStyle.likeWeChat,
      language: _localeToAlbumPickerLanguage(locale),
    );

    AlbumPickerTheme theme = AlbumPickerTheme(
      primaryColor: Theme.of(context).colorScheme.primary,
    );

    final fallbackKinds = <ChatMediaKind>{};
    try {
      await AlbumPickerMediaSendManager.shared.pickAlbumMedia(
        // 此标识只用于相册导出占位的接回，实际发送仍使用原会话。
        conversationID: widget.fixedReplyTarget == null
            ? albumConversation
            : 'reply:${identityHashCode(this)}',
        listener: _albumPickerListener,
        config: config,
        theme: theme,
        isOfflineAtConfirmation: () => mounted && _offlineSubmission,
        onFileFallback: (kind) {
          // 同一批次合并图片和视频提示，避免并行上传时相互覆盖。
          if (!mounted ||
              widget.conversationID != albumConversation ||
              !fallbackKinds.add(kind)) {
            return;
          }
          final messages = [
            if (fallbackKinds.contains(ChatMediaKind.image))
              atomicLocale.resolve(
                'chat.uikit.albumImageFileFallback',
                '图片超过28MB，将以文件形式发送',
              ),
            if (fallbackKinds.contains(ChatMediaKind.video))
              atomicLocale.resolve(
                'chat.uikit.albumVideoFileFallback',
                '视频超过100MB，将以文件形式发送',
              ),
          ];
          AppToast.show(
            messages.join('\n'),
            semanticsIdentifier: 'tim.album.send_as_file',
            context: context,
          );
        },
      );
    } catch (e) {
      debugPrint("_onPickAlbum error: $e");
      if (mounted) Toast.error(context, atomicLocale.sendMessageFail);
    }
  }

  /// 收起编辑器后继续把相册结果插入同一草稿，完成时按原占位身份更新。
  Future<void> _pickInlineRichContentAlbum() {
    final conversationId = widget.conversationID;
    return pickRichContentAlbumMedia(
      context,
      remaining: _buildInlineRichContentDraft().remainingMediaCount,
      reserve: (media) {
        if (!mounted ||
            widget.conversationID != conversationId ||
            !_inlineRichContentEnabled) {
          return null;
        }
        // 相册返回前若已展开，使用展开态当前草稿复查名额并预留。
        if (_isRichContentEditorOpen) {
          return _richContentEditorKey.currentState
              ?.beginMediaPreparation(media);
        }
        return _reserveInlineRichContentMedia(media);
      },
      publish: _publishPreparedMedia,
    );
  }

  /// 在原生确认回调时检查剩余数量；准备中的图片和视频立即占用名额。
  RichContentDraftAttachmentBlock? _reserveInlineRichContentMedia(
      AlbumMedia media) {
    if (_buildInlineRichContentDraft().remainingMediaCount == 0) return null;
    final id = _inlineRichContentAttachments.keys.fold<int>(
      1,
      (next, existing) => existing >= next ? existing + 1 : next,
    );
    final block = RichContentDraftAttachmentBlock(
      id,
      attachment: richContentAlbumAttachment(media),
      status: RichContentAttachmentStatus.preparing,
    );
    _inlineRichContentAttachments[id] = block;
    insertRichContentMediaToken(_textEditingController, id);
    if (_inputMode != _InputMode.text) {
      setState(() => _inputMode = _InputMode.text);
    }
    return block;
  }

  AlbumPickerLanguage _localeToAlbumPickerLanguage(Locale? locale) {
    if (locale == null) return AlbumPickerLanguage.system;
    if (locale.languageCode == 'zh') {
      return (locale.scriptCode == 'Hant')
          ? AlbumPickerLanguage.zhHant
          : AlbumPickerLanguage.zhHans;
    }
    if (locale.languageCode == 'ar') return AlbumPickerLanguage.ar;
    if (locale.languageCode == 'en') return AlbumPickerLanguage.en;
    return AlbumPickerLanguage.system;
  }

  /// 已知断连时不能让 SDK 收到新提交，恢复网络不会触发本地失败行的重发。
  bool get _offlineSubmission =>
      widget.offlineAccountId != null &&
      widget.onOfflineFailure != null &&
      (!widget.sdkAvailable || widget.connectionUnavailable);

  /// 冻结失败提交时的内容和账号，确认重发时再读取当前连接和群权限。
  bool _recordOfflineFailure(
    MessageInfo message,
    Future<bool> Function(void Function() handOff) submit, {
    void Function(MessageInfo)? onRecorded,
  }) {
    final account = widget.offlineAccountId;
    final publish = widget.onOfflineFailure;
    final remove = widget.onOfflineFailureHandedOff;
    final conversation = widget.conversationID;
    if (!mounted || account == null || publish == null || remove == null) {
      return false;
    }
    final failure = OfflineFailedMessage(
      source: message,
      accountId: account,
      onHandedOff: remove,
      submit: (handOff) async {
        // 用户确认期间可能换号、切页或收到新的禁言，发送前重新核对。
        if (!mounted ||
            widget.offlineAccountId != account ||
            widget.conversationID != conversation ||
            widget.sendMuted ||
            widget.readOnly) {
          return false;
        }
        if (widget.connectionUnavailable ||
            !widget.sdkAvailable ||
            LoginStore.shared.loginState.loginUserInfo?.userID != account) {
          Toast.error(context, atomicLocale.sendMessageFail);
          return false;
        }
        try {
          return await submit(handOff);
        } on Object catch (error) {
          if (mounted) Toast.error(context, atomicLocale.sendMessageFail);
          debugPrint('本机失败消息重发异常: $error');
          return false;
        }
      },
    );
    publish(failure);
    onRecorded?.call(failure);
    return true;
  }

  /// 统一组装独立消息的引用和推送选项，再交给对应的发送通道。
  /// 自动发送录音可通过 onMessageCreated 在消息进入聊天列表时关闭浮层。
  /// 批量附件在取得发送名额前显示本地气泡。
  /// submittedDraft 只在提交正文时提供，用于成功后核对原稿并保留用户的新输入。
  /// onAlbumFileFallback 仅用于相册首发，发送确认转为文件后提示当前聊天页。
  Future<CompletionHandler> _sendMessage(MessageInfo messageInfo,
      {MessageInfo? albumUploadPlaceholder,
      VoidCallback? onAlbumFileFallback,
      List<Map<String, Object>> mentions = const [],
      RichContentDraft? submittedDraft,
      void Function(MessageInfo)? onMessageCreated,
      bool includeQuote = true,
      bool forwardOriginal = false,
      bool showQueuedMedia = false,
      bool submittedOffline = false,
      SendMessageOption? retryOption,
      VoidCallback? onTransferAccepted}) async {
    // 只有首次用户提交可生成本地失败行，手动重发不可派生另一条。
    final failLocally = retryOption == null &&
        (_offlineSubmission ||
            (submittedOffline && widget.offlineAccountId != null));
    if (widget.sendMuted ||
        widget.readOnly ||
        (!failLocally &&
            (!widget.sdkAvailable || widget.connectionUnavailable))) {
      if (albumUploadPlaceholder != null) {
        _removePlaceholderMessage(albumUploadPlaceholder);
      }
      return CompletionHandler()
        ..errorCode = -1
        ..errorMessage = widget.sendMuted ? '当前成员被禁言' : '网络未连接';
    }
    final payload = forwardOriginal
        ? null
        : _convertToSendPayload(messageInfo.messagePayload);
    if (!forwardOriginal && payload == null) {
      return CompletionHandler()
        ..errorCode = -1
        ..errorMessage = "Unsupported payload";
    }

    // 固定本次回复目标，用户在异步发送中选择另一条消息时保留新引用。
    final quotedMsg = retryOption == null
        ? widget.fixedReplyTarget ?? (includeQuote ? _quotedMessage : null)
        : retryOption.quotedMessage;
    final replyToken = _replyMentionToken;

    // 切换到同一成员的另一条消息时，正文可能完全相同，旧回包不能清掉新回复。
    void finishSubmission() {
      if (!mounted ||
          retryOption != null ||
          (widget.fixedReplyTarget == null &&
              !identical(_quotedMessage, quotedMsg)) ||
          !identical(_replyMentionToken, replyToken)) {
        return;
      }
      if (submittedDraft != null) _clearSentRichContentDraft(submittedDraft);
      if (quotedMsg != null && widget.fixedReplyTarget == null) {
        clearQuotedMessage(submittedBody: submittedDraft != null);
      }
    }

    // 历史附件对象仍由原消息列表持有，仅给将要投递的副本加引用。
    if (quotedMsg != null && !forwardOriginal) {
      messageInfo.quoteInfo = _quoteInfo(quotedMsg);
    }

    final option =
        retryOption ?? _createSendOption(messageInfo, quotedMessage: quotedMsg);
    if (failLocally) {
      if (albumUploadPlaceholder != null) {
        _removePlaceholderMessage(albumUploadPlaceholder);
      }
      final recorded = _recordOfflineFailure(messageInfo, (handOff) async {
        final result = await _sendMessage(
          messageInfo,
          retryOption: option,
          mentions: mentions,
          forwardOriginal: forwardOriginal,
          onMessageCreated: (_) => handOff(),
          onTransferAccepted: handOff,
        );
        // 原生提及直接发送同一对象，消息 ID 表示 SDK 已接管。
        return result.isSuccess ||
            (mentions.isNotEmpty && messageInfo.msgID.isNotEmpty);
      }, onRecorded: onMessageCreated);
      if (recorded) {
        finishSubmission();
        // 返回本机已接收提交，仅用于消耗原输入，不发布 SDK 发送成功通知。
        return CompletionHandler();
      }
      return CompletionHandler()..errorCode = -1;
    }
    final conversation = widget.conversationID;
    final input = _messageInputStore;
    Future<CompletionHandler> sendMention() =>
        _sendMentionMessage(messageInfo, option, mentions);

    // 排队任务可以晚于输入框销毁才开始，保留本次提交的宿主回调。
    final bindReply = widget.replyConfig?.sendMentionReply;
    Future<CompletionHandler> dispatch() {
      if (!forwardOriginal && mentions.isNotEmpty && _isGroupChat) {
        return quotedMsg == null
            ? sendMention()
            : bindReply?.call(quotedMsg.msgID, sendMention) ?? sendMention();
      }
      return sendChatMedia(
        message: messageInfo,
        conversationID: conversation,
        sender: widget.config.mediaSender,
        albumUploadPlaceholder: albumUploadPlaceholder,
        onAlbumFileFallback: onAlbumFileFallback,
        queuedMediaPlaceholder: showQueuedMedia
            ? QueuedMediaMessage(messageInfo, option: option)
            : null,
        forward: forwardOriginal
            ? () {
                Future<CompletionHandler> forward() =>
                    _forwardPickedFile(messageInfo, option,
                        input: input as MessageInputStoreImpl,
                        conversation: conversation);
                // 历史原件绕过媒体上传器，需要在真正发送副本时单独绑定回复。
                return quotedMsg == null
                    ? forward()
                    : bindReply?.call(quotedMsg.msgID, forward) ?? forward();
              }
            : null,
        canStart: showQueuedMedia ||
                retryOption != null ||
                OaStickerMessage.fromMessage(messageInfo) != null
            ? () =>
                !mounted ||
                (widget.conversationID == conversation &&
                    !widget.connectionUnavailable &&
                    !widget.sendMuted)
            : null,
        onMessageCreated: onMessageCreated,
        onTransferAccepted: onTransferAccepted,
        onRetryFailure: () {
          if (mounted) Toast.error(context, atomicLocale.sendMessageFail);
        },
        store: input,
        payload: payload,
        option: option,
      );
    }

    final result = await _submitReply(dispatch, albumUploadPlaceholder);
    // 资格校验已展示具体原因，不再用通用发送失败覆盖上限提示。
    if (result == null) return CompletionHandler()..errorCode = -1;
    if (!result.isSuccess) {
      // 详情路由在前台时，下层聊天页不会处理这次发送超时。
      if (mounted &&
          widget.fixedReplyTarget != null &&
          ChatSendTimeout.contains(result.errorCode)) {
        AppToast.show(ChatSendTimeout.description(context, result.errorCode),
            semanticsIdentifier: 'tim.message.sendTimeout', context: context);
      }
      if (mounted && !ChatSendTimeout.contains(result.errorCode)) {
        final failure = quotedMsg == null
            ? null
            : widget.replyConfig?.sendError(result.errorCode);
        if (failure == null) {
          Toast.error(context, atomicLocale.sendMessageFail);
        } else {
          AppToast.show(failure.message,
              semanticsIdentifier: 'tim.reply.error');
          if (retryOption == null &&
              failure.reset &&
              identical(_replyMentionToken, replyToken) &&
              identical(_quotedMessage, quotedMsg)) {
            _textEditingController.clear();
            _clearDraft();
            clearQuotedMessage();
          }
        }
      }
    } else {
      finishSubmission();
    }

    return result;
  }

  /// 宿主按发送前已占用的数量校验，因此整批提交只需先核对最后一条的名额。
  bool _canSubmitReplies(int count) {
    final target = widget.fixedReplyTarget;
    if (target == null) return true;
    final occupied =
        widget.fixedReplyCount + _pendingFixedReplies + _unreflectedReplies;
    return widget.replyConfig
            ?.canStart(context, target, occupied + count - 1) ??
        true;
  }

  /// 固定回复按每条独立消息申请名额，最终是否可发仍由宿主临发送时核对原文。
  Future<CompletionHandler?> _submitReply(
      Future<CompletionHandler> Function() send,
      [MessageInfo? placeholder]) async {
    if (widget.fixedReplyTarget == null) return send();
    if (!_canSubmitReplies(1)) {
      if (placeholder != null) _removePlaceholderMessage(placeholder);
      return null;
    }
    return _trackReply(send);
  }

  /// 上传可以晚于编辑器关闭才结束，只有正式成功且尚未渲染的回复需要保留计数。
  Future<CompletionHandler> _trackReply(
      Future<CompletionHandler> Function() send) async {
    if (widget.fixedReplyTarget == null) return send();
    final before = widget.fixedReplyCount;
    _pendingFixedReplies++;
    try {
      final result = await send();
      // 本机确认和云端摘要的到达顺序不固定，已反映到计数的回包无需重复占位。
      if (result.isSuccess && mounted && widget.fixedReplyCount == before) {
        _unreflectedReplies++;
      }
      return result;
    } finally {
      _pendingFixedReplies--;
    }
  }

  /// 详情发送历史附件和名片时只修改投递对象，沿用相同的本地引用格式。
  MessageQuoteInfo _quoteInfo(MessageInfo source) => MessageQuoteInfo(
        msgID: source.msgID,
        timestamp: source.timestamp ?? 0,
        sequence: source.sequence ?? 0,
        sender: source.from,
        messageType: source.messageType,
        messagePayload: source.messagePayload,
      );

  /// 带附件的群提及可能在输入区关闭后才提交，冻结发送入口和回复目标，不能再补发 SDK 消息。
  RichMentionDelivery _richMentionDelivery(
      List<Map<String, Object>> mentions, SendMessageOption option) {
    final sender = widget.config.richMentionSender;
    final bind = widget.replyConfig?.sendMentionReply;
    final record = widget.onLocalMessageSent;
    final conversation = widget.conversationID;
    final account = LoginStore.shared.loginState.loginUserInfo?.userID;
    final quote = option.quotedMessage;
    return (payload, handOff) {
      Future<CompletionHandler> deliver() async {
        if (sender == null) return CompletionHandler()..errorCode = -1;
        final sent = await sender(payload, mentions, quote);
        if (LoginStore.shared.loginState.loginUserInfo?.userID != account) {
          return CompletionHandler()..errorCode = -1;
        }
        // 代发回查已取得真实消息，先发布再交接，列表与回复详情都使用同一消息标识。
        notificationCenter.post(
          MessageSendNotifyKey.messageSendBegin,
          MessageSendEventData(conversationID: conversation, message: sent),
        );
        handOff(sent);
        if (quote != null && account != null) {
          _richReplies.add(
              (account: account, conversation: conversation, message: sent));
        }
        // 真实群消息已确认，凭据登记失败也不能引导用户再次投递。
        try {
          record?.call(sent);
        } on Object {
          debugPrint('群图文已送达，本机凭据登记失败');
        }
        return CompletionHandler();
      }

      return quote == null || bind == null
          ? deliver()
          : bind(quote.msgID, deliver);
    };
  }

  /// 以已校验定位选择发送通道，业务代发永远不回落到 SDK 再发一次。
  Future<CompletionHandler> _sendMentionMessage(MessageInfo message,
      SendMessageOption option, List<Map<String, Object>> mentions) async {
    // 本机凭据绑定提交时的账号和会话。网络回包可能晚于输入框销毁或会话切换。
    final record = widget.onLocalMessageSent;
    final refresh = widget.onFixedReplySent;
    final payload = message.messagePayload;
    if (payload is CustomMessagePayload) {
      final sender = widget.config.richMentionSender;
      if (sender != null) {
        final conversation = widget.conversationID;
        final account = LoginStore.shared.loginState.loginUserInfo?.userID;
        final sent = await sender(payload, mentions, option.quotedMessage);
        // 代发服务已用群、序号和发送键确认真实消息，页面是否可见只影响列表更新。
        record?.call(sent);
        if (mounted && widget.conversationID == conversation) {
          // 富文本代发从历史回查，原文标识可能只在云端附加字段中。
          final target = widget.fixedReplyTarget;
          if (target != null &&
              target.msgID == option.quotedMessage?.msgID &&
              account != null &&
              LoginStore.shared.loginState.loginUserInfo?.userID == account) {
            _notifyFixedReply(sent, target, richMentionAccount: account);
          }
          // 真实消息 ID 由 SDK 提供，同一 ID 已实时回流时列表会去重。
          notificationCenter.post(
            MessageSendNotifyKey.messageSendBegin,
            MessageSendEventData(conversationID: conversation, message: sent),
          );
        }
        return CompletionHandler();
      }
      return CompletionHandler()..errorCode = -1;
    }
    if (payload is! TextMessagePayload ||
        message.atUserList.length > _mentionTargetLimit) {
      return CompletionHandler()..errorCode = -1;
    }
    final conversation = widget.conversationID;
    final account = LoginStore.shared.loginState.loginUserInfo?.userID;
    final sdk = TencentImSDKPlugin.v2TIMManager.getMessageManager();
    final created = await sdk.createTextAtMessage(
        text: payload.text, atUserList: message.atUserList);
    var raw = created.data?.messageInfo;
    if (created.code != 0 || raw == null) {
      return CompletionHandler()
        ..errorCode = created.code == 0 ? -1 : created.code;
    }
    // AtomicX 仅通过内部 SDK 对象保留原生引用字段。
    // ignore: invalid_use_of_internal_member
    var quoted = option.quotedMessage?.rawMessage;
    if (quoted != null) {
      final result =
          await sdk.createQuoteMessage(message: raw, quotedMessage: quoted);
      if (result.code != 0 || result.data == null) {
        if (widget.replyConfig?.sendMentionReply == null) {
          return CompletionHandler()
            ..errorCode = result.code == 0 ? -1 : result.code;
        }
        // 原文可能刚被撤回，由宿主在真正发送时校验并写入可跨端识别的引用快照。
        quoted = null;
      } else {
        raw = result.data!;
      }
    }
    // 沿用 UIKit 原发送通知、引用、推送和回执，不创建第二个消息实体。
    if (!mounted ||
        widget.conversationID != conversation ||
        account == null ||
        LoginStore.shared.loginState.loginUserInfo?.userID != account) {
      return CompletionHandler()..errorCode = -1;
    }
    Map<String, dynamic> cloud = {};
    final existing = raw.cloudCustomData;
    if (existing != null && existing.isNotEmpty) {
      final decoded = jsonDecode(existing);
      if (decoded is! Map<String, dynamic>) {
        return CompletionHandler()..errorCode = -1;
      }
      cloud = decoded;
    }
    raw.cloudCustomData = jsonEncode({
      ...cloud,
      MessageMentions.key: {'version': 1, 'items': mentions},
    });
    // AtomicX 公开输入 API 无法传入已创建的原生消息与云端扩展。
    // ignore: invalid_use_of_internal_member
    message.rawMessage = raw;
    message.needReadReceipt = option.needReadReceipt;
    message.offlinePushInfo = option.offlinePushInfo;
    final input = _messageInputStore as MessageInputStoreImpl;
    final observe = record != null || refresh != null;
    if (observe) _directMentionReceipts[message] = true;
    final result =
        // ignore: invalid_use_of_internal_member
        await input.sendMessageInternal(message, quotedRawMessage: quoted);
    if (result.isSuccess &&
        observe &&
        LoginStore.shared.loginState.loginUserInfo?.userID == account) {
      final receipt = _sentReceipt(message, conversation,
          created: raw, mentionAccount: account);
      if (receipt != null) {
        // 登记不依赖输入框是否仍在，刷新详情则必须仍属于提交时的会话和原文。
        record?.call(receipt);
        if (mounted &&
            widget.conversationID == conversation &&
            widget.fixedReplyTarget?.msgID == receipt.quoteInfo?.msgID) {
          refresh?.call(receipt);
        }
      }
    }
    return result;
  }

  /// 从本次成功发送取得正式标识和消息快照，提及回包还需核对发起账号。
  MessageInfo? _sentReceipt(MessageInfo message, String conversation,
      {V2TimMessage? created, String? mentionAccount}) {
    final group = ChatUtil.getGroupID(conversation);
    final peer = ChatUtil.getUserID(conversation);
    if ((mentionAccount != null &&
            (group.isEmpty ||
                mentionAccount.isEmpty ||
                message.from.userID != mentionAccount)) ||
        message.to != (group.isEmpty ? peer : group) ||
        message.status != MessageStatus.sendSuccess) {
      return null;
    }
    // AtomicX 把同步标识写入界面消息，成功回包则替换内部原始消息。无回包时仅用同步标识。
    // ignore: invalid_use_of_internal_member
    final delivered = message.rawMessage;
    // 稀疏回包可能省略对端或用零表示未知状态，不能覆盖明确的失败、撤回或身份冲突。
    if (delivered != null &&
        (delivered.groupID?.isNotEmpty == true && delivered.groupID != group ||
            delivered.userID?.isNotEmpty == true && delivered.userID != peer ||
            delivered.sender?.isNotEmpty == true &&
                message.from.userID.isNotEmpty &&
                delivered.sender != message.from.userID ||
            delivered.isSelf == false ||
            delivered.hasRiskContent == true ||
            (delivered.status ?? 0) != 0 &&
                delivered.status !=
                    sdk_status.MessageStatus.V2TIM_MSG_STATUS_SEND_SUCC)) {
      return null;
    }
    // 只有富文本代发按本次发送键回查出的群消息可补全缺失的本人方向，普通广播不能推断。
    if (!message.isSentBySelf &&
        (mentionAccount == null ||
            created != null ||
            message.messagePayload is! CustomMessagePayload ||
            delivered == null ||
            delivered.isSelf != null ||
            delivered.sender != mentionAccount ||
            delivered.groupID != group ||
            delivered.msgID != message.msgID ||
            delivered.status !=
                sdk_status.MessageStatus.V2TIM_MSG_STATUS_SEND_SUCC ||
            (message.sequence ?? 0) <= 0 ||
            int.tryParse(delivered.seq ?? '') != message.sequence)) {
      return null;
    }
    final confirmed = delivered != null && !identical(delivered, created);
    final id = [if (confirmed) delivered.msgID, message.msgID]
        .whereType<String>()
        .where((id) =>
            id.trim().isNotEmpty && !id.startsWith(V2TimMessage.createIDPrefix))
        .firstOrNull;
    if (id == null) return null;
    // 成功回包可能只补齐服务器时间和标识，正文与原文引用继续使用本次提交的内容。
    return MessageInfo(
      msgID: id,
      timestamp: (delivered?.timestamp ?? 0) > 0
          ? delivered!.timestamp
          : message.timestamp,
      sequence: int.tryParse(delivered?.seq ?? '') ?? message.sequence,
      from: message.from.userID.isEmpty && delivered?.sender != null
          ? MessageSenderInfo(userID: delivered!.sender!)
          : message.from,
      to: message.to,
      isSentBySelf: true,
      conversationType: message.conversationType,
      status: MessageStatus.sendSuccess,
      messageType: message.messageType,
      messagePayload: message.messagePayload,
      needReadReceipt: message.needReadReceipt,
      readReceiptInfo: message.readReceiptInfo,
      quoteInfo: message.quoteInfo,
      atUserList: message.atUserList,
      rawMessage: delivered,
    );
  }

  /// 固定点击发送时的提及、引用、回执和推送，后台上传不能读取输入框后续状态。
  SendMessageOption _createSendOption(MessageInfo message,
          {MessageInfo? quotedMessage}) =>
      SendMessageOption(
        atUserList: message.atUserList.isNotEmpty ? message.atUserList : null,
        quotedMessage: quotedMessage,
        needReadReceipt: widget.config.enableReadReceipt,
        offlinePushInfo: _createOfflinePushInfo(message),
      );

  void _sendPlaceholderMessage(MessageInfo placeholder) {
    notificationCenter.post(
      MessageSendNotifyKey.messageSendBegin,
      MessageSendEventData(
        conversationID: widget.conversationID,
        message: placeholder,
      ),
    );
  }

  void _removePlaceholderMessage(MessageInfo placeholder) {
    if (placeholder.msgID.isNotEmpty) {
      notificationCenter.post(
        MessageActionNotifyKey.messageDelete,
        MessageDeleteEventData(messageIDList: [placeholder.msgID]),
      );
    }
  }

  static SendMessagePayload? _convertToSendPayload(MessagePayload? payload) {
    if (payload == null || payload is PendingRichContentMessage) return null;
    switch (payload) {
      case TextMessagePayload p:
        return TextSendMessagePayload(text: p.text);
      case ImageMessagePayload p:
        return ImageSendMessagePayload(
          imagePath: p.originalImagePath ?? '',
          imageWidth: p.originalImageWidth,
          imageHeight: p.originalImageHeight,
        );
      case VideoMessagePayload p:
        return VideoSendMessagePayload(
          videoFilePath: p.videoPath ?? '',
          videoType: p.videoType ?? '',
          duration: p.videoDuration,
          snapshotPath: p.videoSnapshotPath ?? '',
          snapshotWidth: p.videoSnapshotWidth,
          snapshotHeight: p.videoSnapshotHeight,
        );
      case AudioMessagePayload p:
        return AudioSendMessagePayload(
          audioFilePath: p.audioPath ?? '',
          duration: p.audioDuration,
        );
      case FileMessagePayload p:
        return FileSendMessagePayload(
          filePath: p.filePath ?? '',
          fileName: p.fileName ?? '',
          fileSize: p.fileSize,
        );
      case FaceMessagePayload p:
        return FaceSendMessagePayload(
          index: p.faceIndex,
          data: p.faceData ?? '',
        );
      case CustomMessagePayload p:
        return CustomSendMessagePayload(
          customData: p.customData,
          description: p.description,
          extensionInfo: p.extensionInfo,
        );
      default:
        return null;
    }
  }

  // ==================== Offline Push Info ====================
  //
  // ==================== 离线推送信息 ====================

  /// Create offline push info for a message
  ///
  /// 为消息创建离线推送信息
  OfflinePushInfo _createOfflinePushInfo(MessageInfo message) {
    final conversationID = widget.conversationID;
    final isGroup = conversationID.startsWith(_groupConversationIDPrefix);
    final groupId = isGroup
        ? conversationID.substring(_groupConversationIDPrefix.length)
        : '';

    final loginUserInfo = LoginStore.shared.loginState.loginUserInfo;
    final selfUserId = loginUserInfo?.userID ?? '';
    final selfName = loginUserInfo?.nickname ?? selfUserId;

    // 详情不读会话草稿，群推送标题仍使用来源会话名称。
    final chatName = (_conversationInfo?.title?.isNotEmpty ?? false)
        ? _conversationInfo?.title
        : widget.fixedReplyTarget == null
            ? null
            : widget.conversationDisplayName;

    final senderNickName = isGroup ? (chatName ?? groupId) : selfName;

    final description = conversationPushDescription(context, message);
    final ext = _createOfflinePushExtJson(
      isGroup: isGroup,
      senderId: isGroup ? groupId : selfUserId,
      senderNickName: senderNickName,
      faceUrl: loginUserInfo?.avatarURL,
      version: 1,
      action: 1,
      content: description,
      customData: null,
    );

    final pushInfo = OfflinePushInfo();
    pushInfo.title = senderNickName;
    pushInfo.description = description;
    pushInfo.extensionInfo = {
      'ext': ext,
      'AndroidOPPOChannelID': 'tuikit',
      'AndroidHuaWeiCategory': 'IM',
      'AndroidVIVOCategory': 'IM',
      'AndroidHonorImportance': 'NORMAL',
      'AndroidMeizuNotifyType': 1,
      'iOSInterruptionLevel': 'time-sensitive',
      'enableIOSBackgroundNotification': false,
    };

    return pushInfo;
  }

  /// Create offline push ext JSON string (same as Swift's createOfflinePushExtJson)
  ///
  /// 创建离线推送扩展 JSON 字符串（和 Swift 的 createOfflinePushExtJson 一样）
  String _createOfflinePushExtJson({
    required bool isGroup,
    required String senderId,
    required String senderNickName,
    String? faceUrl,
    required int version,
    required int action,
    String? content,
    String? customData,
  }) {
    final entity = <String, dynamic>{
      'sender': senderId,
      'nickname': senderNickName,
      'chatType': isGroup ? 2 : 1,
      'version': version,
      'action': action,
    };

    if (content != null && content.isNotEmpty) {
      entity['content'] = content;
    }
    if (faceUrl != null) {
      entity['faceUrl'] = faceUrl;
    }
    if (customData != null) {
      entity['customData'] = customData;
    }

    final timPushFeatures = <String, int>{
      'fcmPushType': 0,
      'fcmNotificationType': 0,
    };

    final extDict = <String, dynamic>{
      'entity': entity,
      'timPushFeatures': timPushFeatures,
    };

    try {
      return jsonEncode(extDict);
    } catch (e) {
      return '{}';
    }
  }

  /// 仅在普通输入模式选择并发送文件，富文本编辑器展开期间不接受文件操作。
  void _onPickFile() async {
    if (_isRichContentEditorOpen) return;
    // 选择页异步返回时，结果仍须属于发起选择的账号和会话。
    final account = LoginStore.shared.loginState.loginUserInfo?.userID;
    final conversation = widget.conversationID;
    bool isCurrentSelection() =>
        mounted &&
        widget.conversationID == conversation &&
        LoginStore.shared.loginState.loginUserInfo?.userID == account;
    final selector = widget.config.fileSelector;
    if (selector != null) {
      final messages = await selector(context);
      if (isCurrentSelection()) await _sendPickedFiles(messages);
      return;
    }
    // 宿主未接管文件选择时使用 SDK 选择器，仍按独立文件消息逐份发送。
    List<PickerResult> filePickerResults = await FilePicker.pickFiles(
      context: context,
      config: FilePickerConfig(maxCount: 10, showLimitToast: true),
    );

    if (!isCurrentSelection()) return;
    await _sendPickedFiles([
      for (final file in filePickerResults)
        MessageInfo(
          messageType: MessageType.file,
          messagePayload: FileMessagePayload(
            filePath: file.filePath,
            fileName: file.fileName,
            fileSize: file.fileSize,
          ),
        ),
    ]);
  }

  /// 按选择顺序展示整批气泡，每条独立等候实际发送名额。
  Future<void> _sendPickedFiles(List<MessageInfo> messages) async {
    final pending = <Future<CompletionHandler>>[];
    var includeQuote = true;
    for (final message in messages) {
      // 历史附件保有原始 SDK 消息，即使本机已有缓存也走转发通道。
      // ignore: invalid_use_of_internal_member
      final forwardOriginal = message.rawMessage != null;
      pending.add(_sendMessage(
        message,
        includeQuote: !forwardOriginal && includeQuote,
        forwardOriginal: forwardOriginal,
        showQueuedMedia: true,
      ).onError<Object>((error, _) {
        // 单条 SDK 异常仍使用原来的失败反馈，其余附件独立完成。
        if (mounted) Toast.error(context, atomicLocale.sendMessageFail);
        debugPrint('聊天附件发送异常: $error');
        return CompletionHandler()..errorCode = -1;
      }));
      // 聊天窗口的临时引用只给第一条手机附件，详情固定目标对整批生效。
      if (!forwardOriginal) includeQuote = false;
    }
    await Future.wait(pending);
  }

  /// 按原消息创建转发副本，并通过输入存储发送到当前会话以同步消息状态。
  Future<CompletionHandler> _forwardPickedFile(
    MessageInfo source,
    SendMessageOption option, {
    required MessageInputStoreImpl input,
    required String conversation,
  }) async {
    final account = LoginStore.shared.loginState.loginUserInfo?.userID;
    bool canSend() =>
        LoginStore.shared.loginState.loginUserInfo?.userID == account &&
        (!mounted ||
            (widget.conversationID == conversation &&
                !widget.connectionUnavailable &&
                !widget.sendMuted));
    try {
      // 只有成功的历史原件可以创建 SDK 副本；校验所选消息的当前状态。
      // ignore: invalid_use_of_internal_member
      final raw = source.rawMessage;
      if (!canSend() ||
          raw == null ||
          source.status != MessageStatus.sendSuccess ||
          source.msgID.isEmpty) {
        return CompletionHandler()..errorCode = -1;
      }
      final created = await TencentImSDKPlugin.v2TIMManager
          .getMessageManager()
          .createForwardMessage(message: raw, msgID: source.msgID);
      final forward = created.data?.messageInfo;
      if (created.code != 0 || forward == null) {
        return CompletionHandler()
          ..errorCode = created.code == 0 ? -1 : created.code
          ..errorMessage = created.desc;
      }
      // 创建期间可能退出账号，发送时再次核对，原历史消息仍供选择器使用。
      if (!canSend()) return CompletionHandler()..errorCode = -1;
      final outgoing = MessageInfo(
        messageType: source.messageType,
        messagePayload: source.messagePayload,
        needReadReceipt: option.needReadReceipt,
        isExtensionEnabled: option.isExtensionEnabled,
        offlinePushInfo: option.offlinePushInfo,
      );
      // ignore: invalid_use_of_internal_member
      outgoing.rawMessage = forward;
      final target = option.quotedMessage;
      if (target != null) outgoing.quoteInfo = _quoteInfo(target);
      // ignore: invalid_use_of_internal_member
      return await input.sendMessageInternal(outgoing);
    } on Object {
      // SDK 异常交给输入框统一反馈，批次仍可处理后续附件。
      return CompletionHandler()..errorCode = -1;
    }
  }

  /// 回复详情不能发起通话，语音消息录制和普通聊天中的临时引用仍沿用宿主配置。
  bool get _allowCallActions =>
      widget.fixedReplyTarget == null && !widget.callInNavigationBar;

  /// 导航栏沿用输入区的通话选择与防重逻辑，回复详情和只读窗口不能发起通话。
  Future<void> openCallFromNavigationBar() async {
    if (!widget.callInNavigationBar ||
        widget.fixedReplyTarget != null ||
        widget.readOnly ||
        widget.sendMuted ||
        (widget.connectionUnavailable && widget.offlineAccountId == null) ||
        _isRichContentEditorOpen) {
      return;
    }
    collapseAllPanels();
    await _selectCallType();
  }

  /// 宿主可接管群通话，其他会话保留已有媒体选择流程。
  Future<void> _selectCallType() =>
      _textSendGuard.singleFlight('tim.call.select', () async {
        // 通话选择使用整页底部浮板，先收起输入法及光标手柄，避免键盘占据浮板区域。
        FocusScope.of(context).unfocus();
        final launcher = widget.config.callLauncher;
        if (launcher != null) {
          await launcher(context, null);
          return;
        }
        if (ChatUtil.getGroupID(widget.conversationID).isNotEmpty) {
          await _onVideoCallTap();
          return;
        }
        final selected = await AppDialog.showSheet<CallMediaType>(
          showCloseButton: false,
          topRadius: 16,
          backgroundColor: context.appColors.surface,
          maskColor: context.appColors.scrim.withValues(alpha: .7),
          // SafeArea由公共Sheet添加；按不随键盘变化的viewPadding补足48像素留白，避免重复计算。
          child: Padding(
            padding: EdgeInsets.only(
                bottom: (48 -
                        MediaQueryData.fromView(View.of(context))
                            .viewPadding
                            .bottom)
                    .clamp(0.0, 48.0)),
            child: CallSelectionSheet(
                name: widget.conversationDisplayName ??
                    _conversationInfo?.title ??
                    ChatUtil.getUserID(widget.conversationID)),
          ),
        );
        if (!mounted || selected == null) return;
        await _startCall(selected);
      });

  Future<void> _onAudioCallTap() => _startCall(CallMediaType.audio);

  Future<void> _onVideoCallTap() => _startCall(CallMediaType.video);

  /// 保留单聊直接呼叫与群聊选人入口；单聊振铃上限由统一 Manager 校验。
  Future<void> _startCall(CallMediaType mediaType) async {
    final launcher = widget.config.callLauncher;
    if (launcher != null) {
      await launcher(context, mediaType);
      return;
    }
    final groupID = ChatUtil.getGroupID(widget.conversationID);
    final isGroup = groupID.isNotEmpty;

    List<String> participantIds;
    String? chatGroupId;

    if (!isGroup) {
      // c2c — single peer derived from the conversationID.
      //
      // c2c — 单个对等者，从 conversationID 得出。
      participantIds = [ChatUtil.getUserID(widget.conversationID)];
    } else {
      chatGroupId = groupID;
      final selectedMembers =
          await context.pushChatUIKitPage<List<UserPickerData>>(
        GroupMemberPicker(groupID: groupID),
      );
      if (selectedMembers == null || selectedMembers.isEmpty) {
        // User cancelled the picker — abort the call.
        //
        // 用户取消了选择器 — 中止调用。
        return;
      }
      participantIds = selectedMembers.map((member) => member.key).toList();
    }

    final params = PublishParams()
      ..isSticky = false
      ..data = {
        "participantIds": participantIds,
        "mediaType": mediaType,
        "chatGroupId": chatGroupId,
        "timeout": 45,
      };
    TUIEventBus.shared.publish("call.startCall", null, params);
    UIKitUtil.reportChatInvokeCall();
  }

  void _onTakeVideo() async {
    try {
      VideoRecorderResult result = await VideoRecorder.startRecord(
        context: context,
        config: const VideoRecorderConfig(
          recordMode: RecordMode.mixed,
          minDurationMs: 500,
        ),
      );

      if (result.filePath.isEmpty) {
        return;
      }

      final messageInfo = MessageInfo();

      if (result.mediaType == RecordMediaType.photo) {
        messageInfo.messageType = MessageType.image;
        final size = await ImageSizeReader.read(result.filePath);
        messageInfo.messagePayload = ImageMessagePayload(
          originalImagePath: result.filePath,
          originalImageWidth: size?.width ?? 0,
          originalImageHeight: size?.height ?? 0,
        );
      } else {
        messageInfo.messageType = MessageType.video;
        messageInfo.messagePayload = VideoMessagePayload(
          videoPath: result.filePath,
          videoSnapshotPath: result.thumbnailPath,
          videoType: result.filePath.split('.').last,
          videoDuration: (result.durationMs != null)
              ? (result.durationMs! / 1000).round()
              : 0,
        );
      }

      final sendResult = await _sendMessage(messageInfo);
      if (!sendResult.isSuccess) {
        debugPrint(
          "_onTakeVideo, errorCode:${sendResult.errorCode}, errorMessage:${sendResult.errorMessage}",
        );
      }
    } catch (e) {
      debugPrint("_onTakeVideo error: $e");
    }
  }

  void _onTakePhoto() async {
    try {
      VideoRecorderResult result = await VideoRecorder.startRecord(
        context: context,
        config: const VideoRecorderConfig(recordMode: RecordMode.photoOnly),
      );

      if (result.filePath.isEmpty) {
        return;
      }

      final messageInfo = MessageInfo();
      messageInfo.messageType = MessageType.image;
      final size = await ImageSizeReader.read(result.filePath);
      messageInfo.messagePayload = ImageMessagePayload(
        originalImagePath: result.filePath,
        originalImageWidth: size?.width ?? 0,
        originalImageHeight: size?.height ?? 0,
      );
      final sendResult = await _sendMessage(messageInfo);
      if (!sendResult.isSuccess) {
        debugPrint(
          "_onTakePhoto, errorCode:${sendResult.errorCode}, errorMessage:${sendResult.errorMessage}",
        );
      }
    } catch (e) {
      debugPrint("_onTakePhoto error: $e");
    }
  }

  /// 开始录音前先关闭旧浮层，预览模式按聊天路由的层级显示。
  void _showRecordOverlay() {
    _removeRecordOverlay();

    if (widget.config.previewVoiceBeforeSend) {
      _voicePreviewPortal.show();
      return;
    }

    // Capture inherited dependencies from current context before creating
    // the OverlayEntry, since the overlay lives in a different widget subtree
    // and cannot look up these InheritedWidgets.
    //
    // 在创建 OverlayEntry 之前捕获当前上下文继承的依赖，因为 overlay 存在于不同的 widget 子树中，无法查找这些 InheritedWidgets。
    final colorScheme = SemanticColorScheme.of(context);
    final atomicLocalizations = AppLocalization.of(context);
    final overlay = Overlay.of(context);
    final enableConvert = widget.config.enableVoiceToTextOnRecord;

    _recordOverlayEntry = OverlayEntry(
      builder: (overlayContext) {
        return Material(
          type: MaterialType.transparency,
          child: AudioRecordOverlay(
            key: _recordOverlayKey,
            colorScheme: colorScheme,
            atomicLocalizations: atomicLocalizations,
            enableVoiceToText: enableConvert,
            onRecordFinish: (recordInfo) {
              // When the user released on the convert button, we DO NOT close
              // the overlay or send the audio: instead, hand the captured
              // file path to the overlay's converting state machine.
              //
              // 当用户在转换按钮上松开时，我们不会关闭 overlay 或发送音频：相反，将捕获的文件路径交给 overlay 的转换状态机。
              if (_pendingConvertRecord) {
                _pendingConvertRecord = false;
                if (recordInfo.errorCode == AudioRecordResultCode.success ||
                    recordInfo.errorCode ==
                        AudioRecordResultCode.successExceedMaxDuration) {
                  _recordOverlayKey.currentState?.enterConverting(
                    recordInfo.path,
                    recordInfo.duration,
                  );
                  return;
                }
                // Recording too short / failed: fall through to default
                // close-and-toast behavior (legacy path).
                //
                // 录音太短/失败：回退到默认关闭并显示提示的行为（旧路径）。
              }
              _removeRecordOverlay();
              _onAudioRecorderFinished(recordInfo);
            },
            onRecordCancelled: () {
              _pendingConvertRecord = false;
              _removeRecordOverlay();
            },
            onSendText: (text) {
              _removeRecordOverlay();
              _sendTextMessageFromVoice(text);
            },
          ),
        );
      },
    );
    overlay.insert(_recordOverlayEntry!);
  }

  /// 创建当前会话的语音预览，群聊沿用主输入区的选人能力。
  Widget _buildVoicePreview(BuildContext context) {
    final groupId = _groupID;
    // 宿主未接管时仍使用 UIKit 群成员页，单聊没有群成员选择上下文。
    final picker = groupId == null || !widget.config.enableMention
        ? null
        : widget.config.mentionPicker ??
            (BuildContext context) =>
                context.pushChatUIKitPage<List<MentionInfo>>(
                  MentionMemberPicker(
                    groupID: groupId,
                    onMembersSelected: context.popChatUIKitPage,
                  ),
                );
    // 预览占据整个窗口，需要读取聊天 Scaffold 消费之前的键盘遮挡。
    return MediaQuery(
      data: MediaQuery.of(Overlay.of(context).context),
      child: VoiceRecordPreview(
        key: _voicePreviewKey,
        guard: _textSendGuard,
        onSendAudio: _onAudioRecorderFinished,
        onSendText: _sendTextMessageFromVoice,
        onClose: _removeRecordOverlay,
        mentionPicker: picker,
      ),
    );
  }

  /// 结束当前录音显示，允许同一个聊天输入区开始下一次录音。
  void _removeRecordOverlay() {
    if (_voicePreviewPortal.isShowing) _voicePreviewPortal.hide();
    _recordOverlayEntry?.remove();
    _recordOverlayEntry = null;
  }

  /// 录音和转文字共用失败处理。提交时固定回复状态，防止回包时引用已切换。
  Future<bool> _sendVoiceMessage(MessageInfo message, String failureText,
      {List<Map<String, Object>> mentions = const [],
      VoidCallback? onQueued}) async {
    final replying = widget.replyConfig != null &&
        (widget.fixedReplyTarget ?? _quotedMessage) != null;
    final result = await _sendMessage(message,
        mentions: mentions,
        onMessageCreated: onQueued == null ? null : (_) => onQueued());
    // 输入区已经展示回复上限，语音的通用失败提示不能覆盖它。
    if (mounted &&
        !result.isSuccess &&
        !(replying && isReplyLimitCode(result.errorCode))) {
      Toast.error(context, failureText);
    }
    return result.isSuccess;
  }

  /// 发送完整录音并返回 SDK 结果，自动发送可在聊天列表收到消息后关闭浮层。
  Future<bool> _onAudioRecorderFinished(RecordInfo recordInfo,
      {VoidCallback? onQueued}) async {
    if (recordInfo.errorCode != AudioRecordResultCode.success &&
        recordInfo.errorCode !=
            AudioRecordResultCode.successExceedMaxDuration) {
      debugPrint("_onAudioRecorderFinished, errorCode:${recordInfo.errorCode}");
      return false;
    }

    final messageInfo = MessageInfo();
    messageInfo.messageType = MessageType.audio;
    messageInfo.messagePayload = AudioMessagePayload(
      audioPath: recordInfo.path,
      audioDuration: recordInfo.duration,
    );

    try {
      return await _sendVoiceMessage(messageInfo, '语音消息发送失败',
          onQueued: onQueued);
    } catch (_) {
      if (mounted) Toast.error(context, '语音消息发送失败');
      return false;
    }
  }

  /// 语音正文沿用普通群聊的文字上限和原生 @ 发送链路。
  Future<bool> _sendTextMessageFromVoice(String text,
      [List<MentionInfo> mentions = const []]) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return false;
    if (messageTextByteCount(trimmed) > messageTextByteLimit) {
      _showTextLimitToast();
      return false;
    }
    // 发送会裁掉首尾空白，校验提及前先把范围换算为实际发出的正文坐标。
    final leading = text.length - text.trimLeft().length;
    final encoded = MessageMentions.encode(
        trimmed,
        mentions.map((mention) =>
            mention.copyWith(startIndex: mention.startIndex - leading)),
        0);
    return _runTextSend(() async {
      final messageInfo = _createTextOrFaceMessage(trimmed)
        ..atUserList = MessageMentions.targets(encoded);
      return _sendVoiceMessage(messageInfo, '发送失败，请重试', mentions: encoded);
    });
  }

  /// 先停止共享播放并确认权限，再保留当前指针的延迟启动；授权结果不补启动旧按压。
  void _onStartRecording(PointerDownEvent event) async {
    final conversationId = widget.conversationID;
    // 权限等待前记录按压状态；系统弹窗吞掉抬手时，本次授权也不直接录音。
    _recordingStarter?.cancel();
    _recordPointerHeld = true;
    _isWaitingToStartRecord = true;

    // 录音等待共享播放队列停止，先到达的抬手仍会撤销本次启动。
    try {
      await voice_audio.AudioPlayer.stopAll();
    } catch (_) {
      _recordPointerHeld = false;
      _isWaitingToStartRecord = false;
      if (mounted) Toast.error(context, '语音录制失败');
      return;
    }
    if (!mounted ||
        !_recordPointerHeld ||
        widget.conversationID != conversationId) {
      return;
    }

    final micStatus = await Permission.check(PermissionType.microphone);
    if (!mounted ||
        !_recordPointerHeld ||
        widget.conversationID != conversationId) {
      return;
    }
    if (!micStatus.isUsable) {
      _isWaitingToStartRecord = false;
      _recordPointerHeld = false;
      // 系统弹窗可能吞掉抬手事件，授权后只允许下一次按压开始录音。
      await _textSendGuard.singleFlight<bool>(
        ('chat.voice.permission', conversationId),
        () => Permission.checkAndRequest(
          context,
          [PermissionType.microphone],
          initialStatus: micStatus,
          isCurrent: () => widget.conversationID == conversationId,
        ),
      );
      return;
    }

    // 等待期间已抬手或切换会话时，不再插入录音浮层。
    if (!_isWaitingToStartRecord) {
      return;
    }

    // 延迟插入全屏录音覆盖层，使按住说话按钮在启动等待期仍能收到 PointerUp 并正常取消。
    _recordingStarter = Timer(const Duration(milliseconds: 100), () {
      if (!mounted || !_isWaitingToStartRecord || !_recordPointerHeld) return;
      _isWaitingToStartRecord = false;

      _showRecordOverlay();

      // Overlay's State needs a frame to be constructed before we can drive it.
      //
      // 覆盖层的状态需要一帧时间来构建，然后我们才能操作它。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_recordPointerHeld) {
          _voicePreviewKey.currentState?.cancel();
          _removeRecordOverlay();
          return;
        }
        if (widget.config.previewVoiceBeforeSend) {
          unawaited(_voicePreviewKey.currentState
              ?.startRecord(origin: event.position));
          return;
        }
        final overlayState = _recordOverlayKey.currentState;
        if (overlayState == null) return;
        overlayState.resetRecordingState();
        final String path = ChatUtil.generateMediaPath(
          messageType: MessageType.audio,
          prefix: "",
          withExtension: "m4a",
          isCache: true,
        );
        overlayState.startRecord(filePath: path);
      });
    });
  }

  void _onStopRecording(PointerUpEvent event) {
    _recordPointerHeld = false;
    if (_isWaitingToStartRecord) {
      _recordingStarter?.cancel();
      _recordingStarter = null;
      _isWaitingToStartRecord = false;
      _removeRecordOverlay();

      if (widget.config.previewVoiceBeforeSend) {
        Toast.simple(context, '说话时长太短');
        return;
      }
      _micTooltipKey.currentState?.ensureTooltipVisible();
      Future.delayed(const Duration(seconds: 1), () {
        Tooltip.dismissAllToolTips();
      });
    } else {
      if (widget.config.previewVoiceBeforeSend) {
        _voicePreviewKey.currentState?.updatePointerPosition(event.position);
        _voicePreviewKey.currentState?.stopRecord();
        return;
      }
      final overlayState = _recordOverlayKey.currentState;
      final overCancel =
          overlayState?.isPointerOverCancelButton(event.position) ?? false;
      final overConvert =
          overlayState?.isPointerOverConvertButton(event.position) ?? false;
      final action = recordPointerUpAction(
        overCancel: overCancel,
        overConvert: overConvert,
      );
      switch (action) {
        case RecordPointerUpAction.cancel:
          // cancelRecord callback will call _removeRecordOverlay.
          //
          // cancelRecord 回调会调用 _removeRecordOverlay。
          overlayState?.cancelRecord();
          break;
        case RecordPointerUpAction.convert:
          // Stop recording; the captured file is routed to the overlay's
          // converting state machine in the onRecordFinish handler.
          //
          // 停止录制；捕获到的文件会在 onRecordFinish 处理器里送到 overlay 的转换状态机。
          _pendingConvertRecord = true;
          overlayState?.stopRecord();
          break;
        case RecordPointerUpAction.send:
          // stopRecord callback will call _removeRecordOverlay via onRecordFinish.
          //
          // stopRecord 回调会通过 onRecordFinish 调用 _removeRecordOverlay。
          overlayState?.stopRecord();
          break;
      }
    }
  }

  /// Handle pointer cancel events (e.g. system gesture interception on Android
  /// such as edge-swipe for payment shortcuts or back navigation).
  /// When the system steals the pointer, we need to gracefully stop/cancel
  /// the ongoing recording to avoid leaving it in a stuck state.
  ///
  /// 处理指针取消事件（例如 Android 上的系统手势拦截，比如边缘滑动启动支付快捷方式或返回导航）。当系统抢占指针时，我们需要优雅地停止/取消正在进行的录制，以避免录制卡住。
  void _onRecordingPointerCancel(PointerCancelEvent event) {
    _recordPointerHeld = false;
    if (widget.config.previewVoiceBeforeSend) {
      _recordingStarter?.cancel();
      _isWaitingToStartRecord = false;
      _voicePreviewKey.currentState?.cancel();
      _removeRecordOverlay();
      return;
    }
    if (_isWaitingToStartRecord) {
      _recordingStarter?.cancel();
      _recordingStarter = null;
      _isWaitingToStartRecord = false;
      _removeRecordOverlay();
    } else {
      // System cancelled the gesture — treat as user cancellation
      // (don't send the recording) since the pointer position is unreliable.
      // cancelRecord's callback (onRecordCancelled) will call _removeRecordOverlay.
      //
      // 系统取消了手势——当作用户取消处理（不发送录制内容），因为指针位置不可靠。cancelRecord 的回调（onRecordCancelled）会调用 _removeRecordOverlay。
      _recordOverlayKey.currentState?.cancelRecord();
    }
  }

  /// 选人可能跨越切号或切换会话，发送和重试必须使用点击时的身份。
  Future<void> _openPersonalCard() async {
    final open = widget.config.onPersonalCard;
    if (open == null || widget.readOnly || widget.sendMuted) return;
    final conversation = widget.conversationID;
    final account = LoginStore.shared.loginState.loginUserInfo?.userID;
    collapseAllPanels();
    await open(
        (message) => _sendMoreCustomMessage(message, conversation, account));
  }

  /// 卡片不消耗聊天窗口的临时引用，详情页的卡片仍是对原消息的直接回复。
  Future<bool> _sendMoreCustomMessage(
    MessageInfo message,
    String conversation,
    String? account,
  ) async {
    bool canSend() =>
        mounted &&
        !widget.connectionUnavailable &&
        !widget.sendMuted &&
        widget.conversationID == conversation &&
        account != null &&
        LoginStore.shared.loginState.loginUserInfo?.userID == account;
    final payload = message.messagePayload;
    if (!canSend() ||
        message.messageType != MessageType.custom ||
        payload is! CustomMessagePayload) {
      return false;
    }
    final sdk = TencentImSDKPlugin.v2TIMManager.getMessageManager();
    if (message.status == MessageStatus.sendSuccess) return true;

    // 已分配消息 ID 时先核对 SDK 状态，未知结果不能转换成第二次新发。
    if (message.msgID.isNotEmpty) {
      final found = await sdk.findMessages(messageIDList: [message.msgID]);
      final raw =
          found.data?.where((item) => item.msgID == message.msgID).firstOrNull;
      if (!canSend() ||
          found.code != 0 ||
          raw == null ||
          'group_${raw.groupID}' != conversation ||
          raw.sender != account) {
        return false;
      }
      if (raw.status == sdk_status.MessageStatus.V2TIM_MSG_STATUS_SEND_SUCC) {
        // SDK 已送达时只回填原消息状态，列表按同一消息 ID 更新。
        message.status = MessageStatus.sendSuccess;
        notificationCenter.post(
          MessageSendNotifyKey.messageSendSuccess,
          MessageSendEventData(conversationID: conversation, message: message),
        );
        return true;
      }
      if (raw.status != sdk_status.MessageStatus.V2TIM_MSG_STATUS_SEND_FAIL) {
        return false;
      }
      // ignore: invalid_use_of_internal_member
      message.rawMessage = raw;
    } else {
      if (message.status == MessageStatus.sending) return false;
      final created = await sdk.createCustomMessage(
        data: payload.customData,
        desc: payload.description ?? '',
        extension: payload.extensionInfo ?? '',
      );
      final raw = created.data?.messageInfo;
      if (!canSend() || created.code != 0 || raw == null) return false;
      // ignore: invalid_use_of_internal_member
      message.rawMessage = raw;
    }

    // 使用原会话的发送通知，发送方列表和现有发送监听都能收到同一 SDK 消息。
    message.needReadReceipt = widget.config.enableReadReceipt;
    message.offlinePushInfo = _createOfflinePushInfo(message);
    final input = _messageInputStore as MessageInputStoreImpl;
    final target = widget.fixedReplyTarget;
    if (target != null) message.quoteInfo = _quoteInfo(target);
    // 名片持有独立的原生消息和重试标识，不能经过普通发送流程重新创建。
    Future<CompletionHandler> send() =>
        // ignore: invalid_use_of_internal_member
        input.sendMessageInternal(message);
    final bindReply = widget.replyConfig?.sendMentionReply;
    final result = await _submitReply(() => target == null
        ? send()
        : bindReply?.call(target.msgID, send) ?? send());
    return result?.isSuccess == true;
  }

  /// 宿主提供整屏内容时直接展示，其余会话沿用默认更多面板。
  Widget _buildMorePanelContent(SemanticColorScheme colorsTheme) {
    final hostPanel = widget.config.morePanelBuilder;
    final dividerColor = colorsTheme.textColorPrimary.withValues(alpha: 0.1);
    if (hostPanel != null) {
      // 固定发送动作所属的账号和会话，选人返回后仍按打开时的目标校验。
      final conversation = widget.conversationID;
      final account = LoginStore.shared.loginState.loginUserInfo?.userID;
      return Container(
        decoration: BoxDecoration(
          color: colorsTheme.bgColorInput,
          border: Border(top: BorderSide(color: dividerColor, width: 0.5)),
        ),
        child: hostPanel(
          context,
          (message) => _sendMoreCustomMessage(message, conversation, account),
          collapseAllPanels,
        ),
      );
    }

    // 缺省配置只构建原有媒体和通话菜单。
    final List<_MorePanelItem> items = [];

    if (widget.config.isShowAlbum) {
      items.add(
        _MorePanelItem(
          icon: 'chat_assets/icon/image_action.svg',
          title: atomicLocale.album,
          onTap: _onPickAlbum,
        ),
      );
    }

    if (widget.config.isShowPhotoTaker) {
      items.add(
        _MorePanelItem(
          icon: 'chat_assets/icon/camera_action.svg',
          title: atomicLocale.takeAPhoto,
          onTap: _onTakePhoto,
        ),
      );
    }

    if (widget.config.isShowVideoRecorder) {
      items.add(
        _MorePanelItem(
          icon: 'chat_assets/icon/record_action.svg',
          title: atomicLocale.recordAVideo,
          onTap: _onTakeVideo,
        ),
      );
    }

    if (widget.config.isShowFile) {
      items.add(
        _MorePanelItem(
          icon: 'chat_assets/icon/file_action.svg',
          title: atomicLocale.file,
          onTap: _onPickFile,
        ),
      );
    }

    if (_allowCallActions && widget.config.isShowVideoCall) {
      items.add(
        _MorePanelItem(
          icon: 'chat_assets/icon/video_call_action.svg',
          title: atomicLocale.videoCall,
          onTap: _onVideoCallTap,
        ),
      );
    }
    if (_allowCallActions && widget.config.isShowAudioCall) {
      items.add(
        _MorePanelItem(
          icon: 'chat_assets/icon/audio_call_action.svg',
          title: atomicLocale.audioCall,
          onTap: _onAudioCallTap,
        ),
      );
    }

    // Each page shows 2 rows × 4 columns = 8 items max
    const int itemsPerPage = 8;
    final pageCount = (items.length / itemsPerPage).ceil();

    return Container(
      color: colorsTheme.bgColorInput,
      child: Column(
        children: [
          Container(
            height: 0.5,
            color: dividerColor,
          ),
          Expanded(
            child: pageCount == 0
                ? const SizedBox.shrink()
                : PageView.builder(
                    itemCount: pageCount,
                    onPageChanged: (index) {
                      setState(() {
                        _morePanelPageIndex = index;
                      });
                    },
                    itemBuilder: (context, pageIndex) {
                      final startIndex = pageIndex * itemsPerPage;
                      final endIndex = (startIndex + itemsPerPage).clamp(
                        0,
                        items.length,
                      );
                      final pageItems = items.sublist(startIndex, endIndex);

                      // Each item row: icon 64 + spacing 8 + text ~14 = ~86pt
                      // Two-row content height: 86 + 20 (gap) + 86 = 192pt
                      const double twoRowHeight = 192;

                      return LayoutBuilder(
                        builder: (context, constraints) {
                          final topPadding =
                              ((constraints.maxHeight - twoRowHeight) / 2)
                                  .clamp(8.0, double.infinity);
                          return Padding(
                            padding: EdgeInsets.only(
                              left: 24,
                              right: 24,
                              top: topPadding,
                            ),
                            child: _buildMorePanelPage(pageItems, colorsTheme),
                          );
                        },
                      );
                    },
                  ),
          ),
          // Page indicator dots — always reserve space, hide when only 1 page
          //
          // 页面指示点——始终保留空间，当只有 1 页时隐藏。
          Opacity(
            opacity: pageCount > 1 ? 1.0 : 0.0,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(pageCount > 1 ? pageCount : 1, (index) {
                  return Container(
                    width: 6,
                    height: 6,
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: index == _morePanelPageIndex
                          ? colorsTheme.textColorTertiary
                          : colorsTheme.switchColorOff,
                    ),
                  );
                }),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Build a single page of the more panel grid (up to 2 rows × 4 columns)
  ///
  /// 在更多面板网格中构建单页（最多 2 行 × 4 列）
  Widget _buildMorePanelPage(
    List<_MorePanelItem> pageItems,
    SemanticColorScheme colorsTheme,
  ) {
    const int columns = 4;
    // Split items into rows of 4
    //
    // 将项目拆分为每行 4 个
    final List<List<_MorePanelItem>> rows = [];
    for (int i = 0; i < pageItems.length; i += columns) {
      rows.add(pageItems.sublist(i, (i + columns).clamp(0, pageItems.length)));
    }

    return SingleChildScrollView(
      physics: const NeverScrollableScrollPhysics(),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (int rowIndex = 0; rowIndex < rows.length; rowIndex++) ...[
            if (rowIndex > 0) const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                for (int colIndex = 0; colIndex < columns; colIndex++)
                  if (colIndex < rows[rowIndex].length)
                    _buildMorePanelItemWidget(
                      rows[rowIndex][colIndex],
                      colorsTheme,
                    )
                  else
                    const SizedBox(width: 64), // Placeholder for grid alignment
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// Build a single action item widget in the more panel
  ///
  /// 在更多面板中构建单个操作项Widget
  Widget _buildMorePanelItemWidget(
    _MorePanelItem item,
    SemanticColorScheme colorsTheme,
  ) {
    return GestureDetector(
      onTap: item.onTap,
      child: SizedBox(
        width: 64,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: colorsTheme.bgColorOperate,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Center(
                child: SvgPicture.asset(
                  item.icon,
                  package: 'tencent_chat_uikit',
                  colorFilter: ColorFilter.mode(
                    colorsTheme.textColorSecondary,
                    BlendMode.srcIn,
                  ),
                  width: 26,
                  height: 22,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              item.title,
              style: FontScheme.caption3Regular.copyWith(
                color: colorsTheme.textColorSecondary,
                decoration: TextDecoration.none,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Stack(
        fit: StackFit.passthrough,
        children: [
          _guardEditing(_buildInput(context)),
          // 预览与富文本浮层锚定聊天路由，后来压入的选人页可覆盖它们。
          Positioned.fill(
            child: OverlayPortal(
              controller: _voicePreviewPortal,
              overlayChildBuilder: _buildVoicePreview,
              child: const IgnorePointer(child: SizedBox.expand()),
            ),
          ),
          Positioned.fill(
            child: OverlayPortal(
              controller: _richContentEditorPortal,
              overlayChildBuilder: (context) => MediaQuery(
                // 使用覆盖层的原始键盘 Insets，避免聊天 Scaffold 已消费底部缩进。
                data: MediaQuery.of(Overlay.of(context).context),
                child: ValueListenableBuilder<int>(
                  valueListenable: _richContentEditorLayout,
                  builder: (context, _, __) => _guardEditing(
                      _richContentEditorBuilder?.call(context) ??
                          const SizedBox()),
                ),
              ),
              child: const IgnorePointer(child: SizedBox.expand()),
            ),
          ),
        ],
      );

  /// 覆盖层独立于底部区域接收输入，上传和提交期间两处同时冻结，避免丢弃后续输入。
  Widget _guardEditing(Widget child) {
    final edit = widget.edit;
    if (edit == null) return child;
    return ExcludeFocus(
        excluding: edit.saving,
        child: AbsorbPointer(absorbing: edit.saving, child: child));
  }

  /// 保留普通输入和键盘占位，富文本与工具条由覆盖层绘制。
  Widget _buildInput(BuildContext context) {
    _bottomPadding = MediaQuery.paddingOf(context).bottom;
    atomicLocale = AppLocalization.of(context);
    final composerBackground = context.appColors.chatComposerBackground;
    if (widget.readOnly) {
      // 保留在线输入框和工具条的尺寸，屏蔽触摸、焦点和读屏操作。
      final colors = SemanticColorScheme.of(context);
      return ColoredBox(
        color: composerBackground,
        child: Padding(
          padding: EdgeInsets.only(bottom: _bottomPadding),
          child: Semantics(
            identifier: 'tim.input.offline',
            enabled: false,
            child: ExcludeFocus(
              child: IgnorePointer(child: _buildInputWidget(colors)),
            ),
          ),
        ),
      );
    }
    final panelHeight = _getBottomContainerHeight();
    final showEmoji = _isEmojiPanelVisible ||
        (_activeKeyboardPanel?.returningToSystem ?? false);
    if (_richContentEditorBuilder != null) {
      // 键盘 Insets 改变后等待工具条完成布局，再校正编辑器底部锚点。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _refreshRichContentEditorLayout();
      });
    }
    final input = LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final colors = SemanticColorScheme.of(context);
        return Column(
          mainAxisSize:
              widget.edit == null ? MainAxisSize.max : MainAxisSize.min,
          children: [
            _buildInputWidget(colors),
            AnimatedContainer(
              // 表情与系统遮挡共同填满同一区域，按尺寸通知直接重排，不叠加第二份高度动画。
              // 更多面板仍保留独立展开动画，富文本覆盖层继续使用工具条实测锚点。
              duration: _showMorePanel
                  ? const Duration(milliseconds: 300)
                  : Duration.zero,
              curve: Curves.ease,
              clipBehavior: Clip.hardEdge,
              decoration: BoxDecoration(color: composerBackground),
              height: panelHeight,
              constraints: (showEmoji || _showMorePanel)
                  ? BoxConstraints(minHeight: panelHeight)
                  : null,
              child: showEmoji
                  ? ClipRect(
                      child: OverflowBox(
                        alignment: Alignment.topCenter,
                        minHeight: _activeKeyboardPanel?.height ?? 280,
                        maxHeight: _activeKeyboardPanel?.height ?? 280,
                        child: _buildComposerEmojiPicker(),
                      ),
                    )
                  : _showMorePanel
                      // 展开动画只改变裁剪高度，面板内容始终按目标高度布局。
                      ? OverflowBox(
                          alignment: Alignment.topCenter,
                          minHeight: panelHeight,
                          maxHeight: panelHeight,
                          child: _buildMorePanelContent(colors),
                        )
                      : Container(),
            ),
          ],
        );
      },
    );
    if (widget.sendMuted) {
      // 整条输入栏共用禁用态，包括没有独立禁用色的附件和语音入口。
      return Semantics(
        identifier: 'tim.input.muted',
        enabled: false,
        label: atomicLocale.muted,
        child: ExcludeFocus(
          child: AbsorbPointer(
            child: Opacity(
              opacity: 0.55,
              child: ColorFiltered(
                colorFilter: const ColorFilter.matrix(<double>[
                  // 三个颜色通道均取亮度，透明度仍沿用原子树。
                  0.2126, 0.7152, 0.0722, 0, 0,
                  0.2126, 0.7152, 0.0722, 0, 0,
                  0.2126, 0.7152, 0.0722, 0, 0,
                  0, 0, 0, 1, 0
                ]),
                child: input,
              ),
            ),
          ),
        ),
      );
    }
    // 未启用本机失败气泡的宿主继续使用原有离线禁用行为。
    return IgnorePointer(
        ignoring:
            widget.connectionUnavailable && widget.offlineAccountId == null,
        child: input);
  }

  /// 准备可独立挂载的表情面板，沿用当前输入区的发送方式。
  Future<bool> getEmojiPanelWidget() async {
    stickerWidget = _buildComposerEmojiPicker();
    return true;
  }

  /// 只在普通聊天输入面板装配图片分类，展开的编辑器继续负责自己的表情。
  Widget _buildComposerEmojiPicker() {
    final pack =
        _isRichContentEditorOpen ? null : widget.config.imageStickerPack;
    if (pack == null) return EmojiPicker(onEmojiClick: _onEmojiClicked);
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _textEditingController,
      builder: (_, value, __) => EmojiPicker(
        onEmojiClick: _onEmojiClicked,
        imageStickerPack: pack,
        onImageStickerClick: _canSendImageSticker
            ? (sticker) => unawaited(_sendImageSticker(sticker))
            : null,
        onDeleteClick: value.text.isEmpty ? null : _deleteEmojiPanelText,
        // iOS 切到表情时系统发送键不可见，改由默认表情页提交同一份草稿。
        onSendClick: _usesSystemKeyboardSend ? _sendFromInlineKeyboard : null,
        canSend: _usesSystemKeyboardSend &&
            !widget.readOnly &&
            (!widget.connectionUnavailable ||
                widget.offlineAccountId != null) &&
            _canSendInlineDraft,
      ),
    );
  }

  /// 表情面板和普通工具栏共用草稿校验，附件上传和发送期间保持相同的禁用状态。
  bool get _canSendInlineDraft =>
      !widget.sendMuted &&
      !_isSendingText &&
      (_inlineRichContentEnabled
          ? _canSubmitRichContentDraft(_buildInlineRichContentDraft())
          : _showSendButton);

  /// 回复复用普通输入区的正文与工具，在输入行内附加引用块。
  Widget _buildInputWidget(SemanticColorScheme colorsTheme) {
    final reply = _quotedMessage;
    return Container(
      color: context.appColors.chatComposerBackground,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 键盘已打开时保留原输入行的占位，避免编辑器覆盖时改变消息列表高度。
          Offstage(
            key: const Key('message_input_normal_input_offstage'),
            offstage: _isRichContentEditorOpen && !_keepNormalInputLayout,
            child: Container(
              padding: const EdgeInsets.all(8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildInputRow(colorsTheme, reply: reply),
                ],
              ),
            ),
          ),
          if (_inputMode != _InputMode.voice)
            KeyedSubtree(
              key: _sharedToolbarAnchorKey,
              child: _buildSharedToolbar(
                key: const Key('message_input_shared_toolbar'),
              ),
            ),
        ],
      ),
    );
  }

  /// 回复和普通发送复用同一行工具与正文入口。
  Widget _buildInputRow(SemanticColorScheme colorsTheme,
          {MessageInfo? reply}) =>
      Row(
        key: const Key('message_input_normal_input_row'),
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (widget.config.isShowAudioRecorder) ...[
            SizedBox(
              width: 36,
              height: 44,
              child: Semantics(
                identifier: 'tim.input.voice_mode',
                child: material.IconButton(
                  tooltip: _inputMode == _InputMode.voice ? '切换文字输入' : '切换语音输入',
                  onPressed: widget.sendMuted ? null : _toggleVoiceMode,
                  padding: EdgeInsets.zero,
                  icon: Icon(
                    _inputMode == _InputMode.voice
                        ? AppIcons.inputKeyboard
                        : AppIcons.speak,
                    size: 24,
                    color: colorsTheme.textColorPrimary,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
          ],
          Expanded(
            child: _inputMode == _InputMode.voice
                ? _buildHoldToTalkButton(colorsTheme)
                : _buildTextInputArea(colorsTheme, reply: reply),
          ),
        ],
      );

  /// 构建普通输入和展开编辑器共用同一状态与回调的工具条视图。
  Widget _buildSharedToolbar({required Key key}) {
    final richEditor = _richContentEditorKey.currentState;
    final edit = widget.edit;
    final toolbar = RichContentInputToolbar(
      key: key,
      switcherKey: const Key('message_input_toolbar_switcher'),
      // 覆盖层与底部工具条同时存在，使用不同前缀保持操作语义唯一。
      keyPrefix: key == const Key('rich_content_overlay_toolbar')
          ? 'rich_content_overlay_toolbar'
          : edit == null
              ? 'message_input_toolbar'
              : 'message.editToolbar',
      keyboardFocusGroup: richEditor?.keyboardFocusGroup ?? _keyboardFocusGroup,
      showFormatting: _isRichContentEditorOpen
          ? richEditor?.showFormatting ?? _showTextFormattingToolbar
          : _showTextFormattingToolbar,
      enabled: _isRichContentEditorOpen
          ? richEditor?.isTitleFocused != true
          : !_titleFocusNode.hasFocus,
      activeFormats: _isRichContentEditorOpen
          ? richEditor?.activeFormats ?? _activeInlineFormats
          : _activeInlineFormats,
      canSend: _isRichContentEditorOpen
          ? !widget.sendMuted &&
              !_isSendingText &&
              (richEditor?.canSend ?? _showSendButton)
          : _canSendInlineDraft,
      // 图标与提示都指向下一步可切换的输入方式，切换表情分类不改变图标。
      showKeyboard: _isEmojiPanelVisible,
      emojiTooltip: _isEmojiPanelVisible ? '显示键盘' : '表情',
      imageTooltip: _isRichContentEditorOpen ? '插入图片/视频' : atomicLocale.album,
      fileTooltip: _isRichContentEditorOpen ? '插入文件' : atomicLocale.file,
      sendTooltip: _isRichContentEditorOpen ? '发送富文本消息' : atomicLocale.send,
      onEmoji: _isRichContentEditorOpen
          ? () => _richContentEditorKey.currentState?.toggleEmojiPanel()
          : _toggleEmojiPanel,
      onMention: !_isGroupChat || !widget.config.enableMention
          ? null
          : _isRichContentEditorOpen
              ? () => _richContentEditorKey.currentState?.insertMention()
              : widget.config.mentionPicker == null
                  ? () => _insertPlainText('@')
                  : () => unawaited(
                      _pickInlineMentions(widget.config.mentionPicker!)),
      onVideo: !_isRichContentEditorOpen &&
              _allowCallActions &&
              widget.config.isShowVideoCall
          ? _selectCallType
          : null,
      onImage: _isRichContentEditorOpen || widget.config.isShowAlbum
          ? _onPickAlbum
          : null,
      // 文件按钮会独立发送消息，只在普通聊天的收起态提供，编辑已有文件仍走正文选区。
      onFile:
          edit == null && !_isRichContentEditorOpen && widget.config.isShowFile
              ? _onPickFile
              : null,
      // 展开编辑器与普通输入共用工具栏，独立消息不进入编辑器。
      onWindowShake: !_isRichContentEditorOpen &&
              widget.fixedReplyTarget == null &&
              !_isGroupChat &&
              widget.config.onWindowShake != null
          ? _sendWindowShake
          : null,
      moreOpen: _showMorePanel,
      // 普通群聊和临时引用可发送独立名片，固定回复及编辑已有消息时不提供。
      onPersonalCard: _isGroupChat &&
              edit == null &&
              !_isRichContentEditorOpen &&
              widget.fixedReplyTarget == null &&
              widget.config.onPersonalCard != null
          ? _openPersonalCard
          : null,
      // 详情页固定回复原消息。普通聊天临时引用时仍可打开会话的更多面板。
      onMore: !_isRichContentEditorOpen &&
              widget.fixedReplyTarget == null &&
              widget.config.isShowMore &&
              widget.config.morePanelBuilder != null
          ? _toggleMorePanel
          : null,
      onShowFormatting: _isRichContentEditorOpen
          ? () => _richContentEditorKey.currentState?.showFormattingToolbar()
          : _showInlineFormattingToolbar,
      onCloseFormatting: _isRichContentEditorOpen
          ? () => _richContentEditorKey.currentState?.closeFormattingToolbar()
          : _closeInlineFormattingToolbar,
      onToggleFormat: _isRichContentEditorOpen
          ? (marker) => _richContentEditorKey.currentState?.toggleFormat(marker)
          : _toggleInlineFormat,
      onSend: edit != null
          ? null
          : _isRichContentEditorOpen
              ? () => _richContentEditorKey.currentState?.send()
              : _usesSystemKeyboardSend
                  ? null
                  : _handleInputSend,
    );
    if (edit == null) return toolbar;
    final canSave = _isRichContentEditorOpen
        ? richEditor?.canSend == true
        : _canSendInlineDraft;
    // 展开时只有覆盖层的工具条可操作，底部锚点保留布局但不重复暴露语义。
    return ExcludeSemantics(
      excluding: _isRichContentEditorOpen &&
          key == const Key('message_input_shared_toolbar'),
      child: Row(children: [
        Expanded(child: toolbar),
        edit.actions(canSave ? _handleInputSend : null),
        const SizedBox(width: 10),
      ]),
    );
  }

  /// 独立提交抖一抖，保持当前草稿、引用和键盘状态。
  Future<void> _sendWindowShake() async {
    final send = widget.config.onWindowShake;
    if (send == null || widget.sendMuted || _windowShakeTask != null) return;
    // 连续抖动按每次成功投递计数，不能复用已完成的正文节流结果。
    try {
      _windowShakeTask = send();
      await _windowShakeTask;
    } finally {
      _windowShakeTask = null;
    }
  }

  /// 根据输入状态创建文本框，空闲时移除文本输入连接以便键盘及时收起。
  Widget _buildTextInputArea(SemanticColorScheme colorsTheme,
      {MessageInfo? reply}) {
    final showTitle =
        _titleController.text.trim().isNotEmpty || _titleFocusNode.hasFocus;
    if (widget.edit == null &&
        _inputMode == _InputMode.idle &&
        reply == null &&
        !showTitle) {
      return _buildIdleInputArea(colorsTheme);
    }
    final input = Container(
      constraints: const BoxConstraints(minHeight: 44),
      decoration: BoxDecoration(
        color: colorsTheme.bgColorOperate,
        borderRadius: BorderRadius.circular(8),
      ),
      // 已有标题在正文上方就地编辑，清空后保留输入位置直到用户移开光标。
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showTitle) _buildInlineTitle(colorsTheme),
          if (reply != null) _buildQuoteBlock(reply),
          _buildInputTextField(colorsTheme: colorsTheme),
        ],
      ),
    );
    // 框内留白与正文共用点击区域，拦住聊天页的收起手势，保留当前字段和选区。
    // 表情或更多面板打开时，留白仍由聊天页处理。
    return TextFieldTapRegion(
      groupId: _keyboardFocusGroup,
      enabled: _canUseInlineKeyboard,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: _canUseInlineKeyboard ? () {} : null,
        child: input,
      ),
    );
  }

  /// 编辑普通输入区的标题，沿用展开态的单行限制和整份草稿字节预算。
  Widget _buildInlineTitle(SemanticColorScheme colorsTheme) => Semantics(
        identifier:
            widget.edit == null ? 'tim.input.title' : 'tim.message.editTitle',
        label: '标题',
        child: ExtendedTextField(
          centerCaretOnTextLine: true,
          controller: _titleController,
          focusNode: _titleFocusNode,
          groupId: _keyboardFocusGroup,
          keyboardMode: _inlineKeyboardMode,
          textInputAction: TextInputAction.next,
          onEditingComplete: _textEditingFocusNode.requestFocus,
          onTap: () => _onInlineFieldTap(_titleFocusNode),
          // 标题变化也推进草稿版本，避免迟到加载或发送结果覆盖本次编辑。
          onChanged: (_) {
            _draftRevision++;
            _onTextChanged();
          },
          inputFormatters: richContentTitleInputFormatters((before, next) {
            final limited = limitRichContentInput(
                before,
                next,
                (title) =>
                    _buildInlineRichContentDraft(title: title).byteCount);
            if (limited != next) _scheduleTextLimitToast();
            return limited;
          }),
          style: FontScheme.body3Medium
              .copyWith(color: colorsTheme.textColorPrimary),
          decoration: InputDecoration(
            filled: false,
            isDense: true,
            hintText: '无标题',
            hintStyle: TextStyle(color: colorsTheme.textColorTertiary),
            border: InputBorder.none,
            // 标题和正文共用输入区背景，聚焦时覆盖主题的独立边框。
            focusedBorder: InputBorder.none,
            contentPadding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          ),
        ),
      );

  /// 展开和折叠时复用同一引用块，用户关闭时一并撤销本次自动添加的提及。
  Widget _buildQuoteBlock(MessageInfo reply) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
        child: QuotePreviewBar(
          quotedMessage: reply,
          onClose: clearQuotedMessage,
          compactReply: widget.replyConfig != null,
          summaryOverride:
              widget.replyConfig?.previewSummary?.call(context, reply),
        ),
      );

  /// 进入普通输入区的富文本模式，并在文本框创建后唤起键盘。
  void _showInlineFormattingToolbar() {
    setState(() {
      _inputMode = _InputMode.text;
      _showEmojiPanel = false;
      _showMorePanel = false;
      _showTextFormattingToolbar = true;
      _inlineRichContentEnabled = true;
    });
    // 空闲态会在本帧创建文本框，等待布局完成后再唤起键盘。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _textEditingFocusNode.requestFocus();
      }
    });
  }

  /// 对普通输入区的选区应用格式；只有光标时切换后续输入格式。
  void _toggleInlineFormat(String marker) {
    final controller = _textEditingController;
    final current = controller.value;
    if (current.selection.isValid && !current.selection.isCollapsed) {
      final result = toggleSelectedMarkdownFormat(current, marker,
          mentionEnds: controller.mentionEnds);
      // 先同步改写后的选区，再同时提交正文与提及坐标，保留本次按钮操作产生的格式。
      _lastObservedEditingValue =
          _lastObservedEditingValue.copyWith(selection: result.value.selection);
      controller.applySelectionFormat(result.value, result.mentionOffsets);
      _activeInlineFormats
        ..clear()
        ..addAll(richContentSelectionFormats(result.value,
            mentionEnds: controller.mentionEnds));
    } else {
      final value = exitActiveMarkdownFormats(current, _activeInlineFormats);
      // 结束原样式范围引起的光标移动不能覆盖用户刚选择的输入格式。
      _lastObservedEditingValue =
          _lastObservedEditingValue.copyWith(selection: value.selection);
      controller.value = value;
      if (!_activeInlineFormats.remove(marker))
        _activeInlineFormats.add(marker);
    }
    setState(() {});
    _textEditingFocusNode.requestFocus();
  }

  /// 退出格式栏并结束当前格式范围，避免隐藏状态继续影响后续输入。
  void _closeInlineFormattingToolbar() {
    final value = exitActiveMarkdownFormats(
      _textEditingController.value,
      _activeInlineFormats,
    );
    _lastObservedEditingValue =
        _lastObservedEditingValue.copyWith(selection: value.selection);
    _textEditingController.value = value;
    setState(() {
      _activeInlineFormats.clear();
      _showTextFormattingToolbar = false;
    });
  }

  void _insertPlainText(String value) {
    final current = _textEditingController.value;
    final selection = current.selection.isValid
        ? current.selection
        : TextSelection.collapsed(offset: current.text.length);
    _textEditingController.value = TextEditingValue(
      text: current.text.replaceRange(selection.start, selection.end, value),
      selection: TextSelection.collapsed(
        offset: selection.start + value.length,
      ),
    );
    setState(() => _inputMode = _InputMode.text);
    _textEditingFocusNode.requestFocus();
  }

  /// Toggle between voice mode and text input mode.
  /// From text/idle → voice: dismiss keyboard and panels.
  /// From voice → text: show keyboard.
  ///
  /// 在语音模式和文本输入模式之间切换。从文本/空闲 → 语音：收起键盘和面板。从语音 → 文本：显示键盘。
  void _toggleVoiceMode() {
    setState(() {
      if (_inputMode != _InputMode.voice) {
        // Switching to voice mode: hide keyboard and panels
        //
        // 切换到语音模式：隐藏键盘和面板
        _inputMode = _InputMode.voice;
        _focusedInlineField?.unfocus();
        _showEmojiPanel = false;
        _showMorePanel = false;
      } else {
        // Switching back to text mode: show keyboard
        //
        // 切回文本模式：显示键盘
        _inputMode = _InputMode.text;
        _textEditingFocusNode.requestFocus();
      }
    });
  }

  /// 保留正文焦点和选区，只切换平台键盘的可见性与同一区域的表情面板。
  void _toggleEmojiPanel() {
    if (_showEmojiPanel) {
      setState(() => _showEmojiPanel = false);
      _keyboardPanel!.showSystem(_textEditingFocusNode);
    } else {
      setState(() {
        _inputMode = _InputMode.text;
        _showEmojiPanel = true;
        _showMorePanel = false;
      });
      final keyboard = _keyboardPanel!;
      // 设计面板含分类栏，常规屏幕预留三行高度，小屏继续允许滚动。
      final stickerPanelHeight = widget.config.imageStickerPack == null
          ? null
          : math.max(
              keyboard.height,
              math.min(334.0, MediaQuery.sizeOf(context).height / 2),
            );
      keyboard.showEmoji(_textEditingFocusNode,
          previousHeight: stickerPanelHeight);
    }
  }

  /// 收起当前输入法或表情面板，保留文字和引用以便从选人页返回后继续编辑。
  void _toggleMorePanel() {
    if (_showMorePanel) {
      collapseAllPanels();
      return;
    }
    final focusedField = _focusedInlineField;
    _isSwitchingPanel = focusedField != null;
    focusedField?.unfocus();
    _keyboardPanel?.clear();
    setState(() {
      _showEmojiPanel = false;
      _showMorePanel = true;
      _morePanelPageIndex = 0;
    });
  }

  /// 构建与文本输入区同色的按住说话按钮。
  Widget _buildHoldToTalkButton(SemanticColorScheme colorsTheme) {
    return Semantics(
      identifier: 'chat.voice.hold',
      label: '按住说话',
      child: Listener(
        onPointerDown: _onStartRecording,
        onPointerUp: _onStopRecording,
        onPointerCancel: _onRecordingPointerCancel,
        onPointerMove: (PointerMoveEvent event) {
          _voicePreviewKey.currentState?.updatePointerPosition(event.position);
          _recordOverlayKey.currentState?.updatePointerPosition(event.position);
        },
        child: Container(
          height: 44,
          decoration: BoxDecoration(
            color: colorsTheme.bgColorOperate,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Center(
            child: Text(
              atomicLocale.holdToTalk,
              style: FontScheme.caption1Medium.copyWith(
                color: colorsTheme.textColorPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 构建空闲输入区；录音只由独立麦克风入口触发，避免与键盘焦点竞争。
  Widget _buildIdleInputArea(SemanticColorScheme colorsTheme) {
    return Semantics(
      identifier: 'tim.input.text',
      button: true,
      child: GestureDetector(
        onTap: () {
          setState(() {
            _showEmojiPanel = false;
            _showMorePanel = false;
            _inputMode = _InputMode.text;
          });
          // 文本框创建完成后再申请焦点，避免向已移除的输入连接发起键盘请求。
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              _textEditingFocusNode.requestFocus();
            }
          });
        },
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          decoration: BoxDecoration(
            color: colorsTheme.bgColorOperate,
            borderRadius: BorderRadius.circular(8),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _placeholder,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: FontScheme.caption1Regular.copyWith(
                    color: _chatInputHintColor(context),
                  ),
                ),
              ),
              _buildRichContentExpandButton(colorsTheme),
            ],
          ),
        ),
      ),
    );
  }

  /// iOS 普通正文使用系统键盘发送，底部工具条无需提供重复入口。
  bool get _usesSystemKeyboardSend =>
      widget.edit == null &&
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.iOS;

  /// 系统键盘与表情面板只提交普通草稿，丢弃展开编辑器接管焦点后迟到的发送动作。
  void _sendFromInlineKeyboard() {
    if (!_isRichContentEditorOpen) unawaited(_handleInputSend());
  }

  /// 文本、草稿和富文本入口在回复与普通发送时共用。
  Widget _buildInputTextField({
    required SemanticColorScheme colorsTheme,
  }) {
    return _MentionTextField(
      editingMessage: widget.edit != null,
      controller: _textEditingController,
      onCopy: (editor) => _writeClipboardSelection(editor, cut: false),
      onCut: (editor) => _writeClipboardSelection(editor, cut: true),
      onPaste: (editor) => _restoreCopiedMessage(editor: editor),
      onPlatformTextChanged: _onPlatformTextChanged,
      focusNode: _textEditingFocusNode,
      keyboardFocusGroup: _keyboardFocusGroup,
      keyboardMode: _inlineKeyboardMode,
      inputFormatter: _messageInputFormatter,
      inlineAttachments: _inlineRichContentAttachments,
      fileIconBuilder: widget.fileIconBuilder,
      videoPlayIcon: widget.config.videoPlayIcon,
      imageLoadingPlaceholder: widget.config.imageLoadingPlaceholder,
      videoLoadingPlaceholder: widget.config.videoLoadingPlaceholder,
      colorsTheme: colorsTheme,
      hintText: _placeholder,
      onKeyboardSend: _usesSystemKeyboardSend ? _sendFromInlineKeyboard : null,
      onExpand: _openRichContentEditor,
      onTap: () => _onInlineFieldTap(_textEditingFocusNode),
    );
  }

  /// 标题和正文共享表情面板的占位与返回过渡。
  ExtendedKeyboardMode get _inlineKeyboardMode => _showEmojiPanel
      ? ExtendedKeyboardMode.custom
      : _keyboardPanel?.returningToSystem == true
          ? ExtendedKeyboardMode.returningToSystem
          : ExtendedKeyboardMode.system;

  /// 点击目标字段时收起业务面板，系统键盘已显示时沿用该连接。
  void _onInlineFieldTap(FocusNode focus) {
    if (!_showEmojiPanel && !_showMorePanel && _inputMode == _InputMode.text) {
      return;
    }
    setState(() {
      _showEmojiPanel = false;
      _showMorePanel = false;
      _inputMode = _InputMode.text;
    });
    _keyboardPanel!.showSystem(focus);
  }

  Widget _buildRichContentExpandButton(SemanticColorScheme colorsTheme) {
    return Semantics(
      key: const Key('open_rich_content_editor'),
      container: true,
      identifier: 'tim.input.expand',
      label: '展开富文本编辑器',
      button: true,
      child: GestureDetector(
        onTap: _openRichContentEditor,
        child: SizedBox(
          width: 24,
          height: 22,
          child: Icon(
            AppIcons.expand1,
            size: 24,
            color: colorsTheme.textColorSecondary,
          ),
        ),
      ),
    );
  }

  /// 展开编辑器持有自身面板状态，普通输入区只读取它来安排共用键盘区域。
  bool get _isEmojiPanelVisible => _isRichContentEditorOpen
      ? _richContentEditorKey.currentState?.showEmojiPanel ?? _showEmojiPanel
      : _showEmojiPanel;

  /// 当前活动输入区的过渡几何，宿主不复制展开编辑器的键盘状态。
  InputKeyboardPanel? get _activeKeyboardPanel => _isRichContentEditorOpen
      ? _richContentEditorKey.currentState?.keyboardPanel ?? _keyboardPanel
      : _keyboardPanel;

  /// 更多面板按内容来源确定高度，键盘与系统遮挡共用同一区域。
  double _getBottomContainerHeight() {
    if (_showMorePanel) {
      return widget.config.morePanelBuilder != null ? 155 : 280;
    }
    final keyboard = _activeKeyboardPanel;
    return keyboard?.hasReservedSpace == true
        ? keyboard!.remainingHeight
        : _bottomPadding;
  }
}

/// 展示当前输入正文及展开入口，复用父输入区持有的控制器和焦点。
class _MentionTextField extends StatefulWidget {
  /// 父输入区持有的正文与提及范围，子组件只监听并修正选区。
  final MentionTextEditingController controller;

  /// 由父输入区释放，切换编辑模式时保持同一焦点身份。
  final FocusNode focusNode;

  /// 与普通标题输入共用连接交接范围，由父输入区持有。
  final ExtendedKeyboardFocusGroup keyboardFocusGroup;

  /// 表情面板仅抑制此输入框的系统键盘显示，不修改全局输入绑定。
  final ExtendedKeyboardMode keyboardMode;

  /// 当前宿主解析后的文字、占位和背景语义色。
  final SemanticColorScheme colorsTheme;

  /// 正文被点击时通知父输入区收起其他输入面板。
  final VoidCallback? onTap;

  /// iOS 普通正文的系统发送动作，由父输入区复用工具栏的校验和提交。
  final VoidCallback? onKeyboardSend;

  /// 当前会话的空输入提示，不作为实际正文保存。
  final String? hintText;

  /// 展开编辑器时交回父输入区保留当前草稿。
  final VoidCallback? onExpand;

  /// 输入选区的粘贴回调，应用外继续读取纯文本。
  final Future<void> Function(ExtendedEditableTextState) onPaste;

  /// 将原选区的正文和附件写入聊天剪贴板，保留草稿内容。
  final Future<void> Function(ExtendedEditableTextState) onCopy;

  /// 确认选区可恢复后交给父输入区删除原片段。
  final Future<void> Function(ExtendedEditableTextState) onCut;

  /// 对照键盘提交值和格式化结果，交给聊天页恢复复制的富文本。
  final void Function(TextEditingValue before, TextEditingValue submitted,
      TextEditingValue applied) onPlatformTextChanged;

  /// 父输入区按普通正文和富文本分别提供编辑约束。
  final TextInputFormatter? inputFormatter;

  /// 编辑态令牌对应的附件，用于按真实图片高度布局正文。
  final Map<int, RichContentDraftAttachmentBlock> inlineAttachments;

  /// 普通输入和展开正文共用的文件类型图标。
  final ChatFileIconBuilder? fileIconBuilder;

  /// 与展开编辑器共用的宿主播放图标。
  final ImageProvider? videoPlayIcon;

  /// 普通输入区与展开编辑器共用的图片加载占位图。
  final ImageProvider? imageLoadingPlaceholder;

  /// 普通输入区与展开编辑器共用的视频加载占位图。
  final ImageProvider? videoLoadingPlaceholder;

  /// 普通草稿与编辑框同时挂载时，保留编辑正文和展开操作原有的独立语义标识。
  final bool editingMessage;

  const _MentionTextField({
    required this.editingMessage,
    required this.controller,
    required this.onCopy,
    required this.onCut,
    required this.onPaste,
    required this.onPlatformTextChanged,
    required this.focusNode,
    required this.keyboardFocusGroup,
    this.keyboardMode = ExtendedKeyboardMode.system,
    required this.colorsTheme,
    this.onTap,
    this.onKeyboardSend,
    this.hintText,
    this.onExpand,
    this.inputFormatter,
    this.inlineAttachments = const {},
    this.fileIconBuilder,
    this.videoPlayIcon,
    this.imageLoadingPlaceholder,
    this.videoLoadingPlaceholder,
  });

  @override
  State<_MentionTextField> createState() => _MentionTextFieldState();
}

/// 将提及选区修正为完整边界，并让正文在固定最大高度内独立滚动。
class _MentionTextFieldState extends State<_MentionTextField> {
  bool _isAdjustingSelection = false;

  /// 正文与右侧滚动条共用滚动位置，随当前输入组件创建和释放。
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onSelectionChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onSelectionChanged);
    _scrollController.dispose();
    super.dispose();
  }

  void _onSelectionChanged() {
    if (_isAdjustingSelection) return;

    final selection = widget.controller.selection;
    if (!selection.isValid) return;

    final selStart = selection.start;
    final selEnd = selection.end;

    // Check if cursor is inside a mention
    //
    // 检查光标是否在提及内容内
    if (selStart == selEnd) {
      // Single cursor
      //
      // 单一光标
      final mention = widget.controller.getMentionContaining(selStart);
      if (mention != null) {
        // Jump to nearest boundary
        //
        // 跳到最近的边界
        final anchorPos = widget.controller.getAnchorPosition(
          mention,
          selStart,
        );

        // Only adjust if cursor is actually inside the mention (not at boundary)
        //
        // 只有当光标确实在提及内容内（而不是在边界）时才调整
        if (selStart != anchorPos) {
          _isAdjustingSelection = true;
          // Use microtask to ensure adjustment happens immediately but after current event
          //
          // 使用微任务确保调整立即发生，但在当前事件之后
          Future.microtask(() {
            if (mounted) {
              widget.controller.selection = TextSelection.collapsed(
                offset: anchorPos,
              );
            }
            _isAdjustingSelection = false;
          });
        }
      }
    } else {
      // Selection range - expand to include full mentions
      //
      // 选择范围 - 扩展以包含完整的提及内容
      int newStart = selStart;
      int newEnd = selEnd;
      bool needsUpdate = false;

      for (final mention in widget.controller.mentionList) {
        // If selection starts inside a mention, extend to mention start
        if (selStart > mention.startIndex && selStart < mention.endIndex) {
          newStart = mention.startIndex;
          needsUpdate = true;
        }
        // If selection ends inside a mention, extend to mention end
        if (selEnd > mention.startIndex && selEnd < mention.endIndex) {
          newEnd = mention.endIndex;
          needsUpdate = true;
        }
      }

      if (needsUpdate) {
        _isAdjustingSelection = true;
        Future.microtask(() {
          if (mounted) {
            widget.controller.selection = TextSelection(
              baseOffset: newStart,
              extentOffset: newEnd,
            );
          }
          _isAdjustingSelection = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final style = FontScheme.caption1Regular.copyWith(
          color: widget.colorsTheme.textColorPrimary,
          height: 1.5,
        );
        // 普通文字三行以外内部滚动，图文草稿保留独立的媒体展示空间。
        final maxImageWidth = constraints.maxWidth;
        final lineHeight = TextPainter(
          text: TextSpan(text: ' ', style: style),
          textDirection: Directionality.of(context),
        ).preferredLineHeight;
        final maxInputHeight =
            lineHeight * (widget.inlineAttachments.isEmpty ? 3 : 5) + 20;
        // 展开按钮独立于文本滚动区，输入内容只由 ExtendedTextField 自身滚动。
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxInputHeight),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                // 上下留白放在轨道外侧，确保轨道长度与正文滚动视口完全一致。
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: ClipRect(
                    child: Semantics(
                      identifier: widget.editingMessage
                          ? 'tim.message.editScrollbar'
                          : 'tim.input.scrollbar',
                      container: true,
                      explicitChildNodes: true,
                      child: RawScrollbar(
                        key: const Key('message_input_scrollbar'),
                        controller: _scrollController,
                        thumbColor: widget.colorsTheme.textColorTertiary,
                        thickness: 3,
                        radius: const Radius.circular(2),
                        scrollbarOrientation: ScrollbarOrientation.right,
                        interactive: true,
                        child: Semantics(
                          identifier: widget.editingMessage
                              ? 'tim.message.editInput'
                              : 'tim.input.text',
                          child: ExtendedTextField(
                            key: const Key('message_input_text_field'),
                            centerCaretOnTextLine: true,
                            onTap: widget.onTap,
                            focusNode: widget.focusNode,
                            textInputAction: widget.onKeyboardSend == null
                                ? null
                                : TextInputAction.send,
                            // 接管编辑完成动作，保留焦点和候选词状态供统一发送入口判断。
                            onEditingComplete: widget.onKeyboardSend,
                            groupId: widget.keyboardFocusGroup,
                            keyboardMode: widget.keyboardMode,
                            controller: widget.controller,
                            onPlatformTextChanged: widget.onPlatformTextChanged,
                            extendedContextMenuBuilder: (context, editor) =>
                                buildMessageClipboardMenu(
                              context,
                              editor,
                              () => widget.onPaste(editor),
                              onCopy: () => widget.onCopy(editor),
                              onCut: () => widget.onCut(editor),
                            ),
                            scrollController: _scrollController,
                            minLines: 1,
                            // 媒体段落由外层限高，避免图片撑大输入框。
                            maxLines:
                                widget.inlineAttachments.isEmpty ? 3 : null,
                            inputFormatters: [
                              if (widget.inputFormatter != null)
                                widget.inputFormatter!,
                            ],
                            style: style,
                            // 与展开编辑器一致，让图片参与真实行高而不被固定 strut 上移。
                            strutStyle: StrutStyle.disabled,
                            cursorHeight: richContentAttachmentCursorHeight(
                              context: context,
                              controller: widget.controller,
                              attachments: widget.inlineAttachments,
                              maxImageWidth: maxImageWidth,
                              textStyle: style,
                            ),
                            decoration: InputDecoration(
                              // 背景与圆角由父输入框承载，避免主题填充覆盖圆角。
                              filled: false,
                              isDense: true,
                              hintText: widget.hintText,
                              hintMaxLines: 1,
                              hintStyle: FontScheme.caption1Regular.copyWith(
                                color: _chatInputHintColor(context),
                                height: 1.5,
                              ),
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              disabledBorder: InputBorder.none,
                              contentPadding:
                                  const EdgeInsets.symmetric(horizontal: 12),
                            ),
                            specialTextSpanBuilder:
                                RichContentAttachmentSpanBuilder(
                              videoPlayIcon: widget.videoPlayIcon,
                              imageLoadingPlaceholder:
                                  widget.imageLoadingPlaceholder,
                              videoLoadingPlaceholder:
                                  widget.videoLoadingPlaceholder,
                              fileIconBuilder: widget.fileIconBuilder,
                              attachments: widget.inlineAttachments,
                              mentionRanges: widget.controller.mentionEnds,
                              maxImageWidth: maxImageWidth,
                              devicePixelRatio:
                                  MediaQuery.devicePixelRatioOf(context),
                              colorScheme: widget.colorsTheme,
                              onTapUrl: (_) {},
                              mapMarkdownMarkers: true,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (widget.onExpand != null)
                SizedBox(
                  width: 44,
                  height: 44,
                  child: Semantics(
                    identifier: widget.editingMessage
                        ? 'tim.message.editExpand'
                        : 'tim.input.expand',
                    container: true,
                    child: material.IconButton(
                      key: const Key('open_rich_content_editor'),
                      tooltip: '展开富文本编辑器',
                      onPressed: widget.onExpand,
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        AppIcons.expand1,
                        size: 24,
                        color: widget.colorsTheme.textColorSecondary,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Data model for a "more" panel grid item
///
/// “更多”面板网格项的数据模型
class _MorePanelItem {
  final String icon;
  final String title;
  final VoidCallback onTap;

  const _MorePanelItem({
    required this.icon,
    required this.title,
    required this.onTap,
  });
}

// MARK: - AlbumPickerMediaSendListener Implementation
//
// MARK: - AlbumPickerMediaSendListener 实现

/// 将相册的导出结果转交当前输入框的统一消息发送流程。
class _AlbumPickerMediaSendListenerImpl
    implements AlbumPickerMediaSendListener {
  final MessageInputState _state;

  _AlbumPickerMediaSendListenerImpl(this._state);

  @override
  void onSendMessage(MessageInfo messageInfo,
      {MessageInfo? albumUploadPlaceholder,
      VoidCallback? onFileFallback,
      bool submittedOffline = false}) {
    // 详情已退出时，导出回调不能读取销毁的输入框或把附件转交给普通聊天。
    if (!_state.mounted) {
      if (albumUploadPlaceholder != null) {
        _state._removePlaceholderMessage(albumUploadPlaceholder);
      }
      return;
    }
    _state
        ._sendMessage(
      messageInfo,
      albumUploadPlaceholder: albumUploadPlaceholder,
      onAlbumFileFallback: onFileFallback,
      submittedOffline: submittedOffline,
    )
        .then((result) {
      if (!result.isSuccess) {
        debugPrint(
          "AlbumPicker onSendMessage failed: ${result.errorCode}, ${result.errorMessage}",
        );
      }
    });
  }

  @override
  void onSendPlaceholderMessage(MessageInfo placeholder) {
    if (_state.mounted) _state._sendPlaceholderMessage(placeholder);
  }

  @override
  void onRemovePlaceholderMessage(MessageInfo placeholder) {
    _state._removePlaceholderMessage(placeholder);
  }

  @override
  void onMediaPreparationFailed() {
    if (_state.mounted) {
      Toast.error(_state.context, _state.atomicLocale.sendMessageFail);
    }
  }
}

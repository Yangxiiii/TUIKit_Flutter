import '../mention/mention_text_editing_controller.dart';
import '../rich_content_album_picker.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui show ParagraphBuilder;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../emoji_picker/emoji_manager.dart';
import '../../emoji_picker/emoji_picker.dart';
import '../message_clipboard.dart';
import 'message_clipboard_menu.dart';
import '../input_keyboard_panel.dart';
import '../../message_list/widgets/chat_media_placeholder.dart';
import 'package:app_ui/app_ui.dart'
    show AppIcons, AppColorBuildContext, AppToast;
import 'package:tencent_chat_uikit/src/file_picker/file_picker.dart';
import 'package:tencent_chat_uikit/src/message_input/chat_media_sender.dart';
import 'package:tencent_chat_uikit/src/message_input/message_input_config.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_draft.dart';
import '../rich_message_edit.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_selection_format.dart';
import 'package:tencent_chat_uikit/src/message_input/src/chat_special_text_span_builder.dart';
import 'package:tencent_chat_uikit/src/message_input/utils/image_size_reader.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/file_message_widget.dart'
    show ChatFileCard;
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/rich_content_video_preview.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/rich_video_frame_image.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text_field/extended_text_field.dart';
import 'package:tuikit_atomic_x/album_picker/album_picker.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart'
    hide IconButton;

const _editorBodyTopPadding = 12.0;
const _editorBodyBottomPadding = 20.0;

/// 媒体与相邻正文或媒体之间的间隔，单位为逻辑像素。
const _editorImageVerticalMargin = 8.0;

/// 在显示物理像素上保留清晰度余量，不改变媒体的逻辑展示尺寸。
const _editorMediaDecodeScale = 1.5;

/// 按当前行内最高图片或视频封面计算光标高度，普通文字行返回 null。
double? richContentAttachmentCursorHeight({
  required BuildContext context,
  required TextEditingController controller,
  required Map<int, RichContentDraftAttachmentBlock> attachments,
  required double maxImageWidth,
  required TextStyle textStyle,
}) {
  if (attachments.isEmpty) return null;
  final text = controller.text;
  final selection = controller.selection;
  if (!selection.isValid || !selection.isCollapsed) return null;
  final caret = selection.extentOffset.clamp(0, text.length);
  final lineStart = caret == 0 ? 0 : text.lastIndexOf('\n', caret - 1) + 1;
  final separator = text.indexOf('\n', caret);
  final lineEnd = separator < 0 ? text.length : separator;
  final line = text.substring(lineStart, lineEnd);
  double? imageLineHeight;
  for (final match in richContentAttachmentTokenPattern.allMatches(line)) {
    final block = attachments[int.parse(match.group(1)!)];
    if (block == null || !block.attachment.isInlineMedia) continue;
    final height = richContentEditorImageSize(
      block.attachment,
      maxImageWidth,
    ).height;
    if (imageLineHeight == null || height > imageLineHeight) {
      imageLineHeight = height;
    }
  }
  if (imageLineHeight == null) return null;
  final textLineHeight = TextPainter(
    text: TextSpan(text: ' ', style: textStyle),
    textDirection: Directionality.of(context),
  ).preferredLineHeight;
  return imageLineHeight > textLineHeight ? imageLineHeight : textLineHeight;
}

/// 富文本编辑器关闭时返回的草稿和发送结果。
final class RichContentEditorResult {
  /// 关闭时的最新草稿。
  final RichContentDraft draft;

  /// 是否已经成功发送；成功时调用方应清空普通输入框草稿。
  final bool sent;

  const RichContentEditorResult({required this.draft, required this.sent});
}

/// 将编辑器绘制在普通输入区之上，并让共享工具条保持在编辑器之上。
final class RichContentEditorOverlayLayout extends StatelessWidget {
  /// 编辑器区域从页面顶部延伸到共享工具条上沿。
  final double editorBottom;

  /// 共享工具条在根 Overlay 中的位置和尺寸。
  final Rect toolbarRect;

  /// 包含遮罩和上升动画的编辑器。
  final Widget editor;

  /// 与普通输入区共用状态和回调的顶层工具条视图。
  final Widget toolbar;

  const RichContentEditorOverlayLayout({
    super.key,
    required this.editorBottom,
    required this.toolbarRect,
    required this.editor,
    required this.toolbar,
  });

  @override
  Widget build(BuildContext context) {
    return BlockSemantics(
      child: Stack(
        children: [
          // 编辑器和遮罩覆盖聊天窗口，底层聊天控件退出无障碍树。
          Positioned(
            key: const Key('rich_content_editor_layer'),
            top: 0,
            left: 0,
            right: 0,
            height: editorBottom,
            child: editor,
          ),
          // 工具条单独绘制在编辑器上方，不参与面板的位移动画。
          Positioned.fromRect(
            key: const Key('rich_content_toolbar_layer'),
            rect: toolbarRect,
            child: toolbar,
          ),
        ],
      ),
    );
  }
}

/// 为普通输入和展开编辑器提供同一套快捷操作与文字格式工具条。
final class RichContentInputToolbar extends StatelessWidget {
  /// 工具条切换动画的稳定身份，普通输入与展开态分别持有。
  final Key _switcherKey;

  /// 当前工具条的键与无障碍标识前缀。
  final String _keyPrefix;

  /// 与当前编辑器的标题和正文共用，避免置灰发送按钮被判定为输入区外。
  final ExtendedKeyboardFocusGroup _keyboardFocusGroup;

  /// 为真时展示格式操作，为假时展示当前输入模式支持的快捷操作。
  final bool _showFormatting;

  /// 当前草稿已启用的格式标记，组件不维护第二份格式状态。
  final Set<String> _activeFormats;

  /// 调用方已校验内容上限及发送状态，禁用时不触发发送回调。
  final bool _canSend;

  /// 标题聚焦时禁用正文工具，发送仍独立校验整份草稿。
  final bool _enabled;

  /// 由调用方决定表情入口是否显示键盘字形，与切换动作分别控制。
  final bool _showKeyboard;

  final String _emojiTooltip;
  final String _imageTooltip;
  final String _fileTooltip;
  final String _sendTooltip;
  final VoidCallback? _onEmoji;
  final VoidCallback? _onMention;
  final VoidCallback? _onVideo;
  final VoidCallback? _onImage;
  final VoidCallback? _onFile;

  /// 抖一抖只在普通单聊快捷栏中紧跟文字格式。
  final VoidCallback? _onWindowShake;

  /// 普通群聊在发送按钮前直接打开名片选人页。
  final VoidCallback? _onPersonalCard;

  /// 普通输入区提供的更多动作，展开编辑器不持有该面板。
  final VoidCallback? _onMore;

  /// 更多面板展开时显示关闭字形及主色。
  final bool _moreOpen;

  final VoidCallback _onShowFormatting;
  final VoidCallback _onCloseFormatting;
  final ValueChanged<String> _onToggleFormat;

  /// 为空时由输入区提供发送入口，工具条省略按钮和对应占位。
  final VoidCallback? _onSend;

  /// 根据调用方的编辑状态构建统一工具条，事件仍由各自输入区处理。
  const RichContentInputToolbar({
    super.key,
    required Key switcherKey,
    required String keyPrefix,
    required ExtendedKeyboardFocusGroup keyboardFocusGroup,
    required bool showFormatting,
    required Set<String> activeFormats,
    required bool canSend,
    bool enabled = true,
    bool showKeyboard = false,
    required String emojiTooltip,
    required String imageTooltip,
    required String fileTooltip,
    required String sendTooltip,
    required VoidCallback? onEmoji,
    required VoidCallback? onMention,
    required VoidCallback? onVideo,
    required VoidCallback? onImage,
    required VoidCallback? onFile,
    VoidCallback? onWindowShake,
    VoidCallback? onPersonalCard,
    VoidCallback? onMore,
    bool moreOpen = false,
    required VoidCallback onShowFormatting,
    required VoidCallback onCloseFormatting,
    required ValueChanged<String> onToggleFormat,
    required VoidCallback? onSend,
  })  : _switcherKey = switcherKey,
        _keyPrefix = keyPrefix,
        _keyboardFocusGroup = keyboardFocusGroup,
        _showFormatting = showFormatting,
        _activeFormats = activeFormats,
        _canSend = canSend,
        _enabled = enabled,
        _showKeyboard = showKeyboard,
        _emojiTooltip = emojiTooltip,
        _imageTooltip = imageTooltip,
        _fileTooltip = fileTooltip,
        _sendTooltip = sendTooltip,
        _onEmoji = onEmoji,
        _onMention = onMention,
        _onVideo = onVideo,
        _onImage = onImage,
        _onFile = onFile,
        _onWindowShake = onWindowShake,
        _onPersonalCard = onPersonalCard,
        _onMore = onMore,
        _moreOpen = moreOpen,
        _onShowFormatting = onShowFormatting,
        _onCloseFormatting = onCloseFormatting,
        _onToggleFormat = onToggleFormat,
        _onSend = onSend;

  @override
  Widget build(BuildContext context) {
    final colors = SemanticColorScheme.of(context);
    return ClipRect(
      child: AnimatedSwitcher(
        key: _switcherKey,
        duration: const Duration(milliseconds: 180),
        reverseDuration: const Duration(milliseconds: 180),
        transitionBuilder: (child, animation) {
          final isFormatting =
              child.key == ValueKey('${_keyPrefix}_formatting');
          // 切换动画的旧工具条仍在绘制，但不能保留可操作的重复语义入口。
          return ExcludeSemantics(
            excluding: child.key !=
                ValueKey(
                  _showFormatting
                      ? '${_keyPrefix}_formatting'
                      : '${_keyPrefix}_main',
                ),
            child: SlideTransition(
              position: Tween<Offset>(
                begin: Offset(0, isFormatting ? 1 : -1),
                end: Offset.zero,
              ).animate(animation),
              child: child,
            ),
          );
        },
        child: KeyedSubtree(
          key: ValueKey(
            _showFormatting ? '${_keyPrefix}_formatting' : '${_keyPrefix}_main',
          ),
          child: _showFormatting
              ? _buildFormattingToolbar(colors)
              : _buildMainToolbar(colors),
        ),
      ),
    );
  }

  /// 快捷操作由调用方的回调决定，展开态不为不支持的操作预留位置。
  Widget _buildMainToolbar(SemanticColorScheme colors) => _buildActionRow(
        [
          // 入口身份在表情和系统键盘之间保持稳定，提示对应当前操作。
          MergeSemantics(
            child: Semantics(
              identifier: 'tim.$_keyPrefix.emoji',
              child: _iconButton(
                  _showKeyboard ? AppIcons.inputKeyboard : AppIcons.emoji,
                  _emojiTooltip,
                  _onEmoji,
                  colors),
            ),
          ),
          if (_onMention != null)
            MergeSemantics(
              child: Semantics(
                identifier: 'tim.$_keyPrefix.mention',
                child: _iconButton(AppIcons.a, '提及成员', _onMention, colors),
              ),
            ),
          if (_onVideo != null)
            MergeSemantics(
              child: Semantics(
                identifier: 'tim.$_keyPrefix.call',
                child: _iconButton(
                    AppIcons.startVideoConference, '视频通话', _onVideo, colors),
              ),
            ),
          if (_onImage != null)
            MergeSemantics(
              child: Semantics(
                identifier: 'tim.$_keyPrefix.album',
                child: _iconButton(
                    AppIcons.photo, _imageTooltip, _onImage, colors),
              ),
            ),
          // 群聊按相册、文字格式、文件、名片排列，其他输入场景保留原顺序。
          if (_onPersonalCard != null)
            _formatButton(
                AppIcons.format, '文字格式', 'show', _onShowFormatting, colors),
          if (_onFile != null)
            MergeSemantics(
              child: Semantics(
                identifier: 'tim.$_keyPrefix.file',
                child:
                    _iconButton(AppIcons.flile, _fileTooltip, _onFile, colors),
              ),
            ),
          if (_onPersonalCard == null)
            _formatButton(
                AppIcons.format, '文字格式', 'show', _onShowFormatting, colors),
          if (_onWindowShake != null)
            MergeSemantics(
              child: Semantics(
                identifier: 'tim.$_keyPrefix.shake',
                child:
                    _iconButton(AppIcons.shake, '抖一抖', _onWindowShake, colors),
              ),
            ),
          if (_onPersonalCard != null)
            MergeSemantics(
              child: Semantics(
                identifier: 'tim.$_keyPrefix.personalCard',
                child: _iconButton(
                    AppIcons.myCard, '个人名片', _onPersonalCard, colors),
              ),
            )
          else if (_onMore != null)
            Semantics(
              identifier: 'tim.$_keyPrefix.more',
              child: _iconButton(
                _moreOpen ? AppIcons.circleX : AppIcons.circleAdd,
                _moreOpen ? '关闭更多' : '更多',
                _onMore,
                colors,
                highlight: _moreOpen,
              ),
            ),
        ],
        _buildSendButton(colors, _sendTooltip),
      );

  /// 格式切换只改变工具条内容，发送仍使用同一个字形和可用状态。
  Widget _buildFormattingToolbar(SemanticColorScheme colors) => _buildActionRow(
        [
          _formatButton(
              AppIcons.expand, '关闭文字格式', 'close', _onCloseFormatting, colors),
          for (final format in [
            (AppIcons.bold, '粗体', '**', 'bold'),
            (AppIcons.strikethrough, '删除线', '~~', 'strikethrough'),
            (AppIcons.tilt, '斜体', '*', 'italic'),
            (AppIcons.underline, '下划线', '~', 'underline'),
          ])
            _formatButton(format.$1, format.$2, format.$4,
                () => _onToggleFormat(format.$3), colors,
                selected: _activeFormats.contains(format.$3)),
        ],
        _buildSendButton(colors, '发送富文本消息'),
      );

  /// 格式操作属于输入区，鼠标按下时也要保留正文焦点和选区。
  Widget _formatButton(
    IconData icon,
    String tooltip,
    String action,
    VoidCallback onPressed,
    SemanticColorScheme colors, {
    bool selected = false,
  }) =>
      TextFieldTapRegion(
        child: MergeSemantics(
          child: Semantics(
            identifier: 'tim.$_keyPrefix.format.$action',
            child: _iconButton(icon, tooltip, onPressed, colors,
                selected: selected),
          ),
        ),
      );

  /// 普通群聊均分按钮间距，其余场景沿用原有的发送区和工具间距。
  Widget _buildActionRow(List<Widget> actions, Widget? send) => SizedBox(
        height: 44,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: LayoutBuilder(builder: (context, constraints) {
            // 发送也参与等距排列，窄屏缩小点击区宽度，避免末项被挤出屏幕。
            if (_onPersonalCard != null && !_showFormatting) {
              final buttons = [...actions, if (send != null) send];
              final width =
                  (constraints.maxWidth / buttons.length).clamp(0.0, 44.0);
              return Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  for (final button in buttons)
                    SizedBox(width: width, child: button),
                ],
              );
            }
            // 窄屏只收缩操作触控区，避免七个入口与发送间隔挤出可用宽度。
            // 更多占用原空白区，群聊 390 宽度仍能容纳八个 44 宽触控区。
            final sendGap = _onMore == null ? 34.0 : 2.0;
            final sendSpace = send == null ? 0.0 : 44.0 + sendGap;
            final actionWidth =
                ((constraints.maxWidth - sendSpace) / actions.length)
                    .clamp(0.0, 44.0);
            return Row(
              children: [
                // 快捷栏将剩余空间留在末尾，隐藏入口时后续按钮会自动前移。
                Expanded(
                  child: Row(
                    mainAxisAlignment: _showFormatting
                        ? MainAxisAlignment.spaceBetween
                        : MainAxisAlignment.start,
                    children: [
                      for (final action in actions)
                        SizedBox(width: actionWidth, child: action),
                    ],
                  ),
                ),
                if (send != null) ...[SizedBox(width: sendGap), send],
              ],
            );
          }),
        ),
      );

  /// 构建调用方提供的发送入口，置灰时保留输入焦点和禁用语义。
  Widget? _buildSendButton(SemanticColorScheme colors, String tooltip) {
    final send = _onSend;
    if (send == null) return null;
    final onPressed = _canSend ? send : null;
    final disabled = onPressed == null;
    // 置灰时将按钮纳入输入区，并拦住聊天页用于收起键盘的外层点按。
    return TextFieldTapRegion(
      groupId: _keyboardFocusGroup,
      enabled: disabled,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: disabled ? () {} : null,
        child: MergeSemantics(
          child: Semantics(
            identifier: 'tim.$_keyPrefix.send',
            child: _iconButton(AppIcons.send1, tooltip, onPressed, colors,
                highlight: true, isSend: true),
          ),
        ),
      ),
    );
  }

  Widget _iconButton(
    IconData icon,
    String tooltip,
    VoidCallback? onPressed,
    SemanticColorScheme colors, {
    bool highlight = false,
    bool selected = false,
    bool isSend = false,
  }) {
    final action = _enabled || isSend ? onPressed : null;
    return SizedBox(
      width: 44,
      height: 44,
      child: IconButton(
        tooltip: tooltip,
        onPressed: action,
        isSelected: _enabled && selected,
        constraints: const BoxConstraints.tightFor(width: 44, height: 44),
        padding: EdgeInsets.zero,
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          backgroundColor: _enabled && selected
              ? colors.buttonColorPrimaryDefault.withValues(alpha: 0.12)
              : null,
        ),
        icon: Icon(
          icon,
          size: 24,
          color: action == null
              ? colors.textColorTertiary
              : highlight || selected
                  ? colors.buttonColorPrimaryDefault
                  : colors.textColorPrimary,
        ),
      ),
    );
  }
}

/// 按 MasterGo 展开态展示标题、有序正文块和格式工具栏。
final class RichContentEditorSheet extends StatefulWidget {
  /// 当前会话名称，用于正文空态提示。
  final String conversationName;

  /// 详情页提供完整的正文提示，仅首段为空时显示。
  final String? placeholder;

  /// 上次收起时保存的富文本草稿。
  final RichContentDraft initialDraft;

  /// 宿主是否能在提交后上传本地附件，已有远端地址的草稿不依赖此能力。
  final bool canUploadAttachments;

  /// 已准备的本地附件在离线时也能交给输入栏创建失败气泡。
  final bool Function()? canSubmitOffline;

  /// 保留宿主原有播放图标配置入口；展开和普通编辑态均使用视频时长角标。
  final ImageProvider? videoPlayIcon;

  /// 图片导出或首帧解码期间展示的宿主占位图。
  final ImageProvider? imageLoadingPlaceholder;

  /// 视频导出或首帧封面解码期间展示的宿主占位图。
  final ImageProvider? videoLoadingPlaceholder;

  /// 远端文件预览与聊天气泡共用的类型图标。
  final ChatFileIconBuilder? fileIconBuilder;

  /// 原地编辑的本地文件和远端文件一样保留在行内，收起时不拆分正文与提及。
  final bool editingMessage;

  /// 普通发送接管草稿后返回成功；原地编辑由宿主直接结束整个编辑会话。
  final Future<bool> Function(RichContentDraft draft) onSend;

  /// 群聊宿主选择真实成员；未提供时按普通字符插入 @。
  final ChatMentionPicker? mentionPicker;

  /// 关闭时把最新草稿和发送结果交回输入区。
  final ValueChanged<RichContentEditorResult>? onClose;

  /// 编辑状态变化时通知外部共享工具条刷新。
  final VoidCallback? onToolbarChanged;

  /// 编辑内容变化时把完整草稿交给输入区执行防抖持久化。
  final ValueChanged<RichContentDraft>? onDraftChanged;

  /// 聊天宿主可复用其回复或普通输入的超限提示。
  final VoidCallback? onInputLimit;

  /// 与普通输入框同款的引用块，在标题与富文本正文之间展示。
  final Widget? quotePreview;

  /// 媒体处理结果交给宿主合并，编辑器收起或重开后仍只能替换原占位。
  final void Function(RichContentDraftAttachmentBlock original,
      RichContentDraftAttachmentBlock result)? onMediaPrepared;

  /// 是否在编辑器内嵌工具条；生产聊天页使用外部共享工具条。
  final bool showToolbar;

  /// 打开前共享工具条是否已切换到 Markdown 格式模式。
  final bool initialShowFormatting;

  /// 打开前共享工具条已选中的 Markdown 标记。
  final Set<String> initialActiveFormats;

  /// 从普通输入展开时沿用表情模式，避免正文首次聚焦触发系统键盘。
  final bool initialShowEmojiPanel;

  /// 上一个编辑区的键盘高度，单位为逻辑像素；未提供时使用当前系统遮挡或默认值。
  final double? initialKeyboardHeight;

  /// 普通输入区扁平原文中的UTF-16选区，附件按编辑态令牌长度计算。
  final TextSelection? initialSelection;

  /// iOS 已显示系统键盘时提供旧输入焦点，供正文挂载后接管连接。
  final FocusNode? initialFocusSource;

  /// iOS 键盘收起时，先完成面板入场，再自动聚焦正文。
  final bool focusAfterEntrance;

  /// 底层聊天布局保持原位时，收起沿用面板位移和遮罩动画。
  final bool animateClose;

  const RichContentEditorSheet({
    super.key,
    required this.conversationName,
    this.placeholder,
    required this.initialDraft,
    this.editingMessage = false,
    required this.onSend,
    this.mentionPicker,
    this.canUploadAttachments = false,
    this.canSubmitOffline,
    this.videoPlayIcon,
    this.imageLoadingPlaceholder,
    this.videoLoadingPlaceholder,
    this.fileIconBuilder,
    this.onClose,
    this.onToolbarChanged,
    this.onDraftChanged,
    this.onInputLimit,
    this.quotePreview,
    this.onMediaPrepared,
    this.showToolbar = true,
    this.initialShowFormatting = false,
    this.initialActiveFormats = const {},
    this.initialShowEmojiPanel = false,
    this.initialKeyboardHeight,
    this.initialSelection,
    this.initialFocusSource,
    this.focusAfterEntrance = false,
    this.animateClose = false,
  });

  @override
  State<RichContentEditorSheet> createState() => RichContentEditorSheetState();
}

/// 管理编辑器的正文、焦点、表情键盘与本地媒体占位，由宿主处理上传和发送。
final class RichContentEditorSheetState extends State<RichContentEditorSheet> {
  /// 键盘收起时的面板入场时长，动画结束后才请求显示系统键盘。
  static const _entranceBeforeKeyboard = Duration(milliseconds: 200);

  /// 入场绘制完成前保留初始正文焦点目标，关闭时取消。
  FocusNode? _pendingEntranceFocus;

  /// 退场期间禁止点击编辑器操作，动画结束后再交接草稿和焦点。
  bool _isClosing = false;

  /// 外部工具条在退场期间暂停响应点击。
  bool get isClosing => _isClosing;

  /// 当前展开编辑的标题，与正文和附件一起回传给普通输入区。
  late final TextEditingController _titleController;

  /// 标题也能主动切回系统键盘，焦点生命周期与编辑器一致。
  final FocusNode _titleFocusNode = FocusNode();

  /// 同一展开编辑器的标题和正文接力持有系统输入连接。
  final _keyboardFocusGroup = ExtendedKeyboardFocusGroup();

  /// 让覆盖层工具条与展开编辑器的输入框共享点击区域。
  ExtendedKeyboardFocusGroup get keyboardFocusGroup => _keyboardFocusGroup;

  /// 标题和正文共用表情面板的显示与返回过渡。
  ExtendedKeyboardMode get _keyboardMode => _showEmojiPanel
      ? ExtendedKeyboardMode.custom
      : _keyboardPanel?.returningToSystem == true
          ? ExtendedKeyboardMode.returningToSystem
          : ExtendedKeyboardMode.system;

  /// 当前窗口的输入区域过渡，宿主通过只读入口复用几何，不复制其状态。
  InputKeyboardPanel? _keyboardPanel;
  final List<_EditorBlock> _blocks = [];

  /// 正文图片和视频令牌对应的草稿块；令牌被删除时同步移除，避免已删媒体参与发送。
  final Map<int, RichContentDraftAttachmentBlock> _inlineMedia = {};

  /// 已处理媒体兼容入口的去重记录；原生选择流程按各次选择会话单独去重。
  final Set<int> _insertedAlbumMediaIds = {};
  int _nextBlockId = 1;
  int? _activeTextBlockId;
  late bool _showFormatting;

  /// 当前编辑器是否使用表情键盘，宿主只读取该状态，不维护第二份展开标志。
  bool _showEmojiPanel = false;

  /// 仅限制本编辑器的提交交互；跨入口业务防重仍由宿主发送入口处理。
  bool _isSending = false;

  /// 键入和工具栏共用一次选人过程，返回前不再打开新页面。
  bool _isMentionPickerShowing = false;

  /// 展开的所有正文块共用剪贴板写入状态，切换块时避免重复剪切。
  final _clipboardSelection = MessageClipboardSelection();

  /// 当前格式栏中处于选中状态的 Markdown 标记。
  final Set<String> _activeFormats = {};
  late final _formatInputFormatter = activeMarkdownFormatInputFormatter(
    () => _activeFormats,
  );

  /// 外部共享工具条和底部面板共同读取的表情键盘状态。
  bool get showEmojiPanel => _showEmojiPanel;

  /// 展开时以各正文块为准，取消引用后由正文监听器把最新草稿同步回输入栏。
  void removeReplyMention(Object token) {
    for (final block in _blocks.whereType<_TextEditorBlock>()) {
      block.controller.removeReplyMention(token);
    }
  }

  /// 当前正文选区在普通输入扁平原文中的偏移，失效选区交给宿主按末尾回填。
  TextSelection? get inlineSelection {
    var offset = 0;
    // 非内联附件在普通输入中占一个完整令牌，不能把其前缀误算成可见字符数。
    for (final block in _blocks) {
      if (block is _TextEditorBlock) {
        if (block.id == _activeTextBlockId) {
          final selection = block.controller.selection;
          return selection.isValid
              ? selection.copyWith(
                  baseOffset: offset + selection.baseOffset,
                  extentOffset: offset + selection.extentOffset)
              : null;
        }
        offset += block.controller.text.length;
      } else if (block is _AttachmentEditorBlock) {
        offset += richContentAttachmentToken(block.block.id).length;
      }
    }
    return null;
  }

  /// 普通输入区复用展开编辑器的面板高度与切回系统键盘的过渡占位。
  InputKeyboardPanel? get keyboardPanel => _keyboardPanel;

  /// 外部共享工具条当前是否显示文字格式操作。
  bool get showFormatting => _showFormatting;

  /// 共享工具条在标题聚焦时暂停正文编辑动作。
  bool get isTitleFocused => _titleFocusNode.hasFocus;

  /// 外部共享工具条当前的格式选中集合。
  Set<String> get activeFormats => Set.unmodifiable(_activeFormats);

  /// 本地媒体准备好后允许提交，网络上传与失败重试交给气泡。
  bool get canSend {
    if (_isSending) return false;
    final draft = _buildDraft();
    return (widget.canSubmitOffline?.call() == true && draft.canSubmit) ||
        draft.canSendFromEditor(
            canUploadAttachments: widget.canUploadAttachments);
  }

  /// 应用编辑状态后同步最新草稿和共享工具条，保证持久化读取更新后的内容。
  void _setEditorState(VoidCallback change) {
    setState(change);
    widget.onDraftChanged?.call(_buildDraft());
    widget.onToolbarChanged?.call();
  }

  @override
  void initState() {
    super.initState();
    _showFormatting = widget.initialShowFormatting;
    _showEmojiPanel = widget.initialShowEmojiPanel;
    _activeFormats.addAll(widget.initialActiveFormats);
    _titleController = TextEditingController(text: widget.initialDraft.title)
      ..addListener(_refresh);
    _titleFocusNode.addListener(_refresh);
    _restoreDraft(widget.initialDraft);
    // 仅含标题或旧文件的草稿也需要正文焦点，供标题的下一项和后续输入使用。
    if (!_blocks.any((block) => block is _TextEditorBlock)) {
      _blocks.add(_newTextBlock());
    }
    // 初始选区先于监听器恢复，避免覆盖层首帧创建时反向触发宿主setState。
    final initialBlock = _restoreInitialSelection();
    _activeTextBlockId = initialBlock.id;
    for (final block in _blocks.whereType<_TextEditorBlock>()) {
      block.lastValue = block.controller.value;
      block.controller.addListener(_refresh);
      block.focusNode.addListener(_refresh);
    }
    final waitsForEntrance = widget.focusAfterEntrance && !widget.showToolbar;
    if (waitsForEntrance) _pendingEntranceFocus = initialBlock.focusNode;
    // 首帧同步实际富文本大小；即使键盘延迟聚焦，也能立即校验恢复的草稿。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.onDraftChanged?.call(_buildDraft());
      if (!waitsForEntrance) {
        // 已打开键盘时沿用原输入连接，避免收起后重新弹出。
        final sourceEditable = widget.initialFocusSource?.context
            ?.findAncestorStateOfType<ExtendedEditableTextState>();
        if (sourceEditable == null) {
          initialBlock.focusNode.requestFocus();
        } else {
          sourceEditable.transferKeyboardFocusTo(initialBlock.focusNode);
        }
      }
      widget.onToolbarChanged?.call();
    });
  }

  /// 等入场最后一帧绘制后唤起键盘，保留用户在动画期间手动选择的焦点。
  void _focusAfterEntrance() {
    if (_pendingEntranceFocus == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final focus = _pendingEntranceFocus;
      _pendingEntranceFocus = null;
      if (focus == null || _showEmojiPanel || _titleFocusNode.hasFocus) return;
      if (_blocks
          .whereType<_TextEditorBlock>()
          .any((block) => block.focusNode.hasFocus)) {
        return;
      }
      focus.requestFocus();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final firstLayout = _keyboardPanel == null;
    _keyboardPanel ??= InputKeyboardPanel(
        view: View.of(context),
        onChanged: () {
          if (!mounted) return;
          setState(() {});
          widget.onToolbarChanged?.call();
        });
    if (firstLayout && _showEmojiPanel) {
      _keyboardPanel!.showEmoji(_activeTextBlock!.focusNode,
          previousHeight: widget.initialKeyboardHeight);
    }
  }

  @override
  void dispose() {
    _keyboardPanel?.dispose();
    _titleFocusNode
      ..removeListener(_refresh)
      ..dispose();
    _titleController
      ..removeListener(_refresh)
      ..dispose();
    for (final block in _blocks.whereType<_TextEditorBlock>()) {
      block.controller
        ..removeListener(_refresh)
        ..dispose();
      block.focusNode
        ..removeListener(_refresh)
        ..dispose();
    }
    super.dispose();
  }

  /// 同步当前正文块的选区样式并清理已删除附件，再刷新编辑器及外部工具栏。
  void _refresh() {
    if (!mounted) return;
    // 退格和移动选区都按新光标派生格式，切到另一正文块也重新读取其选区。
    for (final block in _blocks.whereType<_TextEditorBlock>()) {
      final value = block.controller.value;
      final previous = block.lastValue;
      block.lastValue = value;
      final activated =
          block.focusNode.hasFocus && block.id != _activeTextBlockId;
      if ((activated && value.selection.isValid) ||
          shouldSyncRichContentSelectionFormats(previous, value)) {
        _activeTextBlockId = block.id;
        _activeFormats
          ..clear()
          ..addAll(richContentSelectionFormats(value));
      }
    }
    // ExtendedTextField 会整体删除图片令牌，此处以控制器原文为准回收图片状态。
    final source = _blocks
        .whereType<_TextEditorBlock>()
        .map((block) => block.controller.text)
        .join();
    _inlineMedia.removeWhere(
      (id, _) => !source.contains(richContentAttachmentToken(id)),
    );
    _setEditorState(() {});
  }

  /// 将普通输入的选区定位到对应正文块；跨独立附件的端点钳制到该正文块边界。
  _TextEditorBlock _restoreInitialSelection() {
    final selection = widget.initialSelection;
    final fallback = _blocks.whereType<_TextEditorBlock>().first;
    if (selection == null || !selection.isValid) return fallback;
    var offset = 0;
    // 合并后的正文保留内联媒体令牌，独立文件按普通输入的令牌长度推进偏移。
    for (final block in _blocks) {
      if (block is _TextEditorBlock) {
        if (selection.baseOffset <= offset + block.controller.text.length) {
          block.controller.selection = selection.copyWith(
            baseOffset: (selection.baseOffset - offset)
                .clamp(0, block.controller.text.length),
            extentOffset: (selection.extentOffset - offset)
                .clamp(0, block.controller.text.length),
          );
          return block;
        }
        offset += block.controller.text.length;
      } else if (block is _AttachmentEditorBlock) {
        offset += richContentAttachmentToken(block.block.id).length;
      }
    }
    return fallback;
  }

  _TextEditorBlock _newTextBlock([String text = '']) {
    return _TextEditorBlock(
      _nextBlockId++,
      MentionTextEditingController()..text = text,
      FocusNode(),
    );
  }

  /// 把图片、视频和远端文件还原为正文中的原子附件，保留已有本地文件卡片。
  void _restoreDraft(RichContentDraft draft) {
    for (final block in draft.blocks) {
      _nextBlockId = _nextBlockId > block.id ? _nextBlockId : block.id + 1;
    }
    _TextEditorBlock? currentText;
    for (final block in draft.blocks) {
      switch (block) {
        case RichContentDraftTextBlock block:
          currentText ??= _TextEditorBlock(
            block.id,
            MentionTextEditingController(),
            FocusNode(),
          );
          if (!_blocks.contains(currentText)) _blocks.add(currentText);
          final controller = currentText.controller;
          final start = controller.text.length;
          controller.text += block.text;
          for (final mention in block.mentions) {
            controller.addMention(
                mention.copyWith(startIndex: start + mention.startIndex));
          }
        case RichContentDraftAttachmentBlock block
            when widget.editingMessage ||
                block.attachment.isInlineMedia ||
                block.isInlineFilePreview:
          currentText ??= _newTextBlock();
          if (!_blocks.contains(currentText)) _blocks.add(currentText);
          _inlineMedia[block.id] = block;
          currentText.controller.text += richContentAttachmentToken(block.id);
        case RichContentDraftAttachmentBlock block:
          currentText = null;
          _blocks.add(_AttachmentEditorBlock(block));
      }
    }
  }

  /// 按正文中的文字和媒体令牌顺序还原发送草稿。
  RichContentDraft _buildDraft({int? editedId, String? body, String? title}) {
    final draftBlocks = <RichContentDraftBlock>[];
    var nextDraftId = _nextBlockId;
    // 媒体令牌只用于编辑态；发送前拆回有序文字块及各自的媒体协议。
    for (final block in _blocks) {
      if (block is _AttachmentEditorBlock) {
        draftBlocks.add(block.block);
        continue;
      }
      final textBlock = block as _TextEditorBlock;
      final source =
          textBlock.id == editedId ? body! : textBlock.controller.text;
      var offset = 0;
      for (final match in richContentAttachmentTokenPattern.allMatches(
        source,
      )) {
        final text = source.substring(offset, match.start);
        if (text.isNotEmpty) {
          draftBlocks.add(RichContentDraftTextBlock(nextDraftId++, text,
              mentions: textBlock.controller.mentionsIn(offset, match.start)));
        }
        final image = _inlineMedia[int.parse(match.group(1)!)];
        if (image != null) draftBlocks.add(image);
        offset = match.end;
      }
      final trailing = source.substring(offset);
      if (trailing.isNotEmpty) {
        draftBlocks.add(RichContentDraftTextBlock(nextDraftId++, trailing,
            mentions: textBlock.controller.mentionsIn(offset, source.length)));
      }
    }
    return RichContentDraft(
      title: title ?? _titleController.text,
      blocks: draftBlocks,
    );
  }

  /// 普通输入和展开编辑器按同一发送预算截断，保留独立编辑页的提示能力。
  TextEditingValue _limitInput(TextEditingValue before, TextEditingValue next,
      int Function(String) measure) {
    final limited = limitRichContentInput(before, next, measure);
    if (limited == next) return limited;
    final notify = widget.onInputLimit;
    if (notify != null) {
      notify();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          AppToast.show(AppLocalization.of(context).messageTextLimitExceeded,
              context: context);
        }
      });
    }
    return limited;
  }

  /// 保持系统键盘和底层聊天布局，待面板滑出后才交接焦点。
  void _close() {
    if (_isClosing) return;
    if (!widget.showToolbar &&
        widget.animateClose &&
        !_showEmojiPanel &&
        View.of(context).viewInsets.bottom > 0) {
      setState(() => _isClosing = true);
      widget.onToolbarChanged?.call();
      return;
    }
    _finishClose();
  }

  /// 读取退场结束时的草稿，保留动画期间键盘已提交的输入。
  void _finishClose() {
    _pendingEntranceFocus = null;
    final result = RichContentEditorResult(draft: _buildDraft(), sent: false);
    final onClose = widget.onClose;
    if (onClose != null) {
      onClose(result);
    } else {
      Navigator.of(context).pop(result);
    }
  }

  /// 提交当前快照；发送成功后关闭未继续编辑的草稿，提交失败时释放忙碌态。
  Future<void> send() async {
    final composing = _activeTextBlock?.controller.value.composing;
    if (composing != null && composing.isValid && !composing.isCollapsed)
      return;
    final draft = _buildDraft();
    if (!canSend) return;
    _setEditorState(() => _isSending = true);
    var closed = false;
    try {
      final sent = await widget.onSend(draft);
      // 发送期间允许继续编辑，旧消息成功不能带走用户新增的内容。
      if (!mounted || !sent || !_buildDraft().hasSameContentAs(draft)) {
        return;
      }
      _pendingEntranceFocus = null;
      const result = RichContentEditorResult(
        draft: RichContentDraft(),
        sent: true,
      );
      final onClose = widget.onClose;
      if (onClose != null) {
        onClose(result);
      } else {
        Navigator.of(context).pop(result);
      }
      closed = true;
    } finally {
      // 已关闭的编辑器不能再回传旧草稿，未关闭时保证失败后可以重试。
      if (mounted && !closed) _setEditorState(() => _isSending = false);
    }
  }

  /// 保留正文焦点与选区，只切换系统键盘和同一区域的ZDEmoji面板。
  void toggleEmojiPanel() {
    final focus =
        (_activeTextBlock ?? _blocks.whereType<_TextEditorBlock>().last)
            .focusNode;
    if (_showEmojiPanel) {
      _setEditorState(() => _showEmojiPanel = false);
      _keyboardPanel!.showSystem(focus);
    } else {
      _setEditorState(() => _showEmojiPanel = true);
      _keyboardPanel!.showEmoji(focus);
    }
  }

  /// 在当前正文选区插入完整业务令牌，选择期间不重新唤起系统键盘。
  void insertEmoji(String code) {
    if (EmojiManager.getEmoji(code) == null) return;
    _insertText(code, requestFocus: !_showEmojiPanel);
  }

  /// 使用当前草稿的附件复制或剪切正文，关闭编辑器后停止写回。
  Future<void> _writeClipboardSelection(
    ExtendedEditableTextState editor, {
    required bool cut,
  }) =>
      _clipboardSelection.write(
        editor,
        attachments: _inlineMedia,
        conversation: '',
        cut: cut,
        isActive: () => mounted && !_isClosing,
      );

  /// 正文可从菜单或系统键盘恢复格式和媒体，标题继续使用纯文本粘贴。
  Future<void> _restoreCopiedMessage(
    _TextEditorBlock block, {
    ExtendedEditableTextState? editor,
    TextSelection? preview,
  }) async {
    final original = block.controller.value;
    final copied = await MessageClipboard.read('');
    // 编辑器可能已经关闭或焦点已经切换，旧选区不能覆盖后续输入。
    if (!mounted ||
        (editor != null && !editor.mounted) ||
        _isClosing ||
        !block.focusNode.hasFocus ||
        block.controller.value != original) {
      return;
    }
    if (copied == null) {
      await editor?.pasteText(SelectionChangedCause.toolbar);
      return;
    }
    final selection = preview ?? original.selection;
    if (!selection.isValid || selection.end > original.text.length) return;
    final message = copied.message;
    final draft = message.richDraft;
    var insertion = message.text.isEmpty ? message.preview : message.text;
    if (draft != null) {
      // 只移除当前块的目标选区，其他正文块的媒体仍占同一条消息的额度。
      final retainedBody =
          original.text.replaceRange(selection.start, selection.end, '');
      insertion = richContentClipboardFragment(
        draft,
        () => _nextBlockId++,
        _inlineMedia,
        remainingMediaCount: _buildDraft(editedId: block.id, body: retainedBody)
            .remainingMediaCount,
        onMediaLimit: () => showMessageClipboardMediaLimit(context),
      );
      // 菜单拒绝了全部内容时保留选区，系统预览仍交给后续替换清除。
      if (insertion.isEmpty && preview == null) {
        editor?.hideToolbar();
        return;
      }
    }
    // 直接更新目标正文块，保留附件令牌和显式格式，不套用当前工具条样式。
    final next = original.replaced(selection, insertion).copyWith(
          selection: TextSelection.collapsed(
              offset: selection.start + insertion.length),
          composing: TextRange.empty,
        );
    block.controller.value = _limitInput(original, next,
        (body) => _buildDraft(editedId: block.id, body: body).byteCount);
    if (draft != null && block.controller.text != original.text) {
      // 输入监听已清理截断的附件；回包可交给宿主，以便收起后继续更新同一草稿。
      refreshPastedVideoMetadata(insertion, _inlineMedia,
          widget.onMediaPrepared ?? applyPreparedMedia);
    }
    editor?.hideToolbar();
  }

  /// 工具栏提及使用当前正文选区，没有群选人能力时沿用普通字符插入。
  Future<void> insertMention() async {
    final picker = widget.mentionPicker;
    if (picker == null) {
      _insertText('@');
      return;
    }
    final block =
        _activeTextBlock ?? _blocks.whereType<_TextEditorBlock>().last;
    await _pickMentions(block, picker);
  }

  /// 群选人返回后原位回填；从键入入口打开时只替换触发字符。
  Future<void> _pickMentions(_TextEditorBlock block, ChatMentionPicker picker,
      {TextSelection? trigger}) async {
    if (_isClosing || _isMentionPickerShowing) return;
    final before = block.controller.value;
    if (before.composing.isValid && !before.composing.isCollapsed) return;
    _isMentionPickerShowing = true;
    try {
      // 工具栏打开选人页后不再自动弹出系统键盘，包括入场动画尚未结束的情况。
      if (trigger == null && !_showEmojiPanel) {
        _pendingEntranceFocus = null;
        _keyboardPanel?.clear();
        block.focusNode.unfocus();
      }
      final members = await picker(context);
      // 选人返回时正文块或内容可能已失效；取消则保留正文和触发字符。
      if (!mounted ||
          !_blocks.contains(block) ||
          _isClosing ||
          block.controller.text != before.text) {
        return;
      }
      if (members != null && members.isNotEmpty) {
        final selection = trigger ??
            (before.selection.isValid
                ? before.selection
                : TextSelection.collapsed(offset: before.text.length));
        block.controller.insertMentions(selection, members);
      }
      // 键入触发时继续编辑，表情面板则保留自定义键盘模式和正文选区。
      if (trigger != null || _showEmojiPanel) block.focusNode.requestFocus();
    } finally {
      _isMentionPickerShowing = false;
    }
  }

  /// 保留正文原有格式及字节限制，只对实际写入的单个 @ 调用选人。
  TextEditingValue _formatBodyInput(_TextEditorBlock block,
      TextEditingValue before, TextEditingValue submitted) {
    // 格式器可能插入 Markdown 标记，先确定提交值，再使用实际光标计算回填位置。
    if (widget.editingMessage) {
      submitted = protectRichEditAttachments(before, submitted);
    }
    final formatted = _formatInputFormatter.formatEditUpdate(before, submitted);
    final applied = _limitInput(before, formatted,
        (body) => _buildDraft(editedId: block.id, body: body).byteCount);
    final picker = widget.mentionPicker;
    if (picker == null ||
        applied != formatted ||
        !submitted.selection.isCollapsed ||
        !submitted.composing.isCollapsed) {
      return applied;
    }

    // 组合态提交与选区替换都可能不增加总长度，按本次实际替换的范围判定。
    final replaced =
        before.composing.isCollapsed ? before.selection : before.composing;
    if (!replaced.isValid || replaced.end > before.text.length) return applied;
    final typed = MentionTextEditingController.triggerSelection(
        submitted, before.text.length - (replaced.end - replaced.start));
    if (typed == null || typed.start != replaced.start) return applied;
    final symbol = submitted.text[typed.start];
    if (before.text.replaceRange(replaced.start, replaced.end, symbol) !=
        submitted.text) return applied;
    final cursor = applied.selection.extentOffset;
    if (cursor <= 0 ||
        cursor > applied.text.length ||
        applied.text[cursor - 1] != symbol) {
      return applied;
    }
    final trigger = TextSelection(baseOffset: cursor - 1, extentOffset: cursor);

    // 等编辑器接收格式化后的值再导航，焦点或输入已变化时丢弃本次触发。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _blocks.contains(block) &&
          block.focusNode.hasFocus &&
          block.controller.value == applied) {
        unawaited(_pickMentions(block, picker, trigger: trigger));
      }
    });
    return applied;
  }

  /// 按原文选区替换正文；面板选择只更新内容和光标，其他插入入口保持焦点行为。
  void _insertText(String value, {bool requestFocus = true}) {
    final block =
        _activeTextBlock ?? _blocks.whereType<_TextEditorBlock>().last;
    final current = block.controller.value;
    final selection = current.selection.isValid
        ? current.selection
        : TextSelection.collapsed(offset: current.text.length);
    final next = TextEditingValue(
      text: current.text.replaceRange(selection.start, selection.end, value),
      selection: TextSelection.collapsed(
        offset: selection.start + value.length,
      ),
    );
    block.controller.value = _limitInput(current, next,
        (body) => _buildDraft(editedId: block.id, body: body).byteCount);
    if (requestFocus) {
      if (_showEmojiPanel) {
        _setEditorState(() => _showEmojiPanel = false);
        _keyboardPanel!.showSystem(block.focusNode);
      } else {
        block.focusNode.requestFocus();
      }
    }
  }

  _TextEditorBlock? get _activeTextBlock {
    for (final block in _blocks.whereType<_TextEditorBlock>()) {
      if (block.id == _activeTextBlockId) return block;
    }
    return null;
  }

  /// 点击正文时同步当前块的选区格式；空正文保留已手动选择、尚待输入的样式。
  void _activateTextBlock(_TextEditorBlock block) {
    if (_activeTextBlockId == block.id && !_showEmojiPanel) return;
    final returnToKeyboard = _showEmojiPanel;
    _setEditorState(() {
      _showEmojiPanel = false;
      _activeTextBlockId = block.id;
      final value = block.controller.value;
      if (value.text.isNotEmpty && value.selection.isValid) {
        _activeFormats
          ..clear()
          ..addAll(richContentSelectionFormats(value));
      }
    });
    if (returnToKeyboard) _keyboardPanel!.showSystem(block.focusNode);
  }

  /// 对正文选区立即应用格式；只有光标时切换后续输入的格式。
  void toggleFormat(String marker) {
    final block =
        _activeTextBlock ?? _blocks.whereType<_TextEditorBlock>().last;
    final current = block.controller.value;
    final hasSelection =
        current.selection.isValid && !current.selection.isCollapsed;
    final formatted = hasSelection
        ? toggleSelectedMarkdownFormat(current, marker,
            mentionEnds: block.controller.mentionEnds)
        : null;
    final value =
        formatted?.value ?? exitActiveMarkdownFormats(current, _activeFormats);
    if (hasSelection) {
      _activeFormats
        ..clear()
        ..addAll(richContentSelectionFormats(value));
    } else if (!_activeFormats.remove(marker)) {
      _activeFormats.add(marker);
    }
    // 先记录改写后的选区，控制器监听器才能区分程序更新与用户拖动。
    block.lastValue = value;
    if (formatted == null) {
      block.controller.value = value;
    } else {
      block.controller.applySelectionFormat(value, formatted.mentionOffsets);
    }
    _setEditorState(() {});
    block.focusNode.requestFocus();
  }

  /// 返回快捷工具条，并结束当前格式范围。
  void closeFormattingToolbar() {
    final block =
        _activeTextBlock ?? _blocks.whereType<_TextEditorBlock>().last;
    final value = exitActiveMarkdownFormats(
      block.controller.value,
      _activeFormats,
    );
    block.lastValue = value;
    block.controller.value = value;
    _setEditorState(() {
      _activeFormats.clear();
      _showFormatting = false;
    });
  }

  /// 确认选择即按光标顺序预留位置，导出、压缩和尺寸读取完成后只替换原占位。
  Future<void> pickAlbumMedia() => pickRichContentAlbumMedia(
        context,
        remaining: _buildDraft().remainingMediaCount,
        reserve: beginMediaPreparation,
        // 收起编辑页会销毁 State，选图时就固定仍可接收该草稿的宿主回调。
        publish: widget.onMediaPrepared ?? applyPreparedMedia,
      );

  /// 在任何本地耗时处理之前插入可整体删除的占位，尚无沙盒路径时也可预留位置。
  RichContentDraftAttachmentBlock? beginMediaPreparation(AlbumMedia media) {
    if (!mounted || _isClosing || _buildDraft().remainingMediaCount == 0) {
      return null;
    }
    return _insertAttachment(richContentAlbumAttachment(media),
        status: RichContentAttachmentStatus.preparing);
  }

  /// 兼容已经取得沙盒文件的入口，读取尺寸期间同样先展示占位，重复完成事件不再插入。
  @visibleForTesting
  Future<bool> insertProcessedMedia(
    AlbumMedia media, {
    Future<ImageSize?> Function(String path)? readSize,
  }) async {
    if (!mounted ||
        media.mediaPath.isEmpty ||
        !_insertedAlbumMediaIds.add(media.id)) {
      return false;
    }
    final original = beginMediaPreparation(media);
    if (original == null) {
      _insertedAlbumMediaIds.remove(media.id);
      return false;
    }
    return completeMediaPreparation(original, media, readSize: readSize);
  }

  /// 用处理后的本地媒体替换原占位，结果晚到时保留当前正文及删除操作。
  @visibleForTesting
  Future<bool> completeMediaPreparation(
      RichContentDraftAttachmentBlock original, AlbumMedia media,
      {Future<ImageSize?> Function(String path)? readSize}) async {
    final publish = widget.onMediaPrepared ?? applyPreparedMedia;
    final prepared =
        await prepareRichContentAlbumMedia(original, media, readSize: readSize);
    publish(original, prepared);
    return prepared.status != RichContentAttachmentStatus.preparationFailed;
  }

  /// 只更新仍在正文中的同一附件，避免本地处理结果复活已删除的块。
  void applyPreparedMedia(RichContentDraftAttachmentBlock original,
      RichContentDraftAttachmentBlock result) {
    if (!mounted) return;
    if (identical(_inlineMedia[original.id]?.attachment, original.attachment)) {
      _setEditorState(() => _inlineMedia[original.id] = result);
      return;
    }
    // 非媒体文件在编辑器内仍使用独立卡片，也需要同步远端地址及上传状态。
    final index = _blocks.indexWhere(
      (block) =>
          block is _AttachmentEditorBlock &&
          block.id == original.id &&
          identical(block.block.attachment, original.attachment),
    );
    if (index != -1) {
      _setEditorState(() => _blocks[index] = _AttachmentEditorBlock(result));
    }
  }

  /// 选择文件并插入当前正文位置。
  Future<void> pickFiles() async {
    final files = await FilePicker.pickFiles(
      context: context,
      config: FilePickerConfig(maxCount: 9),
    );
    for (final file in files) {
      if (!mounted || _isClosing) return;
      _insertAttachment(
        RichContentLocalAttachment(
          type: RichContentAttachmentType.file,
          localPath: file.filePath,
          fileName: file.fileName,
          fileSize: file.fileSize,
          mimeType: _mimeType(file.extension),
        ),
      );
    }
  }

  /// 把附件插入当前光标位置，并用稳定块 ID 防止已删除附件被异步结果复活。
  RichContentDraftAttachmentBlock _insertAttachment(
      RichContentLocalAttachment attachment,
      {RichContentAttachmentStatus status =
          RichContentAttachmentStatus.pending}) {
    final active =
        _activeTextBlock ?? _blocks.whereType<_TextEditorBlock>().last;
    final selection = active.controller.selection.isValid
        ? active.controller.selection
        : TextSelection.collapsed(offset: active.controller.text.length);
    final before = active.controller.text.substring(0, selection.start);
    final after = active.controller.text.substring(selection.end);
    final attachmentBlock = RichContentDraftAttachmentBlock(
      _nextBlockId++,
      attachment: attachment,
      status: status,
    );
    // 原地编辑统一使用行内令牌，避免插入文件截断原提及。普通旧文件草稿保留独立块。
    if (widget.editingMessage || attachment.isInlineMedia) {
      _inlineMedia[attachmentBlock.id] = attachmentBlock;
      insertRichContentMediaToken(active.controller, attachmentBlock.id);
      active.focusNode.requestFocus();
    } else {
      final index = _blocks.indexOf(active);
      final trailing = _newTextBlock(after);
      trailing.controller.addListener(_refresh);
      trailing.focusNode.addListener(_refresh);
      active.controller.text = before;
      _setEditorState(() {
        _blocks.insert(index + 1, _AttachmentEditorBlock(attachmentBlock));
        _blocks.insert(index + 2, trailing);
        _activeTextBlockId = trailing.id;
      });
      trailing.focusNode.requestFocus();
    }
    return attachmentBlock;
  }

  void _removeAttachment(int id) {
    _setEditorState(() => _blocks.removeWhere((block) => block.id == id));
  }

  /// 显示文字格式工具条。
  void showFormattingToolbar() {
    _setEditorState(() => _showFormatting = true);
  }

  @override
  Widget build(BuildContext context) {
    final colors = SemanticColorScheme.of(context);
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final renderEmojis =
        _showEmojiPanel || (_keyboardPanel?.returningToSystem ?? false);
    final panel = Material(
      color: colors.bgColorOperate,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          _buildTitle(colors),
          if (widget.quotePreview case final quote?) quote,
          Expanded(child: _buildBody(colors)),
          if (widget.showToolbar) ...[
            Divider(height: 1, color: colors.strokeColorModule),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: RichContentInputToolbar(
                switcherKey: const Key('rich_content_toolbar_switcher'),
                keyPrefix: 'rich_content_toolbar',
                keyboardFocusGroup: _keyboardFocusGroup,
                showFormatting: _showFormatting,
                activeFormats: _activeFormats,
                canSend: canSend,
                enabled: !isTitleFocused,
                showKeyboard: _showEmojiPanel,
                emojiTooltip: _showEmojiPanel ? '显示键盘' : '表情',
                imageTooltip: '插入图片/视频',
                fileTooltip: '插入文件',
                sendTooltip: '发送富文本消息',
                onEmoji: toggleEmojiPanel,
                onMention: insertMention,
                onVideo: null,
                onImage: pickAlbumMedia,
                onFile: null,
                onShowFormatting: showFormattingToolbar,
                onCloseFormatting: closeFormattingToolbar,
                onToggleFormat: toggleFormat,
                onSend: send,
              ),
            ),
            // 表情面板只负责插入，发送由当前工具栏统一处理。
            if (renderEmojis)
              SizedBox(
                height: _keyboardPanel!.remainingHeight,
                child: ClipRect(
                    child: OverflowBox(
                  alignment: Alignment.topCenter,
                  minHeight: _keyboardPanel!.height,
                  maxHeight: _keyboardPanel!.height,
                  child: EmojiPicker(
                    onEmojiClick: (data) => insertEmoji(data['name'] as String),
                  ),
                )),
              ),
          ],
        ],
      ),
    );
    final editor = widget.showToolbar
        ? panel
        : TweenAnimationBuilder<double>(
            key: const Key('rich_content_editor_entrance'),
            tween: Tween(begin: 0, end: _isClosing ? 0 : 1),
            duration: widget.focusAfterEntrance
                ? _entranceBeforeKeyboard
                : const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            onEnd: _isClosing ? _finishClose : _focusAfterEntrance,
            builder: (context, progress, child) {
              // 遮罩覆盖工具条上方全部区域，面板从下边界进入，确保共享工具条始终露出。
              return Stack(
                clipBehavior: Clip.hardEdge,
                children: [
                  Positioned.fill(
                    key: const Key('rich_content_editor_backdrop'),
                    child: Opacity(
                      key: const Key('rich_content_editor_backdrop_opacity'),
                      opacity: progress,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {},
                        child: ColoredBox(color: colors.bgColorMask),
                      ),
                    ),
                  ),
                  Positioned(
                    key: const Key('rich_content_editor_panel_position'),
                    top: 57,
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: FractionalTranslation(
                      translation: Offset(0, 1 - progress),
                      child: child,
                    ),
                  ),
                ],
              );
            },
            // 位移动画复用编辑器绘制结果，键盘焦点和选区仍由原组件持有。
            child: RepaintBoundary(
              child: AbsorbPointer(absorbing: _isClosing, child: panel),
            ),
          );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: widget.showToolbar
          ? Padding(
              padding: EdgeInsets.only(bottom: keyboardInset),
              child: SizedBox(
                height: MediaQuery.sizeOf(context).height - keyboardInset - 57,
                child: editor,
              ),
            )
          : editor,
    );
  }

  /// 单行标题与收起入口同排，键盘的下一项将焦点交给首个正文块。
  Widget _buildTitle(SemanticColorScheme colors) {
    return SizedBox(
      height: 54,
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              identifier: 'tim.rich.title',
              // 标题与正文共用焦点交接机制，收起时都能保留系统键盘。
              child: ExtendedTextField(
                key: const Key('rich_content_title'),
                centerCaretOnTextLine: true,
                controller: _titleController,
                focusNode: _titleFocusNode,
                groupId: _keyboardFocusGroup,
                keyboardMode: _keyboardMode,
                onTap: () {
                  if (_showEmojiPanel) {
                    _setEditorState(() => _showEmojiPanel = false);
                    _keyboardPanel!.showSystem(_titleFocusNode);
                  }
                },
                maxLines: 1,
                textInputAction: TextInputAction.next,
                onEditingComplete: () => _blocks
                    .whereType<_TextEditorBlock>()
                    .first
                    .focusNode
                    .requestFocus(),
                inputFormatters: richContentTitleInputFormatters(
                    (before, next) => _limitInput(before, next,
                        (title) => _buildDraft(title: title).byteCount)),
                style: TextStyle(
                  color: colors.textColorPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
                decoration: InputDecoration(
                  hintText: '无标题',
                  hintStyle: TextStyle(color: colors.textColorTertiary),
                  border: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: '收起富文本编辑器',
            onPressed: _close,
            icon: Icon(AppIcons.narrow, color: colors.textColorPrimary),
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }

  /// 点击留白时沿用当前正文块的选区和待输入格式，焦点仍在时也要重新请求键盘。
  void _showBodyKeyboard() {
    if (_isClosing) return;
    if (_showEmojiPanel) {
      toggleEmojiPanel();
      return;
    }
    final block =
        _activeTextBlock ?? _blocks.whereType<_TextEditorBlock>().last;
    _keyboardPanel!.showSystem(block.focusNode);
    // 显示请求在帧末执行。同一输入框保留焦点时，点击留白本身不会触发重绘。
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 按草稿块顺序渲染正文与附件，正文焦点与标题使用同一键盘交接范围。
  Widget _buildBody(SemanticColorScheme colors) {
    final content = ListView.builder(
      key: const Key('rich_content_body'),
      // 只有未命中输入框或附件的触点能传到底层，拖动仍由列表处理。
      hitTestBehavior: HitTestBehavior.translucent,
      padding: const EdgeInsets.fromLTRB(
        16,
        _editorBodyTopPadding,
        16,
        _editorBodyBottomPadding,
      ),
      itemCount: _blocks.length,
      itemBuilder: (context, index) {
        final block = _blocks[index];
        return switch (block) {
          _TextEditorBlock block => LayoutBuilder(
              builder: (context, constraints) {
                final style = TextStyle(
                  color: colors.textColorPrimary,
                  fontSize: 16,
                );
                final maxImageWidth = constraints.maxWidth;
                final defaultMinLines =
                    _blocks.length == 1 && index == 0 ? 5 : 1;
                return Semantics(
                  identifier: 'tim.rich.text.${block.id}',
                  child: ExtendedTextField(
                    key: Key('rich_content_text_${block.id}'),
                    centerCaretOnTextLine: true,
                    controller: block.controller,
                    extendedContextMenuBuilder: (context, editor) =>
                        buildMessageClipboardMenu(
                      context,
                      editor,
                      () => _restoreCopiedMessage(block, editor: editor),
                      onCopy: () =>
                          _writeClipboardSelection(editor, cut: false),
                      onCut: () => _writeClipboardSelection(editor, cut: true),
                    ),
                    onPlatformTextChanged: (before, submitted, applied) {
                      final preview = MessageClipboard.richPreviewSelection(
                          before, submitted, applied);
                      if (preview != null) {
                        unawaited(
                            _restoreCopiedMessage(block, preview: preview));
                      }
                    },
                    focusNode: block.focusNode,
                    groupId: _keyboardFocusGroup,
                    keyboardMode: _keyboardMode,
                    inputFormatters: [
                      TextInputFormatter.withFunction((before, next) =>
                          _formatBodyInput(block, before, next)),
                    ],
                    onTap: () => _activateTextBlock(block),
                    keyboardType: TextInputType.multiline,
                    minLines: defaultMinLines,
                    maxLines: null,
                    style: style,
                    // 图片需要参与真实行高，固定 strut 会把图片绘制到上一行之上。
                    strutStyle: StrutStyle.disabled,
                    cursorHeight: richContentAttachmentCursorHeight(
                      context: context,
                      controller: block.controller,
                      attachments: _inlineMedia,
                      maxImageWidth: maxImageWidth,
                      textStyle: style,
                    ),
                    // 正文只由外层列表滚动，避免图片撑高后内外滚动手势互相抢占。
                    scrollPhysics: const NeverScrollableScrollPhysics(),
                    decoration: InputDecoration(
                      hintText: index == 0
                          ? widget.placeholder ??
                              '发送给 ${widget.conversationName}'
                          : null,
                      hintStyle: TextStyle(color: colors.textColorTertiary),
                      border: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 6),
                    ),
                    specialTextSpanBuilder: RichContentAttachmentSpanBuilder(
                      videoPlayIcon: widget.videoPlayIcon,
                      imageLoadingPlaceholder: widget.imageLoadingPlaceholder,
                      videoLoadingPlaceholder: widget.videoLoadingPlaceholder,
                      fileIconBuilder: widget.fileIconBuilder,
                      attachments: _inlineMedia,
                      mentionRanges: block.controller.mentionEnds,
                      maxImageWidth: maxImageWidth,
                      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
                      onTapUrl: (_) {},
                      colorScheme: colors,
                      mapMarkdownMarkers: true,
                    ),
                  ),
                );
              },
            ),
          _AttachmentEditorBlock block => _buildAttachment(block.block, colors),
        };
      },
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        TextFieldTapRegion(
          groupId: _keyboardFocusGroup,
          child: Semantics(
            identifier: 'tim.rich.body_keyboard',
            label: '继续编辑正文',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _showBodyKeyboard,
            ),
          ),
        ),
        content,
      ],
    );
  }

  /// 展示旧文件草稿的名称和上传状态，图片和视频统一由行内预览处理。
  Widget _buildAttachment(
    RichContentDraftAttachmentBlock block,
    SemanticColorScheme colors,
  ) {
    final attachment = block.attachment;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Stack(
        children: [
          // 旧文件保留附件卡片，图片和视频不进入此布局。
          Container(
            constraints: const BoxConstraints(minHeight: 72),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: colors.bgColorInput,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.insert_drive_file,
                  color: colors.textColorSecondary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    attachment.fileName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: colors.textColorPrimary),
                  ),
                ),
              ],
            ),
          ),
          // 删除按稳定块ID操作，迟到的上传结果找不到旧块时直接丢弃。
          Positioned(
            top: 0,
            right: 0,
            child: Semantics(
              identifier: 'tim.rich.remove_attachment.${block.id}',
              child: IconButton(
                tooltip: '删除附件',
                onPressed: () => _removeAttachment(block.id),
                icon: Icon(Icons.close, color: colors.textColorSecondary),
              ),
            ),
          ),
          Positioned(
            left: 10,
            bottom: 10,
            child: Text(
              _uploadStatusText(block.status),
              style: TextStyle(fontSize: 12, color: colors.textColorSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

sealed class _EditorBlock {
  final int id;
  const _EditorBlock(this.id);
}

/// 保存正文块的输入与光标状态，由编辑器统一注册监听并释放资源。
final class _TextEditorBlock extends _EditorBlock {
  /// 当前块的原文及选区，偏移包含隐藏的格式标签。
  final MentionTextEditingController controller;

  /// 当前块的输入焦点，用于切换共享工具条所对应的正文。
  final FocusNode focusNode;

  /// 上次输入快照，用于识别退格和光标移动，并保护工具条的主动格式切换。
  TextEditingValue lastValue;
  _TextEditorBlock(super.id, this.controller, this.focusNode)
      : lastValue = controller.value;
}

final class _AttachmentEditorBlock extends _EditorBlock {
  final RichContentDraftAttachmentBlock block;
  _AttachmentEditorBlock(this.block) : super(block.id);
}

/// 把附件令牌渲染为可由 ExtendedTextField 整体选择和删除的元素。
final class RichContentAttachmentSpanBuilder
    extends ChatSpecialTextSpanBuilder {
  /// 在同一次扫描中查找媒体、表情和链接令牌。
  static RegExp? _attachmentTokenStartPattern;

  /// 保留宿主原有配置入口；编辑态统一使用右下角的视频字形。
  final ImageProvider? videoPlayIcon;

  /// 图片导出或首帧解码期间展示的宿主占位图。
  final ImageProvider? imageLoadingPlaceholder;

  /// 视频导出或首帧封面解码期间展示的宿主占位图。
  final ImageProvider? videoLoadingPlaceholder;

  /// 交给文件卡片选择对应的类型图标。
  final ChatFileIconBuilder? fileIconBuilder;

  /// 按稳定 ID 索引的附件草稿块。
  final Map<int, RichContentDraftAttachmentBlock> attachments;

  /// 文件卡片、图片和视频封面在当前正文可使用的最大宽度。
  final double maxImageWidth;

  /// 当前屏幕的物理像素倍率，必须为正数；按显示尺寸计算媒体解码上限。
  final double devicePixelRatio;

  /// 按令牌结束偏移记录预览类型，用于合并附件间隔并区分图片和文件。
  Map<int, RichContentAttachmentType> _attachmentEnds = {};

  RichContentAttachmentSpanBuilder({
    this.videoPlayIcon,
    this.imageLoadingPlaceholder,
    this.videoLoadingPlaceholder,
    this.fileIconBuilder,
    required this.attachments,
    required this.maxImageWidth,
    this.devicePixelRatio = 1,
    required super.onTapUrl,
    required super.colorScheme,
    required super.mapMarkdownMarkers,
    super.mentionRanges,
    super.linkifyHttpUrls = true,
  }) : assert(devicePixelRatio > 0);

  @override
  RegExp get tokenStartPattern => _attachmentTokenStartPattern ??= RegExp(
        '${super.tokenStartPattern.pattern}|$richContentAttachmentTokenStart',
      );

  /// 附件行按封面或卡片高度排版，正文保留主题行距及原文偏移。
  @override
  TextSpan build(
    String data, {
    TextStyle? textStyle,
    SpecialTextGestureTapCallback? onTap,
  }) {
    // 相邻卡片和媒体共用一份 8px 间隔，避免上下边距叠加成 16px。
    _attachmentEnds = attachments.isEmpty
        ? const {}
        : {
            for (final match
                in richContentAttachmentTokenPattern.allMatches(data))
              if (attachments[int.parse(match.group(1)!)] case final block?
                  when block.attachment.isInlineMedia ||
                      block.isInlineFilePreview)
                match.end: block.attachment.type,
          };
    final source = super.build(data, textStyle: textStyle, onTap: onTap);
    if (_attachmentEnds.isEmpty) return source;
    final children = <InlineSpan>[];
    var afterAttachment = false;
    for (final span in source.children ?? const <InlineSpan>[]) {
      final isAttachment = span is ExtendedWidgetSpan &&
          _attachmentEnds.containsKey(span.textRange.end);
      // 附件行按封面或卡片和边距计算高度，避免叠加正文行距。
      if (isAttachment) {
        final range = span.textRange;
        // 只有图文混排行需要调整基线，独占行、视频和文件仍按外框底部排版。
        final sample =
            _attachmentEnds[range.end] == RichContentAttachmentType.image
                ? _adjacentText(data, range)
                : null;
        children.add(TextSpan(style: const TextStyle(height: 1), children: [
          if (sample != null)
            _InlineEditorImageSpan(
                span, TextSpan(text: sample, style: source.style))
          else
            span,
        ]));
      } else if (afterAttachment &&
          span is TextSpan &&
          span.children == null &&
          (span.text?.startsWith('\n') ?? false)) {
        children.add(const TextSpan(text: '\n', style: TextStyle(height: 1)));
        if (span.text!.length > 1) {
          children.add(TextSpan(
              text: span.text!.substring(1),
              style: span.style ?? source.style));
        }
      } else {
        children.add(TextSpan(style: source.style, children: [span]));
      }
      afterAttachment = isAttachment;
    }
    // 段落末尾的空行用无原文的字形恢复正常行高，避免再次计入上一附件的高度。
    if (data.endsWith('\n')) {
      children.add(SpecialTextSpan(
        text: '\u200B',
        actualText: '',
        start: data.length,
        deleteAll: false,
        style: source.style,
      ));
    }
    return TextSpan(
        style: (source.style ?? const TextStyle()).copyWith(height: 1),
        children: children);
  }

  /// 优先取图片后输入的字来匹配实际字体，跳过换行和相邻附件的令牌边界。
  String? _adjacentText(String data, TextRange range) {
    final after = RuneIterator.at(data, range.end);
    if (after.moveNext() &&
        after.currentAsString != '\n' &&
        after.currentAsString != richContentAttachmentTokenStart) {
      return after.currentAsString;
    }
    final before = RuneIterator.at(data, range.start);
    if (before.movePrevious() &&
        before.currentAsString != '\n' &&
        before.currentAsString != richContentAttachmentTokenEnd) {
      return before.currentAsString;
    }
    return null;
  }

  @override
  SpecialText? createSpecialText(
    String flag, {
    TextStyle? textStyle,
    SpecialTextGestureTapCallback? onTap,
    int? index,
  }) {
    if (isStart(flag, richContentAttachmentTokenStart)) {
      return _EditorAttachmentText(
        attachments: attachments,
        imageLoadingPlaceholder: imageLoadingPlaceholder,
        videoLoadingPlaceholder: videoLoadingPlaceholder,
        fileIconBuilder: fileIconBuilder,
        maxImageWidth: maxImageWidth,
        devicePixelRatio: devicePixelRatio,
        start: index!,
        margin: EdgeInsets.only(
          top: _attachmentEnds.containsKey(index - 1)
              ? 0
              : _editorImageVerticalMargin,
          bottom: _editorImageVerticalMargin,
        ),
        textStyle: textStyle,
      );
    }
    return super.createSpecialText(
      flag,
      textStyle: textStyle,
      onTap: onTap,
      index: index,
    );
  }
}

/// 保留图片控件和原文偏移，只为同行正文提供图片可见底边对应的基线。
final class _InlineEditorImageSpan extends ExtendedWidgetSpan {
  /// 展开和收起时的正文字号、字体和行距可能不同，按当前输入框的样式测量。
  final TextSpan _sample;

  _InlineEditorImageSpan(ExtendedWidgetSpan image, this._sample)
      : super(
          child: image.child,
          actualText: image.actualText,
          start: image.textRange.start,
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
        );

  @override
  void build(
    ui.ParagraphBuilder builder, {
    TextScaler textScaler = TextScaler.noScaling,
    List<PlaceholderDimensions>? dimensions,
  }) {
    final size = dimensions![builder.placeholderCount].size;
    // 选区和光标仍按完整占位尺寸计算，底部留白不参与正文对齐。
    widgetSpanSize.size = size;
    final painter = TextPainter(
      text: _sample,
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
    )..layout();
    try {
      // 取文字框底边到基线的距离，避免把主题行距也算进字形高度。
      final boxes = painter.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: _sample.text!.length),
      );
      final descent = boxes.isEmpty
          ? 0.0
          : boxes.first.bottom -
              painter.computeDistanceToActualBaseline(TextBaseline.alphabetic);
      // 行内控件连同内边距一起按字号缩放，非线性缩放也应使用正文的字号。
      final fontSize = _sample.style?.fontSize ?? kDefaultFontSize;
      final scale = fontSize == 0 ? 0.0 : textScaler.scale(fontSize) / fontSize;
      builder.addPlaceholder(
        size.width,
        size.height,
        alignment,
        baseline: baseline,
        baselineOffset: math.max(
            0, size.height - _editorImageVerticalMargin * scale - descent),
      );
    } finally {
      painter.dispose();
    }
  }
}

/// 将附件令牌转换成单个可编辑元素，actualText 保持控制器偏移可逆。
final class _EditorAttachmentText extends SpecialText {
  /// 按稳定块 ID 查找草稿，未知令牌保留原文以免误删内容。
  final Map<int, RichContentDraftAttachmentBlock> attachments;

  /// 当前输入区可用宽度，最终媒体仍受 120×160 上限约束。
  final double maxImageWidth;

  /// 将逻辑展示尺寸换算为解码所需的物理像素，避免缓存整张原图。
  final double devicePixelRatio;

  /// 令牌在控制器原文中的起始偏移，用于原子选择和删除。
  final int start;

  /// 连续媒体的上边距已合并；与正文相邻的两侧各保留 8px。
  final EdgeInsets margin;

  /// 图片处理及解码期间展示的占位图，和外层加载状态共用。
  final ImageProvider? imageLoadingPlaceholder;

  /// 视频处理及封面解码期间展示的占位图，和外层加载状态共用。
  final ImageProvider? videoLoadingPlaceholder;

  /// 远端文件使用宿主文件图标，与会话里的文件卡片对齐。
  final ChatFileIconBuilder? fileIconBuilder;

  _EditorAttachmentText({
    required this.attachments,
    this.imageLoadingPlaceholder,
    this.videoLoadingPlaceholder,
    this.fileIconBuilder,
    required this.maxImageWidth,
    required this.devicePixelRatio,
    required this.start,
    required this.margin,
    required TextStyle? textStyle,
  }) : super(
          richContentAttachmentTokenStart,
          richContentAttachmentTokenEnd,
          textStyle,
        );

  /// 从附件令牌还原文件卡片或媒体封面，选中和删除均以整块为单位。
  @override
  InlineSpan finishText() {
    final id = int.tryParse(getContent());
    final block = id == null ? null : attachments[id];
    if (block == null) return TextSpan(text: toString(), style: textStyle);
    final attachment = block.attachment;
    if (block.isInlineFilePreview) return _buildFileSpan(attachment);
    if (!attachment.isInlineMedia) {
      return SpecialTextSpan(
        text: attachment.fileName,
        actualText: toString(),
        start: start,
        deleteAll: true,
        style: textStyle,
      );
    }
    final size = richContentEditorImageSize(
      attachment,
      maxImageWidth,
    );
    final loadingPlaceholder =
        attachment.isVideo ? videoLoadingPlaceholder : imageLoadingPlaceholder;
    // 未完成本地处理时不读取原文件，宿主占位与真实媒体共用原子令牌及整体删除行为。
    if (block.status == RichContentAttachmentStatus.preparing ||
        block.status == RichContentAttachmentStatus.preparationFailed) {
      final loading = block.status == RichContentAttachmentStatus.preparing;
      return ExtendedWidgetSpan(
        actualText: toString(),
        start: start,
        deleteAll: true,
        alignment: PlaceholderAlignment.bottom,
        child: Padding(
          padding: margin,
          child: Builder(
              builder: (context) => Semantics(
                    identifier:
                        'tim.rich_content.media_${loading ? 'loading' : 'failed'}.$id',
                    container: true,
                    label: loading ? '媒体加载中' : '媒体加载失败，请删除后重新选择',
                    child: IgnorePointer(
                        child: Container(
                      width: size.width,
                      height: size.height,
                      decoration: BoxDecoration(
                        color: context.appColors.scrim.withAlpha(255),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      alignment: Alignment.center,
                      child: loading
                          ? ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: ChatMediaPlaceholder(
                                  image: loadingPlaceholder, showLoading: true))
                          : Icon(Icons.broken_image_outlined,
                              color: context.appColors.onScrim, size: 20),
                    )),
                  )),
        ),
      );
    }
    // 本地视频优先用相册封面，已发送视频复用消息气泡的远端封面缓存。
    final path = attachment.thumbnailPath;
    final ImageProvider? original = attachment.isVideo
        ? path != null && path.isNotEmpty
            ? FileImage(File(path))
            : block.thumbnailUrl != null
                ? CachedNetworkImageProvider(block.thumbnailUrl!)
                : null
        : attachment.localPath.isNotEmpty || block.remoteUrl == null
            ? FileImage(File(attachment.localPath))
            : NetworkImage(block.remoteUrl!);
    // 解码按展示物理像素的 1.5 倍保留清晰度；fit 保留原比例且不放大小图。
    final decodeScale = devicePixelRatio * _editorMediaDecodeScale;
    ResizeImage resize(ImageProvider source) => ResizeImage(
          source,
          width: math.max(1, (size.width * decodeScale).ceil()),
          height: math.max(1, (size.height * decodeScale).ceil()),
          policy: ResizeImagePolicy.fit,
        );
    final image = original == null ? null : resize(original);
    if (attachment.isVideo) {
      // 历史消息可能缺少封面，远端封面也可能失效；按原视频地址按需取帧。
      final videoUrl = block.remoteUrl;
      return ExtendedWidgetSpan(
        actualText: toString(),
        start: start,
        deleteAll: true,
        alignment: PlaceholderAlignment.bottom,
        child: Padding(
          key: Key('rich_content_inline_video_$id'),
          padding: margin,
          child: RichContentVideoPreview(
            image: image,
            fallbackImage:
                videoUrl == null ? null : resize(RichVideoFrameImage(videoUrl)),
            loadingPlaceholder: videoLoadingPlaceholder,
            size: size,
            isEditing: true,
            durationMs: attachment.durationMs,
          ),
        ),
      );
    }
    return ImageSpan(
      image!,
      key: Key('rich_content_inline_image_$id'),
      imageWidth: size.width,
      imageHeight: size.height,
      actualText: toString(),
      start: start,
      alignment: PlaceholderAlignment.bottom,
      fit: BoxFit.contain,
      frameBuilder: (_, child, frame, synchronous) => ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: synchronous || frame != null
            ? child
            : SizedBox(
                width: size.width,
                height: size.height,
                child: ChatMediaPlaceholder(
                  image: imageLoadingPlaceholder,
                  showLoading: imageLoadingPlaceholder == null,
                )),
      ),
      margin: margin,
    );
  }

  /// 卡片在正文中独占一行，原文仅保留一个可整体删除的附件令牌。
  InlineSpan _buildFileSpan(RichContentLocalAttachment attachment) =>
      ExtendedWidgetSpan(
        actualText: toString(),
        start: start,
        deleteAll: true,
        alignment: PlaceholderAlignment.bottom,
        child: Padding(
          padding: margin,
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: IgnorePointer(
              child: ChatFileCard(
                name: attachment.fileName,
                size: attachment.fileSize,
                maxWidth: maxImageWidth,
                fileIconBuilder: fileIconBuilder,
              ),
            ),
          ),
        ),
      );
}

/// 在 120×160 及正文可用宽度内等比缩小媒体，小图保持原尺寸。
Size richContentEditorImageSize(
  RichContentLocalAttachment attachment,
  double maxWidth,
) {
  final widthLimit = math.min(maxWidth, 120.0);
  final sourceWidth = attachment.width ?? 0;
  final sourceHeight = attachment.height ?? 0;
  if (sourceWidth <= 0 || sourceHeight <= 0) {
    // 旧远端草稿可能缺少尺寸，在读取前用不超限的方形占位。
    return Size.square(widthLimit);
  }
  final scale =
      math.min(1.0, math.min(widthLimit / sourceWidth, 160.0 / sourceHeight));
  return Size(sourceWidth * scale, sourceHeight * scale);
}

String _mimeType(String extension) {
  final normalized = extension.toLowerCase().replaceFirst('.', '');
  return switch (normalized) {
    'pdf' => 'application/pdf',
    'txt' => 'text/plain',
    'doc' => 'application/msword',
    'docx' =>
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xls' => 'application/vnd.ms-excel',
    'xlsx' =>
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    _ => 'application/octet-stream',
  };
}

String _uploadStatusText(RichContentAttachmentStatus status) {
  return switch (status) {
    RichContentAttachmentStatus.pending => '等待上传',
    RichContentAttachmentStatus.uploading => '上传中',
    RichContentAttachmentStatus.uploaded => '已上传',
    RichContentAttachmentStatus.failed => '上传失败',
    RichContentAttachmentStatus.preparing => '加载中',
    RichContentAttachmentStatus.preparationFailed => '加载失败，请删除后重新选择',
  };
}

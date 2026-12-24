import 'dart:ui';
import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart'
    show SemanticColorScheme;
import '../../emoji_picker/emoji_picker.dart';
import '../../third_party/extended_text_field/extended_text_field.dart';
import '../mention/mention_text_editing_controller.dart';
import '../mention/message_mentions.dart';
import '../message_input_config.dart';
import '../rich_content_draft.dart';
import '../rich_content_selection_format.dart';
import '../src/chat_special_text_span_builder.dart';

/// 编辑原文本消息的独立输入区；普通草稿保持挂载，取消及失败不会清空草稿。
class MessageEditComposer extends StatefulWidget {
  const MessageEditComposer(
      {super.key,
      required this.text,
      this.cloudCustomData,
      this.mentionPicker,
      required this.onCancel,
      required this.onSave,
      required this.onBounds});

  /// SDK查询取得的最新原文，仅在本次编辑开始时回填。
  final String text;

  /// 与原文同一次查询返回的云端扩展，仅恢复通过正文校验的提及。
  final String? cloudCustomData;

  /// 仅可提及的群聊提供成员选择器，其他会话沿用普通字符输入。
  final ChatMentionPicker? mentionPicker;

  /// 取消后由聊天页恢复普通输入模式，不调用SDK。
  final VoidCallback onCancel;

  /// 原文与按最终正文编码的提及一并保存，失败时保留当前输入。
  final Future<String?> Function(
      String text, List<Map<String, Object>> mentions) onSave;

  /// 整个编辑区域的实测边界，包含展开或表情面板时增加的高度。
  final ValueChanged<Rect> onBounds;

  @override
  State<MessageEditComposer> createState() => _MessageEditComposerState();
}

/// 管理本次编辑的输入连接与可见面板，保存忙碌态仅限制当前组件的提交交互。
class _MessageEditComposerState extends State<MessageEditComposer> {
  final _text = MentionTextEditingController();

  /// 当前光标的后续输入样式，与普通输入框共用标记规则。
  final Set<String> _activeFormats = {};
  late final _formatter =
      activeMarkdownFormatInputFormatter(() => _activeFormats);

  /// 区分光标移动和输入法提交，后者不能覆盖用户主动选择的样式。
  late TextEditingValue _previous;

  /// 成员页返回前只允许一个选区等待回填。
  bool _picking = false;
  final FocusNode _focus = FocusNode();
  final GlobalKey _bounds = GlobalKey();

  /// 原消息保存期间冻结正文与工具栏，避免重复提交。
  bool _saving = false;

  /// 表情面板与系统键盘互斥，选人成功后回到键盘。
  bool _emojis = false;

  /// 仅改变本次编辑框的可见行数。
  bool _expanded = false;

  /// 工具栏关闭后不再给后续输入套用格式。
  bool _formats = false;

  @override
  void initState() {
    super.initState();
    _text
      ..text = widget.text
      ..selection = TextSelection.collapsed(offset: widget.text.length);
    for (final mention in MessageMentions.readCloudData(
        widget.cloudCustomData, widget.text, 0)) {
      _text.addMention(mention);
    }
    _previous = _text.value;
    _text.addListener(_syncSelection);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focus.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// 选区移动或退格时同步按钮，正文变化时同时刷新提及高亮和保存状态。
  void _syncSelection() {
    final value = _text.value;
    final sync = shouldSyncRichContentSelectionFormats(_previous, value);
    final changed = _previous.text != value.text;
    _previous = value;
    if (sync) {
      _activeFormats
        ..clear()
        ..addAll(
            richContentSelectionFormats(value, mentionEnds: _text.mentionEnds));
    }
    if (changed || sync) setState(() {});
  }

  /// 选区直接套用或撤销格式，只有光标时切换后续输入样式。
  void _toggleFormat(String marker) {
    final value = _text.value;
    if (value.selection.isValid && !value.selection.isCollapsed) {
      // 标记会改变底层偏移，正文与成员位置必须一起更新。
      final result = toggleSelectedMarkdownFormat(value, marker,
          mentionEnds: _text.mentionEnds);
      _text.applySelectionFormat(result.value, result.mentionOffsets);
      _activeFormats
        ..clear()
        ..addAll(richContentSelectionFormats(result.value,
            mentionEnds: _text.mentionEnds));
    } else {
      // 离开已闭合标记后再切换，避免新光标反过来覆盖所选样式。
      _previous = exitActiveMarkdownFormats(value, _activeFormats);
      _text.value = _previous;
      if (!_activeFormats.remove(marker)) _activeFormats.add(marker);
    }
    setState(() {});
    _focus.requestFocus();
  }

  /// 关闭工具栏时结束连续格式，已套用的正文不变。
  void _toggleToolbar() {
    if (_formats) {
      _text.value = exitActiveMarkdownFormats(_text.value, _activeFormats);
      _activeFormats.clear();
    }
    setState(() => _formats = !_formats);
  }

  /// 只在发起选人的编辑会话仍有效且原文未变化时回填，取消不插入触发字符。
  Future<void> _pickMention() async {
    final picker = widget.mentionPicker;
    if (_picking || picker == null || !_text.value.composing.isCollapsed) {
      return;
    }
    final before = _text.value;
    _picking = true;
    try {
      final members = await picker(context);
      // 离开聊天、禁言或更改正文时，旧选区不能再用于写入。
      if (!mounted ||
          widget.mentionPicker == null ||
          _saving ||
          _text.text != before.text) {
        return;
      }
      if (members != null && members.isNotEmpty) {
        // 沿用选人前的选区，替换可见文字并保留选区两侧的格式标记。
        final selection = before.selection.isValid
            ? before.selection
            : TextSelection.collapsed(offset: before.text.length);
        _text.insertMentions(selection, members);
        setState(() => _emojis = false);
      }
      if (!_emojis) _focus.requestFocus();
    } finally {
      _picking = false;
    }
  }

  /// 插入普通文本或TUIKit表情令牌，保持选区和正文偏移一致。
  void _insert(String value) {
    final selection = _text.selection;
    final start = selection.isValid ? selection.start : _text.text.length;
    final end = selection.isValid ? selection.end : start;
    _text.value = TextEditingValue(
      text: _text.text.replaceRange(start, end, value),
      selection: TextSelection.collapsed(offset: start + value.length),
    );
  }

  /// 忙碌态只限制当前编辑器交互，真正的重复请求合并由宿主统一保存入口负责。
  Future<void> _save() async {
    if (_saving || _text.text.trim().isEmpty) {
      return;
    }
    setState(() => _saving = true);
    try {
      // 编辑对象只有一个文本块，按最终 Markdown 原文校验并编码 UTF-16 位置。
      final mentions = MessageMentions.encode(_text.text, _text.mentionList, 0);
      await widget.onSave(_text.text, mentions);
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  /// 为编辑工具、取消和确认提供稳定语义标识，禁用态不触发业务回调。
  Widget _button(String id, IconData icon, VoidCallback? action,
      {bool filled = false,
      bool cancel = false,
      bool? selected,
      double width = 50,
      double height = 32}) {
    final colors = context.appColors;
    return Semantics(
        identifier: 'tim.message.$id',
        button: true,
        enabled: action != null,
        selected: selected,
        child: SizedBox(
            width: filled || cancel ? 40 : width,
            height: height,
            child: Material(
                color: filled
                    ? colors.primary
                    : cancel
                        ? colors.outline
                        : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
                child: InkWell(
                    onTap: action,
                    borderRadius: BorderRadius.circular(8),
                    child: Center(
                        child: Icon(icon,
                            size: 24,
                            color: filled
                                ? colors.onPrimary
                                : cancel
                                    ? colors.textSecondary
                                    : selected == true
                                        ? colors.primary
                                        : colors.textPrimary))))));
  }

  /// 输入行独立测量换行高度，展开仅改变本次编辑视图。
  Widget _buildInputRow() {
    final colors = context.appColors;
    return Padding(
        padding: const EdgeInsets.all(8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          _button('editVoice', AppIcons.voice1, null, width: 40, height: 44),
          // 展开入口覆盖输入区右上角，正文右侧预留空间，避免文字被遮挡。
          Expanded(
              child: Stack(children: [
            Semantics(
                identifier: 'tim.message.editInput',
                child: ExtendedTextField(
                  controller: _text,
                  inputFormatters: [_formatter],
                  focusNode: _focus,
                  readOnly: _saving,
                  minLines: _expanded ? 6 : 1,
                  maxLines: _expanded ? 10 : 6,
                  style: TextStyle(
                      fontSize: 16, height: 1.5, color: colors.textPrimary),
                  specialTextSpanBuilder: ChatSpecialTextSpanBuilder(
                      onTapUrl: (_) {},
                      mapMarkdownMarkers: true,
                      mentionRanges: _text.mentionEnds,
                      colorScheme: SemanticColorScheme.of(context)),
                  decoration: InputDecoration(
                      filled: true,
                      isDense: true,
                      fillColor: colors.surface,
                      contentPadding: const EdgeInsets.fromLTRB(12, 10, 40, 10),
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide.none)),
                )),
            Positioned(
              top: 8,
              right: 8,
              child: Semantics(
                  identifier: 'tim.message.editExpand',
                  button: true,
                  child: GestureDetector(
                      onTap: () => setState(() => _expanded = !_expanded),
                      child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                              _expanded ? AppIcons.narrow : AppIcons.expand,
                              size: 20,
                              color: colors.textSecondary)))),
            ),
          ])),
        ]));
  }

  /// 工具栏保持普通发送入口隐藏，取消与确认固定在右侧。
  Widget _buildToolbar(bool canSave) => SizedBox(
      height: 44,
      child: Padding(
          padding: const EdgeInsets.only(right: 10),
          child: Row(children: [
            _button(
                'editEmoji',
                AppIcons.emoji,
                _saving
                    ? null
                    : () {
                        setState(() => _emojis = !_emojis);
                        if (_emojis) {
                          _focus.unfocus();
                        } else {
                          _focus.requestFocus();
                        }
                      }),
            _button(
                'editMention',
                AppIcons.a,
                _saving
                    ? null
                    : widget.mentionPicker != null
                        ? _pickMention
                        : () => _insert('@')),
            _button(
                'editFormat', AppIcons.format, _saving ? null : _toggleToolbar),
            const Spacer(),
            _button('editCancel', AppIcons.close, widget.onCancel,
                cancel: true),
            const SizedBox(width: 12),
            _button('editSave', AppIcons.check, canSave ? _save : null,
                filled: true),
          ])));

  @override
  Widget build(BuildContext context) {
    // 键盘、表情和展开高度均以布局后的屏幕边界通知列表，不能用固定高度猜测。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final box = _bounds.currentContext?.findRenderObject();
      if (box is RenderBox && box.hasSize) {
        widget.onBounds(box.localToGlobal(Offset.zero) & box.size);
      }
    });
    final colors = context.appColors;
    final canSave = !_saving && _text.text.trim().isNotEmpty;
    return ClipRect(
        child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 40, sigmaY: 40),
            child: Material(
                key: _bounds,
                color: colors.chatInputBackground.withValues(alpha: 0.85),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  _buildInputRow(),
                  _buildToolbar(canSave),
                  // 格式与表情只展开当前编辑视图，不改动普通输入区的面板状态。
                  if (_formats)
                    SizedBox(
                        height: 44,
                        child: Row(children: [
                          for (final format in [
                            ('editBold', AppIcons.bold, '**'),
                            ('editItalic', AppIcons.tilt, '*'),
                            ('editStrike', AppIcons.strikethrough, '~~'),
                          ])
                            _button(format.$1, format.$2,
                                _saving ? null : () => _toggleFormat(format.$3),
                                selected: _activeFormats.contains(format.$3)),
                        ])),
                  if (_emojis)
                    SizedBox(
                        height: 280,
                        child: EmojiPicker(onEmojiClick: (data) {
                          final value = data['name'];
                          if (value is String) {
                            _insert(value);
                          }
                        })),
                ]))));
  }
}

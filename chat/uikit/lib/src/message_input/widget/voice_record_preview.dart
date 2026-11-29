import 'dart:async';
import 'dart:math' as math;

import 'package:app_core/app_core.dart';
import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart' show MessageType, ChatUtil;
import 'package:flutter/material.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart' show Toast;

import '../../ai/ai_media_process_manager.dart';
import '../../audio_recoder/audio_recorder.dart';
import '../../audio_recoder/audio_recording_draft.dart';
import '../../emoji_picker/emoji_picker.dart';
import '../mention/mention_info.dart';
import '../mention/mention_text_editing_controller.dart';
import '../message_text.dart';
import '../message_input_config.dart';
import '../input_keyboard_panel.dart';
import '../../third_party/extended_text_field/extended_text_field.dart';
import '../src/chat_special_text_span_builder.dart';
import 'package:tuikit_atomic_x/base_component/theme/color_scheme.dart';

enum _VoicePhase { recording, recognizing, preview }

/// 管理单条语音的录音与识别预览；累计达到60秒时交给宿主自动发送原音。
class VoiceRecordPreview extends StatefulWidget {
  const VoiceRecordPreview({
    super.key,
    required this.guard,
    required this.onSendAudio,
    required this.onSendText,
    required this.onClose,
    this.mentionPicker,
    this.recorder,
    this.mediaProcessManager,
  });

  /// 与聊天其他发送入口共用的防重复实例。
  final ActionGuard guard;

  /// 返回真实发送结果；自动发送时用 onQueued 通知聊天列表已接管语音。
  final Future<bool> Function(RecordInfo, {VoidCallback? onQueued}) onSendAudio;

  /// 确认后发送当前正文及已选成员在正文中的位置。
  final Future<bool> Function(String, List<MentionInfo>) onSendText;

  /// 由群聊提供同一选人页；为空时隐藏提及按钮。
  final ChatMentionPicker? mentionPicker;

  /// 草稿取消、手动发送成功或自动发送已进入聊天列表时移除浮层。
  final VoidCallback onClose;

  /// 默认复用原生录音器，测试可替换采音以验证手势及迟到回调。
  final AudioRecorder? recorder;

  /// 默认使用已有腾讯识别链路，不引入新的上传协议。
  final AiMediaProcessManager? mediaProcessManager;

  @override
  State<VoiceRecordPreview> createState() => VoiceRecordPreviewState();
}

/// 协调录音手势、累计倒计时和终态发送，音频合并及清理由同一草稿维护。
class VoiceRecordPreviewState extends State<VoiceRecordPreview>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  /// 仅在整条语音剩余最后10秒时提示自动发送，单位为毫秒。
  static const _countdownWindowMs = 10000;

  late final _recorder = widget.recorder ?? AudioRecorder();
  late final _draft = AudioRecordingDraft(guard: widget.guard);
  late final _manager =
      widget.mediaProcessManager ?? AiMediaProcessManager.shared;

  /// 新音量到达后用100毫秒原地形变，不移动音量柱或循环固定波形。
  late final _wave = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 100))
    ..value = 1;
  final _text = MentionTextEditingController();
  final _focus = FocusNode();

  /// 合成中的正文不推进长度，输入法提交后才识别本次 @ 字符。
  int _previousTextLength = 0;

  /// 选人期间保留编辑状态，避免路由切换收起键盘时退出文字编辑。
  bool _pickingMentions = false;

  /// 与普通聊天输入区共用键盘/表情交接与高度保留，随当前浮层释放。
  InputKeyboardPanel? _keyboardPanel;

  /// 原生自动结束与手势抬起共用当前阶段，一条录音只处理一次终态。
  _VoicePhase _phase = _VoicePhase.recording;

  /// 关闭后所有原生及识别回调只可清理资源，不能更新界面或发送。
  bool _closed = false;

  /// 手指已滑入取消区时，即使录音达到上限也按取消处理。
  bool _cancelHover = false;

  /// 原生采音进度换算出的剩余整秒；空值表示录音尚未进入倒计时或已到上限。
  int? _countdownSeconds;

  /// 当前片段已用完剩余额度；落盘后的时长可能因编码取整略短。
  bool _recordingLimitReached = false;
  bool _editing = false;
  bool _emoji = false;

  /// 等待发送结果期间阻止重复提交和取消，并保留草稿。
  bool _sending = false;
  bool _poorNetwork = false;

  /// 当前录音片段的识别提示；续录时清除，避免沿用上一段的错误。
  String? _recognitionFailure;

  /// 仅让各柱外形独立变化，真实音量仍决定所有柱的振幅上限。
  final _waveRandom = math.Random();

  /// 当前形变的起点，保留被新采音打断时的可见高度，避免突跳。
  List<double> _waveFrom = List.filled(22, 0);

  /// 固定位置各柱的目标振幅，范围0至1；静音时全部归零。
  List<double> _waveTo = List.filled(22, 0);

  /// 仅在系统键盘实际出现后响应收起，避免初次进入编辑或切换表情时误退出。
  bool _keyboardWasVisible = false;

  /// 按下的全局逻辑坐标；向上移动72逻辑像素进入取消悬停。
  Offset _pressOrigin = Offset.zero;

  /// 识别请求代次；续录、取消及关闭会使旧结果失效。
  int _recognition = 0;

  /// 8秒后只显示等待提示，终止当前草稿或识别结束时取消。
  Timer? _networkHint;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _recorder.initialize(
        onProgressUpdate: _onRecordingProgress,
        onPowerLevel: (value) {
          if (mounted && !_closed && _phase == _VoicePhase.recording) {
            final double power = ((value + 60) / 60).clamp(0, 1);
            final peak = _waveRandom.nextInt(22);
            // 每条柱在原位置独立起伏，随机峰值位置不形成传播方向；至少一柱保留真实音量上限。
            setState(() {
              _waveFrom = List.generate(
                  22,
                  (i) =>
                      _waveFrom[i] + (_waveTo[i] - _waveFrom[i]) * _wave.value);
              _waveTo = List.generate(
                  22,
                  (i) =>
                      power *
                      (i == peak ? 1.0 : .15 + .8 * _waveRandom.nextDouble()));
            });
            _wave.forward(from: 0);
          }
        });
    _text.addListener(_onTextChanged);
    _focus.addListener(_refresh);
  }

  /// 用整条语音的剩余额度扣除当前片段的原生采音时长，预览停顿不计入倒计时。
  int? _countdownForProgress(int durationMs) {
    final remainingMs = _draft.remainingDurationMs - durationMs;
    if (remainingMs <= 0 || remainingMs > _countdownWindowMs) return null;
    // 向上取整，累计50秒显示10，直到原生采音再满一秒才减一。
    return (remainingMs + 999) ~/ 1000;
  }

  /// 用原生采音进度刷新倒计时，到上限后请求落盘并等待文件终态。
  void _onRecordingProgress(int durationMs, double _) {
    if (!mounted ||
        _closed ||
        _phase != _VoicePhase.recording ||
        _recordingLimitReached) {
      return;
    }
    if (durationMs >= _draft.remainingDurationMs) {
      // 达到额度时沿用上滑取消意图；其余情况先锁定结果，再等待原生完成写盘。
      if (_cancelHover) {
        cancel();
        return;
      }
      setState(() {
        _recordingLimitReached = true;
        _countdownSeconds = null;
      });
      _recorder.stopRecord();
      return;
    }
    final seconds = _countdownForProgress(durationMs);
    if (seconds != _countdownSeconds) {
      setState(() => _countdownSeconds = seconds);
    }
  }

  void _refresh() {
    if (mounted && !_closed) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _keyboardPanel ??=
        InputKeyboardPanel(view: View.of(context), onChanged: _refresh);
  }

  @override
  void didChangeMetrics() {
    final view = View.of(context);
    final inset = view.viewInsets.bottom / view.devicePixelRatio;
    final visible = inset > 0;
    final hidden = _keyboardWasVisible && !visible;
    _keyboardWasVisible = visible;
    // 聊天浮层可能已经消费 MediaQuery 的 Insets，真实窗口变化仍须刷新工具栏。
    if (_editing) _refresh();
    if (!hidden ||
        _closed ||
        !_editing ||
        _pickingMentions ||
        _emoji ||
        _keyboardPanel?.returningToSystem == true) {
      return;
    }
    // 输入法的收起按钮只隐藏IME，不会替Flutter清焦点；回到预览并保留编辑正文。
    _keyboardPanel?.clear();
    _focus.unfocus();
    setState(() => _editing = false);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 来电、系统中断或切后台时丢弃正在采集的草稿，不允许恢复后自动发送。
    if (state != AppLifecycleState.resumed && _phase == _VoicePhase.recording) {
      cancel();
    }
  }

  /// 输入栏按下后启动首段；续录也使用同一入口，并只使用整条语音的剩余额度。
  Future<void> startRecord({required Offset origin}) async {
    if (_closed || _draft.remainingDurationMs < 1000) return;
    _recognition++;
    _networkHint?.cancel();
    _keyboardPanel?.clear();
    _focus.unfocus();
    setState(() {
      _pressOrigin = origin;
      _cancelHover = false;
      _editing = false;
      _emoji = false;
      _phase = _VoicePhase.recording;
      _recognitionFailure = null;
      // 每段采音从零开始，续录仍以已确认的草稿时长为起点。
      _recordingLimitReached = false;
      _countdownSeconds = _countdownForProgress(0);
      _waveFrom = List.filled(22, 0);
      _waveTo = List.filled(22, 0);
      _wave.stop();
      _wave.value = 1;
    });
    final path = ChatUtil.generateMediaPath(
        messageType: MessageType.audio,
        prefix: '',
        withExtension: 'm4a',
        isCache: true);
    final started = await _recorder.startRecord(
      filePath: path,
      maxDurationMs: _draft.remainingDurationMs,
      onComplete: (info) => unawaited(_complete(info)),
    );
    if (!started && mounted && !_closed) {
      Toast.error(context, '语音录制失败');
      cancel();
    }
  }

  /// 记录指针相对按下位置的上移；连续移动不套用点击防抖。
  void updatePointerPosition(Offset position) {
    if (_phase != _VoicePhase.recording || _closed || _recordingLimitReached) {
      return;
    }
    final cancel = position.dy < _pressOrigin.dy - 72;
    if (cancel != _cancelHover) setState(() => _cancelHover = cancel);
  }

  /// 松手时停止采音或取消；录音终态由完成回调统一处理。
  void stopRecord() {
    if (_closed || _phase != _VoicePhase.recording || _recordingLimitReached) {
      return;
    }
    if (_cancelHover) {
      cancel();
    } else {
      _recorder.stopRecord();
    }
  }

  /// 先关闭当前会话，再停止原生采音，迟到回调不能重新打开预览。
  void cancel() {
    if (_closed || _sending) return;
    _closed = true;
    _recognition++;
    _networkHint?.cancel();
    unawaited(_recorder.cancelRecord());
    widget.onClose();
  }

  /// 有效片段先追加到草稿；达到上限时发送完整原音，其余片段进入识别预览。
  Future<void> _complete(RecordInfo? info) async {
    if (_closed || !mounted || _phase != _VoicePhase.recording) return;
    if (_cancelHover) {
      cancel();
      return;
    }
    if (info == null ||
        (info.errorCode != AudioRecordResultCode.success &&
            info.errorCode != AudioRecordResultCode.successExceedMaxDuration)) {
      Toast.simple(
          context,
          info?.errorCode == AudioRecordResultCode.errorLessThanMinDuration
              ? '说话时长太短'
              : '语音录制失败');
      if (_draft.current == null) {
        cancel();
      } else {
        setState(() => _phase = _VoicePhase.preview);
      }
      return;
    }
    // 原生终态可能先于最后一次进度到达；进度已录满时也接受取整后的普通成功结果。
    final reachedLimit = _recordingLimitReached ||
        info.errorCode == AudioRecordResultCode.successExceedMaxDuration ||
        info.durationMs == _draft.remainingDurationMs;
    // 在等待文件校验和合并前结束录音阶段，随后松手不能再次处理同一录音。
    setState(() => _phase = _VoicePhase.recognizing);
    try {
      await _draft.append(info);
    } catch (_) {
      if (!mounted || _closed) return;
      Toast.error(context, '语音追加失败，请重试');
      if (_draft.current == null) {
        cancel();
      } else {
        setState(() => _phase = _VoicePhase.preview);
      }
      return;
    }
    if (!mounted || _closed) return;
    if (reachedLimit) {
      // 录满直接发送完整原音，前一段识别失败也不影响发送。提交失败时保留草稿供重试。
      setState(() => _phase = _VoicePhase.preview);
      await _send(true, closeWhenQueued: true);
      return;
    }

    final generation = ++_recognition;
    final prefix = _text.text;
    _poorNetwork = false;
    // 只提示当前任务等待较久，绝不另起一次上传或识别。
    _networkHint = Timer(const Duration(seconds: 8), () {
      if (mounted && !_closed && generation == _recognition) {
        setState(() => _poorNetwork = true);
      }
    });
    final result = await _manager.convert(info.path);
    if (!mounted || _closed || generation != _recognition) return;
    _networkHint?.cancel();
    final recognized = result is AiAsrSuccess ? result.text.trim() : '';
    final failureMessage = result is AiAsrFailure && result.requiresLogin
        ? '聊天已离线，请重新登录'
        : '未识别出文字';
    setState(() {
      _phase = _VoicePhase.preview;
      _poorNetwork = false;
      if (recognized.isNotEmpty) {
        _text.text = prefix.isEmpty ? recognized : '$prefix\n$recognized';
      } else {
        _recognitionFailure = failureMessage;
      }
    });
    if (recognized.isEmpty && prefix.isNotEmpty) {
      // 续录失败时用提示保留前一段已识别的正文。
      Toast.error(context, failureMessage);
    }
  }

  /// 共用音频文件和发送入口；自动发送可在消息进入聊天列表时提前关闭。
  Future<void> _send(bool audio, {bool closeWhenQueued = false}) =>
      widget.guard.singleFlight<void>(('chat.voice.confirm', this), () async {
        final recording = _draft.current;
        if (_closed ||
            recording == null ||
            (!audio && _text.text.trim().isEmpty)) {
          return;
        }
        setState(() => _sending = true);
        try {
          // SDK接管后保留路径，即使页面退出或上传失败也可由SDK后台任务及重试继续读取。
          if (audio) _draft.retainSentAudio();
          final sent = audio
              ? await widget.onSendAudio(recording,
                  onQueued: closeWhenQueued ? _closeAfterSend : null)
              : await widget.onSendText(_text.text, _text.mentionList);
          if (sent) _closeAfterSend();
        } finally {
          if (mounted && !_closed) setState(() => _sending = false);
        }
      });

  /// SDK 创建和成功回调可能接连到达，只有第一次会关闭当前录音浮层。
  void _closeAfterSend() {
    if (!mounted || _closed) return;
    _sending = false;
    cancel();
  }

  /// 在编辑阶段识别输入法提交的半角或全角 @，预览回填正文时不打开选人。
  void _onTextChanged() {
    _refresh();
    final value = _text.value;
    if (value.composing.isValid && !value.composing.isCollapsed) return;
    final trigger = MentionTextEditingController.triggerSelection(
        value, _previousTextLength);
    _previousTextLength = value.text.length;
    if (trigger != null) unawaited(_pickMentions(trigger: trigger));
  }

  /// 从群选人页返回后按原选区回填身份，取消时保留正文及触发字符。
  Future<void> _pickMentions({TextSelection? trigger}) async {
    final picker = widget.mentionPicker;
    if (picker == null ||
        _pickingMentions ||
        !_editing ||
        _sending ||
        _closed) {
      return;
    }
    final before = _text.value;
    if (before.composing.isValid && !before.composing.isCollapsed) return;
    final selection = trigger ??
        (before.selection.isValid
            ? before.selection
            : TextSelection.collapsed(offset: before.text.length));
    _pickingMentions = true;
    try {
      final members = await picker(context);
      // 关闭预览或改写正文后，旧选区不再可用于插入成员。
      if (!mounted || _closed || _text.text != before.text) return;
      if (members != null && members.isNotEmpty) {
        _text.insertMentions(selection, members);
      }
    } finally {
      _pickingMentions = false;
      // 回到先前的编辑模式；选人页收起的键盘不算用户主动退出编辑。
      if (mounted && !_closed && _editing) {
        if (_emoji) {
          _keyboardPanel!.showEmoji(_focus);
        } else {
          _keyboardWasVisible = false;
          _keyboardPanel!.showSystem(_focus);
        }
      }
    }
  }

  /// 系统键盘和表情面板编辑同一个控制器，选择和退格沿用项目的完整表情边界。
  void _insert(String value) {
    final selection = _text.selection;
    final start = selection.isValid ? selection.start : _text.text.length;
    final end = selection.isValid ? selection.end : start;
    _text.value = TextEditingValue(
        text: _text.text.replaceRange(start, end, value),
        selection: TextSelection.collapsed(offset: start + value.length));
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final media = MediaQuery.of(context);
    final editing = _editing && _phase == _VoicePhase.preview;
    final panel = _keyboardPanel!;
    final view = View.of(context);
    final keyboard = panel.hasReservedSpace
        ? panel.height
        : view.viewInsets.bottom / view.devicePixelRatio;
    // 只读切换和IME首帧之间保持预览锚点；所有区域共用系统Insets的同一过渡进度。
    final editProgress =
        editing ? (keyboard / panel.height).clamp(0.0, 1.0) : 0.0;
    final contentBottom = editing ? keyboard + 44 * editProgress : 0.0;
    final available = media.size.height - contentBottom;
    final recording = _phase == _VoicePhase.recording;
    final recognizing = _phase == _VoicePhase.recognizing;
    final noText = !recording && !recognizing && _text.text.trim().isEmpty;
    final textBubble = !recording && !recognizing && !noText;

    // 遮罩保留聊天底图；气泡、操作区和编辑工具栏分别按设计锚点承载。
    return Listener(
        // 续录开始后确认按钮会切换成录音区域，根监听器持续接管同一指针的结束事件。
        onPointerMove: (event) => updatePointerPosition(event.position),
        onPointerUp: (_) {
          if (_phase == _VoicePhase.recording) stopRecord();
        },
        onPointerCancel: (_) {
          if (_phase == _VoicePhase.recording) cancel();
        },
        child: PopScope(
          canPop: false,
          onPopInvokedWithResult: (popped, _) {
            if (!popped) cancel();
          },
          child: Material(
              type: MaterialType.transparency,
              child: Stack(children: [
                Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: editing ? available : media.size.height,
                    child: DecoratedBox(
                        decoration: BoxDecoration(
                            gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                stops: const [
                          0,
                          .87
                        ],
                                colors: [
                          colors.scrim,
                          colors.voiceBackdropEnd
                        ])))),
                Positioned(
                  top: textBubble
                      ? null
                      : math.max(
                          24,
                          media.size.height -
                              470 +
                              214 * editProgress -
                              (editing ? keyboard : 0)),
                  // 单行气泡高68，换算原顶部偏移后固定尾角下沿；换行向上展开，仍跟随同一键盘进度。
                  bottom: textBubble
                      ? 402 - 214 * editProgress + (editing ? keyboard : 0)
                      : null,
                  // 取消态外层仍居中，红色气泡固定102宽，不随设备宽度拉伸。
                  left: _cancelHover && recording
                      ? (media.size.width - 102) / 2
                      : 24,
                  right: _cancelHover && recording
                      ? (media.size.width - 102) / 2
                      : 24,
                  child: _bubble(colors, recording, recognizing, noText),
                ),
                if (!recording && !noText && editProgress < 1)
                  Positioned(
                      top: media.size.height - (recognizing ? 354 : 380),
                      left: 24,
                      right: 24,
                      child: Opacity(
                          opacity: 1 - editProgress,
                          child: Text('轻触文字区域可编辑',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  color: colors.onScrimSecondary,
                                  fontSize: 14,
                                  height: 20 / 14)))),
                if (recording)
                  ..._recordingArea(colors)
                else
                  ..._previewActions(colors, media, editing ? keyboard : 0,
                      editProgress, recognizing, noText),
                if (editing) _editingPanel(colors, keyboard, editProgress),
              ])),
        ));
  }

  /// 在波形上方提示自动发送，底部保留松手和上滑取消提示。
  List<Widget> _recordingArea(AppColorScheme colors) => [
        // 倒计时与波形气泡同以屏幕底部定位；进入取消区时隐藏，避免给出相反提示。
        if (_countdownSeconds case final countdown? when !_cancelHover)
          Positioned(
              top: math.max(0, MediaQuery.sizeOf(context).height - 538),
              left: 0,
              right: 0,
              child: Text('$countdown″后将自动发送',
                  semanticsLabel: '还有 $countdown 秒将自动发送',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: colors.onScrim.withValues(alpha: .8),
                      fontSize: 20,
                      fontWeight: FontWeight.w500,
                      height: 1))),
        Positioned(
            // 取消说明跟随气泡下方24像素，普通录音说明仍锚定底部弧形上方。
            top: _cancelHover ? MediaQuery.sizeOf(context).height - 352 : null,
            bottom: _cancelHover ? null : 152,
            left: 0,
            right: 0,
            child: Text(_cancelHover ? '松开 取消' : '松开预览，上滑取消',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 14,
                    height: 20 / 14,
                    color: colors.onScrimSecondary))),
        // 底部弧形保持按住说话的触点位置，进入取消区时同步调整颜色。
        Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            height: 128,
            child: CustomPaint(
                painter: _VoiceArc(colors, _cancelHover),
                child: Padding(
                    padding: const EdgeInsets.only(top: 48),
                    child: Align(
                        alignment: Alignment.topCenter,
                        child: Icon(AppIcons.mic,
                            color: colors.textTertiary, size: 24))))),
      ];

  /// 两种发送出口共享当前草稿，键盘展开时保持确认按钮与工具栏的相对位置。
  List<Widget> _previewActions(
          AppColorScheme colors,
          MediaQueryData media,
          double keyboard,
          double editProgress,
          bool recognizing,
          bool noText) =>
      [
        Positioned(
            top: media.size.height - 267 + 105 * editProgress - keyboard,
            left: 76 - 36 * editProgress,
            child: _action('chat.voice.cancel', '取消', AppIcons.recall,
                _sending ? null : cancel)),
        Positioned(
            top: media.size.height - 267 + 105 * editProgress - keyboard,
            right: 76 - 36 * editProgress,
            child: _action('chat.voice.audio_only', '仅发语音', AppIcons.voice11,
                _sending ? null : () => unawaited(_send(true)))),
        Positioned(
            bottom: 66 + keyboard + 8 * editProgress,
            left: (media.size.width - 88) / 2,
            child: _confirm(colors, recognizing, noText)),
        if (!recognizing && !noText && editProgress < 1)
          Positioned(
              bottom: 38,
              left: 0,
              right: 0,
              child: Opacity(
                  opacity: 1 - editProgress,
                  child: Text('按住 继续说话',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          color: colors.onScrimSecondary,
                          fontSize: 12,
                          height: 17 / 12)))),
        if (_poorNetwork)
          Positioned(
              top: media.size.height - 563,
              left: 0,
              right: 0,
              child: Center(
                  child: Container(
                      width: 214,
                      height: 42,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                          color: colors.textPrimary,
                          borderRadius: BorderRadius.circular(21)),
                      child: Text('网络不佳，正在识别，请稍后',
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w400,
                              color: colors.onScrim))))),
      ];

  /// 气泡只展示当前录音或文本状态；未识别不移除原音发送入口。
  Widget _bubble(
      AppColorScheme colors, bool recording, bool recognizing, bool noText) {
    final color =
        noText || _cancelHover ? colors.danger : colors.voicePreviewBackground;
    final Widget content;
    if (recording) {
      content = SizedBox(
          height: 86,
          child: Center(
              child: AnimatedBuilder(
                  animation: _wave,
                  builder: (_, __) => CustomPaint(
                      size: Size(_cancelHover ? 54 : 108, 24),
                      painter: _VoiceWave(
                          _cancelHover
                              ? Color.alphaBlend(
                                  colors.scrim.withValues(alpha: .4),
                                  colors.danger)
                              : colors.primary,
                          _wave.value,
                          _waveFrom,
                          _waveTo)))));
    } else if (recognizing) {
      content = SizedBox(
          height: 86,
          child: Center(
              child: Text('•••',
                  style: TextStyle(
                      color: colors.textTertiary,
                      fontSize: 18,
                      letterSpacing: 2))));
    } else if (noText) {
      content = SizedBox(
          height: 60,
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(AppIcons.info, size: 20, color: colors.onPrimary),
            const SizedBox(width: 8),
            Flexible(
                child: Text(_recognitionFailure ?? '未识别出文字',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: colors.onPrimary, fontSize: 16)))
          ]));
    } else {
      content = Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 19),
          child: ExtendedTextField(
            specialTextSpanBuilder: ChatSpecialTextSpanBuilder(
              mentionRanges: _text.mentionEnds,
              onTapUrl: (_) {},
              colorScheme: SemanticColorScheme.of(context),
              mapMarkdownMarkers: true,
            ),
            controller: _text,
            focusNode: _focus,
            maxLines: 5,
            minLines: 1,
            readOnly: !_editing,
            keyboardType: TextInputType.multiline,
            keyboardMode: _emoji
                ? ExtendedKeyboardMode.custom
                : _keyboardPanel!.returningToSystem
                    ? ExtendedKeyboardMode.returningToSystem
                    : ExtendedKeyboardMode.system,
            onTap: () {
              if (!_sending) {
                setState(() {
                  _editing = true;
                  _emoji = false;
                });
                _keyboardPanel!.showSystem(_focus);
              }
            },
            style: TextStyle(
                color: colors.textPrimary, fontSize: 16, height: 22 / 16),
            decoration: const InputDecoration(
                // 气泡承载编辑背景，不能继承全局输入框的白底和聚焦描边。
                isCollapsed: true,
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none),
          ));
    }
    return Semantics(
        identifier: 'chat.voice.preview_text',
        child: CustomPaint(
            painter: _VoiceBubble(color),
            child: Padding(
                padding: const EdgeInsets.only(bottom: 8), child: content)));
  }

  /// 独立点击区域承载设计中的24像素图标及12像素标签，不采用默认IconButton间距。
  Widget _action(String id, String text, IconData icon, VoidCallback? onTap) =>
      Semantics(
          identifier: id,
          button: true,
          enabled: onTap != null,
          child: GestureDetector(
              onTap: onTap,
              behavior: HitTestBehavior.opaque,
              child: SizedBox(
                  width: 74,
                  height: 56,
                  child: Column(children: [
                    Icon(icon, size: 24, color: context.appColors.onScrim),
                    const SizedBox(height: 8),
                    Text(text,
                        style: TextStyle(
                            fontSize: 12,
                            height: 17 / 12,
                            color: context.appColors.onScrim))
                  ]))));

  /// 点击确认文字，长按继续录音；Flutter手势竞争保证长按结束不会顺带触发文字发送。
  Widget _confirm(AppColorScheme colors, bool recognizing, bool noText) =>
      Semantics(
          identifier: 'chat.voice.confirm',
          button: true,
          enabled: !recognizing &&
              !_sending &&
              (!noText || _draft.remainingDurationMs >= 1000),
          label: '发送文字，长按继续说话',
          child: GestureDetector(
            onTap: recognizing || noText || _sending
                ? null
                : () => unawaited(_send(false)),
            onLongPressStart:
                recognizing || _sending || _draft.remainingDurationMs < 1000
                    ? null
                    : (details) =>
                        unawaited(startRecord(origin: details.globalPosition)),
            child: Container(
                width: 88,
                height: 88,
                decoration: BoxDecoration(
                    color: noText
                        ? colors.onScrim.withValues(alpha: .12)
                        : colors.onScrim,
                    shape: BoxShape.circle),
                alignment: Alignment.center,
                child: recognizing || _sending
                    ? SizedBox(
                        width: 28,
                        height: 28,
                        child: CircularProgressIndicator(
                            strokeWidth: 4,
                            color: colors.primary,
                            backgroundColor:
                                colors.primary.withValues(alpha: .3)))
                    : Icon(AppIcons.check,
                        size: 36,
                        color: noText
                            ? colors.onScrim.withValues(alpha: .3)
                            : colors.primary)),
          ));

  /// 编辑面板跟随真实键盘Insets，表情使用已有目录，禁止使用设计键盘截图。
  Widget _editingPanel(
          AppColorScheme colors, double keyboard, double editProgress) =>
      Positioned(
          bottom: 0,
          left: 0,
          right: 0,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ClipRect(
                child: Align(
                    heightFactor: editProgress,
                    child: Container(
                        height: 44,
                        color: colors.surface,
                        child: Row(children: [
                          Semantics(
                              identifier: 'chat.voice.emoji',
                              button: true,
                              label: _emoji ? '显示键盘' : '表情',
                              child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () {
                                    setState(() => _emoji = !_emoji);
                                    if (_emoji) {
                                      _keyboardPanel!.showEmoji(_focus);
                                    } else {
                                      _keyboardPanel!.showSystem(_focus);
                                    }
                                  },
                                  child: SizedBox(
                                      width: 52,
                                      height: 44,
                                      child: Icon(
                                          _emoji
                                              ? AppIcons.inputKeyboard
                                              : AppIcons.emoji,
                                          size: 24,
                                          color: colors.textPrimary)))),
                          // 群聊有选人入口时才显示提及操作。
                          if (widget.mentionPicker != null)
                            Semantics(
                                identifier: 'chat.voice.at',
                                button: true,
                                label: '提及成员',
                                child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => unawaited(_pickMentions()),
                                    child: SizedBox(
                                        width: 52,
                                        height: 44,
                                        child: Icon(AppIcons.a,
                                            size: 24,
                                            color: colors.textPrimary)))),
                        ])))),
            if (_emoji || _keyboardPanel!.returningToSystem)
              SizedBox(
                  height: keyboard,
                  child: EmojiPicker(
                      voicePreview: true,
                      onEmojiClick: (data) => _insert(data['name'] as String),
                      onDeleteClick: _text.text.isEmpty
                          ? null
                          : () {
                              final selection = _text.selection;
                              if (selection.isValid && !selection.isCollapsed) {
                                _insert('');
                              } else {
                                _text.value =
                                    deleteMessageCharacterBefore(_text.value);
                              }
                            })),
            if (!_emoji && !_keyboardPanel!.returningToSystem)
              SizedBox(height: keyboard),
          ]));

  @override
  void dispose() {
    _closed = true;
    _recognition++;
    _networkHint?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _keyboardPanel?.dispose();
    unawaited(_recorder.cancelRecord().whenComplete(_recorder.dispose));
    unawaited(_draft.dispose());
    _text.dispose();
    _focus.dispose();
    _wave.dispose();
    super.dispose();
  }
}

/// 气泡背景与尾角属于同一容器，文字和波形不使用截图拼接。
class _VoiceBubble extends CustomPainter {
  const _VoiceBubble(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(
          Rect.fromLTWH(0, 0, size.width, size.height - 8),
          const Radius.circular(12)))
      ..moveTo(size.width / 2 - 8, size.height - 8)
      ..lineTo(size.width / 2, size.height)
      ..lineTo(size.width / 2 + 8, size.height - 8)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_VoiceBubble old) => old.color != color;
}

/// 固定22条音量柱的位置，在真实音量约束的不规则目标之间原地插值，不横向推进。
class _VoiceWave extends CustomPainter {
  const _VoiceWave(this.color, this.phase, this.from, this.to);
  final Color color;

  /// 当前原地形变的进度，0至1；没有新音量时不循环变化。
  final double phase;

  /// 每条固定位置音量柱的起点，值在0至1内，不搬移历史样本。
  final List<double> from;

  /// 每条固定位置音量柱的目标，均不超过当前真实音量映射值。
  final List<double> to;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2;
    for (var i = 0; i < 22; i++) {
      final height = 3 + 20 * (from[i] + (to[i] - from[i]) * phase);
      final x = i * size.width / 22 + 2;
      canvas.drawLine(Offset(x, (size.height - height) / 2),
          Offset(x, (size.height + height) / 2), paint);
    }
  }

  @override
  bool shouldRepaint(_VoiceWave old) =>
      old.phase != phase ||
      old.from != from ||
      old.to != to ||
      old.color != color;
}

/// 底部弧形只表示当前按住区域，与波形气泡共用取消状态。
class _VoiceArc extends CustomPainter {
  const _VoiceArc(this.colors, this.cancel);
  final AppColorScheme colors;
  final bool cancel;
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(0, 44)
      ..quadraticBezierTo(size.width / 2, -40, size.width, 44)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
        path,
        Paint()
          ..shader = LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: cancel
                      ? [
                          Color.alphaBlend(colors.scrim.withValues(alpha: .2),
                              colors.voiceBackdropEnd),
                          Color.alphaBlend(colors.scrim.withValues(alpha: .2),
                              colors.voiceBackdropEnd),
                        ]
                      : [
                          colors.onScrim.withValues(alpha: .6),
                          colors.onScrim.withValues(alpha: .8)
                        ])
              .createShader(Offset.zero & size));
    // 取消态为纯暗色弧形，设计中没有普通录音的浅色描边。
    if (cancel) return;
    final arc = Path()
      ..moveTo(0, 44)
      ..quadraticBezierTo(size.width / 2, -40, size.width, 44);
    canvas.drawPath(
        arc,
        Paint()
          ..color = colors.onScrim.withValues(alpha: .5)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4);
  }

  @override
  bool shouldRepaint(_VoiceArc old) =>
      old.colors != colors || old.cancel != cancel;
}

import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';

import '../../core/common/widget/controls_button.dart';
import '../controls/call_audio_route_button.dart';
import 'group_call_layout.dart';

/// 群/多人通话的两排操作区，录制按服务器确认的阶段展示。
class GroupCallControls extends StatelessWidget {
  const GroupCallControls({
    super.key,
    required this.incoming,
    required this.connected,
    required this.ended,
    required this.retryable,
    required this.microphoneOn,
    required this.cameraOn,
    required this.canFlip,
    required this.onEnd,
    required this.onAccept,
    required this.onMicrophone,
    required this.onCamera,
    required this.onFlip,
    this.onRetry,
    this.speakerOn = false,
    this.video = false,
    this.onSpeaker,
    this.audioOutputActions,
    this.canOpenMicrophone = true,
    this.canOpenCamera = true,
    this.microphonePending = false,
    this.cameraPending = false,
    this.microphoneHint,
    this.cameraHint,
    this.showRecording = true,
    this.recording = false,
    this.recordingScheduled = false,
    this.recordingPending = false,
    this.onRecord,
    this.accepting = false,
  });

  /// 应用内已点击接听、仍在自检与接入中；接听钮置灰并展示加载，拒绝保持可点。
  final bool accepting;

  /// 尚未接听的被叫只显示拒绝与接听。
  final bool incoming;

  /// 接通后统一显示挂断，不沿用设计样例中冲突的取消文案。
  final bool connected;

  /// 已结束快照不得继续操纵设备。
  final bool ended;

  /// 只有生命周期控制器允许时才能重新发起新场次。
  final bool retryable;

  /// SDK的本端麦克风、摄像头实际状态。
  final bool microphoneOn, cameraOn;

  /// 由 SDK 当前音频路由决定扬声器是否开启。
  final bool speakerOn;

  /// 视频场次可使用系统通话设备选择器，即使本机镜头已关闭。
  final bool video;

  /// 鸿蒙浮层提供通话设备指令和输出源菜单。
  final CallAudioOutputActions? audioOutputActions;

  /// 已知策略只限制开启；成员仍可关闭已经开启的本人设备。
  final bool canOpenMicrophone, canOpenCamera;

  /// 等待真实设备结果时禁止重复提交，不提前翻转实际状态图标。
  final bool microphonePending, cameraPending;

  /// 当前会控给出的限制、等待或失败原因。
  final String? microphoneHint, cameraHint;

  /// 设备确认具备前后摄像头时允许显示翻转入口。
  final bool canFlip;

  /// 拒绝、取消或确认挂断当前场次，已结束时退出结果页。
  final VoidCallback onEnd;

  /// 接听当前有效邀请；系统已提交接听时为空。
  final VoidCallback? onAccept;

  /// 本人设备操作复用权限检查和 SDK 错误处理。
  final VoidCallback onMicrophone, onCamera;

  /// 切换本机听筒和免提，与群会控权限无关。
  final VoidCallback? onSpeaker;

  /// 请求 SDK 切换前后摄像头，无媒体执行入口的预览可传空。
  final VoidCallback? onFlip;

  /// 可选的重新呼叫入口，创建新通话而不恢复旧场次。
  final VoidCallback? onRetry;

  /// 由场次发起人身份决定入口显隐，隐藏时保留左侧位置让退出操作居中。
  final bool showRecording;

  /// 服务器已确认当前片段开始，按钮用于结束这个片段。
  final bool recording;

  /// 发起人已选择在接通后录制，等待时可以撤销。
  final bool recordingScheduled;

  /// 保存片段期间保留服务器最近确认的状态并禁止重复操作。
  final bool recordingPending;

  /// 由当前场次处理预约、取消预约或实际片段的开始与结束。
  final VoidCallback? onRecord;

  @override
  Widget build(BuildContext context) {
    // 多人来电沿用原位置和操作；系统已提交接听时仅提供取消。
    if (incoming && !ended) {
      if (onAccept == null) {
        return Center(
          child: _button(
            context,
            'reject',
            AppLocalization.of(context).callCancel,
            onEnd,
            imagePath: 'call_assets/hangup.png',
          ),
        );
      }
      return Padding(
        padding: const EdgeInsets.only(left: 60, right: 72),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _button(context, 'reject', '拒绝', onEnd,
                imagePath: 'call_assets/hangup.png'),
            _button(
              context,
              'accept',
              '接听',
              accepting ? null : onAccept,
              imagePath: 'call_assets/dialing.png',
              pending: accepting,
              pendingLabel: '正在接入...',
            ),
          ],
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 上排集中本机设备，音频按钮按通话类型显示当前输出或设备入口。
        _row([
          _button(
            context,
            'microphone',
            microphoneOn ? '麦克风已开' : '麦克风已关',
            ended || microphonePending || (!microphoneOn && !canOpenMicrophone)
                ? null
                : onMicrophone,
            imagePath: microphoneOn
                ? 'call_assets/mute.png'
                : 'call_assets/mute_on.png',
            pending: microphonePending,
            hint: microphoneHint,
          ),
          _speakerButton(context),
          _button(
            context,
            'camera',
            cameraOn ? '摄像头已开' : '摄像头已关',
            ended || cameraPending || (!cameraOn && !canOpenCamera)
                ? null
                : onCamera,
            imagePath: cameraOn
                ? 'call_assets/camera_on.png'
                : 'call_assets/camera_off.png',
            pending: cameraPending,
            hint: cameraHint,
          ),
        ]),
        const SizedBox(height: 40),
        _outgoingActions(context),
      ],
    );
  }

  /// 主叫和接通页的下排保留录制、退出及重呼操作。
  Widget _outgoingActions(BuildContext context) => _row([
    if (showRecording)
      _button(
        context,
        'record',
        recording
            ? '结束录制'
            : recordingScheduled
            ? '取消录制'
            : '录制通话',
        !ended && !recordingPending ? onRecord : null,
        icon: Icons.adjust,
        background: recording ? context.appColors.danger : null,
        pending: recordingPending,
        pendingLabel: '正在保存录制',
      )
    else
      const SizedBox(width: 60),
    _button(
      context,
      'end',
      retryable || (!connected && !ended)
          ? '取消'
          : connected
          ? '挂断'
          : '关闭',
      onEnd,
      imagePath: 'call_assets/hangup.png',
    ),
    if (retryable)
      _button(
        context,
        'retry',
        '重新呼叫',
        onRetry,
        imagePath: 'call_assets/dialing.png',
      )
    else if (canFlip && connected && cameraOn && !ended)
      ControlsButton(
        dimension: 60,
        labelSpacing: 8,
        labelMaxLines: 1,
        semanticsIdentifier: 'call.group.flip',
        // 字体库缺少双循环翻转字形，复用 SDK 既有同语义资源。
        imgUrl: ControlsButton.cameraFlipImage,
        imgHeight: 60,
        tips: '翻转摄像头',
        textColor: context.appColors.onScrim,
        backgroundColor: Colors.transparent,
        // 摄像头开关尚未确认时不能同时切换镜头。
        onTap: cameraPending ? null : onFlip,
      )
    else
      const SizedBox(width: 60),
  ]);

  /// 已结束的场次只显示禁用按钮，避免原生选择器继续修改音频输出。
  Widget _speakerButton(BuildContext context) {
    final text = AppLocalization.of(context);
    Widget button(bool on, VoidCallback? select, {VoidCallback? onLongPress}) => _button(
      context,
      'speaker',
      on ? text.callSpeakerIsOn : text.callSpeakerIsOff,
      select,
      imagePath: on ? 'call_assets/handsfree_on.png' : 'call_assets/handsfree.png',
      onLongPress: onLongPress,
    );
    final select = onSpeaker;
    if (ended || select == null) {
      return button(speakerOn, ended ? null : select);
    }
    return CallAudioRouteButton(
      identifier: 'call.group.speaker',
      connected: connected,
      speakerOn: speakerOn,
      onSpeaker: select,
      buildSpeaker: button,
      audioOutputActions: audioOutputActions,
    );
  }

  /// 两排共用三列位置，宽屏按可用宽度展开并限制最远按钮的距离，空位仍保留。
  Widget _row(List<Widget> children) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      // 最大档五个汉字宽约 105，另外保留左右间距。窄屏均分三列，避免挤掉末字。
      final columnWidth = (width / 3).clamp(0.0, 112.0).toDouble();
      // 手机沿用相邻圆心间距 126，空间不足时由父约束收窄整排。
      final rowWidth = useWideGroupCallLayout(context, width)
          ? (width * 0.75).clamp(0.0, 640.0).toDouble()
          : 2 * 126.0 + columnWidth;
      return Center(
        child: SizedBox(
          width: rowWidth,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: children
                .map((child) => SizedBox(width: columnWidth, child: child))
                .toList(),
          ),
        ),
      );
    },
  );

  /// 旧版设备和接挂操作使用自带圆底的资源，群通话专有的录制仍使用独立图标。
  Widget _button(
    BuildContext context,
    String id,
    String label,
    VoidCallback? onTap, {
    String imagePath = '',
    IconData? icon,
    Color? background,
    bool pending = false,
    String pendingLabel = '正在等待设备确认',
    String? hint,
    VoidCallback? onLongPress,
  }) {
    final colors = context.appColors;
    final button = Opacity(
      opacity: onTap == null ? .45 : 1,
      child: ControlsButton(
        imgUrl: imagePath,
        imgHeight: 60,
        icon: icon,
        iconSize: 32,
        dimension: 60,
        labelSpacing: incoming ? 22 : 8,
        labelMaxLines: 1,
        tips: label,
        semanticsIdentifier: 'call.group.$id',
        backgroundColor: icon == null
            ? Colors.transparent
            : background ?? colors.groupCallControlBackground,
        imgColor: icon == null ? null : colors.onScrim,
        textColor: colors.onScrim,
        onTap: onTap,
        onLongPress: onLongPress,
      ),
    );
    // 等待设备或录制结果时，在原圆钮上叠加进度提示。
    return Tooltip(
      message: hint ?? (pending ? pendingLabel : label),
      // 音频菜单与提示共用一块按钮，长按交给系统输出源选择。
      triggerMode: onLongPress != null ? TooltipTriggerMode.manual : null,
      child: Stack(
        alignment: Alignment.topCenter,
        children: [
          button,
          if (pending)
            Positioned(
              top: 18,
              child: Semantics(
                label: pendingLabel,
                liveRegion: true,
                child: SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: colors.onScrim,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import '../../core/common/widget/controls_button.dart';
import 'call_audio_route_button.dart';

/// 只呈现单聊控件；生产和预览传入相同事实及动作，按钮不自行订阅 SDK。
class SingleCallControls extends StatelessWidget {
  const SingleCallControls(
      {super.key,
      required this.video,
      required this.incoming,
      required this.accepted,
      required this.microphoneOn,
      required this.speakerOn,
      required this.cameraOn,
      required this.onEnd,
      required this.onAccept,
      required this.onMicrophone,
      required this.onSpeaker,
      required this.onCamera,
      required this.onFlip,
      this.backgroundBlur,
      this.accepting = false,
      this.audioOutputActions});

  /// 应用内已点击接听、仍在自检与接入中；接听按钮置灰并显示加载，拒接保持可点。
  final bool accepting;

  /// 当前媒体是否为视频。
  final bool video;

  /// 当前是否为尚未接听的被叫。
  final bool incoming;

  /// 当前是否已经连接。
  final bool accepted;

  /// 本端麦克风事实。
  final bool microphoneOn;

  /// 当前路由是否为扬声器。
  final bool speakerOn;

  /// 本端摄像头事实。
  final bool cameraOn;

  /// 拒绝、取消或挂断入口。
  final VoidCallback onEnd;

  /// 接听当前邀请；系统已经提交接听时为空。
  final VoidCallback? onAccept;

  /// 切换本端麦克风。
  final VoidCallback onMicrophone;

  /// 切换声音路由。
  final VoidCallback onSpeaker;

  /// 鸿蒙浮层提供通话设备指令和输出源菜单。
  final CallAudioOutputActions? audioOutputActions;

  /// 切换本端摄像头。
  final VoidCallback onCamera;

  /// 翻转本端镜头。
  final VoidCallback onFlip;

  /// 本场虚化选择与切换动作。未接入虚化的平台保留空列。
  final ({bool selected, VoidCallback onTap})? backgroundBlur;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalization.of(context);
    final connecting = incoming && onAccept == null;
    final end = _button(
      context,
      'end',
      'call_assets/hangup.png',
      connecting
          ? l10n.callCancel
          : incoming
          ? l10n.callRejectAction
          : accepted
              ? l10n.callHangUp
              : l10n.callCancel,
      onEnd,
    );
    if (connecting) return _row([end]);
    final accept = _button(
      context,
      'accept',
      'call_assets/dialing.png',
      l10n.callAcceptAction,
      accepting ? null : onAccept,
      pending: accepting,
    );
    // 单聊语音不提供摄像头，主被叫接通后共用一排麦克风、挂断和扬声器。
    if (!video) {
      return _row(
        incoming
            ? [end, accept]
            : [_microphone(context), end, _speaker(context)],
      );
    }
    // 只有视频邀请使用两排按钮，镜头关闭时仍保留翻转按钮的列位。
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _row([_microphone(context), _speaker(context), _camera(context)]),
        const SizedBox(height: 32),
        _row(
          incoming
              ? [end, const SizedBox.shrink(), accept]
              : [
                  if (backgroundBlur case final action?)
                    _blurButton(context, action)
                  else
                    const SizedBox.shrink(),
                  end,
                  // 镜头翻转与群通话使用相同的完整圆钮。
                  _button(
                    context,
                    'flip',
                    ControlsButton.cameraFlipImage,
                    l10n.callSwitchCamera,
                    cameraOn ? onFlip : null,
                  ),
                ],
        ),
      ],
    );
  }

  /// 视频两排共用 34 逻辑像素边距，语音按来电角色保留原有列位。
  Widget _row(List<Widget> children) => Padding(
        padding: EdgeInsets.symmetric(
            horizontal: video ? 34 : (incoming ? 0 : 22)),
        child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: children.map((child) => Expanded(child: child)).toList()),
      );

  /// 关闭镜头后仍可预选虚化，不跟随翻转按钮禁用。
  Widget _blurButton(
    BuildContext context,
    ({bool selected, VoidCallback onTap}) action,
  ) {
    final colors = context.appColors;
    return ControlsButton(
      semanticsIdentifier: 'call.backgroundBlur',
      icon: AppIcons.blur,
      iconSize: 32,
      dimension: 60,
      labelMaxLines: 1,
      tips: action.selected ? '虚化已开' : '背景虚化',
      backgroundColor: colors.singleCallControlBackground(
        selected: action.selected,
      ),
      imgColor: action.selected ? colors.callHintBackground : colors.onScrim,
      textColor: colors.onScrim,
      onTap: action.onTap,
    );
  }

  Widget _microphone(BuildContext context) {
    final on = microphoneOn;
    final text = AppLocalization.of(context);
    return _button(
      context,
      'microphone',
      on ? 'call_assets/mute.png' : 'call_assets/mute_on.png',
      on ? text.callMicrophoneIsOn : text.callMicrophoneIsOff,
      onMicrophone,
    );
  }

  /// 提供输出源菜单时，语音与视频共用扬声器的短按和长按操作。
  Widget _speaker(BuildContext context) {
    final text = AppLocalization.of(context);
    Widget button(bool on, VoidCallback select, {VoidCallback? onLongPress}) => _button(
      context,
      'speaker',
      on ? 'call_assets/handsfree_on.png' : 'call_assets/handsfree.png',
      on ? text.callSpeakerIsOn : text.callSpeakerIsOff,
      select,
      onLongPress: onLongPress,
    );
    return CallAudioRouteButton(
      identifier: 'call.speaker',
      connected: accepted,
      speakerOn: speakerOn,
      onSpeaker: onSpeaker,
      buildSpeaker: button,
      audioOutputActions: audioOutputActions,
    );
  }

  Widget _camera(BuildContext context) {
    final on = cameraOn;
    final text = AppLocalization.of(context);
    return _button(
      context,
      'camera',
      on ? 'call_assets/camera_on.png' : 'call_assets/camera_off.png',
      on ? text.callCameraIsOn : text.callCameraIsOff,
      onCamera,
    );
  }

  /// 原版实心素材自带圆底，按当前通话页的 60 像素按钮绘制。
  Widget _button(
    BuildContext context,
    String id,
    String imagePath,
    String label,
    VoidCallback? onTap, {
    VoidCallback? onLongPress,
    bool pending = false,
  }) {
    final colors = context.appColors;
    final button = Opacity(
      opacity: pending ? .55 : 1,
      child: ControlsButton(
        imgUrl: imagePath,
        imgHeight: 60,
        dimension: 60,
        labelMaxLines: 1,
        tips: label,
        semanticsIdentifier: 'call.$id',
        backgroundColor: Colors.transparent,
        textColor: colors.onScrim,
        onTap: onTap,
        onLongPress: onLongPress,
      ),
    );
    if (!pending) return button;
    return Stack(
      alignment: Alignment.topCenter,
      children: [
        button,
        Positioned(
          top: 18,
          child: Semantics(
            label: '正在接入...',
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
    );
  }
}

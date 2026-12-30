import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/material.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart'
    show AppChatLocalizedText, AppLocalization, AppLocalizedText;
import 'package:tencent_calls_uikit/src/manager/call_manager.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart';
import 'package:tencent_calls_uikit/src/view/callview/core/common/widget/controls_button.dart';

import '../../core/common/call_colors.dart';

/// 按接听状态显示多人操作区，设备请求交给通话管理器和会控处理。
class MultiCallControlsWidget extends StatefulWidget {
  /// 展开或收起时向宿主报告新的操作区高度。
  final ValueChanged<double>? onHeightChanged;

  const MultiCallControlsWidget({super.key, this.onHeightChanged});

  @override
  State<MultiCallControlsWidget> createState() =>
      _MultiCallControlsWidgetState();
}

/// 保存多人操作区的展开状态，媒体状态仍由通话组件提供。
class _MultiCallControlsWidgetState extends State<MultiCallControlsWidget> {
  final double bigBtnHeight = 56;
  final double smallBtnHeight = 42;
  final double edge = 40;
  final double bottomEdge = 16;
  final double collapsedBottomEdge = 28;
  final int duration = 300;
  final int btnWidth = 100;

  bool isFunctionExpand = false;
  late AppLocalizedText _l10n;

  @override
  void initState() {
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    _l10n = AppLocalization.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([
        CallStore.shared.state.selfInfo,
        CallStore.shared.state.activeCall,
        GlobalState.instance.answeringCallId,
      ]),
      builder: (context, child) {
        final selfInfo = CallStore.shared.state.selfInfo.value;
        final call = CallStore.shared.state.activeCall.value;
        if (selfInfo.status == CallParticipantStatus.waiting &&
            selfInfo.id != call.inviterId) {
          final accepting =
              call.callId.isNotEmpty &&
              GlobalState.instance.answeringCallId.value == call.callId;
          return _buildWaitingFunctionView(accepting: accepting);
        } else {
          return _buildAcceptedFunctionView(context);
        }
      },
    );
  }

  _buildWaitingFunctionView({bool accepting = false}) {
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [_getRejectButton(), _getAcceptButton(accepting: accepting)],
        ),
        const SizedBox(height: 40),
      ],
    );
  }

  _buildAcceptedFunctionView(BuildContext context) {
    Curve curve = Curves.easeInOut;
    return ClipRRect(
      borderRadius: const BorderRadius.only(
        topLeft: Radius.circular(16.0),
        topRight: Radius.circular(16.0),
      ),
      child: GestureDetector(
        onVerticalDragUpdate: (details) =>
            _functionWidgetVerticalDragUpdate(details),
        child: AnimatedContainer(
          curve: curve,
          height: isFunctionExpand ? 210 : 115,
          duration: Duration(milliseconds: duration),
          color: const Color.fromRGBO(52, 56, 66, 1.0),
          child: Stack(
            children: [
              AnimatedPositioned(
                curve: curve,
                duration: Duration(milliseconds: duration),
                left: isFunctionExpand
                    ? ((MediaQuery.of(context).size.width / 4) - (btnWidth / 2))
                    : (MediaQuery.of(context).size.width * 2 / 6 -
                          btnWidth / 2),
                bottom: isFunctionExpand
                    ? bottomEdge + bigBtnHeight + edge
                    : collapsedBottomEdge,
                child: _getAnimatedMicButton(isFunctionExpand),
              ),
              AnimatedPositioned(
                curve: curve,
                duration: Duration(milliseconds: duration),
                left: isFunctionExpand
                    ? (MediaQuery.of(context).size.width / 2 - btnWidth / 2)
                    : (MediaQuery.of(context).size.width * 3 / 6 -
                          btnWidth / 2),
                bottom: isFunctionExpand
                    ? bottomEdge + bigBtnHeight + edge
                    : collapsedBottomEdge,
                child: _getAnimatedSpeakerPhoneButton(isFunctionExpand),
              ),
              AnimatedPositioned(
                curve: curve,
                duration: Duration(milliseconds: duration),
                left: isFunctionExpand
                    ? (MediaQuery.of(context).size.width * 3 / 4 - btnWidth / 2)
                    : (MediaQuery.of(context).size.width * 4 / 6 -
                          btnWidth / 2),
                bottom: isFunctionExpand
                    ? bottomEdge + bigBtnHeight + edge
                    : collapsedBottomEdge,
                child: _getAnimatedCameraButton(isFunctionExpand),
              ),
              AnimatedPositioned(
                curve: curve,
                duration: Duration(milliseconds: duration),
                left: isFunctionExpand
                    ? (MediaQuery.of(context).size.width / 2 - btnWidth / 2)
                    : (MediaQuery.of(context).size.width * 5 / 6 -
                          btnWidth / 2),
                bottom: isFunctionExpand ? bottomEdge : collapsedBottomEdge,
                child: _getAnimatedHangupButton(isFunctionExpand),
              ),
              AnimatedPositioned(
                curve: curve,
                duration: Duration(milliseconds: duration),
                left:
                    (MediaQuery.of(context).size.width / 6 -
                    smallBtnHeight / 2),
                bottom: isFunctionExpand
                    ? bottomEdge + smallBtnHeight / 4 + 22
                    : bottomEdge + 35,
                child: InkWell(
                  onTap: () {
                    isFunctionExpand = !isFunctionExpand;
                    widget.onHeightChanged?.call(isFunctionExpand ? 210 : 115);
                    setState(() {});
                  },
                  child: Transform(
                    alignment: Alignment.center,
                    transform: Matrix4.identity()
                      ..scale(1.0, isFunctionExpand ? 1.0 : -1.0, 1.0),
                    child: Image.asset(
                      'call_assets/arrow.png',
                      package: 'tuikit_atomic_x',
                      width: smallBtnHeight,
                    ),
                  ),
                ),
              ),
              AnimatedPositioned(
                curve: curve,
                duration: Duration(milliseconds: duration),
                left:
                    (MediaQuery.of(context).size.width * 3 / 4 -
                    bigBtnHeight / 2 -
                    20),
                bottom: isFunctionExpand
                    ? bottomEdge + smallBtnHeight / 4
                    : bottomEdge + 35,
                child: AnimatedOpacity(
                  duration: Duration(milliseconds: duration),
                  opacity: isFunctionExpand ? 1.0 : 0.0,
                  child: IgnorePointer(
                    ignoring: !isFunctionExpand,
                    child: ValueListenableBuilder(
                      valueListenable: DeviceStore.shared.state.cameraStatus,
                      builder: (context, value, child) {
                        if (value != DeviceStatus.on) {
                          return SizedBox(
                            width: btnWidth.toDouble(),
                            height: 28,
                          );
                        }
                        return _getSwitchCameraSmallButton();
                      },
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _getSwitchCameraSmallButton() {
    return ControlsButton(
      imgUrl: "call_assets/switch_camera.png",
      tips: '',
      textColor: CallColors.colorG7,
      imgHeight: 28,
      imgOffsetX: -16,
      onTap: CallManager.instance.flipCamera,
    );
  }

  _functionWidgetVerticalDragUpdate(DragUpdateDetails details) {
    if (details.delta.dy < 0 && !isFunctionExpand) {
      isFunctionExpand = true;
      widget.onHeightChanged?.call(210);
    } else if (details.delta.dy > 0 && isFunctionExpand) {
      isFunctionExpand = false;
      widget.onHeightChanged?.call(115);
    }
    setState(() {});
  }

  Widget _getRejectButton() {
    return ControlsButton(
      imgUrl: "call_assets/hangup.png",
      tips: _l10n.callHangUp,
      textColor: CallColors.colorG7,
      imgHeight: 60,
      onTap: () {
        CallManager.instance.reject();
      },
    );
  }

  Widget _getAcceptButton({bool accepting = false}) {
    final button = Opacity(
      opacity: accepting ? .55 : 1,
      child: ControlsButton(
        imgUrl: "call_assets/dialing.png",
        tips: _l10n.callAcceptAction,
        textColor: CallColors.colorG7,
        imgHeight: 60,
        onTap: accepting
            ? null
            : () {
                CallManager.instance.accept();
              },
      ),
    );
    if (!accepting) return button;
    return Stack(
      alignment: Alignment.topCenter,
      children: [
        button,
        const Positioned(
          top: 18,
          child: SizedBox.square(
            dimension: 24,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: CallColors.colorG7,
            ),
          ),
        ),
      ],
    );
  }

  Widget _getAnimatedMicButton(bool isFunctionExpand) {
    return ValueListenableBuilder(
      valueListenable: DeviceStore.shared.state.microphoneStatus,
      builder: (context, value, child) {
        return ControlsButton(
          imgUrl: value == DeviceStatus.on
              ? "call_assets/mute.png"
              : "call_assets/mute_on.png",
          tips: isFunctionExpand
              ? (value == DeviceStatus.on
                    ? _l10n.callMicrophoneIsOn
                    : _l10n.callMicrophoneIsOff)
              : '',
          textColor: CallColors.colorG7,
          imgHeight: isFunctionExpand ? bigBtnHeight : smallBtnHeight,
          onTap: () {
            if (value == DeviceStatus.on) {
              CallManager.instance.closeLocalMicrophone();
            } else {
              CallManager.instance.openLocalMicrophone();
            }
          },
          useAnimation: true,
          duration: Duration(milliseconds: duration),
        );
      },
    );
  }

  Widget _getAnimatedSpeakerPhoneButton(bool isFunctionExpand) {
    return ValueListenableBuilder(
      valueListenable: DeviceStore.shared.state.currentAudioRoute,
      builder: (context, value, child) {
        return ControlsButton(
          imgUrl: value == AudioRoute.speakerphone
              ? "call_assets/handsfree_on.png"
              : "call_assets/handsfree.png",
          tips: isFunctionExpand
              ? (value == AudioRoute.speakerphone
                    ? _l10n.callSpeakerIsOn
                    : _l10n.callSpeakerIsOff)
              : '',
          textColor: CallColors.colorG7,
          imgHeight: isFunctionExpand ? bigBtnHeight : smallBtnHeight,
          onTap: () {
            if (value == AudioRoute.speakerphone) {
              CallManager.instance.setAudioRoute(AudioRoute.earpiece);
            } else {
              CallManager.instance.setAudioRoute(AudioRoute.speakerphone);
            }
          },
          useAnimation: true,
          duration: Duration(milliseconds: duration),
        );
      },
    );
  }

  Widget _getAnimatedCameraButton(bool isFunctionExpand) {
    return ValueListenableBuilder(
      valueListenable: DeviceStore.shared.state.cameraStatus,
      builder: (context, value, child) {
        return ControlsButton(
          imgUrl: value == DeviceStatus.on
              ? "call_assets/camera_on.png"
              : "call_assets/camera_off.png",
          tips: isFunctionExpand
              ? (value == DeviceStatus.on
                    ? _l10n.callCameraIsOn
                    : _l10n.callCameraIsOff)
              : '',
          textColor: CallColors.colorG7,
          imgHeight: isFunctionExpand ? bigBtnHeight : smallBtnHeight,
          onTap: CallManager.instance.toggleCamera,
          useAnimation: true,
          duration: Duration(milliseconds: duration),
        );
      },
    );
  }

  Widget _getAnimatedHangupButton(bool isFunctionExpand) {
    return ControlsButton(
      imgUrl: "call_assets/hangup.png",
      textColor: CallColors.colorG7,
      imgHeight: isFunctionExpand ? bigBtnHeight : smallBtnHeight,
      onTap: () {
        CallManager.instance.hangup();
      },
      useAnimation: true,
      duration: Duration(milliseconds: duration),
    );
  }
}

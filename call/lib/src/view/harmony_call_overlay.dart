import 'dart:async';

import 'package:app_service/app_service.dart' show appLogger;
import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';
import 'package:tuikit_atomic_x/atomicx.dart' show CallMediaType, LoginStore;

import '../common/utils/error_parser.dart';
import '../control/harmony_group_control_media.dart';
import '../manager/call_duration_limit.dart';
import '../manager/call_manager.dart';
import '../manager/call_push_channel.dart';
import '../manager/group_control_lifecycle.dart';
import '../state/global_state.dart';
import '../state/group_call_metadata.dart';
import '../state/group_control_state.dart';
import '../tui_call_kit.dart';
import '../tui_call_kit_impl.dart';

import 'call_presentation_theme.dart';
import 'callview/public/controls/call_audio_output_menu.dart';
import 'callview/public/controls/call_audio_route_button.dart';
import 'callview/public/controls/single_call_controls.dart';
import 'callview/public/float/call_compact_widget.dart';
import 'callview/public/float/call_minimize_button.dart';
import 'callview/public/float/call_scene.dart';
import 'callview/public/hint/call_hint_messages.dart';
import 'callview/public/hint/timer_widget.dart';
import 'callview/public/multi/group_call_header_actions.dart';
import 'callview/public/multi/group_call_hangup_dialog.dart';
import 'callview/public/multi/group_call_management_flow.dart';
import 'callview/public/multi/group_call_recording_action.dart';
import 'callview/public/multi/group_device_open_dialog.dart';
import 'callview/public/participant/call_participant_pane.dart';
import 'component/incoming_banner/incoming_banner_widget.dart';
import 'harmony_group_call_invitation.dart';
import 'harmony_group_call_view.dart';
import 'outgoing_call_preparation.dart';
import 'outgoing_call_scene.dart';

/// 在鸿蒙宿主上用共享 Flutter 组件呈现单聊和多人通话，原生插件持有通话状态。
class HarmonyCallOverlay extends StatefulWidget {
  const HarmonyCallOverlay({super.key, required this.child, this.outgoing});

  /// 允许独立挂载浮层时注入发起流程，默认使用鸿蒙通话实例。
  final OutgoingCallPreparation? outgoing;

  /// OA 的导航和聊天页面保留在全屏、横幅及小窗下面。
  final Widget child;

  @override
  State<HarmonyCallOverlay> createState() => _HarmonyCallOverlayState();
}

/// 管理与原生 SDK 的展示订阅及当前会话的 Flutter 小窗位置。
class _HarmonyCallOverlayState extends State<HarmonyCallOverlay>
    with WidgetsBindingObserver {
  // 独立通道避免腾讯 Flutter CallKit 后续初始化时覆盖鸿蒙事件监听。
  static const _channel = MethodChannel(
    'tencent_calls_uikit/harmony_presentation',
  );

  /// 原生迟迟未回包时释放当前批次，后续追加邀请可以继续发送。
  static const _inviteReplyTimeout = Duration(seconds: 10);

  /// 无法显示 Flutter 纹理的构建可以切回原生视频窗口。
  static const _useNativeVideo = bool.fromEnvironment(
    'OA_HARMONY_NATIVE_VIDEO',
  );

  /// 最新原生快照，通话内的导航页和管理面板订阅同一来源。
  final _callState = ValueNotifier<_HarmonyCallSnapshot?>(null);
  _HarmonyCallSnapshot? get _call => _callState.value;

  /// 群通话在宿主聊天导航之上，独立历史栈承载选人和管理面板。
  final _groupNavigator = GlobalKey<NavigatorState>();

  /// 选人保存后的完整重呼名单；空值沿用原呼叫名单，换场或关闭时清空。
  List<String>? _retryInvitees;

  /// 只有原生邀请请求排队，选人页面不等待上一批信令。
  ({String id, Future<void> done})? _pendingGroupInvite;

  /// SDK 只有开始和结束事件，通话期间轮询设备、资料和网络状态。
  Timer? _poll;

  /// 路由变化递增代次，过期请求结果不能恢复已结束通话。
  int _generation = 0;

  /// 屏蔽本机已撤下的原生展示，允许同一群通话以新的展示序号再次邀请。
  String? _locallyEndedId;
  bool _reading = false;

  /// 当前通话内的展示形态与拖动偏移，由 Flutter 本地管理。
  bool _compact = false;
  Offset _drag = Offset.zero;

  /// 单聊与多人布局均按场次和用户复用纹理，避免切换宫格时重新订阅。
  final Map<String, GlobalKey> _videoKeys = {};

  /// 接通后只在用户主动点击时交换主次画面。
  bool _localInMainView = false;

  /// 按展示会话和动作防重；等待退出确认与实际挂断分开，避免延误到期挂断。
  final Set<String> _pending = {};

  /// 使用原生接通时长与可信群截止点，到期后同一展示会话只挂断一次。
  late final _durationLimit = CallDurationLimit(onLimit: _endAtDurationLimit);

  /// 共享会控只在鸿蒙宿主注册，测试展示层无需初始化其他平台的通话引擎。
  GroupControlLifecycle? _groupControl;

  /// 与原生快照共用同一全屏区域，收到真实场次后停止显示发起名单。
  late final _outgoing = widget.outgoing ??
      (TUICallKit.usesNativeHarmonyCallKit
          ? TUICallKitImpl.instance.outgoingPreparation
          : null);

  /// 准备、取消和交接不改变原生快照，只刷新浮层内容。
  void _syncOutgoing() => setState(() {});

  /// 当前展示代次和 SDK 信令标识共同绑定本机设备适配。
  HarmonyGroupControlMedia? _groupMedia;

  /// 当前通话中仅显示一个开启确认，超时或换场自动拒绝。
  ({GroupControlDevice device, Completer<bool> response})? _deviceRequest;

  /// 当前通话的菜单锚点、设备事实及提交入口，换场时一起清除。
  ({Rect anchor, bool external, String? current, ValueChanged<String> select})?
      _audioMenu;

  @override
  void initState() {
    super.initState();
    _outgoing?.addListener(_syncOutgoing);
    if (TUICallKit.usesNativeHarmonyCallKit) {
      _groupControl = TUICallKitImpl.instance.harmonyGroupControl;
    }
    WidgetsBinding.instance.addObserver(this);
    _channel.setMethodCallHandler(_onNativeEvent);
    unawaited(_read(ready: true));
  }

  @override
  void dispose() {
    _outgoing?.removeListener(_syncOutgoing);
    WidgetsBinding.instance.removeObserver(this);
    _channel.setMethodCallHandler(null);
    _poll?.cancel();
    _clearGroupControl();
    _callState.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_read(ready: true));
  }

  /// 处理原生通话展示和消息状态，结束界面时作废在途读操作。
  Future<Object?> _onNativeEvent(MethodCall event) async {
    if (event.method == 'harmonyPipRestore') {
      // 仅系统还原同一已接通场次才展开，普通后台恢复保留原有小窗状态。
      final call = _call;
      if (mounted && _compact && call != null && call.accepted &&
          call.sdkCallId.isNotEmpty && call.sdkCallId == event.arguments) {
        setState(() => _compact = false);
      }
      return null;
    }
    if (event.method == 'harmonyCallMessageState') {
      final data = event.arguments;
      // 校验原生参数后交给 CallKit 复核登录账号，避免旧窗口更新聊天状态。
      if (mounted &&
          data is Map &&
          data['accountId'] is String &&
          data['callId'] is String &&
          data['status'] is String &&
          data['userData'] is String) {
        TUICallKitImpl.instance.handleHarmonyCallMessageState(
          account: data['accountId'] as String,
          callId: data['callId'] as String,
          status: data['status'] as String,
          userData: data['userData'] as String,
          details: data['details'] is Map ? data['details'] as Map : null,
        );
      }
      return null;
    }
    if (event.method == 'harmonyToast') {
      final data = event.arguments;
      // 原生事件可能在卸载边缘到达，只有当前页面的有效文字进入根提示层。
      if (!mounted || data is! Map) return null;
      final message = data['message'];
      if (message is! String || message.trim().isEmpty) return null;
      final durationMs = data['durationMs'];
      AppToast.show(
        message,
        context: context,
        duration: durationMs is int && durationMs > 0
            ? Duration(milliseconds: durationMs)
            : AppToast.defaultDuration,
      );
      return null;
    }
    if (event.method != 'harmonyPresentationChanged') {
      throw MissingPluginException(event.method);
    }
    if (event.arguments == true) {
      // 新路由通知优先于正在返回的旧快照，防止旧空快照撤掉新页面。
      _generation++;
      _startPolling();
      unawaited(_read());
    } else {
      _clearCall();
    }
    return null;
  }

  /// 通话已结束时立即撤掉页面并作废在途快照，避免残留不可操作的按钮。
  void _clearCall() {
    _generation++;
    AppToast.clear('call.signal');
    _poll?.cancel();
    _poll = null;
    _clearGroupControl();
    _finishRecording(_call);
    if (mounted && _call != null) {
      _closeGroupRoutes();
      setState(() {
        _callState.value = null;
        _retryInvitees = null;
        _audioMenu = null;
      });
    }
  }

  void _startPolling() {
    _poll ??= Timer.periodic(const Duration(milliseconds: 250), (_) {
      unawaited(_read());
    });
  }

  /// 通道串行读取，避免前一通电话的结果覆盖新会话。
  Future<void> _read({bool ready = false}) async {
    if (_reading) return;
    _reading = true;
    final generation = _generation;
    final cancelRevision = _outgoing?.cancelRevision;
    try {
      final data = await _channel.invokeMapMethod<String, Object?>(
        ready ? 'harmonyPresentationReady' : 'harmonyPresentationSnapshot',
        ready ? {'nativeVideo': _useNativeVideo} : null,
      );
      if (!mounted || generation != _generation) return;
      if (data == null) {
        // 即使原生结束事件未送达，也用只读快照确认通话已经消失。
        if (_call != null) _clearCall();
        return;
      }
      final next = _HarmonyCallSnapshotCodec.fromMap(data, _call?.group);
      // 浮层退出前读到的主叫快照可能晚于挂断返回，保留竞态中到达的新来电。
      if (!next.incoming && cancelRevision != _outgoing?.cancelRevision) return;
      // 前台恢复和迟到的展示事件可能读到尚未退出的 SDK 快照。
      if (next.id == _locallyEndedId) {
        if (_call == null) {
          _poll?.cancel();
          _poll = null;
        }
        return;
      }
      // 同一展示首次补齐 SDK 通话 ID 时保留预约；真正换场才收尾旧录制。
      final previous = _call;
      if (previous != null &&
          previous.group != null &&
          !_matchesGroupPresentation(previous, next)) {
        _closeGroupRoutes();
        _retryInvitees = null;
      }
      if (previous != null &&
          (next.unanswered ||
              next.id != previous.id ||
              (previous.sdkCallId.isNotEmpty &&
                  next.sdkCallId.isNotEmpty &&
                  next.sdkCallId != previous.sdkCallId))) {
        _finishRecording(previous);
      }
      // 原生持有冻结的结果并通知关闭，结果页停止轮询活跃通话。
      if (next.unanswered) {
        _poll?.cancel();
        _poll = null;
      } else {
        _startPolling();
      }
      _syncGroupControl(next);
      // 原生重入快照可能不再给出发起人，保留首次看到的同场身份和时间。
      if (next.group case final group? when !next.unanswered) {
        GlobalState.instance.groupCallRecording.rememberInitiator(
          next.sdkCallId,
          next.self.id,
          group.inviterId,
          connectedAtMs: _recordingStart(next),
        );
      }
      if (next != _call) {
        if (!next.unanswered && _call?.id != next.id) {
          // 原生快照可能先于来电消息到达，不能让旧校验继续发起邀请。
          if (next.incoming) {
            _outgoing?.invalidate();
          } else {
            _outgoing?.handOff();
          }
        }
        setState(() {
          if (_call?.id != next.id) {
            _retryInvitees = null;
            _compact = false;
            _drag = Offset.zero;
            _localInMainView = false;
            _videoKeys.clear();
          } else if (_compact &&
              (!next.video || next.group != null) &&
              next.incoming &&
              _call?.accepted == false &&
              next.accepted) {
            // 被叫接听成功后才展开，权限拒绝时保留待接听浮窗。
            _compact = false;
          }
          if (next.unanswered || _call?.id != next.id) _audioMenu = null;
          _callState.value = next;
        });
      }
      _startScheduledRecording(next);
      // 快照无变化时也要复核群截止点，挂断失败可在下一次轮询重试。
      _checkDurationLimit(next);
    } on PlatformException catch (error) {
      debugPrint('Harmony call state: ${error.code}');
    } on MissingPluginException {
      debugPrint('Harmony call state: presentation channel unavailable');
    } finally {
      _reading = false;
    }
  }

  /// 用原生快照的 SDK 通话 ID 收尾，迟到的开始回包仍沿用已锁定的时间。
  void _finishRecording(_HarmonyCallSnapshot? call) {
    if (call == null || call.group == null) return;
    final generation = _generation;
    unawaited(
      GlobalState.instance.groupCallRecording
          .end(
            call.sdkCallId,
            reservationKey: call.recordingReservationKey,
          )
          .catchError((Object error, StackTrace stack) {
            appLogger.error('通话结束保存云端录制片段失败', error: error, stackTrace: stack);
            if (mounted &&
                generation == _generation &&
                (_call == null || _call?.id == call.id)) {
              AppToast.show('通话已结束，录制保存失败', context: context);
            }
          }),
    );
  }

  /// 快照必须仍属于有效发起人，等待接听时也可操作本场预约。
  bool _isRecordingInitiator(_HarmonyCallSnapshot call) {
    final current = _call;
    final group = current?.group;
    return mounted &&
        current != null &&
        current.id == call.id &&
        (call.sdkCallId.isEmpty || current.sdkCallId == call.sdkCallId) &&
        (call.roomId.isEmpty || current.roomId == call.roomId) &&
        !current.unanswered &&
        current.self.id == call.self.id &&
        group != null &&
        GlobalState.instance.groupCallRecording.isInitiator(
          current.sdkCallId,
          current.self.id,
          group.inviterId,
        );
  }

  /// 远端尚未入会时保持预约，重入后沿用首次接通时间计算整场偏移。
  int? _recordingStart(_HarmonyCallSnapshot call) {
    final remoteJoined = call.group?.members.any(
      (member) => member.joined && member.id != call.self.id,
    );
    if (!call.accepted || remoteJoined != true) return null;
    final control = GlobalState.instance.groupControl.value;
    return GlobalState.instance.groupCallRecording.firstConnectedAtMs(
          call.sdkCallId,
          call.self.id,
        ) ??
        (control?.callId == call.sdkCallId ? control?.connectedAtMs : null) ??
        call.connectedAtMs;
  }

  /// 鸿蒙轮询在全屏和小窗都运行，远端真正入会后启动原场次的预约录制。
  void _startScheduledRecording(_HarmonyCallSnapshot call) {
    final recording = GlobalState.instance.groupCallRecording;
    if (!recording.isScheduled(
      call.sdkCallId,
      reservationKey: call.recordingReservationKey,
    )) {
      return;
    }
    final connectedAtMs = _recordingStart(call);
    if (connectedAtMs == null) return;
    CallManager.instance.startScheduledGroupRecording(
      callId: call.sdkCallId,
      roomId: call.roomId,
      connectedAtMs: connectedAtMs,
      reservationKey: call.recordingReservationKey,
      isCurrent: () => _isRecordingInitiator(call),
    );
  }

  /// 使用当前原生状态提交录制，迟到的点击和提示仍按原场次隔离。
  Future<void> _toggleRecording(_HarmonyCallSnapshot call) {
    final current = _call;
    if (current == null || !_isRecordingInitiator(call)) {
      return Future<void>.value();
    }
    return toggleGroupCallRecording(
      callId: current.sdkCallId,
      roomId: current.roomId,
      connectedAtMs: _recordingStart(current),
      reservationKey: current.recordingReservationKey,
      isCurrentInitiator: () => _isRecordingInitiator(current),
    );
  }

  /// 仅本次接通可触发到期挂断，已开始手动结束时等待原请求结果。
  void _checkDurationLimit(_HarmonyCallSnapshot call) {
    if (!call.accepted || _pending.contains('${call.id}:end')) return;
    final control = _groupControl?.controller?.value;
    unawaited(
      _durationLimit
          .update(
            callId: call.sdkCallId.isEmpty
                ? 'presentation:${call.id}'
                : '${call.self.id}:${call.sdkCallId}',
            sessionId: call.id,
            seconds: call.duration,
            connected: call.accepted,
            deadlineMs: control?.callId == call.sdkCallId
                ? control?.deadlineMs
                : null,
          )
          .catchError((Object error) {
            debugPrint('鸿蒙通话到期挂断失败：$error');
          }),
    );
  }

  /// 与手动结束共用操作标记，原生确认成功后才提示，结束事件先回也能显示。
  Future<void> _endAtDurationLimit() async {
    final id = _call!.id;
    final pendingKey = '$id:end';
    _pending.add(pendingKey);
    try {
      await _channel.invokeMethod<void>('harmonyPresentationAction', {
        'id': id,
        'action': 'endAtDurationLimit',
      });
      if (mounted && (_call?.id ?? id) == id) {
        showCallDurationLimitToast(context);
      }
    } finally {
      _pending.remove(pendingKey);
    }
  }

  /// 只用与当前 IM 登录一致的已接通快照注册会控，通话结束立即撤销。
  void _syncGroupControl(_HarmonyCallSnapshot call) {
    final lifecycle = _groupControl;
    if (lifecycle == null) return;
    final group = call.group;
    if (group == null ||
        !call.accepted ||
        call.sdkCallId.isEmpty ||
        LoginStore.shared.loginState.loginUserInfo?.userID != call.self.id) {
      _clearGroupControl();
      return;
    }
    // 等原生回读本次开关结果后再初始化接通策略，避免把未完成的动作作为默认值。
    if (_groupMedia?.presentationId != call.id &&
        (_pending.contains('${call.id}:microphone') ||
            _pending.contains('${call.id}:camera'))) {
      return;
    }
    var media = _groupMedia;
    if (media == null ||
        media.presentationId != call.id ||
        media.callId != call.sdkCallId) {
      _clearGroupControl();
      _groupMedia = media = HarmonyGroupControlMedia(
        presentationId: call.id,
        callId: call.sdkCallId,
        channel: _channel,
      );
    }
    media.update(microphone: call.microphone, camera: call.self.cameraOn);
    lifecycle.updateHarmony(
      callId: call.sdkCallId,
      selfId: call.self.id,
      inviterId: group.inviterId,
      groupId: call.groupId,
      video: call.video,
      connectedAtMs: call.connectedAtMs,
      joinedIds: [
        call.self.id,
        for (final member in group.members)
          if (member.joined && member.id != call.self.id) member.id,
      ],
      media: media,
      confirm: _confirmDeviceOpen,
      ringingDeviceChoices: {
        if (call.waitingMicrophoneChoice case final choice?)
          GroupControlDevice.microphone: choice,
        if (call.waitingCameraChoice case final choice?)
          GroupControlDevice.camera: choice,
      },
    );
  }

  /// 先废弃控制器和同意，再释放媒体观察，迟到回包无法作用于新通话。
  void _clearGroupControl() {
    if (_groupControl?.controller != null) _groupControl!.clear();
    _groupMedia?.dispose();
    _groupMedia = null;
    final response = _deviceRequest?.response;
    if (response != null && !response.isCompleted) response.complete(false);
  }

  /// 只在当前多人全屏或小窗询问本人；小窗收到请求时恢复通话页。
  Future<bool?> _confirmDeviceOpen(
    GroupControlDevice device,
    Future<void> cancelled,
  ) async {
    if (!mounted || _call?.accepted != true || _deviceRequest != null) {
      return null;
    }
    final response = Completer<bool>();
    setState(() {
      _compact = false;
      _deviceRequest = (device: device, response: response);
    });
    try {
      // 只撤销本次弹窗，即使旧授权回调迟到也不能确认下一次开启。
      unawaited(cancelled.then((_) {
        if (!response.isCompleted) response.complete(false);
      }));
      return await response.future;
    } finally {
      if (mounted) setState(() => _deviceRequest = null);
    }
  }

  /// 宿主导航在通话浮层下方，确认层需遮挡通话本身才能只响应确认和拒绝。
  Widget _buildDeviceRequest(
    BuildContext context,
    GroupControlDevice device,
    Completer<bool> response,
  ) => Positioned.fill(
    child: BlockSemantics(
      child: Stack(
        fit: StackFit.expand,
        children: [
          ModalBarrier(dismissible: false, color: context.appColors.scrim),
          buildGroupDeviceOpenDialog(context, device, (agreed) {
            if (!response.isCompleted) response.complete(agreed);
          }),
        ],
      ),
    ),
  );

  /// 多人本人操作与远端命令共用权限、原生执行及实际结果。
  Future<void> _groupAction(String action) async {
    final controller = _groupControl?.controller;
    final isDevice = action == 'microphone' || action == 'camera';
    if (controller == null || !isDevice) {
      // 等待阶段由原生设备处理，接通且会控可用时改走会控。
      await _act(action);
      return;
    }
    final media = _groupMedia!;
    final microphone = action == 'microphone';
    await controller.setSelfDevice(
      microphone ? GroupControlDevice.microphone : GroupControlDevice.camera,
      microphone ? !media.microphoneOn : !media.cameraOn,
    );
  }

  /// 已接通的群聊需要本人确认，确认期间换场或自动结束时丢弃原操作。
  Future<void> _confirmGroupHangup(
    BuildContext context,
    _HarmonyCallSnapshot shown,
  ) async {
    final pendingKey = '${shown.id}:confirmEnd';
    if (!_pending.add(pendingKey)) return;
    try {
      if (!await confirmGroupCallHangup(context)) return;
      final current = _call;
      if (mounted &&
          current != null &&
          current.accepted &&
          _matchesGroupPresentation(shown, current)) {
        await _act('end');
      }
    } finally {
      _pending.remove(pendingKey);
    }
  }

  /// 操作携带原生展示会话标识，界面从回读的真实结果更新。
  Future<void> _act(String action) async {
    final call = _call;
    if (call == null) return;
    final id = call.id;
    if (action == 'accept' && _pending.contains('$id:end')) return;
    if (!_pending.add('$id:$action')) return;
    // 主叫取消和已接通挂断立即离场，停录、原生信令和迟到错误均不能阻塞界面。
    if (action == 'end' && !call.unanswered && (!call.incoming || call.accepted)) {
      _locallyEndedId = id;
      _clearCall();
      _pending.remove('$id:$action');
      unawaited(_hangUpLocally(id));
      return;
    }
    // 接听和来电拒接仍等待原生确认，失败时保留原来的重试入口。
    final signal = action == 'accept' || action == 'end';
    if (signal && !call.unanswered) {
      AppToast.show(
        action == 'accept' ? '正在接听…' : '正在拒接…',
        context: context,
        semanticsIdentifier: 'call.signal',
      );
    }
    try {
      final request = _sendPresentationAction(id, action);
      // 原生信令有独立上限，平台通道丢失回执时也要归还本轮按钮。
      if (signal) {
        await request.timeout(const Duration(seconds: 24));
      } else {
        await request;
      }
    } on TimeoutException {
      if (mounted && _call?.id == id &&
          (action != 'accept' || _call?.accepted == false)) {
        AppToast.show('网络响应超时，请重试', context: context);
      }
    } on PlatformException catch (error) {
      debugPrint('Harmony call action $action: ${error.code}');
      if (mounted && _call?.id == id) {
        // 只有仍在原通话时才报告设备操作失败，展示随后回读实际状态。
        final message = switch (action) {
          'accept' when _call?.accepted == false => '接听失败，请重试',
          'end' when call.incoming && !call.accepted => '拒接失败，请重试',
          'speaker' => '暂时无法切换音频输出',
          'camera' => '摄像头切换失败，请重试',
          'microphone' => '麦克风切换失败，请重试',
          _ => null,
        };
        if (message != null) AppToast.show(message, context: context);
      }
    } on MissingPluginException {
      debugPrint(
        'Harmony call action $action: presentation channel unavailable',
      );
      if (signal && mounted && _call?.id == id) {
        AppToast.show('当前通话操作不可用，请重试', context: context);
      }
    } finally {
      _pending.remove('$id:$action');
    }
    if (mounted) await _read();
  }

  /// 仅提交一次结束操作，平台通道超时或异常时不重放动作，也不再读取已撤下的页面。
  Future<void> _hangUpLocally(String id) async {
    try {
      await _sendPresentationAction(
        id,
        'end',
      ).timeout(const Duration(seconds: 24));
    } catch (error) {
      // 宿主可能已经卸载，不依赖宿主日志服务，也不记录对端信息。
      debugPrint('鸿蒙本机挂断后原生通道未确认，错误类型为 ${error.runtimeType}');
    }
  }

  /// 原生操作携带展示场次，避免迟到的设备选择作用于下一通电话。
  Future<void> _sendPresentationAction(String id, String action) =>
      _channel.invokeMethod<void>('harmonyPresentationAction', {
        'id': id,
        'action': action,
      });

  /// 使用原生的明确目标指令；错误返回给共享按钮，快照仍负责确认实际设备。
  Future<void> _selectAudioOutput(String callId, String output) async {
    if (_call?.id != callId || _call?.unanswered != false) return;
    final action = switch (output) {
      'speaker' => 'selectSpeaker',
      'earpiece' => 'selectEarpiece',
      _ => output,
    };
    try {
      await _sendPresentationAction(callId, action);
    } finally {
      if (mounted && _call?.id == callId) await _read();
    }
  }

  /// 先打开听筒和扬声器选项，再按原生设备查询结果补充外设入口。
  Future<void> _showAudioMenu(
    Rect anchor,
    ValueChanged<String> select,
  ) async {
    final call = _call;
    if (call == null || call.unanswered) return;
    final menu = (anchor: anchor, external: false, current: null, select: select);
    setState(() => _audioMenu = menu);
    try {
      final data = await _channel.invokeMapMethod<String, Object?>(
        'harmonyPresentationAudioOutputs',
        {'id': call.id},
      );
      if (!mounted || _call?.id != call.id || _audioMenu != menu) {
        return;
      }
      setState(() => _audioMenu = (
        anchor: anchor,
        external: data?['external'] == true,
        current: data?['current'] as String?,
        select: select,
      ));
    } on PlatformException {
      // 设备枚举失败时仍可选择内置路由。
    } on MissingPluginException {
      // 旧平台实现不提供设备枚举，保留已显示的内置选项。
    }
  }

  /// 退出或换场时收起本场路由并完成选人和管理页的 Future。
  void _closeGroupRoutes() {
    _groupNavigator.currentState?.popUntil((route) => route.isFirst);
  }

  /// 等待期允许补齐 SDK ID；一旦确定信令或登录身份，就不能操作其他场次。
  bool _isCurrentGroupCall(_HarmonyCallSnapshot expected) {
    final current = _call;
    return mounted &&
        current != null &&
        _matchesGroupPresentation(expected, current) &&
        LoginStore.shared.loginState.loginUserInfo?.userID == expected.self.id;
  }

  /// 同一展示可以从振铃转为接通；终态或信令更换时，旧操作和路由一起失效。
  bool _matchesGroupPresentation(
    _HarmonyCallSnapshot previous,
    _HarmonyCallSnapshot current,
  ) =>
      current.group != null &&
      previous.id == current.id &&
      previous.self.id == current.self.id &&
      (previous.sdkCallId.isEmpty || previous.sdkCallId == current.sdkCallId) &&
      previous.unanswered == current.unanswered;

  /// 打开与另外两端相同的成员管理，设备事实和主持权持续来自当前场次。
  Future<void> _openGroupManagement(
    BuildContext context,
    _HarmonyCallSnapshot shown,
  ) {
    bool isCurrent() => _isCurrentGroupCall(shown) && !shown.unanswered;
    GroupControlState? readState() {
      final state = GlobalState.instance.groupControl.value;
      return state?.callId == _call?.sdkCallId ? state : null;
    }

    return GroupCallManagementFlow(
      context: context,
      updates: Listenable.merge([_callState, GlobalState.instance.groupControl]),
      readMembers: () {
        final call = isCurrent() ? _call! : shown;
        final group = call.group!;
        return projectHarmonyGroupMembers(
          context,
          group,
          groupId: call.groupId,
          inviterOrganization: call.peer.id == group.inviterId
              ? call.peer.subtitle
              : '',
          incoming: call.incoming,
          unanswered: call.unanswered,
        );
      },
      onRetry: (id) => _inviteGroupMembers(context, _call!, [id]),
      sessionKey: (this, shown.id),
      selfId: shown.self.id,
      isCurrent: isCurrent,
      readState: readState,
      readController: () => _groupControl?.controller,
      isSelfDeviceOn: (device) => device == GroupControlDevice.microphone
          ? _call!.microphone
          : _call!.self.cameraOn,
      closeSelfDevice: (device) async {
        final submitted = await _channel.invokeMethod<bool>(
          'harmonyPresentationGroupDevice',
          {
            'id': shown.id,
            'callId': _call!.sdkCallId,
            'device': device.name,
            'enabled': false,
          },
        );
        if (submitted != true) throw StateError('关闭设备失败');
      },
    ).open();
  }

  /// 追加邀请复用宿主目录，已加入和待接听的成员都占用名额。
  Future<void> _pickGroupInvitees(
    BuildContext context,
    _HarmonyCallSnapshot shown,
  ) async {
    if (!_isCurrentGroupCall(shown) ||
        (!shown.unanswered && !shown.canInviteInActiveCall)) {
      return;
    }
    // 结束后只锁定本人，其他成员可从下一次重呼的草稿中移除。
    final members = {
      for (final member in shown.group!.members) member.id: member,
    };
    final ids = {shown.self.id, ...(_retryInvitees ?? members.keys)};
    final selected = await pickHarmonyGroupInvitees(
      context,
      groupId: shown.groupId,
      contacts: [
        for (final id in ids)
          (
            id: id,
            name: id == shown.self.id
                ? shown.self.name
                : members[id]?.name ?? '',
            avatar: id == shown.self.id
                ? shown.self.avatarUrl
                : members[id]?.avatarUrl,
            locked: id == shown.self.id || !shown.unanswered,
          ),
      ],
      isCurrent: () => _isCurrentGroupCall(shown),
    );
    if (selected == null || !context.mounted || !_isCurrentGroupCall(shown)) {
      return;
    }
    if (shown.unanswered) {
      // 超时结果没有活跃信令，选人只修改下次重呼名单。
      _retryInvitees = selected;
      AppToast.show(
        AppLocalization.of(context).resolve(
          'chat.uikit.groupCallRetryMembersAdded',
          '已加入下次呼叫名单',
        ),
        context: context,
      );
    } else {
      await _inviteGroupMembers(context, shown, selected);
    }
  }

  /// 同场邀请按保存顺序提交，两次保存不会共享上一批的邀请结果。
  Future<void> _inviteGroupMembers(
    BuildContext context,
    _HarmonyCallSnapshot shown,
    List<String> selected,
  ) {
    final pending = _pendingGroupInvite;
    final done = pending?.id == shown.id
        ? pending!.done.then((_) async {
            if (!context.mounted) return;
            await _submitGroupInvite(context, shown, selected);
          })
        : _submitGroupInvite(context, shown, selected);
    _pendingGroupInvite = (id: shown.id, done: done);
    // 旧回包只能清理自己的请求，后续批次继续按顺序发送。
    unawaited(
      done.then((_) {
        if (identical(_pendingGroupInvite?.done, done)) {
          _pendingGroupInvite = null;
        }
      }),
    );
    return done;
  }

  /// 原生重新核对场次、登录与容量，成功后仍以 SDK 成员快照更新界面。
  Future<void> _submitGroupInvite(
    BuildContext context,
    _HarmonyCallSnapshot shown,
    List<String> selected,
  ) async {
    final current = _call;
    if (!context.mounted ||
        !_isCurrentGroupCall(shown) ||
        current == null ||
        !current.canInviteInActiveCall) {
      return;
    }
    try {
      // 原生可能暂用媒体房间号占位，只有仍在等待的主叫可用本次发起参数补齐整场标识。
      final attempt = TUICallKit.usesNativeHarmonyCallKit
          ? TUICallKitImpl.instance.harmonyInviteAttempt(
              account: current.self.id,
              callId: current.sdkCallId,
              groupId: current.groupId,
              media: current.video ? CallMediaType.video : CallMediaType.audio,
              pendingCaller: !current.accepted &&
                  current.group?.inviterId == current.self.id &&
                  (current.sdkCallId.isEmpty || current.sdkCallId == current.roomId),
            )
          : null;
      // 选人期间原生可能补齐信令 ID，展示 ID 一直关联同一场次。
      final code = await _channel
          .invokeMethod<int>('harmonyPresentationInvite', {
            'id': shown.id,
            'callId': current.sdkCallId,
            'accountId': shown.self.id,
            'userIds': selected,
            'userData': GroupCallMetadata.newGroupInvite(attempt),
            // 用本批发出者与原场次媒体生成正文，旧插件会忽略这个可选字段。
            'offlinePushDescription': callPushDescription(
              current.self.id,
              current.video ? CallMediaType.video : CallMediaType.audio,
            ),
          })
          .timeout(_inviteReplyTimeout);
      if (code == 0 || !context.mounted || !_isCurrentGroupCall(shown)) return;
      final text = AppLocalization.of(context);
      AppToast.show(
        code == 101010
            ? text.resolve('chat.uikit.groupCallFull', '已达人员上限')
            : ErrorParser.getErrorMessage(code ?? -3301, text) ??
                  text.callFailedToInitiateOrJoinCall,
        context: context,
      );
    } on Object catch (error) {
      debugPrint('鸿蒙群通话追加邀请失败：${error.runtimeType}');
      if (context.mounted && _isCurrentGroupCall(shown)) {
        AppToast.show(
          error is TimeoutException
              ? '等待邀请结果超时，请重试'
              : AppLocalization.of(context).callFailedToInitiateOrJoinCall,
          context: context,
        );
      }
    }
  }

  /// 只从当前超时结果发起新场次，失败时保留原结果供再次尝试。
  Future<void> _retryUnanswered() async {
    final result = _call;
    if (result == null ||
        !result.unanswered ||
        !_pending.add('${result.id}:retry')) {
      return;
    }
    try {
      await TUICallKitImpl.instance.retryHarmonyGroupCall(
        result.groupId,
        result.video ? CallMediaType.video : CallMediaType.audio,
        selectedUserIds: _retryInvitees,
        // 状态查询期间结果页可能已到期，不能再清理或提交旧名单。
        isCurrent: () => mounted && _call?.id == result.id && _call?.unanswered == true,
      );
    } catch (error) {
      if (mounted && _call?.id == result.id && _call?.unanswered == true) {
        final text = AppLocalization.of(context);
        AppToast.show(
          error is PlatformException && error.code == '-1203'
              ? text.callCurrentlyOnCallCannotInitiateAnother
              : '重新呼叫失败，请重试',
          context: context,
        );
      }
    } finally {
      _pending.remove('${result.id}:retry');
    }
  }

  /// 宿主弹窗让出系统返回后，按设备确认、菜单、多人子路由和全屏的顺序处理。
  @override
  Future<bool> didPopRoute() async {
    final call = _call;
    // 原生场次到达前返回只撤销本次校验，不退出底层聊天。
    final preview = _outgoing?.preview;
    if (call == null && preview != null && !AppDialog.hasInteractiveOverlay) {
      _outgoing!.cancelBeforeSubmit();
      return true;
    }
    if (call == null ||
        call.banner ||
        _compact ||
        AppDialog.hasInteractiveOverlay) {
      return false;
    }
    if (_deviceRequest case final request?) {
      if (!request.response.isCompleted) request.response.complete(false);
      return true;
    }
    if (_audioMenu != null) {
      setState(() => _audioMenu = null);
      return true;
    }
    final navigator = _groupNavigator.currentState;
    if (navigator?.canPop() == true) return navigator!.maybePop();
    return _minimize(call);
  }

  /// 左上角按钮和系统返回共用当前展示场次的应用内小窗。
  bool _minimize(_HarmonyCallSnapshot shown) {
    final current = _call;
    if (!mounted ||
        current == null ||
        current.id != shown.id ||
        current.self.id != shown.self.id ||
        (shown.sdkCallId.isNotEmpty && current.sdkCallId != shown.sdkCallId) ||
        current.unanswered != shown.unanswered ||
        current.banner ||
        _compact ||
        _deviceRequest != null ||
        _audioMenu != null ||
        _groupNavigator.currentState?.canPop() == true) {
      return false;
    }
    setState(() => _compact = true);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final call = _call;
    final preview = call == null ? _outgoing?.preview : null;
    // 浮层顺序与安卓一致，横幅和小窗保留底层聊天的交互区域。
    return Stack(
      fit: StackFit.expand,
      children: [
        // 全屏通话遮住底层，保留页面状态但停止绘制主页底栏，避免 Toast 误避让。
        Offstage(
          offstage: preview != null || (call != null && !call.banner && !_compact),
          child: widget.child,
        ),
        // 通话层在导航器之外挂载，独立 Overlay 承载设备提示，底层聊天仍使用自己的导航。
        if (call != null || preview != null)
          Overlay.wrap(
            child: CallPresentationTheme(
              builder: (context) => call != null
                  ? AppUserAvatarScope.withGroupNames(
                      context,
                      call.groupId,
                      Builder(
                        builder: (context) => _buildPresentation(context, call),
                      ),
                    )
                  : OutgoingCallScene(preview: preview!),
            ),
          ),
      ],
    );
  }

  /// 按当前通话状态选择横幅、小窗或全屏，设备确认在最上层显示。
  Widget _buildPresentation(BuildContext context, _HarmonyCallSnapshot call) {
    return Stack(
      fit: StackFit.expand,
      children: [
        // 横幅仅占状态栏下方的固定区域，小窗及全屏复用各自的布局。
        if (call.banner)
          Positioned(
            left: IncomingBannerContent.horizontalInset,
            right: IncomingBannerContent.horizontalInset,
            top:
                MediaQuery.viewPaddingOf(context).top +
                IncomingBannerContent.topGap,
            child: IncomingBannerContent(
              userId: call.peer.id,
              name: AppUserAvatarScope.personName(
                context,
                call.peer.id,
                groupId: call.groupId,
                fallback: call.peer.name,
              ),
              avatarUrl: call.peer.avatarUrl,
              video: call.video,
              multi: call.group != null,
              onShowCalling: () => _act('expand'),
              onReject: () => _act('end'),
              onAccept: () => _act('accept'),
            ),
          )
        else if (_compact)
          _buildCompact(context, call)
        else if (call.group != null)
          HeroControllerScope.none(
            child: Navigator(
              key: _groupNavigator,
              onGenerateRoute: (settings) => MaterialPageRoute<void>(
                settings: settings,
                builder: (context) => ValueListenableBuilder(
                  valueListenable: _callState,
                  builder: (context, current, _) => current?.group == null
                      ? const SizedBox.shrink()
                      : _buildFull(context, current!),
                ),
              ),
            ),
          )
        else
          _buildFull(context, call),
        // 菜单锚定在扬声器上方，设备确认仍位于通话层顶端。
        if (_audioMenu case final menu?)
          Positioned.fill(
            child: CallAudioOutputMenu(
              anchor: menu.anchor,
              speakerOn: call.speaker,
              externalAvailable: menu.external,
              current: menu.current,
              onDismiss: () => setState(() => _audioMenu = null),
              onSelect: (action) {
                setState(() => _audioMenu = null);
                menu.select(action);
              },
            ),
          ),
        if (_deviceRequest case final request?)
          _buildDeviceRequest(context, request.device, request.response),
      ],
    );
  }

  /// 共享全屏布局仅注入原生状态和腾讯视频层。
  Widget _buildFull(BuildContext context, _HarmonyCallSnapshot call) {
    final recording = GlobalState.instance.groupCallRecording;
    final CallAudioOutputActions audioOutputActions = (
      showMenu: _showAudioMenu,
      select: (output) => _selectAudioOutput(call.id, output),
    );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Material(
        color: context.appColors.scrim,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 多人继续使用宫格、主画面和共享按钮，媒体由鸿蒙纹理提供。
            if (call.group case final group?)
              ListenableBuilder(
                listenable: Listenable.merge([
                  GlobalState.instance.groupControl,
                  recording,
                ]),
                builder: (context, _) {
                  final control = GlobalState.instance.groupControl.value;
                  final currentControl =
                      control?.callId == call.sdkCallId ? control : null;
                  // 停录回包未到时仍展示入口，能否点击由当前场次和片段状态共同决定。
                  final showRecording = recording.isInitiator(
                    call.sdkCallId,
                    call.self.id,
                    group.inviterId,
                  );
                  final canRecord =
                      _isRecordingInitiator(call) &&
                      recording.canToggle(
                        call.sdkCallId,
                        call.roomId,
                        _recordingStart(call),
                        reservationKey: call.recordingReservationKey,
                      );
                  return HarmonyGroupCallView(
                    groupId: call.groupId,
                    key: ValueKey(call.id),
                    group: group,
                    inviterOrganization: call.peer.id == group.inviterId
                        ? call.peer.subtitle
                        : '',
                    selfId: call.self.id,
                    duration: call.duration,
                    incoming: call.incoming,
                    accepted: call.accepted,
                    video: call.video,
                    microphone: call.microphone,
                    speaker: call.speaker,
                    camera: call.self.cameraOn,
                    videoBuilder: (id) => _participantVideo(call, id),
                    onAction: (action) {
                      // 只有已接通的群聊挂断需要二次确认，振铃和结束页沿用原动作。
                      if (action == 'end' && group.chatGroup && call.accepted) {
                        unawaited(_confirmGroupHangup(context, call));
                      } else {
                        unawaited(_groupAction(action));
                      }
                    },
                    control: currentControl,
                    unanswered: call.unanswered,
                    onRetry: call.unanswered ? _retryUnanswered : null,
                    onManage: () => _openGroupManagement(context, call),
                    // 未接通时为下次重呼选人，当前场次的追加邀请仍由原生复核。
                    onInvite: () => unawaited(_pickGroupInvitees(context, call)),
                    inviteEnabled: call.canInviteInActiveCall || call.unanswered,
                    audioOutputActions: audioOutputActions,
                    showRecording: showRecording,
                    recording: recording.isRecording(call.sdkCallId),
                    recordingScheduled: recording.isScheduled(
                      call.sdkCallId,
                      reservationKey: call.recordingReservationKey,
                    ),
                    recordingPending: recording.isPending(call.sdkCallId),
                    onRecord: canRecord ? () => _toggleRecording(call) : null,
                  );
                },
              )
            else
              CallScene(
                key: ValueKey(call.id),
                self: call.self,
                remote: call.peer,
                video: call.video,
                accepted: call.accepted,
                localInMainView: _localInMainView,
                onSwap: () =>
                    setState(() => _localInMainView = !_localInMainView),
                videoBuilder: (id) => _participantVideo(call, id),
                controls: SingleCallControls(
                  video: call.video,
                  incoming: call.incoming,
                  accepted: call.accepted,
                  microphoneOn: call.microphone,
                  speakerOn: call.speaker,
                  cameraOn: call.self.cameraOn,
                  onEnd: () => _act('end'),
                  onAccept: () => _act('accept'),
                  onMicrophone: () => _act('microphone'),
                  onSpeaker: () => _act('speaker'),
                  onCamera: () => _act('camera'),
                  onFlip: () => _act('flip'),
                  audioOutputActions: audioOutputActions,
                ),
                hint: _buildHint(context, call),
                timer: call.accepted
                    ? Text(
                        const TimerWidget().formatDuration(call.duration),
                        style: TextStyle(
                          fontSize: 16,
                          height: 1.25,
                          fontWeight: FontWeight.w600,
                          color: context.appColors.onScrim,
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            if (call.group != null)
              GroupCallMinimizeButton(
                incoming: call.incoming,
                onMinimize: () => _minimize(call),
              )
            else
              CallMinimizeButton(onPressed: () => _minimize(call)),
          ],
        ),
      ),
    );
  }

  /// 小窗仅改变展示区域，拖动限制在系统安全区内。
  Widget _buildCompact(BuildContext context, _HarmonyCallSnapshot call) {
    final size = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    // 多人和其他 Flutter 端一样用状态小卡，恢复全屏后显示多人视频。
    final compactVideo = call.video && call.group == null;
    final width = compactVideo ? 98.0 : CallCompactAudioContent.dimension;
    final height = compactVideo ? 211.0 : CallCompactAudioContent.dimension;
    final topGap = compactVideo ? 62.0 : CallCompactAudioContent.topGap;
    final maxLeft = (size.width - width).clamp(0.0, size.width);
    final maxTop = (size.height - padding.bottom - height).clamp(
      padding.top,
      size.height,
    );
    final left = (size.width - width - 8 + _drag.dx).clamp(0.0, maxLeft);
    final top = (padding.top + topGap + _drag.dy).clamp(padding.top, maxTop);
    void restore() => setState(() => _compact = false);
    return Positioned(
      left: left,
      top: top,
      width: width,
      height: height,
      child: Semantics(
        identifier: 'call.restore',
        button: true,
        label: AppLocalization.of(
          context,
        ).resolve('chat.uikit.callRestore', '返回通话'),
        onTap: restore,
        child: GestureDetector(
          // 原生画面只负责渲染，小窗整块区域都由 Flutter 接收点击和拖动。
          behavior: HitTestBehavior.opaque,
          onTap: restore,
          onPanUpdate: (details) => setState(() {
            _drag =
                Offset(
                  left - size.width + width + 8,
                  top - padding.top - topGap,
                ) +
                details.delta;
          }),
          // 视频需要裁剪纹理，语音浮窗的阴影绘制在卡片边界之外。
          child: compactVideo
              ? ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: _buildCompactVideo(call),
                )
              : CallCompactAudioSurface(
                  child: call.unanswered
                      ? _buildUnansweredCompact(context, call)
                      : CallCompactAudioContent(
                          id: call.peer.id,
                          name: AppUserAvatarScope.personName(
                            context,
                            call.peer.id,
                            groupId: call.groupId,
                            fallback: call.peer.name,
                          ),
                          avatarUrl: call.peer.avatarUrl,
                          incoming: call.incoming,
                          duration: call.accepted ? call.duration : null,
                          onWaitingAction: () {
                            // 卡片更新前的旧手势不能影响新通话或已接通的通话。
                            if (_call?.id == call.id && _call?.accepted == false) {
                              unawaited(_act(call.incoming ? 'accept' : 'end'));
                            }
                          },
                        ),
                ),
        ),
      ),
    );
  }

  /// 小窗继续使用主叫头像和静态结果，点击可恢复完整重呼页。
  Widget _buildUnansweredCompact(
    BuildContext context,
    _HarmonyCallSnapshot call,
  ) => Material(
    // 小窗位于路由外，给文字提供主题样式，避免继承根浮层的双下划线诊断样式。
    type: MaterialType.transparency,
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        AppUserAvatar(
          userId: call.self.id,
          name: AppUserAvatarScope.personName(
            context,
            call.self.id,
            groupId: call.groupId,
            fallback: call.self.name,
          ),
          url: call.self.avatarUrl,
          size: 36,
        ),
        const SizedBox(height: 8),
        Text(
          '呼叫超时',
          style: TextStyle(fontSize: 12, color: context.appColors.textPrimary),
        ),
      ],
    ),
  );

  /// 等待接听时只显示本机，接通后保留当前主次画面顺序。
  Widget _buildCompactVideo(_HarmonyCallSnapshot call) {
    if (!_usesVideoPreview(call)) {
      return CallCompactVideoContent(
        main: _compactPane(call, _localInMainView ? call.self : call.peer),
        small: _compactPane(call, _localInMainView ? call.peer : call.self),
      );
    }
    return _participantVideo(call, call.self.id);
  }

  /// 接通前只预览本机；语音和视频均可渲染实际开启的摄像头。
  Widget _participantVideo(_HarmonyCallSnapshot call, String id) {
    if (id.isEmpty || (!call.accepted && id != call.self.id)) {
      return const SizedBox.shrink();
    }
    return IgnorePointer(
      child: _HarmonyVideo(
        key: _videoKeys.putIfAbsent(id, GlobalKey.new),
        userId: id,
      ),
    );
  }

  Widget _compactPane(_HarmonyCallSnapshot call, CallSceneUser user) =>
      CallParticipantPane(
        userId: user.id,
        name: user.name,
        avatarUrl: user.avatarUrl,
        hasVideo: call.accepted && user.id.isNotEmpty && user.cameraOn,
        video: _participantVideo(call, user.id),
        isMainView: false,
      );

  bool _usesVideoPreview(_HarmonyCallSnapshot call) =>
      !call.accepted && call.self.cameraOn;

  Widget _buildHint(BuildContext context, _HarmonyCallSnapshot call) {
    final text = AppLocalization.of(context);
    return CallHintMessages(
      waiting: !call.accepted,
      messages: call.accepted
          ? [
              if (call.duration < 3) text.callConnected,
              if (call.selfPoor) text.callSelfNetworkLowQuality,
              if (call.peerPoor) text.callOtherPartyNetworkLowQuality,
            ]
          : [
              if (!call.incoming)
                text.callWaitingForInvitationAcceptance
              else if (call.video)
                text.callInvitedToVideoCall
              else
                text.callInvitedToAudioCall,
            ],
    );
  }
}

/// Flutter OHOS 的纹理平台视图通道与 AndroidView 使用相同的创建、尺寸及释放协议。
class _HarmonyVideo extends StatelessWidget {
  const _HarmonyVideo({super.key, required this.userId});

  /// 与当前竖屏通话输出一致的纹理像素尺寸，主小画面互换时保持此尺寸。
  static const _portraitPixels = Size(720, 1280);

  /// 指定鸿蒙纹理要绑定的单路视频。
  final String userId;

  @override
  Widget build(BuildContext context) {
    final viewport = _portraitPixels / MediaQuery.devicePixelRatioOf(context);
    // Flutter 负责等比裁剪，原生纹理不跟随卡片尺寸变化，避免旧帧被拉伸。
    return FittedBox(
      fit: BoxFit.cover,
      clipBehavior: Clip.hardEdge,
      child: SizedBox.fromSize(
        size: viewport,
        child: AndroidView(
          key: ValueKey(userId),
          viewType: 'oa.harmony.call.video',
          hitTestBehavior: PlatformViewHitTestBehavior.opaque,
          creationParams: userId,
          creationParamsCodec: const StandardMessageCodec(),
        ),
      ),
    );
  }
}

/// 原生只读快照使用值类型，相同状态的轮询结果不重建视频或头像。
typedef _HarmonyCallSnapshot = ({
  String id,
  String sdkCallId,
  String roomId,
  String groupId,
  int connectedAtMs,
  bool banner,
  bool video,
  bool accepted,
  bool unanswered,
  bool incoming,
  bool microphone,
  bool? waitingMicrophoneChoice,
  bool? waitingCameraChoice,
  bool speaker,
  int duration,
  bool selfPoor,
  bool peerPoor,
  CallSceneUser self,
  CallSceneUser peer,
  HarmonyGroupCall? group,
});

extension _HarmonyCallSnapshotCodec on _HarmonyCallSnapshot {
  /// 等待阶段由群主叫继续邀请，接通后使用有效的信令标识。
  bool get canInviteInActiveCall =>
      !unanswered &&
      (accepted
          ? sdkCallId.isNotEmpty
          : !incoming && self.id.isNotEmpty && group?.inviterId == self.id);

  /// 原生展示 ID 在等待和接通间保持一致，可用于尚无 SDK ID 的预约。
  String get recordingReservationKey => 'harmony:$id';

  /// 平台通道只传输基本值，转换后交给共享界面。
  static _HarmonyCallSnapshot fromMap(
    Map<String, Object?> map,
    HarmonyGroupCall? previousGroup,
  ) => (
    id: map['id'] as String,
    sdkCallId: map['callId'] as String? ?? '',
    roomId: map['roomId'] as String? ?? '',
    groupId: map['groupId'] as String? ?? '',
    connectedAtMs: (map['connectedAtMs'] as num?)?.toInt() ?? 0,
    banner: map['banner'] == true && map['unanswered'] != true,
    video: map['video'] == true,
    accepted: map['accepted'] == true && map['unanswered'] != true,
    unanswered: map['unanswered'] == true,
    incoming: map['incoming'] == true,
    microphone: map['microphone'] == true,
    // 旧原生插件可能不返回主动选择，缺失时继续使用接通默认值。
    waitingMicrophoneChoice: map['waitingMicrophoneChoice'] as bool?,
    waitingCameraChoice: map['waitingCameraChoice'] as bool?,
    speaker: map['speaker'] == true,
    duration: (map['duration'] as num).toInt(),
    selfPoor: map['selfPoor'] == true,
    peerPoor: map['peerPoor'] == true,
    self: _user(map['self'] as Map<Object?, Object?>),
    peer: _user(map['peer'] as Map<Object?, Object?>),
    group: decodeHarmonyGroup(map, previousGroup),
  );

  static CallSceneUser _user(Map<Object?, Object?> map) => (
    id: map['id'] as String,
    name: map['name'] as String,
    avatarUrl: map['avatar'] as String,
    subtitle: map['organization'] as String? ?? '',
    cameraOn: map['camera'] == true,
  );
}

// Public facade for the call-kit SDK.
//
// Integration model: the SDK owns its top-level renderer. Hosts call
// `attach(windowStage)` once from EntryAbility.onWindowStageCreate; business
// pages do NOT embed any SDK @Component. Tear-down via `detach()` from
// onWindowStageDestroy.
//
// call-kit SDK 的公共外观。
//
// 集成模式：SDK 拥有其顶层渲染器。宿主在 EntryAbility.onWindowStageCreate 中调用一次 attach(windowStage)；业务页面不嵌入任何 SDK
// @Component。通过 detach() 进行拆卸。

import { common } from '@kit.AbilityKit';
import { call, observer } from '@kit.TelephonyKit';
import window from '@ohos.window';
import {
  CallStore, LoginStore, DeviceStore, CallMediaType, CallParams, CallEventListener,
  CallEndReason, UserProfile, CallParticipantStatus,
} from '@tencentcloud/atomicxcore';
import { GlobalState, CallOrientation } from './state/GlobalState';
import { ViewState } from './state/ViewState';
import { RouterManager } from './manager/RouterManager';
import { SubWindowManager } from './manager/SubWindowManager';
import { CallingBellFeature } from './feature/CallingBellFeature';
import { CallingVibratorFeature } from './feature/CallingVibratorFeature';
import {
  IncomingNotificationFeature,
  NOTIFICATION_CALL_ACTION_ACCEPT,
  NOTIFICATION_CALL_ACTION_REJECT,
} from './feature/IncomingNotificationFeature';
import { NetworkQualityToastManager } from './manager/NetworkQualityToastManager';
import { PipManager } from './manager/PipManager';
import { ScreenStateManager } from './manager/ScreenStateManager';
import { AVSessionManager } from './manager/AVSessionManager';
import { Permission } from './common/utils/Permission';
import { Preferences } from './common/utils/Preferences';
import { Logger } from './common/utils/Logger';
import { Toast } from './common/widgets/Toast';
import { TUICallKitLocalize, setLocalizedContext } from './common/Localized';
import { Constants, FrameworkConstants } from './common/Constants';
import { AppStateObserver } from './feature/AppStateObserver';
import { CallEndedFlag } from './state/CallEndedFlag';
import { CallStatusObserver } from './feature/CallStatusObserver';

/** Flutter 群通话透传的场景和版本，只用于选择展示。 */
interface TemporaryMultiMetadata {
  zdoaCallScene?: string;
  version?: number;
}

export abstract class TUICallKit {
  private static _instance: TUICallKit | null = null;

  static createInstance(context: common.Context): TUICallKit {
    if (!TUICallKit._instance) {
      TUICallKit._instance = new TUICallKitImpl(context as common.UIAbilityContext);
    }
    return TUICallKit._instance;
  }

  /**
   * Mount the call-kit overlay onto the given WindowStage's main Window.
   * Idempotent. Requires API 12+.
   *
   * 将 call-kit 覆盖层挂载到给定 WindowStage 的主窗口。幂等。要求 API 12 及以上。
   */
  abstract attach(windowStage: window.WindowStage): void;

  abstract detach(): void;

  abstract setSelfInfo(nickname: string, avatar: string): Promise<void>;

  abstract calls(
    userIdList: string[],
    mediaType: CallMediaType,
    params?: CallParams,
  ): Promise<void>;

  /** 加入腾讯已有场次；媒体类型只用于权限，省略时要求完整音视频权限。 */
  abstract join(callId: string, mediaType?: CallMediaType): Promise<void>;

  abstract setCallingBell(filePath: string): void;

  abstract enableMuteMode(enable: boolean): void;

  /** v1 TODO: virtual background out of scope. */
  /** v1 待办：虚拟背景超出范围。 */
  // abstract enableFloatWindow(enable: boolean): void;

  abstract enableIncomingBanner(enable: boolean): void;

  /** 处理系统来电通知动作；callId 不匹配时不会操作当前通话。 */
  abstract handleNotificationAction(action: string, callId: string): void;

  /** v1 TODO: virtual background out of scope. */
  /** v1 待办：虚拟背景超出范围。 */
  // abstract enableVirtualBackground(enable: boolean): void;

  abstract callExperimentalAPI(jsonStr: string): void;

  /** 0 = portrait, 1 = landscapeLeft, 2 = landscapeRight. */
  abstract setScreenOrientation(orientation: number): Promise<void>;
}

class PendingNotificationAction {
  action: string;
  callId: string;

  constructor(action: string, callId: string) {
    this.action = action;
    this.callId = callId;
  }
}

/** 管理腾讯原生呼叫、系统来电通知和通话设备生命周期。 */
class TUICallKitImpl extends TUICallKit {
  private context: common.UIAbilityContext;
  private listener: CallEventListener | null = null;
  /**
   * Reused across calls — lifecycle is bound to start/end of each call,
   * not the SDK lifetime.
   *
   * 跨调用重用 — 生命周期绑定到每次调用的开始/结束，而不是 SDK 的生命周期。
   */
  private avSessionManager: AVSessionManager = new AVSessionManager();
  private pendingNotificationAction: PendingNotificationAction | null = null;
  /** 当前等待接听的来电标识，用于将空闲状态和清理限定在同一通来电。 */
  private incomingCallId: string = '';
  /** 必须先见到待接听，避免 SDK 刚收到邀请、状态尚未补齐时关闭来电。 */
  private observedIncomingWaiting: boolean = false;
  /** 状态先于结束事件完成清理时，迟到的同场回调不得关闭下一通。 */
  private reconciledIncomingCallId: string = '';
  /** 监听随宿主窗口挂载；只使用状态，不读取或记录号码。 */
  private observingPhone: boolean = false;
  /** 同一通应用语音只处理一次系统接听回调。 */
  private phoneInterruptedCallId: string = '';

  /** 系统接听明确成立后关闭原语音场次，保留 SDK 的结束回调和记录链路。 */
  private readonly onPhoneState = (event: observer.CallStateInfo): void => {
    if (event.state !== call.CallState.CALL_STATE_ANSWERED) return;
    const store = CallStore.shared();
    const active = store.state.activeCall;
    if (active.mediaType !== CallMediaType.audio || !active.callId ||
      store.state.selfInfo.status !== CallParticipantStatus.accept ||
      this.phoneInterruptedCallId === active.callId) {
      return;
    }
    this.phoneInterruptedCallId = active.callId;
    CallEndedFlag().markSelfEnded();
    void store.hangup().catch((error: Object): void => {
      if (store.state.activeCall.callId === this.phoneInterruptedCallId) {
        CallEndedFlag().clear();
        this.phoneInterruptedCallId = '';
      }
      Logger.error('系统电话接听后结束应用通话失败', error);
    });
  };

  constructor(context: common.UIAbilityContext) {
    super();
    this.context = context;
    setLocalizedContext(context);
    void Preferences.init(context);
    AppStateObserver().init(context);
    ScreenStateManager().init(context);
    CallingBellFeature.shared().init(context);
    CallingVibratorFeature.shared().init();
    PipManager().init(context);
    IncomingNotificationFeature.shared().init(context);
    CallStatusObserver().addListener((status: CallParticipantStatus): void => {
      this.handleIncomingStatus(status);
    });
    this.installCallEventListener();
    Logger.info('TUICallKitImpl initialized, version=', Constants.TUICALL_VERSION);
  }

  attach(windowStage: window.WindowStage): void {
    Toast.bindHost(windowStage);
    SubWindowManager.shared().attach(windowStage);
    if (!this.observingPhone) {
      try {
        observer.on('callStateChange', this.onPhoneState);
        this.observingPhone = true;
      } catch (error) {
        Logger.error('无法监听系统电话状态', error);
      }
    }
  }

  detach(): void {
    if (this.observingPhone) {
      this.observingPhone = false;
      try {
        observer.off('callStateChange', this.onPhoneState);
      } catch (error) {
        Logger.error('无法注销系统电话状态监听', error);
      }
    }
    SubWindowManager.shared().detach();
    Toast.unbindHost();
  }

  async setSelfInfo(nickname: string, avatar: string): Promise<void> {
    const profile = new UserProfile();
    const current = LoginStore.shared().state.loginUserInfo;
    profile.userID = current?.userID ?? '';
    profile.nickname = nickname;
    profile.avatarURL = avatar;
    await LoginStore.shared().setSelfInfo(profile);
  }

  /** 权限确认前后都校验账号和占用状态，失败向 Flutter 返回而不伪装为成功。 */
  async calls(userIdList: string[], mediaType: CallMediaType, params?: CallParams): Promise<void> {
    const selfId = LoginStore.shared().state.loginUserInfo?.userID ?? '';
    const ids = Array.from(new Set<string>(userIdList));
    if (selfId.length === 0 || ids.length === 0 ||
      ids.some((id: string): boolean => id.trim().length === 0 || id !== id.trim() || id === selfId)) {
      throw new Error('通话成员或登录状态无效');
    }
    if (ids.length + 1 > Constants.MAX_USER) {
      throw new Error('通话最多支持 9 人');
    }
    if (CallStore.shared().state.activeCall.callId.length > 0
        && CallStore.shared().state.selfInfo.status !== CallParticipantStatus.none) {
      throw new Error('当前正在通话中');
    }
    const ok = await Permission.hasPermission(this.context, mediaType);
    if (!ok) {
      throw new Error('未获得通话所需权限');
    }
    // 系统权限弹窗停留期间可能切号或收到来电，禁止覆盖新会话。
    if (LoginStore.shared().state.loginUserInfo?.userID !== selfId ||
      (CallStore.shared().state.activeCall.callId.length > 0 &&
        CallStore.shared().state.selfInfo.status !== CallParticipantStatus.none)) {
      throw new Error('通话状态已变更，请重试');
    }
    const callParams = params ?? new CallParams();
    callParams.timeout = 45;
    // SDK 的回调可能早于呼叫返回，先登记仅影响界面的临时多人标识。
    ViewState().temporaryMulti = TUICallKitImpl.isTemporaryMulti(callParams.userData);
    let submitted = false;
    try {
      await CallStore.shared().calls(ids, mediaType, callParams);
      submitted = true;
    } finally {
      // 请求失败且 SDK 仍空闲时清除标识，避免影响随后收到的通话。
      if (!submitted && CallStore.shared().state.selfInfo.status === CallParticipantStatus.none) {
        ViewState().temporaryMulti = false;
      }
    }
  }

  /** 已加入同场只恢复窗口；新加入必须在权限前后核对账号和当前通话占用。 */
  async join(callId: string, mediaType: CallMediaType = CallMediaType.video): Promise<void> {
    const selfId = LoginStore.shared().state.loginUserInfo?.userID ?? '';
    if (selfId.length === 0 || callId.length === 0 || callId !== callId.trim()) {
      throw new Error('通话场次或登录状态无效');
    }
    const state = CallStore.shared().state;
    if (state.activeCall.callId === callId && state.selfInfo.status === CallParticipantStatus.accept) {
      RouterManager.showCallingView();
      return;
    }
    if (state.selfInfo.status !== CallParticipantStatus.none) {
      throw new Error('当前正在通话中');
    }
    // 群属性中的媒体类型只决定要申请的本端权限，不能替代 SDK 的入会校验。
    const allowed = await Permission.hasPermission(this.context, mediaType);
    if (!allowed) throw new Error('未获得通话所需权限');
    if (LoginStore.shared().state.loginUserInfo?.userID !== selfId ||
      CallStore.shared().state.selfInfo.status !== CallParticipantStatus.none) {
      throw new Error('通话状态已变更，请重试');
    }
    await CallStore.shared().join(callId);
    // 只为 SDK 确认的同场恢复窗口，迟到成功不能覆盖随后到达的新场次。
    if (LoginStore.shared().state.loginUserInfo?.userID !== selfId ||
      CallStore.shared().state.activeCall.callId !== callId) {
      throw new Error('通话状态已变更，请重试');
    }
    CallEndedFlag().clear();
    void ScreenStateManager().beginCall();
    void this.avSessionManager.start();
    NetworkQualityToastManager.start();
    RouterManager.showCallingView();
    this.setFramework();
  }

  setCallingBell(filePath: string): void {
    CallingBellFeature.shared().setCustomRingFilePath(filePath);
  }

  enableMuteMode(enable: boolean): void {
    GlobalState().enableMuteMode = enable;
    void Preferences.setMuteMode(enable);
    if (enable) {
      CallingBellFeature.shared().stopAll();
      CallingVibratorFeature.shared().stop();
    }
  }

  enableFloatWindow(enable: boolean): void {
    GlobalState().enableFloatWindow = enable;
  }

  enableIncomingBanner(enable: boolean): void {
    GlobalState().enableIncomingBanner = enable;
  }

  handleNotificationAction(action: string, callId: string): void {
    if ((action !== NOTIFICATION_CALL_ACTION_ACCEPT && action !== NOTIFICATION_CALL_ACTION_REJECT)
        || callId.length === 0) {
      Logger.warn('handleNotificationAction: invalid parameters');
      return;
    }

    const activeCallId = CallStore.shared().state.activeCall.callId;
    if (activeCallId.length === 0) {
      // 冷启动时 CallStore 可能尚未恢复邀请，暂存动作并在同一 callId 到达后执行。
      this.pendingNotificationAction = new PendingNotificationAction(action, callId);
      return;
    }
    if (activeCallId !== callId) {
      Logger.warn('handleNotificationAction: stale call action ignored', callId);
      return;
    }
    this.executeNotificationAction(action, callId);
  }

  enableVirtualBackground(enable: boolean): void {
    // TODO: not implemented in v1.
    //
    // 待办：v1 中未实现。
    GlobalState().enableVirtualBackground = enable;
    Logger.warn('enableVirtualBackground is a TODO in call_v2 v1.');
  }

  callExperimentalAPI(jsonStr: string): void {
    CallStore.shared().callExperimentalAPI(jsonStr).catch((e: Object): void => {
      Logger.warn('callExperimentalAPI failed', e);
    });
  }

  async setScreenOrientation(orientation: number): Promise<void> {
    let target = window.Orientation.PORTRAIT;
    switch (orientation) {
      case CallOrientation.landscapeLeft: target = window.Orientation.LANDSCAPE; break;
      case CallOrientation.landscapeRight: target = window.Orientation.LANDSCAPE_INVERTED; break;
      default: target = window.Orientation.PORTRAIT;
    }
    GlobalState().orientation = orientation as CallOrientation;
    try {
      const win = await window.getLastWindow(this.context);
      await win.setPreferredOrientation(target);
    } catch (e) {
      Logger.warn('setScreenOrientation failed', e);
    }
  }

  private setFramework(): void {
    const params: Record<string, Object> = {
      'framework': FrameworkConstants.framework,
      'component': FrameworkConstants.component,
      'language': FrameworkConstants.language,
    };
    const jsonObj: Record<string, Object> = {
      'api': 'setFramework',
      'params': params,
    };
    const jsonStr = JSON.stringify(jsonObj);
    CallStore.shared().callExperimentalAPI(jsonStr).catch((e: Object): void => {
      Logger.error('setFramework failed', e);
    });
  }

  private installCallEventListener(): void {
    this.listener = new CallEventListener(
      (callId: string, mediaType: CallMediaType): void => {
        this.handleCallStarted(callId, mediaType);
      },
      (callId: string, mediaType: CallMediaType, userData: string): void => {
        this.handleCallReceived(callId, mediaType, userData);
      },
      (callId: string, mediaType: CallMediaType, reason: CallEndReason, userId: string): void => {
        this.handleCallEnded(callId, mediaType, reason, userId);
      },
    );
    CallStore.shared().addListener(this.listener);
  }

  private handleCallStarted(callId: string, _mediaType: CallMediaType): void {
    Logger.info('onCallStarted', callId);
    CallEndedFlag().clear();
    void ScreenStateManager().beginCall();
    // Without AVSession + background task, the OS may mute mic / speaker once
    // the call is backgrounded.
    //
    // 如果没有 AVSession + 后台任务，操作系统在通话后台运行时可能会静音麦克风/扬声器。
    void this.avSessionManager.start();
    CallingBellFeature.shared().startDialing();
    NetworkQualityToastManager.start();
    RouterManager.showCallingView();
    this.setFramework();
  }

  /** 单聊和多人共用来电横幅，展示元数据不会授予入会或主持权限。 */
  private handleCallReceived(callId: string, _mediaType: CallMediaType, userData: string): void {
    Logger.info('onCallReceived', callId);
    this.incomingCallId = callId;
    const state = CallStore.shared().state;
    this.observedIncomingWaiting = state.activeCall.callId === callId &&
      state.selfInfo.status === CallParticipantStatus.waiting;
    if (this.observedIncomingWaiting) CallStatusObserver().notify(CallParticipantStatus.waiting);
    CallEndedFlag().clear();
    void ScreenStateManager().beginCall();
    void this.avSessionManager.start();
    CallingBellFeature.shared().startRinging();
    CallingVibratorFeature.shared().start();
    NetworkQualityToastManager.start();
    // Foreground vs background decision is made inside the feature.
    //
    // 前台 vs 后台的决定在功能内部做。
    void IncomingNotificationFeature.shared().publish();
    ViewState().temporaryMulti = TUICallKitImpl.isTemporaryMulti(userData);
    RouterManager.showBannerView(RouterManager.hasFlutterPresenter());
    this.setFramework();

    const pending = this.pendingNotificationAction;
    this.pendingNotificationAction = null;
    if (pending && pending.callId === callId) {
      this.executeNotificationAction(pending.action, pending.callId);
    }
  }

  /** Flutter 快照和原生窗口均上报 SDK 状态，补收未先收到结束事件的来电。 */
  private handleIncomingStatus(status: CallParticipantStatus): void {
    const callId = this.incomingCallId;
    if (callId.length === 0) return;
    const state = CallStore.shared().state;
    const sdkCallId = state.activeCall.callId;
    if (state.selfInfo.status !== status || (sdkCallId.length > 0 && sdkCallId !== callId)) return;
    if (status === CallParticipantStatus.waiting) {
      if (sdkCallId === callId) this.observedIncomingWaiting = true;
    } else if (status === CallParticipantStatus.accept) {
      this.incomingCallId = '';
    } else if (this.observedIncomingWaiting) {
      // SDK 可保留最终场次资料。本机从等待回到空闲后，来电已经不可接听。
      this.reconciledIncomingCallId = callId;
      Logger.info('incoming call returned to idle before end callback', callId);
      this.finishCall(callId);
    }
  }

  /** 优先按 SDK 的结束事件收尾，只为尚未清理的场次展示结束原因。 */
  private handleCallEnded(
    callId: string,
    _mediaType: CallMediaType,
    reason: CallEndReason,
    userId: string,
  ): void {
    Logger.info('onCallEnded', callId, reason);
    if (callId.length > 0 && callId === this.reconciledIncomingCallId) return;
    const state = CallStore.shared().state;
    const activeCall = state.activeCall;
    // 迟到的其他场次事件不能清理 SDK 已明确切换到的新来电。
    if (callId.length > 0 && this.incomingCallId.length > 0 && this.incomingCallId !== callId &&
      this.incomingCallId === activeCall.callId) return;

    const selfId = state.selfInfo.id;
    const isSelfEnded = CallEndedFlag().consumeAndClear() || selfId.length === 0 || userId === selfId;
    const isGroupCall = (activeCall.chatGroupId?.length ?? 0) > 0 ||
      activeCall.inviteeIds.length > 1 || ViewState().temporaryMulti;
    this.finishCall(callId);
    if (!isSelfEnded && !isGroupCall) {
      const msgKey = TUICallKitImpl.endReasonToastKey(reason);
      if (msgKey.length > 0) {
        Toast.show(TUICallKitLocalize(msgKey));
      }
    }
  }

  /** 让结束回调和空闲状态共用界面、铃声、通知及原生会话的回收路径。 */
  private finishCall(callId: string): void {
    // 先作废本场，路由变更或迟到事件就不会再次清理。
    this.incomingCallId = '';
    this.observedIncomingWaiting = false;
    CallEndedFlag().clear();
    CallingBellFeature.shared().stopAll();
    CallingVibratorFeature.shared().stop();
    NetworkQualityToastManager.stop();
    void PipManager().destroy();
    void IncomingNotificationFeature.shared().cancel();
    void ScreenStateManager().endCall();
    void this.avSessionManager.stop();
    if (this.pendingNotificationAction?.callId === callId) {
      this.pendingNotificationAction = null;
    }
    RouterManager.closeView();
  }

  /** 只识别 Flutter 发出的已知展示标识；其他业务传入的透传内容保持原语义。 */
  private static isTemporaryMulti(userData: string): boolean {
    if (!userData) return false;
    try {
      const data = JSON.parse(userData) as TemporaryMultiMetadata | null;
      return data?.zdoaCallScene === 'multi' && data.version === 1;
    } catch (_) {
      return false;
    }
  }

  /** 校验已由统一入口完成；动作失败只记录日志，不阻塞 Ability 恢复。 */
  private executeNotificationAction(action: string, callId: string): void {
    this.pendingNotificationAction = null;
    void IncomingNotificationFeature.shared().cancel();
    const operation = action === NOTIFICATION_CALL_ACTION_ACCEPT
      ? CallStore.shared().accept()
      : CallStore.shared().reject();
    operation.catch((e: Object): void => {
      Logger.warn('handleNotificationAction failed', callId, e);
    });
  }

  private static endReasonToastKey(reason: CallEndReason): string {
    switch (reason) {
      case CallEndReason.hangup: return 'TUICallKit.otherPartyHangup';
      case CallEndReason.reject: return 'TUICallKit.otherPartyReject';
      case CallEndReason.noResponse: return 'TUICallKit.otherPartyNoResponse';
      case CallEndReason.canceled: return 'TUICallKit.otherPartyCanceled';
      case CallEndReason.lineBusy: return 'TUICallKit.lineBusy';
      default: return '';
    }
  }
}

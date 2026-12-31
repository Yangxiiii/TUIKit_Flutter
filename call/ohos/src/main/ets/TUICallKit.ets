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
import { call, observer, sim } from '@kit.TelephonyKit';
import window from '@ohos.window';
import {
  CallStore, LoginStore, DeviceStore, CallMediaType, CallParams, CallEventListener,
  CallEndReason, UserProfile, CallParticipantStatus, LoginEvent, LoginStatus,
} from '@tencentcloud/atomicxcore';
import { GlobalState, CallOrientation } from './state/GlobalState';
import { CallRoute, ViewState } from './state/ViewState';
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
import { GroupCallRecordEvents } from './feature/GroupCallRecordEvents';

/** 临时多人通话透传的场景标记，只用于场景识别和绑定本人记录。 */
interface TemporaryMultiMetadata {
  zdoaCallScene?: string;
  version?: number;
  /** 其他端仍在发送的旧标记，仅布尔真值表示临时多人。 */
  oaMultiCall?: boolean;
}

/** 来电标识和透传先于 SDK 场次资料送达时，按原始邀请补齐个人记录。 */
interface PendingRecordInvitation {
  /** 收到邀请时的 SDK 标识，只与同场资料配对。 */
  callId: string;
  /** 邀请指定的媒体类型，资料未补齐时仍保留。 */
  media: CallMediaType;
  /** 发起端透传的初始邀请标识和临时多人标记。 */
  userData: string;
}

/** 原生展示尚未创建时，用请求标识区分取消、重拨和跨账号的迟到回执。 */
interface PreparedOutgoing {
  /** 仅在本机方法通道内有效，不传入 SDK。 */
  id: string;
  /** 防止前一登录的取消作用于其他账号。 */
  account: string;
  /** 用户已撤下准备页，等待真实呼出后再提交挂断。 */
  canceled: boolean;
  /** 权限检查期间的旧场次通知不能作为新呼叫的提交依据。 */
  submitted: boolean;
  /** SDK 已成功受理或发出属于本次主叫的开始事件。 */
  confirmed: boolean;
}

/** 向当前 Flutter 聊天宿主传递带账号和场次的 SDK 状态。 */
type ChatCallStatusListener = (account: string, callId: string, status: string, userData: string,
  details?: Map<string, Object>) => void;

/** 提供原生通话入口，宿主负责挂载窗口和通知登录会话切换。 */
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

  /** 准备阶段清理服务端状态前，只读复核本机是否已有真实通话。 */
  abstract isBusyForOutgoing(): boolean;

  /** 只等待上一通真实挂断结果，不影响关闭本机窗口和设备。 */
  abstract waitForHangup(): Promise<boolean>;

  abstract calls(
    userIdList: string[],
    mediaType: CallMediaType,
    params?: CallParams,
    requestId?: string,
  ): Promise<void>;

  /** 只取消本机准备页指定的这一轮发起。 */
  abstract cancelOutgoing(requestId: string): void;

  /** 加入已有场次。横幅确认本人离场时，须成对传回账号及该场次的原生接听代次。 */
  abstract join(callId: string, mediaType?: CallMediaType, activeParticipantAccount?: string,
    departureAccount?: string, departureRevision?: number): Promise<void>;

  /** 原生登录会话变化时，清空上一会话的跨设备接听结果。 */
  abstract resetJoinFeedback(): void;

  /** Flutter 展示通道就绪时绑定，卸载时解除。 */
  abstract setChatCallStatusListener(listener: ChatCallStatusListener | null): void;

  /** 登录前绑定本次原生会话的互踢和凭证过期通知。 */
  abstract beginLoginSession(): void;

  /** 退出账号时先提交本场结束信令并收起通话，允许宿主等待信令后再注销。 */
  abstract endSessionCall(): Promise<void>;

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

/** 主动加入的归属，原发起人和普通成员重入时都无需等待对方接听。 */
interface ActiveGroupJoin {
  account: string;
  callId: string;
}

/** 管理腾讯原生呼叫、系统来电通知和通话设备生命周期。 */
class TUICallKitImpl extends TUICallKit {
  /** 只在当前 Flutter 展示通道存活时转交通话消息状态。 */
  private chatCallStatusListener: ChatCallStatusListener | null = null;
  /** 最后通知聊天的本机群横幅，空字符串表示尚无 SDK 场次。 */
  private groupBannerCallId: string | null = null;
  /** SDK 可能先回调发起再返回调用结果，须保留本次邀请的原始名单和透传。 */
  private outgoingParams: CallParams | null = null;
  /** 暂存到 SDK 分配真实场次的初始被叫，保留早退成员。 */
  private outgoingInvitees: string[] = [];
  /** SDK 已确认发起后，才允许缺少早期场次 ID 的请求在结束回调补绑定。 */
  private outgoingSubmitted: boolean = false;
  /** 保留到本次挂断、失败、来电或登录变化，独立于气泡资料的消费。 */
  private preparedOutgoing: PreparedOutgoing | null = null;
  /** 新主叫在准备页等待本次信令，旧回执不能结束新一轮等待。 */
  private pendingHangup: Promise<boolean> | null = null;
  /** 与移动端挂断信令的回执时限一致，超时不自动重发。 */
  private static readonly HANGUP_TIMEOUT_MS: number = 10000;
  /** 等待同场主叫及会话资料的来电，切号或收到本场结束时立即清理。 */
  private recordInvitation: PendingRecordInvitation | null = null;
  /** 个人记录跟随原生场次，独立于窗口的关闭、轮询和重建。 */
  private readonly recordEvents: GroupCallRecordEvents = new GroupCallRecordEvents(
    (id: string, status: string, data: string, details: Map<string, Object>): void =>
      this.emitChatCallStatus(id, status, data, details));
  /** 加入失败后等待同场结束事件的最长时间，单位为毫秒。 */
  private static readonly JOIN_RESULT_GRACE_MS: number = 750;
  /** 失效账号最多等待结束信令三秒，SDK 无回包时仍须完成本地注销。 */
  private static readonly SESSION_END_TIMEOUT_MS: number = 3000;
  /** 原生登录失效与宿主登出共用一次清理，新登录前忽略旧通话的回调。 */
  private sessionCallEnd: Promise<void> | null = null;
  /** 原生登录会话的代次，阻止换号或重登后使用旧的加入结果。 */
  private joinSessionEpoch: number = 0;
  /** 从提交加入到本机离场保留，避免晚于接通的发起回调重新播放拨号音。 */
  private activeGroupJoin: ActiveGroupJoin | null = null;
  /** 只缓存最近一次 SDK 确认的跨设备接听，按账号和场次命中。 */
  private otherDeviceAcceptedAccount: string = '';
  /** 已确认由该账号其他设备接听的 SDK 场次。 */
  private otherDeviceAcceptedCallId: string = '';
  /** 每次跨端接听递增，同账号重新登录或同场再邀也不复用旧代次。 */
  private acceptanceRevision: number = 0;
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
  /** 系统通知操作使用本地对象区分同场重邀，旧回包只释放自己的等待。 */
  private notificationRequest: PendingNotificationAction | null = null;
  /** 通知信令的回执上限，单位毫秒。超时允许从来电页重试。 */
  private static readonly notificationTimeoutMs: number = 10000;
  /** 界面所属场次，SDK 被踢后即使先清空状态仍能识别撤下的通话。 */
  private presentedCallId: string = '';
  /** 只有收到来电事件的场次才允许用本机空闲补收结束，主叫等待 SDK 的结束原因。 */
  private presentedIncoming: boolean = false;
  /** 必须先见到待接听，避免 SDK 刚收到邀请、状态尚未补齐时关闭来电。 */
  private observedIncomingWaiting: boolean = false;
  /** 已在本机收尾的场次，空字符串表示主叫取消时 SDK 尚未分配场次。 */
  private locallyFinishedCallId: string | null = null;
  /** 只有主动挂断的本人可以忽略原场次残留的占用，换号或接收新邀请后失效。 */
  private releasedAccount: string = '';
  /** 用户挂断后作废尚未返回的拨号、加入请求，避免成功回包恢复旧窗口。 */
  private hangupRevision: number = 0;
  /** 挂断时暂存通话引擎的输出音量，下一通恢复，不改系统音量。 */
  private savedOutputVolume: number | null = null;
  /** 每个卡槽保存已注册状态监听的清理动作，窗口卸载后一并作废。 */
  private phoneStateObservers: Array<() => void> = [];
  /** 同一次应用通话只处理一次系统接听回调；场次清理后允许再次加入。 */
  private phoneInterruptedCallId: string = '';

  /** 系统接听明确成立后关闭原音视频场次，保留 SDK 的结束回调和记录链路。 */
  private hangupForSystemPhone(callId: string): void {
    const store = CallStore.shared();
    const active = store.state.activeCall;
    if (!callId || active.callId !== callId ||
      (active.mediaType !== CallMediaType.audio && active.mediaType !== CallMediaType.video) ||
      store.state.selfInfo.status !== CallParticipantStatus.accept ||
      this.phoneInterruptedCallId === callId) {
      return;
    }
    this.phoneInterruptedCallId = callId;
    CallEndedFlag().markSelfEnded();
    void store.hangup().catch((error: Object): void => {
      if (store.state.activeCall.callId === callId && this.phoneInterruptedCallId === callId) {
        CallEndedFlag().clear();
        this.phoneInterruptedCallId = '';
      }
      Logger.error('系统电话接听后结束应用通话失败', error);
    });
  }

  constructor(context: common.UIAbilityContext) {
    super();
    this.context = context;
    setLocalizedContext(context);
    void Preferences.init(context);
    AppStateObserver().init(context);
    ScreenStateManager().init(context);
    CallingBellFeature.shared().init(context);
    CallingVibratorFeature.shared().init();
    IncomingNotificationFeature.shared().init(context);
    CallEndedFlag().bindHangup((): void => this.hangupLocally());
    CallStatusObserver().addListener((status: CallParticipantStatus): void => {
      this.handleIncomingStatus(status);
    });
    this.installCallEventListener();
    Logger.info('TUICallKitImpl initialized, version=', Constants.TUICALL_VERSION);
  }

  /** 绑定主窗口后才能为已接通场次准备系统画中画。 */
  attach(windowStage: window.WindowStage): void {
    Toast.bindHost(windowStage);
    PipManager().init(this.context, windowStage);
    SubWindowManager.shared().attach(windowStage);
    this.observeSystemPhone();
  }

  /** 独立观察每个卡槽；响铃关联的应用场次在接听时必须仍然匹配。 */
  private observeSystemPhone(): void {
    if (this.phoneStateObservers.length > 0 || !canIUse('SystemCapability.Telephony.StateRegistry')) return;
    // 系统尚未返回卡槽数时仍注册默认卡槽，避免冷启动时整次会话错过电话状态。
    let slotCount = 1;
    try {
      if (canIUse('SystemCapability.Telephony.CoreService')) slotCount = Math.max(1, sim.getMaxSimCount());
    } catch (error) {
      Logger.warn('暂未取得卡槽数，使用默认卡槽', error);
    }
    for (let slotId = 0; slotId < slotCount; slotId++) {
      let ringingForCallId: string | undefined;
      let listening = true;
      const onState = (state: call.TelCallState): void => {
        if (!listening) return;
        const active = CallStore.shared().state.activeCall;
        if (state === call.TelCallState.TEL_CALL_STATE_RINGING) {
          ringingForCallId = active.callId;
        } else if (state === call.TelCallState.TEL_CALL_STATE_ANSWERED) {
          this.hangupForSystemPhone(ringingForCallId ?? active.callId);
        } else if (state === call.TelCallState.TEL_CALL_STATE_CONNECTED ||
          state === call.TelCallState.TEL_CALL_STATE_OFFHOOK) {
          // 部分卡槽仅回报摘机；只有本卡从来电响铃转为摘机，才结束响铃时的应用场次。
          if (ringingForCallId !== undefined) this.hangupForSystemPhone(ringingForCallId);
        } else if (state === call.TelCallState.TEL_CALL_STATE_IDLE) {
          ringingForCallId = undefined;
        }
      };
      // 基础事件覆盖只上报响铃和摘机的运营商；扩展事件还能明确区分来电接听。
      const onBasicState = (info: observer.CallStateInfo): void => {
        if (info.state === call.CallState.CALL_STATE_RINGING) onState(call.TelCallState.TEL_CALL_STATE_RINGING);
        if (info.state === call.CallState.CALL_STATE_OFFHOOK) onState(call.TelCallState.TEL_CALL_STATE_OFFHOOK);
        if (info.state === call.CallState.CALL_STATE_IDLE) onState(call.TelCallState.TEL_CALL_STATE_IDLE);
      };
      try {
        observer.on('callStateChange', { slotId }, onBasicState);
        this.phoneStateObservers.push((): void => {
          listening = false;
          observer.off('callStateChange', onBasicState);
        });
      } catch (error) {
        Logger.warn('无法监听基础电话状态', error);
      }
      try {
        observer.on('callStateChangeEx', onState, { slotId });
        this.phoneStateObservers.push((): void => {
          listening = false;
          observer.off('callStateChangeEx', onState);
        });
      } catch (error) {
        Logger.warn('无法监听扩展电话状态', error);
      }
    }
  }

  /** 窗口解绑时同步撤销自动画中画，通话结束仍由原会话逻辑处理。 */
  detach(): void {
    for (const unsubscribe of this.phoneStateObservers) {
      try {
        unsubscribe();
      } catch (error) {
        Logger.error('无法注销系统电话状态监听', error);
      }
    }
    this.phoneStateObservers = [];
    void PipManager().destroy(true);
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

  /** 仅放行本机明确退出且仍残留在 SDK 的旧状态，真实来电、其他设备及新场次照常校验。 */
  private isReleasedCall(): boolean {
    const state = CallStore.shared().state;
    if (!this.releasedAccount || this.releasedAccount !== LoginStore.shared().state.loginUserInfo?.userID ||
      state.selfInfo.id !== this.releasedAccount || !state.activeCall.callId ||
      state.activeCall.callId !== this.locallyFinishedCallId || this.presentedCallId ||
      ViewState().router !== CallRoute.none) return false;
    return state.selfInfo.status === CallParticipantStatus.accept ||
      (state.selfInfo.status === CallParticipantStatus.waiting && state.activeCall.inviterId === this.releasedAccount);
  }

  /** 发起检查仍兼容尚未分配场次的拨号，是否真正可呼叫由 SDK 决定。 */
  isBusyForOutgoing(): boolean {
    const state = CallStore.shared().state;
    return state.activeCall.callId.length > 0 && state.selfInfo.status !== CallParticipantStatus.none &&
      !this.isReleasedCall();
  }

  /** 已结束的挂断不阻塞下一次手动拨号。 */
  waitForHangup(): Promise<boolean> {
    return this.pendingHangup ?? Promise.resolve(true);
  }

  /** 只读取当前请求的完成结果，超时或失败后不再操作设备和通话状态。 */
  private async submitLocalHangup(): Promise<boolean> {
    let timer: number = -1;
    try {
      const signal = CallStore.shared().hangup();
      await Promise.race([signal, new Promise<void>((_, reject): void => {
        timer = setTimeout((): void => reject(new Error('挂断信令超时')), TUICallKitImpl.HANGUP_TIMEOUT_MS);
      })]);
      return true;
    } catch (error) {
      Logger.warn('本机挂断信令未确认', error);
      return false;
    } finally {
      clearTimeout(timer);
    }
  }

  /** 尚未发送时由权限回包阻止发起，已经发送时等 SDK 确认再挂断。 */
  cancelOutgoing(requestId: string): void {
    const pending = this.preparedOutgoing;
    if (!pending || !requestId || pending.id !== requestId ||
      pending.account !== LoginStore.shared().state.loginUserInfo?.userID) return;
    pending.canceled = true;
    if (pending.confirmed) this.endCanceledOutgoing();
  }

  /** 开始事件和提交回执可能乱序，先消费取消意图，防止重复挂断或误挂新来电。 */
  private endCanceledOutgoing(): boolean {
    const pending = this.preparedOutgoing;
    if (!pending || !pending.submitted ||
      pending.account !== LoginStore.shared().state.loginUserInfo?.userID) return false;
    pending.confirmed = true;
    if (!pending.canceled) return false;
    this.preparedOutgoing = null;
    const state = CallStore.shared().state;
    if (this.presentedIncoming || (state.selfInfo.status !== CallParticipantStatus.none &&
      state.activeCall.inviterId && state.activeCall.inviterId !== pending.account)) return true;
    this.hangupLocally(true);
    return true;
  }

  /** 权限确认前后都校验账号和占用状态，失败向 Flutter 返回而不伪装为成功。 */
  async calls(userIdList: string[], mediaType: CallMediaType, params?: CallParams,
    requestId: string = ''): Promise<void> {
    const epoch = this.joinSessionEpoch;
    const revision = this.hangupRevision;
    const selfId = LoginStore.shared().state.loginUserInfo?.userID ?? '';
    const ids = Array.from(new Set<string>(userIdList));
    if (this.sessionCallEnd !== null || selfId.length === 0 || ids.length === 0 ||
      ids.some((id: string): boolean => id.trim().length === 0 || id !== id.trim() || id === selfId)) {
      throw new Error('通话成员或登录状态无效');
    }
    if (ids.length + 1 > Constants.MAX_USER) {
      throw new Error('通话最多支持 9 人');
    }
    if (this.isBusyForOutgoing()) {
      throw new Error('当前正在通话中');
    }
    // 权限确认期间也允许取消。旧版入口没有请求标识，沿用原有行为。
    const pending: PreparedOutgoing | null = requestId.length > 0 ?
      { id: requestId, account: selfId, canceled: false, submitted: false, confirmed: false } : null;
    this.preparedOutgoing = pending;
    const ok = await Permission.hasPermission(this.context, mediaType);
    if (pending && (pending !== this.preparedOutgoing || pending.canceled)) {
      if (pending === this.preparedOutgoing) this.preparedOutgoing = null;
      return;
    }
    if (!ok) {
      if (pending === this.preparedOutgoing) this.preparedOutgoing = null;
      throw new Error('未获得通话所需权限');
    }
    // 系统权限弹窗停留期间可能切号或收到来电，禁止覆盖新会话。
    if (epoch !== this.joinSessionEpoch || revision !== this.hangupRevision ||
      LoginStore.shared().state.loginUserInfo?.userID !== selfId ||
      this.isBusyForOutgoing()) {
      if (pending === this.preparedOutgoing) this.preparedOutgoing = null;
      throw new Error('通话状态已变更，请重试');
    }
    const callParams = params ?? new CallParams();
    // 新呼叫已通过空闲和权限检查，即使复用场次也要恢复正常拨号。
    this.activeGroupJoin = null;
    callParams.timeout = 45;
    // SDK 的发起回调可能早于请求返回，先保留原始邀请再提交呼叫。
    ViewState().temporaryMulti = TUICallKitImpl.isTemporaryMulti(callParams.userData);
    this.outgoingParams = callParams;
    this.outgoingInvitees = ids;
    this.outgoingSubmitted = false;
    let submitted = false;
    try {
      if (pending) pending.submitted = true;
      await CallStore.shared().calls(ids, mediaType, callParams);
      submitted = true;
      // 新场次资料可能晚于发起回执，不能把前一通的号码、成员或横幅绑定给本次请求。
      if (revision !== this.hangupRevision || this.isReleasedCall()) return;
      if (pending && (pending !== this.preparedOutgoing || this.endCanceledOutgoing())) return;
      if (this.outgoingParams === callParams) {
        this.outgoingSubmitted = true;
        const active = CallStore.shared().state.activeCall;
        if (active.inviterId === selfId) this.bindOutgoingRecord(active.callId, mediaType);
      }
      const state = CallStore.shared().state;
      if (this.joinSessionEpoch === epoch) this.emitGroupBanner(mediaType);
      // SDK 请求成功且仍在等待才补充气泡，快速接听或结束后的回包不能恢复振铃。
      if (this.joinSessionEpoch === epoch && state.selfInfo.status === CallParticipantStatus.waiting &&
        !callParams.chatGroupId && ids.length === 1 && !TUICallKitImpl.isTemporaryMulti(callParams.userData)) {
        this.emitDirectRinging(state.activeCall.callId, ids[0], mediaType, true);
      }
    } finally {
      // 请求失败且 SDK 仍空闲时清除标识，避免影响随后收到的通话。
      if (!submitted && pending === this.preparedOutgoing) this.preparedOutgoing = null;
      if (!submitted && (CallStore.shared().state.selfInfo.status === CallParticipantStatus.none || this.isReleasedCall())) {
        ViewState().temporaryMulti = false;
      }
      if (!submitted && this.outgoingParams === callParams) this.clearOutgoingRecord();
    }
  }

  /** 接听同场待处理邀请或加入群通话；群属性用于阻止同账号重复加入。 */
  async join(callId: string, mediaType: CallMediaType = CallMediaType.video,
    activeParticipantAccount?: string, departureAccount?: string, departureRevision?: number): Promise<void> {
    const selfId = LoginStore.shared().state.loginUserInfo?.userID ?? '';
    if (this.sessionCallEnd !== null || selfId.length === 0 || callId.length === 0 || callId !== callId.trim()) {
      throw new Error('通话场次或登录状态无效');
    }
    const state = CallStore.shared().state;
    // 群属性也会列出本机已接通的账号，先核对原生场次再决定是否提示。
    if (state.activeCall.callId === callId && state.selfInfo.id === selfId &&
      state.selfInfo.status === CallParticipantStatus.accept && !this.isReleasedCall()) {
      // 账号失效或等待回落时也可能先撤下窗口，不得靠旧接通状态恢复。
      if (this.locallyFinishedCallId === callId) return;
      RouterManager.showCallingView();
      return;
    }
    // 旧横幅不能跨账号或跨邀请解除限制，原生未收到离场确认时仍拒绝重复入会。
    if (departureAccount !== undefined && departureAccount !== selfId) throw new Error('通话账号已切换');
    if (this.wasAcceptedOnAnotherDevice(selfId, callId)) {
      if (departureAccount !== selfId || departureRevision !== this.acceptanceRevision ||
        state.selfInfo.status !== CallParticipantStatus.none || activeParticipantAccount === selfId) {
        Toast.show('已在其它设备接听', 3000);
        return;
      }
    } else if (departureAccount !== undefined) {
      // 原生已收到新邀请，不能用前一轮重入操作代替本轮接听。
      return;
    }
    if (activeParticipantAccount === selfId) {
      Toast.show('当前账号已在通话中', 3000);
      return;
    }
    const epoch = this.joinSessionEpoch;
    const revision = this.hangupRevision;
    // 异场历史接听不代表仍占线。权限弹窗期间若又发生跨端接听，由接听事件负责提示。
    const initialRevision = this.acceptanceRevision;
    const joining: ActiveGroupJoin = { account: selfId, callId };
    try {
      // 本机仍在同一群的邀请中时复用接听，避免 join 被等待状态的忙线检查拒绝。
      if (state.activeCall.callId === callId && state.activeCall.chatGroupId && state.selfInfo.id === selfId &&
        state.activeCall.inviterId && state.activeCall.inviterId !== selfId &&
        state.selfInfo.status === CallParticipantStatus.waiting) {
        const media = state.activeCall.mediaType ?? mediaType;
        const hasIncomingPresentation = this.presentedCallId === callId;
        if (!await Permission.hasPermission(this.context, media)) throw new Error('未获得通话所需权限');
        const current = CallStore.shared().state;
        // 权限返回后只接听仍有效的原邀请，避免把之后到达的另一场接通。
        if (epoch !== this.joinSessionEpoch || LoginStore.shared().state.loginUserInfo?.userID !== selfId ||
          initialRevision !== this.acceptanceRevision ||
          current.selfInfo.id !== selfId || current.activeCall.callId !== callId ||
          current.selfInfo.status !== CallParticipantStatus.waiting || this.wasAcceptedOnAnotherDevice(selfId, callId) ||
          (hasIncomingPresentation && this.presentedCallId !== callId)) {
          return;
        }
        await CallStore.shared().accept();
        const answered = CallStore.shared().state;
        // SDK 回包成功后先替换悬浮横幅，在场状态仍由后续 SDK 快照决定。
        if (epoch === this.joinSessionEpoch && LoginStore.shared().state.loginUserInfo?.userID === selfId &&
          answered.activeCall.callId === callId && answered.selfInfo.id === selfId &&
          answered.selfInfo.status !== CallParticipantStatus.none && !this.wasAcceptedOnAnotherDevice(selfId, callId) &&
          (!hasIncomingPresentation || this.presentedCallId === callId)) {
          this.emitGroupBanner(media);
          CallingBellFeature.shared().stopAll();
          CallingVibratorFeature.shared().stop();
          RouterManager.showCallingView();
        }
        return;
      }
      if (state.selfInfo.status !== CallParticipantStatus.none && !this.isReleasedCall()) {
        throw new Error('当前正在通话中');
      }
      // 群属性的媒体类型只用于申请本端权限，SDK 仍负责真实入会校验。
      const allowed = await Permission.hasPermission(this.context, mediaType);
      if (!allowed) throw new Error('未获得通话所需权限');
      if (epoch !== this.joinSessionEpoch || LoginStore.shared().state.loginUserInfo?.userID !== selfId) {
        throw new Error('通话状态已变更，请重试');
      }
      if (initialRevision !== this.acceptanceRevision) return;
      if (CallStore.shared().state.selfInfo.status !== CallParticipantStatus.none && !this.isReleasedCall()) {
        throw new Error('当前正在通话中');
      }
      // 权限弹窗期间可能换场或再次被接听，提交前重新核对本轮离场确认。
      if (this.wasAcceptedOnAnotherDevice(selfId, callId)) {
        if (departureAccount !== selfId || departureRevision !== this.acceptanceRevision) return;
      } else if (departureAccount !== undefined) {
        return;
      }
      // SDK 可能先回调发起再返回加入结果，只有主动加入才提前标记静默。
      this.activeGroupJoin = joining;
      await CallStore.shared().join(callId);
    } catch (error) {
      if (revision !== this.hangupRevision) return;
      // 跨设备确认等待期间可能收到新邀请，旧请求只能清除自己的标记。
      if (this.activeGroupJoin === joining) this.activeGroupJoin = null;
      // 加入失败和结束信令可能乱序；窗口内收到同场确认时，结束回调负责展示提示。
      if (epoch === this.joinSessionEpoch && !this.wasAcceptedOnAnotherDevice(selfId, callId, departureRevision)) {
        await new Promise<void>((resolve): void => {
          setTimeout((): void => resolve(), TUICallKitImpl.JOIN_RESULT_GRACE_MS);
        });
      }
      if (epoch === this.joinSessionEpoch && initialRevision !== this.acceptanceRevision) return;
      throw error as Error;
    }
    // 只为 SDK 确认的同场恢复窗口，迟到成功不能覆盖随后到达的新场次。
    if (revision !== this.hangupRevision) return;
    if (epoch !== this.joinSessionEpoch || LoginStore.shared().state.loginUserInfo?.userID !== selfId) {
      if (this.activeGroupJoin === joining) this.activeGroupJoin = null;
      throw new Error('通话状态已变更，请重试');
    }
    if (this.wasAcceptedOnAnotherDevice(selfId, callId, departureRevision)) return;
    if (CallStore.shared().state.activeCall.callId !== callId) {
      if (this.activeGroupJoin === joining) this.activeGroupJoin = null;
      throw new Error('通话状态已变更，请重试');
    }
    // 加入失败可凭原离场确认重试，成功后才清除对应限制，不能清掉其他场次。
    if (this.wasAcceptedOnAnotherDevice(selfId, callId)) {
      this.otherDeviceAcceptedAccount = '';
      this.otherDeviceAcceptedCallId = '';
    }
    this.resumeCallAudio(callId);
    this.presentedCallId = callId;
    this.presentedIncoming = false;
    const active = state.activeCall;
    this.recordEvents.begin(callId, active.mediaType ?? mediaType, active.inviterId,
      active.chatGroupId, active.inviteeIds, '', true);
    CallEndedFlag().clear();
    void ScreenStateManager().beginCall();
    // 加入群通话时以接通后的 SDK 媒体类型创建路由面板所需的会话。
    void this.avSessionManager.start((state.activeCall.mediaType ?? mediaType) === CallMediaType.video ? 'video_call' : 'voice_call');
    NetworkQualityToastManager.start();
    RouterManager.showCallingView();
    this.setFramework();
  }

  /** 仅对本账号主动加入的同场回调静默，不能按群号或原主叫身份判断。 */
  private isActiveGroupJoin(callId: string): boolean {
    const joining = this.activeGroupJoin;
    return joining !== null && joining.callId === callId &&
      joining.account === LoginStore.shared().state.loginUserInfo?.userID;
  }

  /** 使正在等待跨端确认的加入请求与缓存一起失效。 */
  resetJoinFeedback(): void {
    this.preparedOutgoing = null;
    this.pendingHangup = null;
    this.clearGroupBanner();
    this.releasedAccount = '';
    this.activeGroupJoin = null;
    this.joinSessionEpoch++;
    this.recordInvitation = null;
    this.recordEvents.clear();
    this.clearOutgoingRecord();
    this.otherDeviceAcceptedAccount = '';
    this.otherDeviceAcceptedCallId = '';
  }

  /** 替换当前聊天展示回调，不重放旧账号的通话事件。 */
  setChatCallStatusListener(listener: ChatCallStatusListener | null): void {
    this.chatCallStatusListener = listener;
  }

  /** 仅向当前登录者传递 SDK 展示事件，振铃与空闲通知可早于场次标识。 */
  private emitChatCallStatus(callId: string, status: string, userData: string = '', details?: Map<string, Object>): void {
    const account = LoginStore.shared().state.loginUserInfo?.userID ?? '';
    if (account.length > 0 &&
      (callId.length > 0 || status === 'directRinging' || status === 'groupBanner' || status === 'groupBannerIdle')) {
      // 进入后台时 Flutter 通道可能积压，个人时长使用原生事件发生时间。
      details?.set('atMs', Date.now());
      this.chatCallStatusListener?.(account, callId, status, userData, details);
    }
  }

  /** 将原生确认的单聊振铃传给聊天气泡，不经 IM 发送或写入历史。 */
  private emitDirectRinging(callId: string, peerId: string, mediaType: CallMediaType, caller: boolean): void {
    this.emitChatCallStatus(callId, 'directRinging', '', new Map<string, Object>([
      ['peerId', peerId], ['caller', caller], ['video', mediaType === CallMediaType.video],
    ]));
  }

  /** 群属性尚无参会名单时，用当前账号的原生振铃或接通状态提供聊天横幅。 */
  private emitGroupBanner(fallbackMedia?: CallMediaType): void {
    const state = CallStore.shared().state;
    const self = state.selfInfo;
    const account = LoginStore.shared().state.loginUserInfo?.userID ?? '';
    if (self.status === CallParticipantStatus.none) {
      this.clearGroupBanner();
      return;
    }
    if (!account || self.id !== account) return;
    const call = state.activeCall;
    // 主叫的 SDK 完成事件可能早于完整资料，只有已提交且同账号的发起参数可补齐。
    const outgoing = this.outgoingSubmitted && (!call.inviterId || call.inviterId === account)
      ? this.outgoingParams : null;
    const group = call.chatGroupId || outgoing?.chatGroupId;
    const caller = call.inviterId || (outgoing !== null ? account : '');
    const media = call.mediaType ?? fallbackMedia;
    if (!group || !caller || (media !== CallMediaType.audio && media !== CallMediaType.video) ||
      (!call.callId && caller !== account)) return;
    this.groupBannerCallId = call.callId;
    this.emitChatCallStatus(call.callId, 'groupBanner', '', new Map<string, Object>([
      ['group', group], ['caller', caller], ['video', media === CallMediaType.video],
      ['joined', self.status === CallParticipantStatus.accept],
    ]));
  }

  /** 本机空闲或结束同场时撤下横幅，迟到的旧场次不能关闭当前入口。 */
  private clearGroupBanner(callId?: string): void {
    const previous = this.groupBannerCallId;
    if (previous === null || (callId !== undefined && previous.length > 0 && previous !== callId)) return;
    this.groupBannerCallId = null;
    this.emitChatCallStatus(previous, 'groupBannerIdle');
  }

  /** 登录前替换监听，旧账号已入队的失效回调不能挂断新账号的通话。 */
  beginLoginSession(): void {
    this.resetJoinFeedback();
    this.sessionCallEnd = null;
    const epoch = this.joinSessionEpoch;
    const events = LoginStore.shared().loginEventEmitter;
    events.unsubscribe(this);
    events.subscribe(this, (event: LoginEvent): void => {
      if (epoch === this.joinSessionEpoch &&
        (event === LoginEvent.KICKED_OFFLINE || event === LoginEvent.LOGIN_EXPIRED)) {
        void this.endSessionCall();
      }
    });
  }

  /** 准备页已取消且 SDK 确认呼出时，即使原生尚未展示也须结束本机通话。 */
  private hangupLocally(confirmedOutgoing: boolean = false): void {
    if ((!confirmedOutgoing && ViewState().router === CallRoute.none) || this.sessionCallEnd !== null) return;
    this.preparedOutgoing = null;
    const store = CallStore.shared();
    const state = store.state;
    // 呼出初期 SDK 可先给出房间号再换成正式场次，优先使用最新标识。
    const callId = state.activeCall.callId || this.presentedCallId;
    this.locallyFinishedCallId = callId;
    this.releasedAccount = state.selfInfo.id;
    this.hangupRevision++;
    this.activeGroupJoin = null;
    // 本机离场只结算本人记录，不解散群通话，也不等待服务端结束事件。
    try {
      // 主叫等待时主动取消要保留取消记录，不能被未确认的通用结束码归为中断。
      const cancel = state.selfInfo.status === CallParticipantStatus.waiting &&
        state.activeCall.inviterId === state.selfInfo.id;
      const media = state.activeCall.mediaType;
      if (media !== undefined && this.outgoingSubmitted) this.bindOutgoingRecord(callId, media);
      this.bindIncomingRecord();
      this.recordEvents.end(callId, cancel ? CallEndReason.canceled : CallEndReason.hangup, state.selfInfo.id);
    } catch (error) {
      Logger.warn('本机挂断结算通话记录失败', error);
    }
    this.recordEvents.clear();
    this.recordInvitation = null;
    this.clearOutgoingRecord();
    // 关页和停止采集不等待网络，只有重拨会读取此请求的真实结果。
    const pending = this.submitLocalHangup();
    this.pendingHangup = pending;
    void pending.then((): void => {
      if (this.pendingHangup === pending) this.pendingHangup = null;
    });
    // SDK 可能长时间仍在媒体房间内，独立关闭采集并静音引擎的远端播放。
    try {
      const devices = DeviceStore.shared();
      this.savedOutputVolume = devices.state.outputVolume;
      devices.setOutputVolume(0);
    } catch (error) {
      Logger.warn('本机挂断关闭远端声音失败', error);
    }
    try {
      DeviceStore.shared().closeLocalMicrophone();
    } catch (error) {
      Logger.warn('本机挂断关闭麦克风失败', error);
    }
    try {
      DeviceStore.shared().closeLocalCamera();
    } catch (error) {
      Logger.warn('本机挂断关闭摄像头失败', error);
    }
    this.finishCall(callId);
    // 下一场可能直接接通，重置去重状态以便重新订阅画中画及后台任务。
    CallStatusObserver().notify(CallParticipantStatus.none);
  }

  /** 仅真实新邀请、拨号或明确重入可以解除本机静音，保留 SDK 已自行恢复的音量。 */
  private resumeCallAudio(callId: string): void {
    this.releasedAccount = '';
    if (!this.locallyFinishedCallId || this.locallyFinishedCallId === callId) this.locallyFinishedCallId = null;
    const volume = this.savedOutputVolume;
    if (volume === null) return;
    try {
      const devices = DeviceStore.shared();
      if (devices.state.outputVolume === 0) devices.setOutputVolume(volume);
      this.savedOutputVolume = null;
    } catch (error) {
      Logger.warn('新通话恢复引擎输出音量失败', error);
    }
  }

  /** 首个失效来源提交信令并立即撤下页面，重复通知只等待同一结果。 */
  endSessionCall(): Promise<void> {
    this.preparedOutgoing = null;
    if (this.sessionCallEnd !== null) return this.sessionCallEnd;
    this.activeGroupJoin = null;
    this.joinSessionEpoch++;
    this.recordInvitation = null;
    this.recordEvents.clear();
    this.clearOutgoingRecord();
    this.pendingNotificationAction = null;
    const state = CallStore.shared().state;
    const self = state.selfInfo;
    const callId = state.activeCall.callId || this.presentedCallId;
    // SDK 可先清空 CallStore 再通知失效，仍有场次或路由时也要结束底层通话。
    if (callId.length === 0 && self.status === CallParticipantStatus.none && ViewState().router === CallRoute.none) {
      this.sessionCallEnd = Promise.resolve();
      return this.sessionCallEnd;
    }
    const reject = self.status === CallParticipantStatus.none
      ? this.observedIncomingWaiting
      : self.status === CallParticipantStatus.waiting && state.activeCall.inviterId !== self.id;
    this.locallyFinishedCallId = callId;
    this.sessionCallEnd = this.sendSessionEndSignal(reject);
    // 对端信令可能失败，本端立即收回界面、系统通话资源和采集设备。
    this.finishCall(callId);
    const devices = DeviceStore.shared();
    devices.closeLocalMicrophone();
    devices.closeLocalCamera();
    return this.sessionCallEnd;
  }

  /** 给通话引擎一次有界的拒接或挂断机会，失败及超时均允许宿主继续注销。 */
  private async sendSessionEndSignal(reject: boolean): Promise<void> {
    let timeout: number = -1;
    try {
      const store = CallStore.shared();
      const signal = reject ? store.reject() : store.hangup();
      // 超时只结束本地等待；迟到回包没有操作界面或下一场通话的权限。
      await Promise.race([signal, new Promise<void>((_, fail): void => {
        timeout = setTimeout((): void => fail(new Error('结束通话信令超时')), TUICallKitImpl.SESSION_END_TIMEOUT_MS);
      })]);
    } catch (error) {
      Logger.warn('退出会话前结束通话失败', error);
    } finally {
      clearTimeout(timeout);
    }
  }

  /** 同账号同场次的跨端接听只允许本轮确认离场的请求通过，较新接听仍会拦截。 */
  private wasAcceptedOnAnotherDevice(account: string, callId: string, departureRevision?: number): boolean {
    return this.otherDeviceAcceptedAccount === account && this.otherDeviceAcceptedCallId === callId &&
      this.acceptanceRevision !== departureRevision;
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
    if (this.sessionCallEnd !== null) return;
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

  /** SDK 消费本次发起后即释放参数，防止其他场次或账号复用旧邀请。 */
  private clearOutgoingRecord(): void {
    this.outgoingParams = null;
    this.outgoingInvitees = [];
    this.outgoingSubmitted = false;
  }

  /** 振铃初期允许缺少场次，首次收到同场 SDK 标识后再把邀请与个人结果关联。 */
  private bindOutgoingRecord(callId: string, mediaType: CallMediaType): void {
    const params = this.outgoingParams;
    if (params !== null && callId.length > 0) {
      if (params.chatGroupId || this.outgoingInvitees.length > 1 || TUICallKitImpl.isTemporaryMulti(params.userData)) {
        // 发起早期 SDK 可能先用自动生成的媒体房间号占位，不能用它写入聊天状态。
        const roomId = CallStore.shared().state.activeCall.roomId;
        this.recordEvents.begin(callId, mediaType, LoginStore.shared().state.loginUserInfo?.userID ?? '',
          params.chatGroupId, this.outgoingInvitees, params.userData, false, !params.roomId && callId === roomId);
      }
      this.clearOutgoingRecord();
    }
  }

  /** 发起和主动加入都可能收到开始事件，只有新呼叫需要播放拨号音。 */
  private handleCallStarted(callId: string, mediaType: CallMediaType): void {
    if (this.sessionCallEnd !== null) return;
    // 重拨期间原场次可能补发开始事件，只有显式同场加入才可复用旧场次。
    if (callId === this.locallyFinishedCallId && this.isReleasedCall() && !this.isActiveGroupJoin(callId)) return;
    // 取消时可能尚无正式标识，只有下一次真实呼出或主动重入可重新拉起通话。
    if ((this.locallyFinishedCallId === callId || this.locallyFinishedCallId === '') &&
      this.outgoingParams === null && !this.isActiveGroupJoin(callId)) return;
    // 原生先收到开始事件时，已取消的主叫不能再拨号、开窗或播放铃声。
    if (!this.activeGroupJoin && this.endCanceledOutgoing()) return;
    this.resumeCallAudio(callId);
    this.recordInvitation = null;
    if (this.outgoingParams !== null) this.outgoingSubmitted = true;
    this.bindOutgoingRecord(callId, mediaType);
    this.emitGroupBanner(mediaType);
    this.presentedCallId = callId;
    this.presentedIncoming = false;
    Logger.info('onCallStarted', callId);
    CallEndedFlag().clear();
    void ScreenStateManager().beginCall();
    // Without AVSession + background task, the OS may mute mic / speaker once
    // the call is backgrounded.
    //
    // 如果没有 AVSession + 后台任务，操作系统在通话后台运行时可能会静音麦克风/扬声器。
    void this.avSessionManager.start(mediaType === CallMediaType.video ? 'video_call' : 'voice_call');
    // 接通快照可能已送达，不能依赖下一次状态变化来停止误播的铃声。
    if (!this.isActiveGroupJoin(callId)) {
      CallingBellFeature.shared().startDialing();
    } else {
      Logger.info('主动加入群通话，跳过拨号音');
    }
    NetworkQualityToastManager.start();
    RouterManager.showCallingView();
    this.setFramework();
  }

  /** 单聊和多人共用来电横幅，展示元数据不会授予入会或主持权限。 */
  private handleCallReceived(callId: string, mediaType: CallMediaType, userData: string): void {
    if (this.sessionCallEnd !== null) return;
    // 只有本机仍在原邀请期间才合并重复投递，离场清空展示后允许同场再次受邀。
    if (callId.length > 0 && this.presentedIncoming && this.presentedCallId === callId) return;
    // 仍显示已接通的旧场次不能复活；真实重邀会重新进入等待。
    const state = CallStore.shared().state;
    if (this.locallyFinishedCallId === callId && state.activeCall.callId === callId &&
      state.selfInfo.status === CallParticipantStatus.accept) return;
    this.preparedOutgoing = null;
    this.resumeCallAudio(callId);
    Logger.info('onCallReceived', callId);
    this.emitChatCallStatus(callId, 'invited', userData);
    this.recordInvitation = { callId: callId, media: mediaType, userData: userData };
    this.bindIncomingRecord();
    this.emitGroupBanner(mediaType);
    // SDK 同场重新邀请后，可以重新尝试本机接听。
    if (this.otherDeviceAcceptedCallId === callId) {
      this.otherDeviceAcceptedAccount = '';
      this.otherDeviceAcceptedCallId = '';
    }
    this.presentedCallId = callId;
    this.presentedIncoming = true;
    this.observedIncomingWaiting = state.activeCall.callId === callId &&
      state.selfInfo.status === CallParticipantStatus.waiting;
    if (this.observedIncomingWaiting) CallStatusObserver().notify(CallParticipantStatus.waiting);
    CallEndedFlag().clear();
    void ScreenStateManager().beginCall();
    // 被叫只为铃声申请播放任务。系统快速接听可能早于邀请回调，此时直接使用通话任务。
    const accepted = state.activeCall.callId === callId && state.selfInfo.status === CallParticipantStatus.accept;
    void this.avSessionManager.start(mediaType === CallMediaType.video ? 'video_call' : 'voice_call', !accepted);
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

  /** Flutter 快照和原生窗口均上报 SDK 状态，用于本机接听及来电清理。 */
  private handleIncomingStatus(status: CallParticipantStatus): void {
    const callId = this.presentedCallId;
    const state = CallStore.shared().state;
    const sdkCallId = state.activeCall.callId;
    if (state.selfInfo.status !== status || this.sessionCallEnd !== null) return;
    if (this.locallyFinishedCallId === sdkCallId || this.locallyFinishedCallId === '') return;
    if (status !== CallParticipantStatus.none && state.activeCall.inviterId === state.selfInfo.id &&
      state.selfInfo.id.length > 0 && this.endCanceledOutgoing()) return;
    this.emitGroupBanner();
    this.bindIncomingRecord();
    if (sdkCallId && state.activeCall.inviterId === state.selfInfo.id && state.activeCall.mediaType !== undefined) {
      this.bindOutgoingRecord(sdkCallId, state.activeCall.mediaType);
    }
    this.recordEvents.observe();
    // 兼容拨号回包先于本人进入等待的情况，使用 SDK 补齐的单聊对端。
    if (status === CallParticipantStatus.waiting && sdkCallId && state.activeCall.inviterId === state.selfInfo.id &&
      !state.activeCall.chatGroupId && state.activeCall.inviteeIds.length === 1 &&
      state.activeCall.mediaType !== undefined && !ViewState().temporaryMulti) {
      this.emitDirectRinging(sdkCallId, state.activeCall.inviteeIds[0], state.activeCall.mediaType, true);
    }
    // 仅传当前账号本场的媒体房间号。原主叫主动重入仍通知接通，但不再按新呼叫绑定设备。
    if (status === CallParticipantStatus.accept && sdkCallId && state.activeCall.callId === sdkCallId &&
      state.selfInfo.id === LoginStore.shared().state.loginUserInfo?.userID) {
      const active = state.activeCall;
      this.emitChatCallStatus(sdkCallId, 'connected', '', new Map<string, Object>([
        ['roomId', active.roomId ?? ''],
        ['caller', active.inviterId === state.selfInfo.id && !this.isActiveGroupJoin(sdkCallId)],
      ]));
    }
    if (callId.length === 0 || !this.presentedIncoming || (sdkCallId.length > 0 && sdkCallId !== callId)) return;
    if (status === CallParticipantStatus.waiting) {
      if (sdkCallId === callId && state.activeCall.inviterId !== state.selfInfo.id) this.observedIncomingWaiting = true;
    } else if (status === CallParticipantStatus.accept) {
      this.observedIncomingWaiting = false;
      // 只认当前本机接通状态，群内他人接听或旧场次回调不能升级本机任务。
      void this.avSessionManager.acceptIncoming();
    } else if (this.observedIncomingWaiting) {
      // 失效通知到达时仍需知道这通来电未接听，由同一退出入口发送拒接并清理。
      if (LoginStore.shared().state.loginStatus === LoginStatus.UNLOGIN) return;
      // SDK 可保留最终场次资料。本机从等待回到空闲后，来电已经不可接听。
      this.locallyFinishedCallId = callId;
      Logger.info('incoming call returned to idle before end callback', callId);
      this.finishCall(callId);
    }
  }

  /** 来电事件与等待状态可以先后到达，同场资料齐全后才向聊天绑定来电。 */
  private bindIncomingRecord(): void {
    const pending = this.recordInvitation;
    const state = CallStore.shared().state;
    const call = state.activeCall;
    if (!pending || !pending.callId || pending.callId !== call.callId || !call.inviterId) return;
    if (call.chatGroupId || call.inviteeIds.length > 1 || TUICallKitImpl.isTemporaryMulti(pending.userData)) {
      this.recordEvents.begin(call.callId, pending.media, call.inviterId, call.chatGroupId, call.inviteeIds, pending.userData);
      this.recordInvitation = null;
      return;
    }
    // 只有当前登录的被叫确实进入等待，才给随后到达的跨设备结果保留原主叫。
    const self = state.selfInfo;
    const account = LoginStore.shared().state.loginUserInfo?.userID;
    if (account && self.id === account && self.status === CallParticipantStatus.waiting &&
      call.inviterId !== account && (call.inviteeIds.length === 0 || call.inviteeIds[0] === account)) {
      this.emitDirectRinging(call.callId, call.inviterId, pending.media, false);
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
    if (this.sessionCallEnd !== null) return;
    const state = CallStore.shared().state;
    const activeCall = state.activeCall;
    const account = LoginStore.shared().state.loginUserInfo?.userID ?? '';
    // 同场群来电仍由本机接通时，不能用冲突的跨端结束回调撤销本机通话或结算记录。
    if (reason === CallEndReason.otherDeviceAccepted && account.length > 0 &&
      this.presentedIncoming && this.presentedCallId === callId && activeCall.callId === callId &&
      activeCall.chatGroupId && state.selfInfo.id === account && state.selfInfo.status === CallParticipantStatus.accept) {
      Logger.warn('本机群来电仍在通话中，忽略冲突的跨设备结束回调', callId);
      return;
    }
    // 本机离场后同一场通话仍可继续，后续真实邀请不能继承本次静默。
    if (this.activeGroupJoin?.callId === callId) this.activeGroupJoin = null;
    // 本机可能在等待态回落时已关窗，真实结束原因仍需送达本人记录。
    if (this.recordInvitation?.callId === callId) {
      this.bindIncomingRecord();
      this.recordInvitation = null;
    }
    if (this.outgoingSubmitted && (!activeCall.callId || activeCall.callId === callId) &&
      (!this.presentedCallId || this.presentedCallId === callId)) {
      this.bindOutgoingRecord(callId, _mediaType);
    }
    // 系统接听触发的本机挂断沿用 SDK 关窗流程，个人结果保留异常中断及实际时长。
    const recordReason = this.phoneInterruptedCallId === callId && reason === CallEndReason.hangup
      ? CallEndReason.unknown : reason;
    this.recordEvents.end(callId, recordReason, userId);
    // 本地可能先回到空闲，按 SDK 结束原因通知 Flutter 更新同场设备状态。
    if (reason === CallEndReason.otherDeviceReject) {
      this.emitChatCallStatus(callId, 'rejectedElsewhere');
    }
    if (reason === CallEndReason.otherDeviceAccepted) {
      if (account.length > 0 && callId.length > 0 && !this.wasAcceptedOnAnotherDevice(account, callId)) {
        this.otherDeviceAcceptedAccount = account;
        this.otherDeviceAcceptedCallId = callId;
        // 将本轮原生代次交给聊天页，名单确认离场后随加入请求原样带回。
        this.acceptanceRevision++;
        this.emitChatCallStatus(callId, 'acceptedElsewhere', '',
          new Map<string, Object>([['acceptanceRevision', this.acceptanceRevision]]));
        Toast.show('已在其它设备接听', 3000);
      }
    }
    if (callId === this.locallyFinishedCallId || this.locallyFinishedCallId === '') return;
    // 新登录可能已发起或接通另一场，旧回调不能收起新页面。
    if (callId.length > 0 && this.presentedCallId.length > 0 && this.presentedCallId !== callId &&
      this.presentedCallId === activeCall.callId) return;

    const selfId = state.selfInfo.id;
    const endedLocally = CallEndedFlag().consumeAndClear();
    const isSelfEnded = endedLocally || selfId.length === 0 || userId === selfId;
    const isGroupCall = (activeCall.chatGroupId?.length ?? 0) > 0 ||
      activeCall.inviteeIds.length > 1 || ViewState().temporaryMulti;
    // 人工取消不生成超时结果。是否为未接通的群主叫由本场展示快照复核。
    const unanswered = !endedLocally && (reason === CallEndReason.noResponse || reason === CallEndReason.offline);
    this.finishCall(callId, unanswered ? callId : undefined);
    if (!isSelfEnded && !isGroupCall) {
      const msgKey = TUICallKitImpl.endReasonToastKey(reason);
      if (msgKey.length > 0) {
        Toast.show(TUICallKitLocalize(msgKey));
      }
    }
  }

  /** 让结束回调和空闲状态共用界面、铃声、通知及原生会话的回收路径。 */
  private finishCall(callId: string, unansweredCallId?: string): void {
    this.preparedOutgoing = null;
    // 先作废本场，路由变更或迟到事件就不会再次清理。
    this.clearGroupBanner(callId);
    this.emitChatCallStatus(callId, 'ended');
    this.notificationRequest = null;
    this.presentedCallId = '';
    this.presentedIncoming = false;
    this.observedIncomingWaiting = false;
    if (this.phoneInterruptedCallId === callId) {
      this.phoneInterruptedCallId = '';
    }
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
    RouterManager.closeView(unansweredCallId);
  }

  /** 识别当前场景格式及其他端仍在发送的旧布尔标记。 */
  private static isTemporaryMulti(userData: string): boolean {
    if (!userData) return false;
    try {
      const data = JSON.parse(userData) as TemporaryMultiMetadata | null;
      // 单受邀来电需要场景标记绑定多人记录；所有发起端迁移后可移除旧标记。
      return data?.oaMultiCall === true || (data?.zdoaCallScene === 'multi' && data.version === 1);
    } catch (_) {
      return false;
    }
  }

  /** 只操作本机待接的邀请，重复通知不能重发信令，结束可以取代在途接听。 */
  private executeNotificationAction(action: string, callId: string): void {
    this.pendingNotificationAction = null;
    const state = CallStore.shared().state;
    if (state.activeCall.callId !== callId || state.selfInfo.status !== CallParticipantStatus.waiting ||
      state.activeCall.inviterId === state.selfInfo.id) return;
    const pending = this.notificationRequest;
    if (pending?.callId === callId && (pending.action === action || pending.action === NOTIFICATION_CALL_ACTION_REJECT)) return;
    const request = new PendingNotificationAction(action, callId);
    this.notificationRequest = request;
    void IncomingNotificationFeature.shared().cancel();
    CallingBellFeature.shared().stopAll();
    CallingVibratorFeature.shared().stop();
    void this.submitNotificationAction(request);
  }

  /** 通知按钮没有等待方，只有原邀请仍在等待时才提示失败。 */
  private async submitNotificationAction(request: PendingNotificationAction): Promise<void> {
    let timer: number = -1;
    const answer = request.action === NOTIFICATION_CALL_ACTION_ACCEPT;
    try {
      const store = CallStore.shared();
      const operation = answer ? store.accept() : store.reject();
      await Promise.race([operation, new Promise<void>((_, reject): void => {
        timer = setTimeout((): void => reject(new Error('通知操作超时')), TUICallKitImpl.notificationTimeoutMs);
      })]);
      // 锁屏通知接听时界面快照可能尚未恢复，回执与本机状态均确认后即可保障后台通话。
      if (answer && this.notificationRequest === request && this.presentedIncoming &&
        this.presentedCallId === request.callId && store.state.activeCall.callId === request.callId &&
        store.state.selfInfo.status === CallParticipantStatus.accept) {
        void this.avSessionManager.acceptIncoming();
      }
    } catch (error) {
      const state = CallStore.shared().state;
      if (this.notificationRequest !== request || state.activeCall.callId !== request.callId ||
        state.selfInfo.status !== CallParticipantStatus.waiting) return;
      Logger.warn('通知通话操作失败', error);
      Toast.show(answer ? '接听失败，请重试' : '拒接失败，请重试');
    } finally {
      clearTimeout(timer);
      if (this.notificationRequest === request) this.notificationRequest = null;
    }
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

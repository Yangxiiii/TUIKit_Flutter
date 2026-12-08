import { CallDirection, CallEndReason, CallMediaType, CallParticipantInfo, CallParticipantStatus, CallStore, LoginStore } from '@tencentcloud/atomicxcore';

/** 将鸿蒙 SDK 的多人邀请、在场名单和真实结束原因交给三端共用的个人记录计算逻辑。 */
export class GroupCallRecordEvents {
  /** 与鸿蒙展示层相同的 SDK 在场读取间隔，单位为毫秒。 */
  private static readonly pollMs: number = 250;
  /** 当前账号拥有的 SDK 场次；等待正式标识时暂存本次媒体房间号。 */
  private callId: string = '';
  /** 打开场次时的登录账号，切号后不再读取或上报在场状态。 */
  private account: string = '';
  /** 主叫须等到首个被叫实际接通后才开始累计本人参与时长。 */
  private isCaller: boolean = false;
  /** 已确认接通后，短暂缺少远端名单不会把主叫退回振铃态。 */
  private connected: boolean = false;
  /** 去重后的在场快照，避免相同的轮询结果反复跨越平台通道。 */
  private lastSnapshot: string = '';
  /** 原生窗口、浮窗和 Flutter 界面共用同一个在场观察周期。 */
  private timer: number = -1;
  /** 只在正式场次补齐后使用原始邀请，避免丢失聊天气泡的请求标识。 */
  private bindPendingOutgoing: ((callId: string) => void) | null = null;
  /** 向 Flutter 传递带场次的原生事件，调用方负责校验当前账号并标记时间。 */
  private readonly emit: (callId: string, status: string, userData: string, details: Map<string, Object>) => void;

  constructor(emit: (callId: string, status: string, userData: string, details: Map<string, Object>) => void) {
    this.emit = emit;
  }

  /** 群横幅重入由宿主核查受邀资格；主叫只有媒体房间号时先暂存原邀请。 */
  begin(callId: string, media: CallMediaType, caller: string, group: string,
    invitees: string[], userData: string, rejoin: boolean = false, awaitingCallId: boolean = false): void {
    const account = LoginStore.shared().state.loginUserInfo?.userID ?? '';
    if (!callId || !account) return;
    if (this.callId === callId && this.account === account) return;
    this.clear();
    this.callId = callId;
    this.account = account;
    this.isCaller = caller === account;
    if (awaitingCallId) {
      this.bindPendingOutgoing = (id: string): void => this.begin(id, media, caller, group, invitees, userData, rejoin);
    } else {
      const details = new Map<string, Object>([
        ['caller', caller], ['group', group], ['invitees', invitees],
        ['video', media === CallMediaType.video], ['rejoin', rejoin],
      ]);
      this.emit(callId, 'groupBegin', userData, details);
    }
    // 先登记定时器，因为首次读取可能同步绑定正式场次并替换观察周期。
    this.timer = setInterval((): void => this.observe(), GroupCallRecordEvents.pollMs);
    this.observe();
  }

  /** 只转发同场 SDK 的成员变化，退出或清空中的空快照不能作为成员离场证据。 */
  observe(ending: boolean = false): void {
    if (!this.callId) return;
    const state = CallStore.shared().state;
    if (state.selfInfo.id !== this.account || state.selfInfo.status === CallParticipantStatus.none ||
      LoginStore.shared().state.loginUserInfo?.userID !== this.account) return;
    if (this.bindPendingOutgoing !== null) {
      this.confirmOutgoingCallId(state.activeCall.callId);
      return;
    }
    if (state.activeCall.callId !== this.callId) return;
    const members = state.allParticipants;
    const joined = members.filter((p: CallParticipantInfo): boolean =>
      p.status === CallParticipantStatus.accept && p.id !== this.account).map((p: CallParticipantInfo): string => p.id);
    const waiting = members.filter((p: CallParticipantInfo): boolean =>
      p.status === CallParticipantStatus.waiting).map((p: CallParticipantInfo): string => p.id);
    if (state.selfInfo.status === CallParticipantStatus.accept &&
      (!this.isCaller || joined.length > 0 || state.activeCall.startTime > 0)) {
      this.connected = true;
    }
    const connected = this.connected;
    const room = state.activeCall.roomId;
    const key = JSON.stringify([connected, joined, waiting, room]);
    if (key === this.lastSnapshot) return;
    this.lastSnapshot = key;
    this.emit(this.callId, 'groupProgress', '', new Map<string, Object>([
      ['joined', joined], ['waiting', waiting], ['connected', connected], ['room', room], ['ending', ending],
    ]));
  }

  /** 仅把同账号、同媒体房间的正式场次关联到暂存的邀请。 */
  private confirmOutgoingCallId(callId: string): void {
    const bind = this.bindPendingOutgoing;
    if (bind === null || !callId || callId === this.callId) return;
    const active = CallStore.shared().state.activeCall;
    if (active.callId === callId && active.roomId === this.callId && active.inviterId === this.account) {
      bind(callId);
    }
  }

  /** 只有原生结束回调能结算本人结果，窗口撤下、重复及迟到的旧场次均不能重复结算。 */
  end(callId: string, reason: CallEndReason, userId: string): void {
    if (!callId || this.account !== LoginStore.shared().state.loginUserInfo?.userID) return;
    const bind = this.bindPendingOutgoing;
    if (bind !== null && this.callId === callId) {
      // SDK 可能在正式标识补齐前取消，此时用结束回调给出的同一标识结算一次。
      this.clear();
      bind(callId);
    } else {
      this.confirmOutgoingCallId(callId);
    }
    if (this.bindPendingOutgoing !== null || this.callId !== callId) return;
    this.observe(true);
    // 某些自动到期回调只有通用结束码，同时保留 SDK 对本人同场来电的未接分类。
    const active = CallStore.shared().state.activeCall;
    const missed = !this.isCaller && !this.connected && active.callId === callId && active.result === CallDirection.missed;
    this.emit(callId, 'groupResult', '', new Map<string, Object>([['reason', reason], ['user', userId], ['missed', missed]]));
    this.clear();
  }

  /** 换号或场次结束时取消原生观察，丢弃上一场的成员身份。 */
  clear(): void {
    clearInterval(this.timer);
    this.timer = -1;
    this.callId = '';
    this.account = '';
    this.isCaller = false;
    this.connected = false;
    this.lastSnapshot = '';
    this.bindPendingOutgoing = null;
  }
}

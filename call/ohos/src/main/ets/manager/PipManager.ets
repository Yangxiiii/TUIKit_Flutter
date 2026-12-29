import { common } from '@kit.AbilityKit';
import { PiPWindow, window } from '@kit.ArkUI';
import { CallMediaType, CallParticipantStatus, CallStore } from '@tencentcloud/atomicxcore';
import { Logger } from '../common/utils/Logger';
import { AppStateObserver } from '../feature/AppStateObserver';
import { CallStatusObserver } from '../feature/CallStatusObserver';
import { CallRoute, ViewState } from '../state/ViewState';
import { CallPipSource } from './CallPipContent';

/** 还原和停止分开通知，只有用户还原才需要展开应用内小窗。 */
export enum PipState {
  stopped = 0,
  starting = 1,
  started = 2,
  aboutToStop = 3,
  restoring = 4,
  error = 99,
}

type StateChangeCallback = (state: PipState) => void;

/** 只为本机已接通的场次注册系统自动画中画，窗口关闭不代表用户要求挂断。 */
class PipManagerImpl {
  /** 主窗口随 Ability 重建，不能在后台用失效窗口创建新节点。 */
  private stage: window.WindowStage | null = null;
  private context: common.UIAbilityContext | null = null;
  /** 场次和源节点共同隔离快速重拨、同场重入以及迟到的异步创建结果。 */
  private callId: string = '';
  private source: CallPipSource | null = null;
  /** 只接受本场控制器的窗口事件，关闭前立即清空引用。 */
  private controller: PiPWindow.PiPController | null = null;
  /** 每次挂载使用新的原生节点标识，避免与尚未释放的旧节点冲突。 */
  private sequence: number = 0;
  /** 系统确认的当前窗口状态，前台视频按此交接渲染目标。 */
  private currentState: PipState = PipState.stopped;
  private readonly listeners: Set<StateChangeCallback> = new Set();
  /** 主窗口解绑时同步解除应用与 SDK 状态监听。 */
  private subscriptions: Array<() => void> = [];

  /** 只在主窗口可用时安装监听，锁屏接听可在下一次回到前台时补建。 */
  init(context: common.UIAbilityContext, stage: window.WindowStage): void {
    if (this.stage === stage) return;
    void this.destroy(true);
    this.stage = stage;
    this.context = context;
    this.subscriptions.push(CallStatusObserver().addListener((): void => this.sync()));
    this.subscriptions.push(AppStateObserver().addListener((background: boolean): void => {
      if (!background) this.sync();
    }));
    this.sync();
  }

  /** 订阅时回放当前窗口状态，后挂载的纹理不能抢走小窗的渲染目标。 */
  onStateChange(callback: StateChangeCallback): () => void {
    this.listeners.add(callback);
    callback(this.currentState);
    return (): void => {
      this.listeners.delete(callback);
    };
  }

  /** 本机已挂断时即使 SDK 仍显示接通，也不能在回到前台时重建画中画。 */
  private eligibleCall(): string {
    if (ViewState().router === CallRoute.none) return '';
    const state = CallStore.shared().state;
    const call = state.activeCall;
    if (!call.callId || state.selfInfo.status !== CallParticipantStatus.accept ||
      (call.mediaType !== CallMediaType.audio && call.mediaType !== CallMediaType.video)) return '';
    const group = !!call.chatGroupId || call.inviteeIds.length > 1 ||
      state.allParticipants.length > 2 || ViewState().temporaryMulti;
    return call.mediaType === CallMediaType.video || group ? call.callId : '';
  }

  /** 先在前台准备真实源节点，再交给系统判断用户离开、授权和自动启动时机。 */
  private sync(): void {
    const id = this.eligibleCall();
    if (id === this.callId) return;
    void this.destroy();
    if (!id || !this.stage || !this.context || AppStateObserver().isBackground()) return;
    try {
      if (!canIUse('SystemCapability.Window.SessionManager') || !PiPWindow.isPiPEnabled()) return;
      const ui = this.stage.getMainWindowSync().getUIContext();
      const generation = ++this.sequence;
      this.callId = id;
      this.source = new CallPipSource(ui, 'oa_call_pip_' + generation.toString(), (): void => {
        if (generation === this.sequence && this.source && this.context) {
          void this.prepare(this.source, this.context);
        }
      });
      this.source.mount();
    } catch (error) {
      Logger.warn('画中画源节点不可用，保留后台通话', error);
      void this.destroy();
    }
  }

  /** 创建完成时再次核对场次，不能让挂断前的回包重新开启自动进入。 */
  private async prepare(source: CallPipSource, context: common.UIAbilityContext): Promise<void> {
    if (this.controller || this.source !== source) return;
    try {
      const controller = await PiPWindow.create({
        context: context,
        componentController: source.controller,
        customUIController: source.content,
        templateType: PiPWindow.PiPTemplateType.VIDEO_CALL,
        contentWidth: 360,
        contentHeight: 640,
        controlGroups: [],
      });
      // 创建期间可能结束或重拨，旧控制器不能再绑定自动启动及还原事件。
      if (this.source !== source || this.controller) return;
      if (this.callId !== this.eligibleCall()) {
        void this.destroy();
        return;
      }
      this.controller = controller;
      controller.on('stateChange', (state: PiPWindow.PiPState, reason: string): void => {
        if (controller !== this.controller) return;
        // SDK 可能先切换场次再通知窗口。旧窗口还原不能展开新场次。
        if (this.callId !== this.eligibleCall()) {
          void this.destroy();
          return;
        }
        this.handleState(state, reason);
      });
      controller.setAutoStartEnabled(true);
    } catch (error) {
      if (this.source !== source) return;
      Logger.warn('系统未接受自动画中画，保留后台通话', error);
      void this.destroy();
    }
  }

  /** 关闭、恢复和程序主动回收都可能收到停止事件，不能据此提交挂断。 */
  private handleState(state: PiPWindow.PiPState, reason: string): void {
    switch (state) {
      case PiPWindow.PiPState.ABOUT_TO_START:
        this.publish(PipState.starting);
        break;
      case PiPWindow.PiPState.STARTED:
        this.publish(PipState.started);
        break;
      case PiPWindow.PiPState.ABOUT_TO_RESTORE:
        this.publish(PipState.restoring);
        break;
      case PiPWindow.PiPState.ABOUT_TO_STOP:
        this.publish(PipState.aboutToStop);
        break;
      case PiPWindow.PiPState.STOPPED:
        this.source?.content.release();
        this.publish(PipState.stopped);
        break;
      case PiPWindow.PiPState.ERROR:
        Logger.warn('画中画启动失败', reason);
        this.publish(PipState.error);
        void this.destroy();
        break;
    }
  }

  /** 场次结束立即取消自动进入；仅在窗口解绑时注销跨通话监听。 */
  async destroy(detach: boolean = false): Promise<void> {
    if (detach) {
      for (const unsubscribe of this.subscriptions) unsubscribe();
      this.subscriptions = [];
      this.context = null;
      this.stage = null;
    }
    // 先作废控制器的监听身份，停止旧窗口时不会复原或挂断下一场。
    const controller = this.controller;
    const source = this.source;
    const active = this.currentState !== PipState.stopped && this.currentState !== PipState.error;
    this.controller = null;
    this.source = null;
    this.callId = '';
    this.publish(PipState.stopped);
    if (controller) {
      try {
        controller.setAutoStartEnabled(false);
        controller.off('stateChange');
      } catch (error) {
        Logger.warn('撤销画中画配置失败', error);
      }
      if (active) {
        try {
          await controller.stopPiP();
        } catch (error) {
          Logger.warn('系统已收起画中画或窗口不可用', error);
        }
      }
    }
    try {
      source?.dispose();
    } catch (error) {
      Logger.warn('画中画源窗口已释放', error);
    }
  }

  /** 个别展示节点可能已销毁，不能阻断其他订阅者恢复画面。 */
  private publish(state: PipState): void {
    if (this.currentState === state) return;
    this.currentState = state;
    this.listeners.forEach((callback: StateChangeCallback): void => {
      try {
        callback(state);
      } catch (error) {
        Logger.warn('同步画中画状态失败', error);
      }
    });
  }
}

const instance: PipManagerImpl = new PipManagerImpl();

/** 与当前通话 SDK 和主窗口共用一份系统画中画状态。 */
export function PipManager(): PipManagerImpl {
  return instance;
}

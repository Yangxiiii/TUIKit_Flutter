/** 统一转交原生和 Flutter 的挂断操作，并区分主动结束与对方挂断。 */
class CallEndedFlagImpl {
  /** 拒接等仍等待原生回调的操作只消费一次标记，防止 SDK 误报对端账号时提示对方挂断。 */
  private flag: boolean = false;
  /** 由通话实例注册，控件无需反向依赖持有窗口的通话实例。 */
  private localHangup: (() => void) | null = null;

  /** 在安装通话监听前设置共用的本机挂断入口。 */
  bindHangup(action: () => void): void {
    this.localHangup = action;
  }

  /** 仅用于取消呼出或离开通话，待接来电仍由拒接入口确认。 */
  hangup(): void {
    this.localHangup?.();
  }

  markSelfEnded(): void {
    this.flag = true;
  }

  consumeAndClear(): boolean {
    const v = this.flag;
    this.flag = false;
    return v;
  }

  clear(): void {
    this.flag = false;
  }
}

let _instance: CallEndedFlagImpl | null = null;

export function CallEndedFlag(): CallEndedFlagImpl {
  if (_instance === null) {
    _instance = new CallEndedFlagImpl();
  }
  return _instance;
}

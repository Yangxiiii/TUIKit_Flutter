import {
  PlatformView, PlatformViewFactory, StandardMessageCodec,
} from '@ohos/flutter_ohos';
import { Params } from '@ohos/flutter_ohos/src/main/ets/plugin/platform/PlatformView';
import {
  CallParticipantInfo, CallState, CallStore,
  DeviceState, DeviceStore,
} from '@tencentcloud/atomicxcore';
import { PipManager, PipState } from '../../manager/PipManager';
import { HarmonyCallTexture } from './HarmonyCallTexture';

export const HARMONY_VIDEO_VIEW: string = 'oa.harmony.call.video';

@Builder
function buildVideo(params: Params) {
  HarmonyParticipantSurface({
    userId: (params.platformView as HarmonyVideoView).userId,
    viewName: (params.platformView as HarmonyVideoView).viewName,
  });
}

/** 从当前通话查找真实成员，Flutter 视频槽和原生等待预览共用渲染绑定。 */
@Component
export struct HarmonyParticipantSurface {
  /** 创建参数指定绑定的真实参与者。 */
  userId: string = '';
  /** 每个视图独享一个腾讯渲染目标。 */
  viewName: string = '';

  /** 从 SDK 的当前通话读取成员，避免绑定上一通残留的用户。 */
  @State private callState: CallState = CallStore.shared().state;
  /** 本机镜头开关由 SDK 提供，以实际采集状态决定是否绑定。 */
  @State private deviceState: DeviceState = DeviceStore.shared().state;

  /** 系统窗口渲染期间撤下原纹理，退出后由新节点重新绑定同场画面。 */
  @State private pipActive: boolean = false;
  /** 与当前平台视图一同解绑，避免旧纹理在下一通重新订阅。 */
  private unsubscribePip: (() => void) | null = null;

  aboutToAppear(): void {
    this.unsubscribePip = PipManager().onStateChange((state: PipState): void => {
      this.pipActive = state === PipState.starting || state === PipState.started ||
        state === PipState.restoring || state === PipState.aboutToStop;
    });
  }

  aboutToDisappear(): void {
    this.unsubscribePip?.();
    this.unsubscribePip = null;
  }

  /** 原生订阅绑定 SDK 当前会话中的真实参与者对象。 */
  private findParticipant(): CallParticipantInfo | undefined {
    if (this.userId.length === 0) return undefined;
    const self = this.callState.selfInfo;
    if (this.userId === self.id) return self;
    return this.callState.allParticipants.find((participant: CallParticipantInfo) => participant.id === this.userId);
  }

  build() {
    Stack() {
      if (!this.pipActive && this.findParticipant() !== undefined) {
        HarmonyCallTexture({
          participant: this.findParticipant()!,
          deviceState: this.deviceState,
          isLocal: this.userId === this.callState.selfInfo.id,
          viewName: this.viewName,
        });
      }
    }.width('100%').height('100%');
  }
}

/** 在 Flutter 视图的生命周期内承载一个参与者的原生纹理。 */
class HarmonyVideoView extends PlatformView {
  /** 当前画面归属的 SDK 用户标识。 */
  readonly userId: string;
  /** 稳定且与 SDK 原生窗口使用的标识不重叠。 */
  readonly viewName: string;

  constructor(userId: string, viewId: number) {
    super();
    this.userId = userId;
    this.viewName = `oa_flutter_call_${viewId}`;
  }

  getView(): WrappedBuilder<[Params]> {
    return wrapBuilder(buildVideo);
  }

  dispose(): void {}
}

/** 注册 Flutter 传入的视频视图类型。 */
export class HarmonyVideoViewFactory extends PlatformViewFactory {
  constructor() {
    super(StandardMessageCodec.INSTANCE);
  }

  /** Flutter 以字符串指定单路参与者，缺少标识时不绑定媒体。 */
  create(_context: Context, viewId: number, args: ESObject): PlatformView {
    return new HarmonyVideoView(typeof args === 'string' ? args as string : '', viewId);
  }
}

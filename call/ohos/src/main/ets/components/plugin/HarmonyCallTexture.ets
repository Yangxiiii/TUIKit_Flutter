import {
  CallParticipantInfo, CallParticipantStatus, CallStore, DeviceState, DeviceStatus, DeviceStore,
} from '@tencentcloud/atomicxcore';
import { CallVideoManager } from '@tencentcloud/atomicxcore/src/main/ets/impl/view/call/CallVideoManager';
import { EngineBridge } from '@tencentcloud/atomicxcore/src/main/ets/engine/EngineBridge';
import { Logger } from '../../common/utils/Logger';
import { CallRoute, ViewState } from '../../state/ViewState';

/** 将单路视频绘到可合成的纹理，供前台通话和系统画中画分别绑定。 */
@Component
export struct HarmonyCallTexture {
  /** 对端的摄像头状态随 SDK 成员变化更新。 */
  @ObjectLink participant: CallParticipantInfo;
  /** 本端镜头关闭时不能由视图重新启动。 */
  @ObjectLink deviceState: DeviceState;
  /** 本端使用预览，对端使用订阅。 */
  isLocal: boolean = false;
  /** SDK 以 XComponent 的标识查找渲染输出。 */
  viewName: string = '';
  /** 系统窗口限制在创建时的场次，避免旧节点迟到加载时接管下一通。 */
  expectedCallId: string = '';
  /** 只释放此纹理成功接管的对端订阅。 */
  private boundRemoteId: string = '';

  build() {
    // SDK 内置视频节点使用独立的 SURFACE，Flutter 平台视图需要可合成的 TEXTURE。
    if (this.isLocal ? this.deviceState.cameraStatus === DeviceStatus.on : this.participant.isCameraOpened) {
      XComponent({ id: this.viewName, type: XComponentType.TEXTURE, libraryname: 'liteavsdk' })
        .width('100%')
        .height('100%')
        .onLoad((): void => this.bindVideo())
        .onDestroy((): void => this.unbindRemote());
    }
  }

  /** 原生节点就绪后才绑定 SDK 视频，保留用户当前选择的镜头方向。 */
  private bindVideo(): void {
    if (ViewState().router === CallRoute.none) return;
    const state = CallStore.shared().state;
    if (this.expectedCallId && (state.activeCall.callId !== this.expectedCallId ||
      state.selfInfo.status !== CallParticipantStatus.accept)) return;
    // 语音邀请也可手动开镜头，接听前只允许绑定本端采集。
    if (state.activeCall.mediaType === undefined ||
      state.selfInfo.status === CallParticipantStatus.none ||
      (!this.isLocal && state.selfInfo.status !== CallParticipantStatus.accept)) return;
    if (this.isLocal) {
      if (state.selfInfo.id !== this.participant.id || this.deviceState.cameraStatus !== DeviceStatus.on) return;
      // SDK 绑定纹理时会重新传入朝向，使用本场选择避免切换布局时翻回另一侧。
      void EngineBridge.call('DeviceModule.openLocalCamera', JSON.stringify({
        isFront: ViewState().isFrontCamera,
        view: this.viewName,
      })).then((): void => {
        // 纹理绑定也会开启摄像头，迟到回包只能在尚无新通话时收回设备。
        if (ViewState().router === CallRoute.none) DeviceStore.shared().closeLocalCamera();
      }).catch((error: Object): void => {
        Logger.warn('Call video texture local bind failed', error);
      });
    } else {
      this.boundRemoteId = this.participant.id;
      CallVideoManager.shared.startRemoteView(this.boundRemoteId, this.viewName);
    }
    Logger.info('Call video texture attached', this.isLocal ? 'local' : 'remote');
  }

  /** 带旧目标标识退订，避免主小画面切换时取消新视图的订阅。 */
  private unbindRemote(): void {
    if (this.boundRemoteId.length === 0) return;
    CallVideoManager.shared.stopRemoteView(this.boundRemoteId, this.viewName);
    this.boundRemoteId = '';
  }
}

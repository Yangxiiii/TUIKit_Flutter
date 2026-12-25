import { BuilderNode, ComponentContent, FrameNode, NodeController, UIContext } from '@kit.ArkUI';
import {
  CallInfo, CallParticipantInfo, CallParticipantStatus, CallStore, DeviceState, DeviceStatus, DeviceStore,
} from '@tencentcloud/atomicxcore';
import { HarmonyCallTexture } from '../components/plugin/HarmonyCallTexture';
import { callPipRegions, CallPipRegion } from './CallPipLayout';

/** 每次创建新的纹理使用不同标识，旧节点延迟销毁时不能退订新节点。 */
let textureSequence: number = 0;

/** 镜头关闭时保留原位头像，不展示通话页的姓名、时间或操作区。 */
@Component
struct CallPipPicture {
  /** 成员的摄像头和头像变化由 SDK 原地通知。 */
  @ObjectLink participant: CallParticipantInfo;
  /** 本机是否采集以实际设备状态为准。 */
  @ObjectLink device: DeviceState;
  /** 本机绑定预览，其余成员绑定远端流。 */
  local: boolean = false;
  /** 仅允许本场次的纹理接管渲染。 */
  callId: string = '';

  /** 同一成员在该区域存续时保持渲染目标不变。 */
  private readonly viewName: string = 'oa_pip_video_' + (++textureSequence).toString();

  build() {
    if (this.local ? this.device.cameraStatus === DeviceStatus.on : this.participant.isCameraOpened) {
      HarmonyCallTexture({
        participant: this.participant,
        deviceState: this.device,
        isLocal: this.local,
        expectedCallId: this.callId,
        viewName: this.viewName,
      })
    } else {
      Image(this.participant.avatarURL || $r('app.media.default_participant_icon'))
        .alt($r('app.media.default_participant_icon'))
        .objectFit(ImageFit.Cover)
        .width('100%')
        .height('100%')
    }
  }
}

/** 直接使用系统窗口的尺寸排布各路视频，发言音量变化不参与布局。 */
@Component
struct CallPipVideo {
  /** 源节点创建时的通话标识，旧窗口停止前不能显示新场次。 */
  callId: string = '';
  /** 当前场次和接听状态随通话 SDK 更新。 */
  @State private active: CallInfo = CallStore.shared().state.activeCall;
  /** 本人可能暂未出现在成员列表中。 */
  @State private self: CallParticipantInfo = CallStore.shared().state.selfInfo;
  /** SDK 列表顺序与 iOS 取用的顺序一致。 */
  @State private members: CallParticipantInfo[] = CallStore.shared().state.allParticipants;
  /** 同一通话的摄像头状态由所有布局共用。 */
  @State private device: DeviceState = DeviceStore.shared().state;

  /** 排位可能包含后补的本人，远端须按标识回查 SDK 列表下标。 */
  private memberIndex(id: string): number {
    return this.members.findIndex((user: CallParticipantInfo) => user.id === id);
  }

  private regions(): CallPipRegion[] {
    return callPipRegions(this.members.map((user: CallParticipantInfo) => user.id), this.self.id);
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.active.callId === this.callId && this.self.id.length > 0 && this.self.status === CallParticipantStatus.accept) {
        ForEach(this.regions(), (region: CallPipRegion) => {
          Stack() {
            // 直接传递受观察的成员对象，让镜头和头像的原地更新能刷新当前区域。
            if (region.id === this.self.id) {
              CallPipPicture({
                participant: this.self,
                device: this.device,
                local: true,
                callId: this.callId,
              })
            } else if (this.memberIndex(region.id) >= 0) {
              CallPipPicture({
                participant: this.members[this.memberIndex(region.id)],
                device: this.device,
                local: false,
                callId: this.callId,
              })
            }
          }
          .width(region.scale * 100 + '%')
          .height(region.scale * 100 + '%')
          .position({ x: region.x * 100 + '%', y: region.y * 100 + '%' })
          .clip(true)
        }, (region: CallPipRegion) => JSON.stringify(region))
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#111111')
    .hitTestBehavior(HitTestMode.None)
  }
}

@Builder
function buildPipVideo(callId: string) {
  CallPipVideo({ callId: callId })
}

/** 通过系统画中画的自定义内容层合成多路原生视频，避免依赖后台暂停的 Flutter 纹理。 */
export class CallPipContent extends NodeController {
  /** 系统每次进入时创建新节点，离开时及时释放旧视频目标。 */
  private node: BuilderNode<[string]> | null = null;

  /** 将系统内容绑定到创建源节点时的场次。 */
  private readonly callId: string = CallStore.shared().state.activeCall.callId;

  /** 使用系统提供的小窗上下文构建，避免引用已移除的主窗口节点。 */
  makeNode(context: UIContext): FrameNode | null {
    this.release();
    this.node = new BuilderNode<[string]>(context);
    this.node.build(wrapBuilder(buildPipVideo), this.callId);
    return this.node.getFrameNode();
  }

  /** 系统移除自定义节点时释放订阅，主窗口随后重新绑定本场视频。 */
  release(): void {
    this.node?.dispose();
    this.node = null;
  }
}

/** 主窗口只提供画中画所需的原生源节点，摄像头和视频订阅由小窗布局持有。 */
export class CallPipSource {
  /** 控制器必须来自实际挂载的 SURFACE，不能传入独立的空控制器。 */
  readonly controller: XComponentController = new XComponentController();
  /** 当前窗口对应的系统内容，支持退出后再次自动进入。 */
  readonly content: CallPipContent = new CallPipContent();
  /** 仅在原生节点加载后才允许创建系统窗口。 */
  readonly ready: () => void;
  /** 旧节点完成异步销毁前，新场次必须使用独立标识。 */
  readonly id: string;
  private readonly context: UIContext;
  private readonly anchor: ComponentContent<CallPipSource>;

  constructor(context: UIContext, id: string, ready: () => void) {
    this.context = context;
    this.id = id;
    this.ready = ready;
    this.anchor = new ComponentContent(context, wrapBuilder(buildPipSource), this);
  }

  /** 将源节点挂在当前主窗口，原生回退页与 Flutter 通话共用。 */
  mount(): void {
    this.context.getOverlayManager().addComponentContent(this.anchor);
  }

  /** 系统已停止或创建失败后移除主窗口上的源节点。 */
  dispose(): void {
    try {
      this.context.getOverlayManager().removeComponentContent(this.anchor);
    } finally {
      this.anchor.dispose();
      this.content.release();
    }
  }
}

/** 主窗口源节点的宽度，单位为 vp，定位与布局共用以确保整个表面移出屏幕。 */
const pipSourceWidth: number = 90;

@Builder
function buildPipSource(source: CallPipSource) {
  // 独立视频表面在透明度为零时仍可能显示黑框。保留有效尺寸和加载回调，放在主窗口左侧之外。
  XComponent({ id: source.id, type: XComponentType.SURFACE, controller: source.controller })
    .width(pipSourceWidth)
    .height(160)
    .position({ x: -pipSourceWidth - 1, y: 0 })
    .hitTestBehavior(HitTestMode.None)
    .onLoad((): void => source.ready())
}

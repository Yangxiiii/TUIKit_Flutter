import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { camera } from '@kit.CameraKit';
import {
  AbilityAware,
  AbilityPluginBinding,
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { CallMediaType, CallParams, CallParticipantStatus, CallStore, CloudRecordPolicy, LoginStore } from '@tencentcloud/atomicxcore';
import { TUICallKit } from '../../TUICallKit';
import { PipManager, PipState } from '../../manager/PipManager';
import { RouterManager } from '../../manager/RouterManager';
import { Logger } from '../../common/utils/Logger';
import { Permission } from '../../common/utils/Permission';
import { Toast } from '../../common/widgets/Toast';
import { FlutterCallPresentation } from './FlutterCallPresentation';
import { HarmonyVideoViewFactory, HARMONY_VIDEO_VIEW } from './HarmonyVideoView';
import { CallRoute, ViewState } from '../../state/ViewState';

/** 在 Flutter 与 HarmonyOS 原生 TUICallKit 之间转发登录和呼叫命令。 */
export default class TencentCallsUikitPlugin implements FlutterPlugin, MethodCallHandler, AbilityAware {
  private channel: MethodChannel | null = null;
  /** 独立于腾讯通用方法通道，避免 Flutter 侧通话事件监听被覆盖。 */
  private presentationChannel: MethodChannel | null = null;
  private context: common.UIAbilityContext | null = null;
  /** Flutter 可展示通话后才接管，卸载引擎时释放对窗口的引用。 */
  private presentation: FlutterCallPresentation | null = null;
  /** 只为当前 Flutter 展示通道转交系统小窗还原请求。 */
  private unsubscribePip: (() => void) | null = null;

  getUniqueClassName(): string {
    return 'TencentCallsUikitPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'tencent_calls_uikit');
    this.channel.setMethodCallHandler(this);
    this.presentationChannel = new MethodChannel(binding.getBinaryMessenger(), 'tencent_calls_uikit/harmony_presentation');
    this.presentationChannel.setMethodCallHandler(this);
    // 资料走独立通道，和呼叫控制及展示快照互不覆盖。
    const organizationChannel = new MethodChannel(binding.getBinaryMessenger(), 'tencent_calls_uikit/harmony_organization');
    ViewState().setPeerOrganizationLoader((accountId: string, userId: string): Promise<string> =>
      new Promise<string>((resolve): void => {
        organizationChannel.invokeMethod('loadPeerOrganization',
          new Map<string, string>([['accountId', accountId], ['userId', userId]]), {
            success: (result: ESObject): void => resolve(typeof result === 'string' ? result as string : ''),
            error: (): void => resolve(''),
            notImplemented: (): void => resolve(''),
          });
      }));
    binding.getPlatformViewRegistry().registerViewFactory(HARMONY_VIDEO_VIEW, new HarmonyVideoViewFactory());
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    ViewState().setPeerOrganizationLoader(null);
    this.detachPresentation();
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.presentationChannel?.setMethodCallHandler(null);
    this.presentationChannel = null;
  }

  onAttachedToAbility(binding: AbilityPluginBinding): void {
    this.context = binding.getAbility().context;
  }

  onDetachedFromAbility(): void {
    this.detachPresentation();
    this.context = null;
  }

  /** 在当前宿主内分发 Flutter 命令，宿主退出后不再执行权限检查和通话操作。 */
  onMethodCall(call: MethodCall, result: MethodResult): void {
    const context = this.context;
    if (context === null) {
      result.error('NO_ABILITY', 'HarmonyOS Ability 尚未就绪', null);
      return;
    }

    switch (call.method) {
      case 'getCameraCount': {
        try {
          // 仅统计前后朝向，不能把同侧多枚摄像头当作支持翻转。
          const devices = camera.getCameraManager(context).getSupportedCameras();
          const positions = new Set<camera.CameraPosition>();
          devices.forEach((device: camera.CameraDevice): void => {
            if (device.cameraPosition === camera.CameraPosition.CAMERA_POSITION_FRONT ||
              device.cameraPosition === camera.CameraPosition.CAMERA_POSITION_BACK) {
              positions.add(device.cameraPosition);
            }
          });
          result.success(positions.size);
        } catch (_) {
          result.error('CAMERA_QUERY_FAILED', '无法读取摄像头能力', null);
        }
        return;
      }
      case 'harmonyPresentationReady': {
        const channel = this.presentationChannel;
        if (channel === null) {
          result.error('NO_CHANNEL', 'Flutter 通道尚未就绪', null);
          return;
        }
        if (this.presentation === null) {
          // 缺省值兼容尚未传入显示模式的旧宿主，保留已验证的原生窗口。
          const presentation = new FlutterCallPresentation(channel, context, call.argument('nativeVideo') !== false);
          this.presentation = presentation;
          this.unsubscribePip = PipManager().onStateChange((state: PipState): void => {
            if (state !== PipState.restoring || this.presentation !== presentation) return;
            // 只上报本机仍接通的场次，旧客户端忽略此单向事件即可。
            const current = CallStore.shared().state;
            if (current.selfInfo.status === CallParticipantStatus.accept && current.activeCall.callId) {
              channel.invokeMethod('harmonyPipRestore', current.activeCall.callId);
            }
          });
          RouterManager.bindFlutterPresenter((route, unansweredCallId): boolean =>
            presentation.present(route, unansweredCallId));
          // 通话窗口关闭后 Dart 浮层仍存在，可安全呈现结束提示。
          Toast.bindPresenter((message: string, durationMs: number): void => {
            channel.invokeMethod('harmonyToast',
              new Map<string, Object>([['message', message], ['durationMs', durationMs]]));
          });
          // 聊天状态沿用展示通道，原生全屏时仍转发本机接听事实。
          TUICallKit.createInstance(context).setChatCallStatusListener(
            (accountId: string, callId: string, status: string, userData: string, details?: Map<string, Object>): void => {
              const event = new Map<string, Object>([
                ['accountId', accountId], ['callId', callId], ['status', status], ['userData', userData],
              ]);
              if (details !== undefined) event.set('details', details);
              channel.invokeMethod('harmonyCallMessageState', event);
            });
        }
        result.success(this.presentation.snapshot());
        return;
      }
      case 'harmonyPresentationSnapshot':
        result.success(this.presentation?.snapshot() ?? null);
        return;
      case 'harmonyPresentationAudioOutputs': {
        const id = call.argument('id') as string;
        try {
          result.success(typeof id === 'string' ? this.presentation?.audioOutputs(id) ?? null : null);
        } catch (error) {
          result.error('AUDIO_OUTPUT_QUERY_FAILED', (error as Error).message, null);
        }
        return;
      }
      case 'harmonyPresentationAction': {
        const presentation = this.presentation;
        const id = call.argument('id') as string;
        const action = call.argument('action') as string;
        if (presentation === null || typeof id !== 'string' || typeof action !== 'string') {
          result.error('CALL_ACTION_UNAVAILABLE', '当前通话操作不可用', null);
          return;
        }
        void presentation.action(id, action)
          .then((): void => result.success(null))
          .catch((error: Error): void => {
            Logger.warn('Flutter call action failed:', action, error);
            result.error('CALL_ACTION_FAILED', error.message, null);
          });
        return;
      }
      case 'harmonyPresentationInvite': {
        const presentation = this.presentation;
        const id = call.argument('id') as string;
        const callId = call.argument('callId') as string;
        const accountId = call.argument('accountId') as string;
        const userIds = call.argument('userIds') as string[];
        // 旧版 Flutter 可缺少透传，新版按批次原样交给 SDK，保留轮次大小写。
        const userData = call.argument('userData') as string | null;
        // 旧版未携带离线正文，保留原有的 SDK 默认行为。
        const description = call.argument('offlinePushDescription') as string | null;
        // 通道参数可能来自过期页面，原生提交前逐项校验类型、内容与当前场次。
        if (presentation === null || typeof id !== 'string' || typeof callId !== 'string' ||
          typeof accountId !== 'string' || (userData != null && typeof userData !== 'string') ||
          (description != null && typeof description !== 'string') ||
          !Array.isArray(userIds) ||
          userIds.some((userId: string): boolean =>
            typeof userId !== 'string' || userId.trim().length === 0 || userId !== userId.trim())) {
          result.success(101002);
          return;
        }
        void presentation.invite(id, callId, accountId, userIds, userData ?? '', description ?? '')
          .then((code: number): void => result.success(code))
          .catch((error: BusinessError): void => {
            Logger.warn('Flutter group call invite failed', error.code);
            result.success(error.code ?? -3301);
          });
        return;
      }
      case 'harmonyPresentationGroupDevice': {
        const presentation = this.presentation;
        const id = call.argument('id') as string;
        const callId = call.argument('callId') as string;
        const device = call.argument('device') as string;
        const enabled = call.argument('enabled') as boolean | null;
        // 省略目标状态时只申请权限，申请失败或参数异常都不会开启设备。
        if (presentation === null || typeof id !== 'string' || typeof callId !== 'string' ||
          (device !== 'microphone' && device !== 'camera') || (enabled != null && typeof enabled !== 'boolean')) {
          result.error('CALL_ACTION_UNAVAILABLE', '当前通话操作不可用', null);
          return;
        }
        void presentation.groupDevice(id, callId, device, enabled ?? null)
          .then((submitted: boolean): void => result.success(submitted))
          .catch((error: Error): void => result.error('CALL_ACTION_FAILED', error.message, null));
        return;
      }
      case 'harmonyLogin':
        this.presentation?.dismissUnanswered();
        ViewState().clearPeerOrganization();
        TUICallKit.createInstance(context).beginLoginSession();
        this.login(call, context, result);
        return;
      case 'harmonyResetPeerOrganization': {
        const view = ViewState();
        view.clearPeerOrganization();
        if (view.router !== CallRoute.none) {
          const state = CallStore.shared().state;
          view.refreshPeerOrganization(state.activeCall, state.selfInfo);
        }
        result.success(null);
        return;
      }
      case 'harmonyLogout':
        void this.logout(TUICallKit.createInstance(context), result);
        return;
      case 'harmonyAuthorizeOutgoingMedia': {
        // 清理账号状态前复核本机忙线，不触发授权弹窗。旧调用仍只申请媒体权限。
        if (call.argument('checkOnly') === true) {
          result.success(!TUICallKit.createInstance(context).isBusyForOutgoing());
          return;
        }
        // 进入 Flutter 准备页之前检查系统权限，不创建场次或初始化原生窗口。
        const media = call.argument('mediaType') as string | null;
        if (media !== 'video' && media !== 'audio') {
          result.error('INVALID_ARGUMENT', '通话媒体类型无效', null);
          return;
        }
        void Permission.hasPermission(context, media === 'video' ? CallMediaType.video : CallMediaType.audio)
          .then((granted: boolean): void => result.success(granted));
        return;
      }
      case 'harmonyCalls':
        this.calls(call, context, result);
        return;
      case 'harmonyCancelOutgoing':
        // 不接受空标识，旧 Flutter 端仍按原有正式页面操作结束通话。
        TUICallKit.createInstance(context).cancelOutgoing(call.argument('requestId') as string);
        result.success(null);
        return;
      case 'harmonyWaitForHangup':
        // 指令接收与腾讯挂断确认分开，等待期间 Flutter 仍能关闭重拨页面。
        void TUICallKit.createInstance(context).waitForHangup()
          .then((confirmed: boolean): void => result.success(confirmed));
        return;
      case 'harmonyJoin':
        this.join(call, context, result);
        return;
      default:
        result.notImplemented();
    }
  }

  /** 引擎或 Ability 离开后清除 Flutter 接管，后续由原生窗口处理通话。 */
  private detachPresentation(): void {
    this.unsubscribePip?.();
    this.unsubscribePip = null;
    if (this.presentation !== null) {
      const context = this.context;
      if (context !== null) TUICallKit.createInstance(context).setChatCallStatusListener(null);
      RouterManager.bindFlutterPresenter(null);
      Toast.bindPresenter(null);
      this.presentation.dispose();
      this.presentation = null;
    }
  }

  /** 同步原生通话登录态，并在鉴权完成后开启同账号的多端接听。 */
  private login(call: MethodCall, context: common.UIAbilityContext, result: MethodResult): void {
    const sdkAppId = call.argument('sdkAppId') as number;
    const userId = call.argument('userId') as string;
    const userSig = call.argument('userSig') as string;
    const xiaomiChannelID = call.argument('xiaomiChannelID') as string | null;
    LoginStore.shared().login(sdkAppId, userId, userSig, context.getApplicationContext())
      .then((): Promise<void> => this.enableMultiDeviceCalls())
      .then(async (): Promise<void> => {
        // 老版 Flutter 不传渠道，保留原生默认配置。
        if (typeof xiaomiChannelID === 'string' && xiaomiChannelID.length > 0) {
          await this.configureCallPushChannel(xiaomiChannelID);
        }
      })
      .then((): void => result.success(null))
      .catch((error: Error): void => result.error('LOGIN_FAILED', error.message, null));
  }

  /** 原生首次呼叫和追加邀请共用此配置，渠道不可用时不阻断已成功的登录。 */
  private async configureCallPushChannel(channelId: string): Promise<void> {
    const params: Record<string, string> = { 'xiaomiChannelID': channelId };
    const request: Record<string, Object> = { 'api': 'setOfflinePushChannelIDs', 'params': params };
    const payload: Record<string, string> = { 'jsonStr': JSON.stringify(request) };
    try {
      await CallStore.shared().callExperimentalAPI(JSON.stringify(payload));
    } catch (error) {
      Logger.warn('小米通话渠道设置失败，沿用 SDK 配置', error);
    }
  }

  /** 鸿蒙 SDK 通过实验接口启用多端信令，收到其他设备接听后由原生结束当前邀请。 */
  private async enableMultiDeviceCalls(): Promise<void> {
    const params: Record<string, Object> = { 'enabled': true };
    const request: Record<string, Object> = { 'api': 'enableMultiDeviceAbility', 'params': params };
    // SDK 会把顶层 api 当作引擎命令，使用 jsonStr 进入通话实验接口的分发入口。
    const payload: Record<string, string> = { 'jsonStr': JSON.stringify(request) };
    try {
      await CallStore.shared().callExperimentalAPI(JSON.stringify(payload));
      Logger.info('Multi-device call ability enabled');
    } catch (error) {
      // 套餐或 SDK 拒绝多端能力时，保留已经成功的原生登录和单端通话。
      Logger.warn('Multi-device call ability unavailable', error);
    }
  }

  /** 与原生互踢共用结束动作，通话清理失败也必须注销本机账号。 */
  private async logout(kit: TUICallKit, result: MethodResult): Promise<void> {
    this.presentation?.dismissUnanswered();
    ViewState().clearPeerOrganization();
    try {
      await kit.endSessionCall();
    } catch (error) {
      Logger.warn('退出会话前结束通话失败', error);
    }
    try {
      await LoginStore.shared().logout();
      result.success(null);
    } catch (error) {
      result.error('LOGOUT_FAILED', (error as Error).message, null);
    }
  }

  /** 把 Flutter 通话参数交给原生 CallKit，群归属必须在第一次呼叫时设置。 */
  private calls(call: MethodCall, context: common.UIAbilityContext, result: MethodResult): void {
    const userIds = call.argument('userIds') as string[];
    const mediaType = call.argument('mediaType') === 'video'
      ? CallMediaType.video
      : CallMediaType.audio;
    const groupId = call.argument('chatGroupId') as string | null;
    const params = new CallParams();
    params.chatGroupId = groupId ?? '';
    params.timeout = 45;
    // 缺省参数使用原生默认值，兼容仍只传群标识的 Flutter 调用。
    params.roomId = (call.argument('roomId') as string | null) ?? '';
    params.userData = (call.argument('userData') as string | null) ?? '';
    params.isEphemeralCall = call.argument('isEphemeralCall') === true;
    params.offlinePushTitle = (call.argument('offlinePushTitle') as string | null) ?? '';
    params.offlinePushDescription = (call.argument('offlinePushDescription') as string | null) ?? '';
    const policy = call.argument('cloudRecordPolicy') as string | null;
    if (policy === 'enable') {
      params.cloudRecordPolicy = CloudRecordPolicy.enable;
    } else if (policy === 'disable') {
      params.cloudRecordPolicy = CloudRecordPolicy.disable;
    }
    const requestId = (call.argument('requestId') as string | null) ?? '';
    TUICallKit.createInstance(context).calls(userIds, mediaType, params, requestId)
      .then((): void => result.success(null))
      .catch((error: BusinessError): void => {
        // 本机占用由通话实例统一判断，旧场次挂断后仍须交由 SDK 尝试新呼叫。
        if (error.code === undefined && error.message === '当前正在通话中') {
          result.error('-1203', '当前正在通话中，无法发起新通话', null);
          return;
        }
        // 仅带本机请求标识的主叫准备页识别进房超时，旧发起入口和账号忙线沿用原协议。
        const entryTimedOut = requestId.length > 0 && error.code === -3307;
        result.error(this.isAccountBusy(error.code) || entryTimedOut ? `${error.code}` : 'CALL_FAILED',
          error.message, null);
      });
  }

  /** 发起和加入共用 SDK 账号占用码，其他错误仍按各自的通道协议返回。 */
  private isAccountBusy(code: number): boolean {
    return code === -1203 || code === -1204 || code === 101008;
  }

  /** 转发真实场次及群属性参会账号；原生核对本端状态后展示跨端结果。 */
  private join(call: MethodCall, context: common.UIAbilityContext, result: MethodResult): void {
    const callId = call.argument('callId') as string;
    const media = call.argument('mediaType') as string;
    const activeParticipantAccount = call.argument('activeParticipantAccount') as string | null;
    const departureAccount = call.argument('departureAccount') as string | null;
    const departureRevision = call.argument('departureRevision') as number | null;
    // 旧调用不带离场信息，新增两个字段必须成对且代次为正整数。
    if (typeof callId !== 'string' || (media != null && media !== 'audio' && media !== 'video') ||
      ((departureAccount != null || departureRevision != null) &&
        (typeof departureAccount !== 'string' || departureAccount.length === 0 ||
          typeof departureRevision !== 'number' || !Number.isSafeInteger(departureRevision) || departureRevision <= 0)) ||
      (activeParticipantAccount != null && typeof activeParticipantAccount !== 'string')) {
      result.error('INVALID_ARGUMENT', '通话场次或媒体类型无效', null);
      return;
    }
    // 兼容只传 callId 的调用。未知媒体时先申请麦克风，摄像头按原生页面读到的实际类型申请。
    const mediaType = media === 'video' ? CallMediaType.video : CallMediaType.audio;
    TUICallKit.createInstance(context).join(callId, mediaType, activeParticipantAccount ?? undefined,
      departureAccount ?? undefined, departureRevision ?? undefined)
      .then((): void => result.success(null))
      .catch((error: BusinessError): void => {
        Logger.warn('加入群通话失败', error);
        // 本机校验没有 SDK 错误码，统一按忙线返回；旧 SDK 可能只在消息中标明占用。
        const code = error.message === '当前正在通话中' ? '-1203' :
          (this.isAccountBusy(error.code) ? `${error.code}` : 'JOIN_FAILED');
        result.error(code, error.message, null);
      });
  }
}

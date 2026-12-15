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
import { abilityAccessCtrl, common } from '@kit.AbilityKit';
import { BusinessError, deviceInfo, pasteboard } from '@kit.BasicServicesKit';
import AudioPlayer from '../../audioplayer/AudioPlayer';
import AudioRecorder from '../../audiorecorder/AudioRecorder';
import FilePicker from '../../filepicker/FilePicker';
import VideoRecorder from '../../videorecorder/VideoRecorder';
import {
  readLocalVideoFrame, readLocalVideoMetadata, readRemoteVideoFrame, readRemoteVideoMetadata, REMOTE_VIDEO_MIN_API,
} from '../../videoplayer/RichVideoFrame';

/** 变更计数从 API 18 开始提供，更旧的版本使用条目标签。 */
const CLIPBOARD_CHANGE_COUNT_MIN_API: number = 18;
/** 将随机标识与应用的纯文本条目绑定，避免与其他剪贴板标签冲突。 */
const MESSAGE_CLIPBOARD_TAG_PREFIX: string = 'oa.chat.clipboard:';

/** 记录最近一次富文本复制的身份；空计数表示由剪贴板标签校验。 */
interface MessageClipboardEntry {
  token: string;
  changeCount: number | null;
}

/**
 * TencentChatUikitPlugin
 *
 * OpenHarmony 侧的根插件类,对齐 pubspec.yaml 中 `ohos.pluginClass: TencentChatUikitPlugin`。
 * 与 Android 端保持一致的聚合模式:根类只做子模块生命周期编排 + AbilityAware 转发。
 *
 * 子模块清单(P0):
 *   [x] file_picker      -> filepicker/FilePicker.ets           (需要 UIAbilityContext)
 *   [x] audio_player     -> audioplayer/AudioPlayer.ets         (含 EventChannel)
 *   [x] audio_recorder   -> audiorecorder/AudioRecorder.ets     (含 EventChannel + UIAbilityContext)
 *   [x] video_recorder   -> videorecorder/VideoRecorder.ets     (cameraPicker + UIAbilityContext)
 *   [-] video_player     -> 用 Dart 降级方案:ohos 上 VideoPlayer.play 直接调
 *                            FilePicker.openFile 由系统视频播放器打开,不做 PlatformView。
 *                            见 chat/uikit/lib/src/video_player/video_player.dart。
 */
export default class TencentChatUikitPlugin implements FlutterPlugin, MethodCallHandler, AbilityAware {
  private channel: MethodChannel | null = null;
  /** 首帧与视频信息通道随引擎注册和解除。 */
  private videoFrameChannel: MethodChannel | null = null;
  /** 与本次纯文本写入绑定，条目被替换后不能恢复草稿。 */
  private messageClipboard: MessageClipboardEntry | null = null;
  /** 标识最近发起的写入，迟到的回调和已解绑的 Ability 不能恢复旧条目。 */
  private clipboardWriteVersion: number = 0;
  /** 旧系统按需读取标签，权限申请随当前前台 Ability。 */
  private clipboardContext: common.UIAbilityContext | null = null;
  /** 同一次系统授权期间，剪切回读和粘贴共用授权结果。 */
  private clipboardPermissionRequest: Promise<boolean> | null = null;
  private filePicker: FilePicker | null = null;
  private audioPlayer: AudioPlayer | null = null;
  private audioRecorder: AudioRecorder | null = null;
  private videoRecorder: VideoRecorder | null = null;

  constructor() {
  }

  getUniqueClassName(): string {
    return 'TencentChatUikitPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'tencent_chat_uikit');
    this.channel.setMethodCallHandler(this);
    this.videoFrameChannel = new MethodChannel(binding.getBinaryMessenger(), 'tencent_chat_uikit/video_frame');
    this.videoFrameChannel.setMethodCallHandler(this);

    this.filePicker = new FilePicker(binding);
    this.audioPlayer = new AudioPlayer(binding);
    this.audioRecorder = new AudioRecorder(binding);
    this.videoRecorder = new VideoRecorder(binding);
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.videoRecorder?.dispose();
    this.videoRecorder = null;
    this.audioRecorder?.dispose();
    this.audioRecorder = null;
    this.audioPlayer?.dispose();
    this.audioPlayer = null;
    this.messageClipboard = null;
    this.clipboardWriteVersion++;
    this.filePicker?.dispose();
    this.filePicker = null;
    this.videoFrameChannel?.setMethodCallHandler(null);
    this.videoFrameChannel = null;

    if (this.channel !== null) {
      this.channel.setMethodCallHandler(null);
      this.channel = null;
    }
  }

  // ---- AbilityAware ----
  onAttachedToAbility(binding: AbilityPluginBinding): void {
    this.clipboardContext = binding.getAbility().context;
    this.filePicker?.onAttachedToAbility(binding);
    this.audioRecorder?.onAttachedToAbility(binding);
    this.videoRecorder?.onAttachedToAbility(binding);
  }

  onDetachedFromAbility(): void {
    this.clipboardContext = null;
    this.messageClipboard = null;
    this.clipboardWriteVersion++;
    this.clipboardPermissionRequest = null;
    this.filePicker?.onDetachedFromAbility();
    this.audioRecorder?.onDetachedFromAbility();
    this.videoRecorder?.onDetachedFromAbility();
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    // 旧系统的本地路径由 Dart 从当前账号的缓存取得，原生不自行下载。
    if (call.method === 'readVideoMetadata' || call.method === 'readFirstFrame') {
      if (deviceInfo.sdkApiVersion < REMOTE_VIDEO_MIN_API) {
        result.error('REMOTE_VIDEO_REQUIRES_CACHE', '当前系统需要从本地视频读取预览', null);
      } else if (call.method === 'readVideoMetadata') {
        readRemoteVideoMetadata(call.args as string | null).then((metadata) => result.success(metadata));
      } else {
        readRemoteVideoFrame(call.args as string | null).then((bytes) => result.success(bytes));
      }
      return;
    }
    if (call.method === 'readLocalFirstFrame' || call.method === 'readLocalVideoMetadata') {
      if (deviceInfo.sdkApiVersion >= REMOTE_VIDEO_MIN_API) {
        result.success(null);
      } else if (call.method === 'readLocalFirstFrame') {
        readLocalVideoFrame(call.args as string | null).then((bytes) => result.success(bytes));
      } else {
        readLocalVideoMetadata(call.args as string | null).then((metadata) => result.success(metadata));
      }
      return;
    }
    if (call.method === 'getPlatformVersion') {
      result.success('OpenHarmony ^ ^ ');
      return;
    }
    if (call.method === 'writeMessageClipboard' || call.method === 'readMessageClipboardToken') {
      this.handleMessageClipboard(call, result);
      return;
    }
    result.notImplemented();
  }

  /** 只写入可见文本和条目身份，富文本及附件始终由 Dart 按账号保管。 */
  private async handleMessageClipboard(call: MethodCall, result: MethodResult): Promise<void> {
    try {
      const clipboard = pasteboard.getSystemPasteboard();
      if (call.method === 'readMessageClipboardToken') {
        const entry = this.messageClipboard;
        result.success(entry === null ? null : await this.readMessageClipboardToken(clipboard, entry));
        return;
      }
      const text = call.argument('text') as string | null;
      const token = call.argument('token') as string | null;
      if (typeof text !== 'string' || typeof token !== 'string') {
        result.error('INVALID_ARGUMENT', '剪贴板参数无效', null);
        return;
      }
      // 旧条目从写入开始即失效，失败也不能恢复先前复制的富文本。
      this.messageClipboard = null;
      const writeVersion = ++this.clipboardWriteVersion;
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      if (deviceInfo.sdkApiVersion >= CLIPBOARD_CHANGE_COUNT_MIN_API) {
        const previousCount = clipboard.getChangeCount();
        await clipboard.setData(data);
        const currentCount = clipboard.getChangeCount();
        if (writeVersion === this.clipboardWriteVersion && currentCount === previousCount + 1) {
          this.messageClipboard = { token: token, changeCount: currentCount };
        }
      } else {
        const property = data.getProperty();
        property.tag = MESSAGE_CLIPBOARD_TAG_PREFIX + token;
        data.setProperty(property);
        await clipboard.setData(data);
        if (writeVersion === this.clipboardWriteVersion) {
          this.messageClipboard = { token: token, changeCount: null };
        }
      }
      result.success(null);
    } catch (_) {
      result.error('CLIPBOARD_UNAVAILABLE', '系统剪贴板不可用', null);
    }
  }

  /** 旧系统读取条目标签确认身份，文本相同的外部复制也当作普通剪贴板内容。 */
  private async readMessageClipboardToken(clipboard: pasteboard.SystemPasteboard,
    entry: MessageClipboardEntry): Promise<string | null> {
    if (entry.changeCount !== null) {
      return clipboard.getChangeCount() === entry.changeCount ? entry.token : null;
    }
    let data: pasteboard.PasteData;
    try {
      data = await clipboard.getData();
    } catch (error) {
      // 只有系统明确要求授权时才申请，其他读取错误交给普通粘贴流程处理。
      if ((error as BusinessError).code !== 201 || !await this.requestClipboardPermission() ||
        this.messageClipboard !== entry) return null;
      data = await clipboard.getData();
    }
    return this.messageClipboard === entry && data.getProperty().tag === MESSAGE_CLIPBOARD_TAG_PREFIX + entry.token
      ? entry.token : null;
  }

  /** 复用应用已有的剪贴板读取权限，前台 Ability 失效后不继续读回。 */
  private async requestClipboardPermission(): Promise<boolean> {
    const context = this.clipboardContext;
    if (context === null) return false;
    const request = this.clipboardPermissionRequest ?? abilityAccessCtrl.createAtManager()
      .requestPermissionsFromUser(context, ['ohos.permission.READ_PASTEBOARD'])
      .then((response): boolean => response.authResults[0] === 0);
    this.clipboardPermissionRequest = request;
    try {
      return await request && this.clipboardContext === context;
    } catch (_) {
      return false;
    } finally {
      if (this.clipboardPermissionRequest === request) this.clipboardPermissionRequest = null;
    }
  }
}

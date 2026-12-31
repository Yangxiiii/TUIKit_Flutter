const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const ts = require('typescript');

/** 加载工程的 ArkTS 实现，仅替换真机 SDK、窗口和系统资源。 */
function load(file, modules) {
  const source = fs.readFileSync(path.join(__dirname, '../ohos/src/main/ets', file), 'utf8');
  const js = ts.transpile(source, { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 });
  const exports = {};
  vm.runInNewContext(js, { exports, require: name => modules[path.basename(name)] ?? {},
    setTimeout, clearTimeout, setInterval, clearInterval, canIUse: () => true });
  return exports;
}

test('鸿蒙通话登录兼容旧参数，设置小米渠道失败仍可拨号', async () => {
  const requests = [];
  const store = {
    async callExperimentalAPI(payload) {
      const request = JSON.parse(JSON.parse(payload).jsonStr);
      requests.push(request);
      if (request.api === 'setOfflinePushChannelIDs') throw new Error('不支持配置渠道');
    },
  };
  const { default: Plugin } = load('components/plugin/TencentCallsUikitPlugin.ets', {
    atomicxcore: {
      LoginStore: { shared: () => ({ login: async () => {} }) },
      CallStore: { shared: () => store },
    },
    Logger: { Logger: { warn() {}, info() {} } },
  });
  const plugin = new Plugin();
  const login = args => new Promise((success, error) => plugin.login(
    { argument: key => args[key] }, { getApplicationContext: () => ({}) }, { success, error },
  ));
  await login({});
  await login({ xiaomiChannelID: '171594' });
  assert.deepEqual(requests, [
    { api: 'enableMultiDeviceAbility', params: { enabled: true } },
    { api: 'enableMultiDeviceAbility', params: { enabled: true } },
    { api: 'setOfflinePushChannelIDs', params: { xiaomiChannelID: '171594' } },
  ]);
});

test('鸿蒙前台全屏等待页按媒体准备设备，横幅和后台来电不启动采集', async () => {
  const operations = [];
  let foreground = false;
  const view = { router: 'banner', isFrontCamera: true };
  const state = {
    activeCall: { callId: 'incoming', inviterId: 'peer', mediaType: 1, chatGroupId: 'group', inviteeIds: ['self'] },
    selfInfo: { id: 'self', status: 1 },
  };
  const devices = {
    state: { microphoneStatus: 0, cameraStatus: 0 },
    setAudioRoute() {},
    async openLocalMicrophone() { operations.push('开启麦克风'); this.state.microphoneStatus = 1; },
    async openLocalCamera(front) { operations.push(front ? '开启前置摄像头' : '开启后置摄像头'); this.state.cameraStatus = 1; },
    closeLocalMicrophone() { operations.push('关闭麦克风'); this.state.microphoneStatus = 0; },
    closeLocalCamera() { operations.push('关闭摄像头'); this.state.cameraStatus = 0; },
  };
  let cameraGranted = true;
  const modules = {
    '@kit.AbilityKit': { appManager: { ProcessState: { STATE_FOREGROUND: 1, STATE_ACTIVE: 2 } } },
    atomicxcore: {
      AudioRoute: { earpiece: 0, speakerphone: 1 }, CallMediaType: { audio: 0, video: 1 },
      CallParticipantStatus: { none: 0, waiting: 1, accept: 2 },
      CallStore: { shared: () => ({ state }) }, DeviceStatus: { on: 1 },
      DeviceStore: { shared: () => devices },
    },
    Logger: { Logger: { warn() {}, info() {} } },
    Permission: { Permission: {
      canUseWaitingDevice: async camera => !camera || cameraGranted,
      requestCameraInCall: async () => cameraGranted,
      hasPermission: async () => true,
    } },
    ViewState: { ViewState: () => view, CallRoute: { none: 'none', banner: 'banner', fullView: 'full' } },
    NetworkQualityToastManager: { NetworkQualityToastManager: { stop() {} } },
  };
  modules.WaitingCallMedia = load('common/utils/WaitingCallMedia.ets', modules);
  const { FlutterCallPresentation } = load('components/plugin/FlutterCallPresentation.ets', modules);
  const context = { getApplicationContext: () => ({
    getRunningProcessInformation: async () => [{ state: foreground ? 2 : 3 }],
  }) };
  const presentation = new FlutterCallPresentation({ invokeMethod() {} }, context, false);
  presentation.present('banner');
  view.router = 'full';
  presentation.present('full');
  await presentation.waitingMedia;
  assert.deepEqual(operations, []);

  foreground = true;
  presentation.present('full');
  await presentation.waitingMedia;
  presentation.present('full');
  assert.deepEqual(operations.sort(), ['开启前置摄像头', '开启麦克风']);

  presentation.initializedId = '';
  devices.state = { microphoneStatus: 0, cameraStatus: 0 };
  operations.length = 0;
  state.activeCall.inviterId = 'self';
  state.activeCall.mediaType = 0;
  cameraGranted = false;
  presentation.present('full');
  await presentation.waitingMedia;
  assert.deepEqual(operations, ['开启麦克风']);

  // 语音等待页权限失败后应可再次开启，主动开关保持原语音邀请。
  const presentationId = presentation.presentationId;
  await presentation.action(presentationId, 'camera');
  assert.equal(presentation.selectedWaitingDevices.has('camera'), false);
  cameraGranted = true;
  await presentation.action(presentationId, 'camera');
  await presentation.action(presentationId, 'camera');
  await presentation.action(presentationId, 'camera');
  await presentation.action(presentationId, 'microphone');
  await presentation.action(presentationId, 'microphone');
  assert.deepEqual(operations, [
    '开启麦克风', '开启前置摄像头', '关闭摄像头', '开启前置摄像头', '关闭麦克风', '开启麦克风',
  ]);
  assert.equal(presentation.selectedWaitingDevices.get('camera'), true);
  assert.equal(presentation.selectedWaitingDevices.get('microphone'), true);
  assert.equal(state.activeCall.mediaType, 0);
});

test('鸿蒙单聊语音接通复核已开启的镜头，且不依赖麦克风授权', async () => {
  const operations = [];
  const state = {
    activeCall: { callId: 'voice', inviterId: 'self', mediaType: 0, chatGroupId: '', inviteeIds: ['peer'], duration: 0 },
    selfInfo: { id: 'self', status: 1 },
    allParticipants: [],
    networkQualities: new Map(),
  };
  const view = { router: 'full', isFrontCamera: true, refreshPeerOrganization() {}, organizationFor() { return ''; } };
  const devices = {
    state: { cameraStatus: 0, microphoneStatus: 0 },
    setAudioRoute() {},
    async openLocalCamera() { operations.push('开镜头'); this.state.cameraStatus = 1; },
    closeLocalCamera() { operations.push('关镜头'); this.state.cameraStatus = 0; },
  };
  const modules = {
    '@kit.AbilityKit': { appManager: { ProcessState: { STATE_FOREGROUND: 1, STATE_ACTIVE: 2 } } },
    atomicxcore: {
      AudioRoute: { earpiece: 0, speakerphone: 1 }, CallMediaType: { audio: 0, video: 1 },
      CallParticipantStatus: { none: 0, waiting: 1, accept: 2 },
      NetworkQuality: { bad: 3, veryBad: 4, down: 5 },
      CallStore: { shared: () => ({ state }) }, DeviceStatus: { on: 1 },
      DeviceStore: { shared: () => devices },
    },
    Logger: { Logger: { warn() {}, info() {} } },
    Permission: { Permission: {
      canUseWaitingDevice: async camera => camera,
      requestCameraInCall: async () => true,
      hasPermission: async () => false,
    } },
    CallStatusObserver: { CallStatusObserver: () => ({ notify() {} }) },
    ViewState: { ViewState: () => view, CallRoute: { none: 'none', banner: 'banner', fullView: 'full' } },
    NetworkQualityToastManager: { NetworkQualityToastManager: { stop() {} } },
  };
  modules.WaitingCallMedia = load('common/utils/WaitingCallMedia.ets', modules);
  const { FlutterCallPresentation } = load('components/plugin/FlutterCallPresentation.ets', modules);
  const context = { getApplicationContext: () => ({
    getRunningProcessInformation: async () => [{ state: 1 }],
  }) };
  const presentation = new FlutterCallPresentation({ invokeMethod() {} }, context, false);
  presentation.present('full');
  await presentation.action(presentation.presentationId, 'camera');
  assert.deepEqual(operations, ['开镜头']);

  // 首次接通仍读到开启，随后的快照才收到设备关闭。
  state.selfInfo.status = 2;
  state.selfInfo.isCameraOpened = true;
  assert.equal(presentation.snapshot().get('self').get('camera'), true);
  assert.deepEqual(operations, ['开镜头']);
  devices.state.cameraStatus = 0;
  assert.equal(presentation.snapshot().get('self').get('camera'), true);
  presentation.snapshot();
  await presentation.connectedVoiceCamera;
  assert.deepEqual(operations, ['开镜头', '开镜头']);
  assert.equal(devices.state.cameraStatus, 1);

  await presentation.action(presentation.presentationId, 'camera');
  assert.equal(presentation.snapshot().get('self').get('camera'), false);
  assert.deepEqual(operations, ['开镜头', '开镜头', '关镜头']);
  assert.equal(devices.state.cameraStatus, 0);
  assert.equal(state.activeCall.mediaType, 0);
});

test('鸿蒙群聊和临时多人重呼结果到期关闭，重复结束与新来电不会重置或串用计时', async () => {
  const events = [];
  const timers = [];
  const state = { activeCall: { callId: 'incoming', mediaType: 0 }, selfInfo: { id: 'self' } };
  const { FlutterCallPresentation } = load('components/plugin/FlutterCallPresentation.ets', {
    atomicxcore: { CallStore: { shared: () => ({ state }) } },
    NetworkQualityToastManager: { NetworkQualityToastManager: { stop() {} } },
    ViewState: { CallRoute: { none: 'none', banner: 'banner', fullView: 'full' } },
    TimerUtil: { TimerUtil: {
      delay(ms, fire) {
        timers.push({ ms, fire, canceled: false });
        return timers.length - 1;
      },
      cancelDelay(id) { timers[id].canceled = true; },
    } },
  });
  const presentation = new FlutterCallPresentation({
    invokeMethod(name, active) { events.push([name, active]); },
  }, {}, false);
  function timeout(callId, chatGroup = true) {
    presentation.outgoingGroup = new Map([['id', callId], ['callId', callId], ['chatGroup', chatGroup]]);
    presentation.present('none', callId);
  }

  timeout('first');
  presentation.present('none', 'first');
  assert.equal(presentation.snapshot().get('unanswered'), true);
  assert.deepEqual(timers.map(timer => timer.ms), [10000]);
  timers[0].fire();
  assert.equal(presentation.snapshot(), null);
  assert.deepEqual(events, [['harmonyPresentationChanged', true], ['harmonyPresentationChanged', false]]);

  timeout('manual-close');
  await presentation.action('manual-close', 'end');
  assert.equal(timers[1].canceled, true);
  assert.equal(presentation.snapshot(), null);

  timeout('before-incoming');
  assert.equal(presentation.present('banner'), true);
  assert.equal(timers[2].canceled, true);
  const incomingPresentation = presentation.presentationId;
  timers[2].fire();
  assert.equal(presentation.presentationId, incomingPresentation);
  assert.deepEqual(events.at(-1), ['harmonyPresentationChanged', true]);

  timeout('temporary', false);
  assert.equal(timers.length, 4);
  assert.equal(presentation.snapshot().get('unanswered'), true);
  assert.equal(timers[3].ms, 10000);
  timers[3].fire();
  assert.equal(presentation.snapshot(), null);
  assert.deepEqual(events.at(-1), ['harmonyPresentationChanged', false]);
});

test('鸿蒙视频接听打开权限设置时不发送信令，授权后可重试同一个邀请', async () => {
  const actions = [];
  let cameraGranted = false;
  let systemDialogShown = true;
  let dialogIndex = 1;
  const state = { activeCall: { callId: 'incoming', inviterId: 'peer', mediaType: 1 },
    selfInfo: { id: 'self', status: 1 } };
  const store = {
    state,
    accept: async () => { actions.push('接听'); },
    reject: async () => { actions.push('拒接'); },
    hangup: async () => { actions.push('挂断'); },
  };
  const modules = {
    '@kit.AbilityKit': {
      abilityAccessCtrl: {
        GrantStatus: { PERMISSION_GRANTED: 0 },
        createAtManager: () => ({
          checkAccessToken: async (_, permission) => permission.endsWith('CAMERA') && !cameraGranted ? -1 : 0,
          requestPermissionsFromUser: async () => ({ authResults: [-1], dialogShownResults: [systemDialogShown] }),
        }),
      },
      bundleManager: {
        BundleFlag: { GET_BUNDLE_INFO_WITH_APPLICATION: 1 },
        getBundleInfoForSelf: async () => ({ appInfo: { accessTokenId: 1, label: 'OA' } }),
      },
    },
    PermissionSettingsDialog: { confirmPermissionSettings: async () => dialogIndex === 1 },
    atomicxcore: {
      CallMediaType: { audio: 0, video: 1 },
      CallParticipantStatus: { none: 0, waiting: 1, accept: 2 },
      CallStore: { shared: () => store },
      DeviceStore: { shared: () => ({}) },
    },
    Localized: { TUICallKitLocalize: key => key },
    Logger: { Logger: { info() {}, warn() {} } },
    ViewState: { ViewState: () => ({ router: 'banner' }), CallRoute: { none: 'none' } },
    CallingBellFeature: { CallingBellFeature: { shared: () => ({ stopAll() {} }) } },
    CallingVibratorFeature: { CallingVibratorFeature: { shared: () => ({ stop() {} }) } },
    RouterManager: { RouterManager: { showCallingView() {} } },
    CallEndedFlag: { CallEndedFlag: () => ({ markSelfEnded() {} }) },
  };
  modules.Permission = load('common/utils/Permission.ets', modules);
  const { FlutterCallPresentation } = load('components/plugin/FlutterCallPresentation.ets', modules);
  const presentation = new FlutterCallPresentation({}, {
    abilityInfo: { bundleName: 'oa' },
    startAbility: async () => { actions.push('去设置'); },
  }, false);
  presentation.presentationId = 'visible';

  await presentation.action('visible', 'accept');
  assert.deepEqual(actions, []);
  systemDialogShown = false;
  await presentation.action('visible', 'accept');
  assert.deepEqual(actions, ['去设置']);
  assert.equal(state.selfInfo.status, 1);

  dialogIndex = 0;
  await presentation.action('visible', 'accept');
  assert.deepEqual(actions, ['去设置']);

  cameraGranted = true;
  await presentation.action('visible', 'accept');
  assert.deepEqual(actions, ['去设置', '接听']);
});

for (const [scene, chatGroupId, inviteeIds] of [
  ['群语音', 'group', ['peer']],
  ['多人语音', '', ['peer', 'other']],
]) {
  test(`鸿蒙${scene}接通后可授权并直接开关本机摄像头`, async () => {
    const operations = [];
    let granted = false;
    const state = {
      activeCall: { callId: 'audio-call', chatGroupId, inviteeIds, mediaType: 0 },
      selfInfo: { id: 'self', status: 2 },
    };
    const devices = {
      state: { cameraStatus: 0 },
      async openLocalCamera(front) {
        operations.push(['开启摄像头', front]);
        this.state.cameraStatus = 1;
      },
      closeLocalCamera() {
        operations.push('关闭摄像头');
        this.state.cameraStatus = 0;
      },
    };
    const modules = {
      atomicxcore: {
        CallStore: { shared: () => ({ state }) },
        DeviceStore: { shared: () => devices },
        CallMediaType: { audio: 0, video: 1 },
        CallParticipantStatus: { waiting: 1, accept: 2 },
        DeviceStatus: { on: 1 },
      },
      ViewState: { ViewState: () => ({ router: 'full', isFrontCamera: true }), CallRoute: { none: 'none' } },
      Permission: { Permission: { requestCameraInCall: async () => {
        operations.push('检查权限');
        return granted;
      } } },
    };
    modules.WaitingCallMedia = load('common/utils/WaitingCallMedia.ets', modules);
    const { FlutterCallPresentation } = load('components/plugin/FlutterCallPresentation.ets', modules);
    const presentation = new FlutterCallPresentation({}, {}, false);
    presentation.presentationId = 'audio-view';
    const camera = enabled => presentation.groupDevice('audio-view', 'audio-call', 'camera', enabled);

    assert.equal(await presentation.groupDevice('audio-view', 'old-call', 'camera', null), false);
    state.selfInfo.status = 1;
    assert.equal(await camera(null), false);
    assert.deepEqual(operations, []);
    state.selfInfo.status = 2;
    assert.equal(await camera(null), false);
    assert.deepEqual(operations, ['检查权限']);
    granted = true;
    assert.equal(await camera(null), true);
    assert.equal(await camera(true), true);
    assert.equal(await camera(false), true);
    assert.deepEqual(operations, ['检查权限', '检查权限', ['开启摄像头', true], '关闭摄像头']);
    assert.equal(state.activeCall.mediaType, 0);
  });
}

test('群通话追加邀请复核实际账号、场次和等待成员占位', async () => {
  const state = {
    activeCall: { callId: '', inviterId: 'self', inviteeIds: ['waiting', 'left', 'loading'], chatGroupId: 'group', mediaType: 0 },
    selfInfo: { id: 'self', status: 1 },
    allParticipants: [
      { id: 'peer', status: 2 },
      { id: 'waiting', status: 1 },
      { id: 'left', status: 0 },
    ],
  };
  const requests = [];
  const payloads = [];
  const descriptions = [];
  const store = { state, invite: async (ids, params) => {
    requests.push(Array.from(ids));
    payloads.push(params?.userData);
    descriptions.push(params?.offlinePushDescription);
  } };
  const { FlutterCallPresentation } = load('components/plugin/FlutterCallPresentation.ets', {
    atomicxcore: {
      CallParams: class {},
      CallStore: { shared: () => store },
      LoginStore: { shared: () => ({ state: { loginUserInfo: { userID: 'self' } } }) },
      CallParticipantStatus: { none: 0, waiting: 1, accept: 2 },
    },
    ViewState: { ViewState: () => ({ router: 'full' }), CallRoute: { none: 'none' } },
  });
  const presentation = new FlutterCallPresentation({}, {}, false);
  presentation.presentationId = 'full-view';
  const invite = ids => presentation.invite('full-view', state.activeCall.callId, 'self', ids);
  assert.equal(await presentation.invite('full-view', 'old-call', 'self', ['other']), 101002);
  assert.equal(await presentation.invite('full-view', 'call', 'old-user', ['other']), 101002);
  assert.equal(await invite(['self', 'peer', 'waiting', 'loading']), 101002);
  assert.equal(await invite(['a', 'b', 'c', 'd', 'e', 'f']), 101010);
  // 鸿蒙 Store 删除超时成员，但初始信令名单仍保留该成员。
  state.allParticipants = state.allParticipants.filter(member => member.id !== 'waiting');
  assert.equal(await invite(['waiting', 'left', 'left', 'new']), 0);
  assert.deepEqual(requests, [['waiting', 'left', 'new']]);
  state.activeCall.callId = 'call';
  state.activeCall.inviterId = 'peer';
  assert.equal(await invite(['other']), 101002);
  state.selfInfo.status = 2;
  assert.equal(await invite(['other']), 0);
  assert.deepEqual(payloads, [undefined, undefined]);

  // 从 Flutter 通道到实际调用的 SDK 参数保持原始大小写，非法通道类型不提交。
  const { default: Plugin } = load('components/plugin/TencentCallsUikitPlugin.ets', {});
  const plugin = new Plugin();
  plugin.context = {};
  plugin.presentation = presentation;
  const send = (userData, offlinePushDescription) => new Promise((success, error) => {
    const args = { id: 'full-view', callId: 'call', accountId: 'self', userIds: ['a', 'b'], userData, offlinePushDescription };
    plugin.onMethodCall({ method: 'harmonyPresentationInvite', argument: key => args[key] }, { success, error });
  });
  const data = JSON.stringify({
    oaCallAttemptId: '0123456789abcdef0123456789abcdef', oaGroupInviteAttempt: 'Test_A-2',
  });
  assert.equal(await send(123), 101002);
  assert.equal(await send(data, 123), 101002);
  assert.equal(await send(data), 0);
  assert.equal(await send(data, '张三邀请你语音通话'), 0);
  assert.deepEqual(payloads, [undefined, undefined, data, data]);
  assert.deepEqual(descriptions, [undefined, undefined, '', '张三邀请你语音通话']);
  assert.deepEqual(requests.at(-1), ['a', 'b']);
});

/** 从原生 SDK 回调及 Flutter 方法通道驱动同一通话，以操作序列核对关页与注销顺序。 */
function fixture({ acceptUpdatesStatus = true, onAccept, onJoin, authorize = async () => true } = {}) {
  const basicPhoneListeners = new Map();
  const ops = [];
  // 单独记录播放请求，避免接通后立即停止掩盖短暂的误响。
  const bells = [];
  const sessions = [];
  let onLoginEvent, callListener, onCallStatus, acknowledge, fail;
  const phoneListeners = new Map();
  const unanswered = [];
  const state = { activeCall: { callId: 'old', inviterId: 'peer', inviteeIds: ['self'], chatGroupId: '', roomId: '' }, allParticipants: [],
    selfInfo: { id: 'self', status: 2 } };
  const signal = action => {
    ops.push(action);
    return new Promise((resolve, reject) => { acknowledge = resolve; fail = reject; });
  };
  const view = { router: 'none', clearPeerOrganization() {} };
  const devices = {
    state: { outputVolume: 63 },
    setOutputVolume(volume) { this.state.outputVolume = volume; ops.push(['volume', volume]); },
    closeLocalMicrophone: () => ops.push('micOff'), closeLocalCamera: () => ops.push('cameraOff'),
  };
  const store = { state, addListener: listener => { callListener = listener; },
    join: onJoin,
    accept: async () => {
      ops.push('accept');
      if (onAccept) await onAccept();
      if (acceptUpdatesStatus) state.selfInfo.status = 2;
    },
    hangup: () => signal('hangup'), reject: () => signal('reject'), callExperimentalAPI: async () => {} };
  const login = { state: { loginUserInfo: { userID: 'self' } },
    loginEventEmitter: { unsubscribe() {}, subscribe: (_, cb) => { onLoginEvent = cb; } },
    logout: async () => { ops.push('logout'); } };
  const resource = { init() {}, start() {}, startDialing() { bells.push('拨号'); },
    startRinging() { bells.push('来电'); }, publish() {},
    stop() {}, stopAll() {}, destroy() {}, cancel() {}, beginCall() {}, endCall() {}, clear() {},
    addListener() {}, notify() {} };
  const modules = {
    '@kit.TelephonyKit': {
      call: { CallState: { CALL_STATE_IDLE: 0, CALL_STATE_RINGING: 1, CALL_STATE_OFFHOOK: 2 }, TelCallState: { TEL_CALL_STATE_IDLE: 0, TEL_CALL_STATE_RINGING: 1,
        TEL_CALL_STATE_OFFHOOK: 2, TEL_CALL_STATE_ANSWERED: 3, TEL_CALL_STATE_CONNECTED: 4 } },
      observer: {
        on: (event, first, second) => {
          if (event === 'callStateChange') basicPhoneListeners.set(first.slotId, second);
          else phoneListeners.set(second.slotId, first);
        },
        off: (_, callback) => {
          for (const [slotId, listener] of basicPhoneListeners) {
            if (listener === callback) basicPhoneListeners.delete(slotId);
          }
          for (const [slotId, listener] of phoneListeners) {
            if (listener === callback) phoneListeners.delete(slotId);
          }
        },
      },
      sim: { getMaxSimCount: () => 2 },
    },
    atomicxcore: {
      CallStore: { shared: () => store }, LoginStore: { shared: () => login },
      CallParams: class {},
      DeviceStore: { shared: () => devices },
      DeviceStatus: { on: 1 },
      CallMediaType: { audio: 0, video: 1 },
      CallParticipantStatus: { none: 0, waiting: 1, accept: 2 }, LoginEvent: { KICKED_OFFLINE: 0 }, LoginStatus: { UNLOGIN: 0 }, CallDirection: { missed: 1 },
      CallEndReason: { unknown: 0, hangup: 1, noResponse: 3, offline: 4, lineBusy: 5, canceled: 6, otherDeviceAccepted: 7 }, CallEventListener: class {
        constructor(start, receive, end) { Object.assign(this, { start, receive, end }); }
      },
    },
    ViewState: { ViewState: () => view, CallRoute: { none: 'none' } },
    RouterManager: { RouterManager: {
      showCallingView() { view.router = 'full'; }, hasFlutterPresenter: () => true,
      showBannerView() { view.router = 'banner'; },
      closeView(callId) {
        if (callId) unanswered.push(callId);
        ops.push('close');
        view.router = 'none';
      },
    } },
    Permission: { Permission: { hasPermission: authorize } },
    Localized: { setLocalizedContext() {}, TUICallKitLocalize: key => key }, Preferences: { Preferences: resource },
    Constants: { Constants: {}, FrameworkConstants: {} }, Logger: { Logger: { info() {}, warn() {} } },
    AVSessionManager: { AVSessionManager: class {
      start(type, ringing) { sessions.push([type, ringing]); }
      acceptIncoming() { sessions.push('接通'); }
      stop() { sessions.push('停止'); }
    } },
    NetworkQualityToastManager: { NetworkQualityToastManager: resource },
    Toast: { Toast: { bindHost() {}, unbindHost() {}, show: text => ops.push(text) } },
    SubWindowManager: { SubWindowManager: { shared: () => ({ attach() {}, detach() {} }) } },
  };
  for (const key of ['AppStateObserver', 'ScreenStateManager', 'PipManager', 'CallStatusObserver']) {
    modules[key] = { [key]: () => resource };
  }
  modules.CallStatusObserver.CallStatusObserver = () => ({
    addListener: listener => { onCallStatus = listener; },
    notify: status => onCallStatus(status),
  });
  for (const key of ['CallingBellFeature', 'CallingVibratorFeature', 'IncomingNotificationFeature']) {
    modules[key] = { [key]: { shared: () => resource } };
  }
  modules.IncomingNotificationFeature.NOTIFICATION_CALL_ACTION_ACCEPT = 'accept';
  modules.IncomingNotificationFeature.NOTIFICATION_CALL_ACTION_REJECT = 'reject';
  modules.CallEndedFlag = load('state/CallEndedFlag.ets', modules);
  modules.GroupCallRecordEvents = load('feature/GroupCallRecordEvents.ets', modules);
  modules.TUICallKit = load('TUICallKit.ets', modules);
  const kit = modules.TUICallKit.TUICallKit.createInstance({});
  kit.beginLoginSession();
  const Plugin = load('components/plugin/TencentCallsUikitPlugin.ets', modules).default;
  const plugin = new Plugin();
  plugin.onAttachedToAbility({ getAbility: () => ({ context: {} }) });
  const firstKick = onLoginEvent;
  return { state, view, ops, bells, sessions, unanswered, status: onCallStatus, call: callListener, kick: () => firstKick(0),
    devices, store, hangup: () => modules.CallEndedFlag.CallEndedFlag().hangup(),
    presentation() {
      modules.WaitingCallMedia = load('common/utils/WaitingCallMedia.ets', modules);
      const { FlutterCallPresentation } = load('components/plugin/FlutterCallPresentation.ets', modules);
      const overlay = new FlutterCallPresentation({}, {}, false);
      overlay.presentationId = 'first';
      return overlay;
    },
    ack: () => acknowledge(), fail: () => fail(new Error('失效账号')),
    waitForHangup: () => new Promise((success, error) => plugin.onMethodCall({
      method: 'harmonyWaitForHangup', argument: () => null,
    }, { success, error })),
    attach: () => kit.attach({}), detach: () => kit.detach(),
    submit: (ids, params, onCalls) => {
      store.calls = onCalls;
      return kit.calls(ids, 1, params);
    },
    notify: (action, id) => kit.handleNotificationAction(action, id),
    listenToChatStatus: listener => kit.setChatCallStatusListener(listener),
    basicPhone: (state, slot = 0) => basicPhoneListeners.get(slot)?.({ state }),
    phone: (state, slot = 0) => phoneListeners.get(slot)?.(state),
    newLogin: () => kit.beginLoginSession(),
    cancelOutgoing: requestId => new Promise((success, error) => plugin.onMethodCall({
      method: 'harmonyCancelOutgoing', argument: key => key === 'requestId' ? requestId : null,
    }, { success, error })),
    join: args => new Promise((success, error) => plugin.onMethodCall({
      method: 'harmonyJoin', argument: key => args[key],
    }, { success, error })),
    start: (args, onCalls) => {
      store.calls = onCalls;
      return new Promise(resolve => plugin.onMethodCall({
        method: 'harmonyCalls', argument: key => args[key],
      }, { success: resolve, error: (code, message) => resolve({ code, message }) }));
    },
    authorizeOutgoing: (mediaType, authorize, checkOnly) => {
      modules.Permission.Permission.hasPermission = authorize;
      return new Promise((success, error) => plugin.onMethodCall({
        method: 'harmonyAuthorizeOutgoingMedia', argument: key => ({ mediaType, checkOnly })[key],
      }, { success, error }));
    },
    logout: () => new Promise((success, error) => plugin.onMethodCall({ method: 'harmonyLogout' }, { success, error })),
  };
}

test('鸿蒙主动挂断无需回包，关闭采集与窗口，迟到错误和结束通知不影响下一通', async () => {
  const f = fixture();
  const events = [];
  f.listenToChatStatus((_, id, status) => events.push([id, status]));
  f.state.activeCall.chatGroupId = 'group';
  f.call.receive('old', 1, '{}');
  const overlay = f.presentation();
  const signal = overlay.action('first', 'end');
  assert.deepEqual(f.ops, ['hangup', ['volume', 0], 'micOff', 'cameraOff', 'close']);
  assert.equal(f.view.router, 'none');
  assert.equal(f.sessions.at(-1), '停止');
  assert.equal(f.devices.state.outputVolume, 0);
  await signal;
  f.hangup();
  f.status(2);
  f.call.start('old', 1);
  f.call.receive('old', 1, '{}');
  assert.equal(f.view.router, 'none');
  assert.equal(events.at(-1)[1], 'ended');
  assert.equal(f.ops.length, 5);

  f.state.activeCall.callId = 'next';
  f.state.selfInfo.status = 1;
  f.call.receive('next', 1, '{}');
  assert.equal(f.devices.state.outputVolume, 63);
  f.fail();
  await new Promise(resolve => setImmediate(resolve));
  f.call.end('old', 1, 1, 'peer');
  assert.equal(f.view.router, 'banner');
  assert.deepEqual(f.ops.slice(5), [['volume', 63]]);
  assert.equal(events.filter(([id, status]) => id === 'old' && status === 'groupResult').length, 1);
  f.call.end('next', 1, 1, 'peer');
});

test('鸿蒙首次呼叫把离线正文传给原生通话引擎', async () => {
  const f = fixture();
  f.state.selfInfo.status = 0;
  const args = { userIds: ['peer'], mediaType: 'video', offlinePushDescription: '李四邀请你视频通话' };
  let submitted;
  await f.start(args, async (ids, media, params) => { submitted = params; });
  assert.equal(submitted.offlinePushDescription, args.offlinePushDescription);
  assert.equal(submitted.offlinePushTitle, '');
});

test('鸿蒙挂断无回包时可立即重拨，SDK 拒绝照常返回，旧通话不复活', async () => {
  for (const status of [1, 2]) {
    const f = fixture();
    f.state.selfInfo.status = status;
    f.state.activeCall.inviterId = 'self';
    f.call.start('old', 1);
    f.hangup();
    const args = { userIds: ['peer'], mediaType: 'video' };
    let attempts = 0;
    const busy = await f.start(args, async () => {
      attempts++;
      f.call.start('old', 1);
      throw Object.assign(new Error('服务端忙线'), { code: 101008 });
    });
    assert.deepEqual(busy, { code: '101008', message: '服务端忙线' });
    assert.equal(f.view.router, 'none');
    assert.equal(f.devices.state.outputVolume, 0);
    assert.equal(f.state.selfInfo.status, status);
    await f.start(args, async () => {
      attempts++;
      f.state.activeCall.callId = 'new';
      f.state.selfInfo.status = 1;
      f.call.start('new', 1);
    });
    assert.equal(attempts, 2);
    assert.equal(f.view.router, 'full');
    assert.equal(f.devices.state.outputVolume, 63);
    f.fail();
    f.call.end('old', 1, 1, 'peer');
    assert.equal(f.view.router, 'full');
    f.call.end('new', 1, 1, 'self');
  }
});

test('鸿蒙主动重入仍向 SDK 提交，不凭挂断前的接通状态恢复页面', async t => {
  let attempts = 0;
  const f = fixture({ onJoin: async id => {
    assert.equal(id, 'old');
    assert.equal(f.view.router, 'none');
    if (++attempts === 1) throw Object.assign(new Error('服务端忙线'), { code: -1204 });
  } });
  t.after(() => f.newLogin());
  f.state.activeCall.chatGroupId = 'group';
  f.call.receive('old', 1, '{}');
  f.hangup();
  const args = { callId: 'old', mediaType: 'video' };
  await f.join({ ...args, activeParticipantAccount: 'self' });
  assert.equal(attempts, 0);
  assert.equal(f.ops.at(-1), '当前账号已在通话中');
  await assert.rejects(f.join(args), code => code === '-1204');
  assert.equal(f.view.router, 'none');
  assert.equal(f.devices.state.outputVolume, 0);
  await f.join(args);
  assert.equal(attempts, 2);
  assert.equal(f.view.router, 'full');
  assert.equal(f.devices.state.outputVolume, 63);
  f.fail();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(f.view.router, 'full');
});

test('鸿蒙本机挂断后，新来电、重邀及重新登录仍保留占用校验', async () => {
  for (const scene of ['新场次', '同场重邀', '重登', '授权期间来电']) {
    const incoming = () => {
      f.state.activeCall.callId = scene === '同场重邀' ? 'old' : 'new';
      f.state.selfInfo.status = 1;
      f.call.receive(f.state.activeCall.callId, 1, '{}');
    };
    const f = fixture({ authorize: async () => {
      if (scene === '授权期间来电') incoming();
      return true;
    } });
    f.call.receive('old', 1, '{}');
    f.hangup();
    if (scene === '重登') f.newLogin();
    else if (scene !== '授权期间来电') incoming();
    let called = false;
    const result = await f.start({ userIds: ['peer'] }, async () => { called = true; });
    assert.equal(called, false);
    assert.equal(result.code, scene === '授权期间来电' ? 'CALL_FAILED' : '-1203');
    assert.equal(f.view.router, scene === '重登' ? 'none' : 'banner');
    f.ack();
  }
});

test('鸿蒙取消呼出时信令和麦克风同步报错仍会关闭镜头和页面，同场可再次受邀', () => {
  const f = fixture();
  f.state.activeCall.inviterId = 'self';
  f.state.selfInfo.status = 1;
  f.call.start('old', 0);
  f.store.hangup = () => { throw new Error('信令失败'); };
  f.devices.closeLocalMicrophone = () => { throw new Error('设备失败'); };
  f.hangup();
  assert.deepEqual(f.ops, [['volume', 0], 'cameraOff', 'close']);
  assert.equal(f.view.router, 'none');
  f.state.activeCall.inviterId = 'peer';
  f.call.receive('old', 0, '{}');
  assert.equal(f.view.router, 'banner');
  assert.equal(f.devices.state.outputVolume, 63);
});

test('鸿蒙准备页取消按本轮标识消费开始事件或成功回执，未展示也仅挂断一次', async () => {
  for (const stage of ['先开始', '先回包', '回包后取消', '失败', '切号', '来电']) {
    const f = fixture();
    Object.assign(f.state.activeCall, { callId: '', inviterId: 'self', mediaType: 1, inviteeIds: ['peer'] });
    f.state.selfInfo.status = 0;
    let finish;
    const pending = f.start({ requestId: 'dial', userIds: ['peer'], mediaType: 'video' },
      () => new Promise(resolve => { finish = resolve; }));
    // 等待跨虚拟机的权限回执，保证此处测试的是提交后的取消。
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(typeof finish, 'function');
    await f.cancelOutgoing('old');
    if (stage !== '回包后取消') await f.cancelOutgoing('dial');
    assert.equal(f.ops.includes('hangup'), false);
    if (stage === '先开始') {
      f.call.start('outgoing', 1);
      assert.equal(f.ops.includes('hangup'), true);
      assert.deepEqual(f.bells, []);
    }
    if (stage === '切号') f.newLogin();
    if (stage === '来电') {
      Object.assign(f.state.activeCall, { callId: 'next', inviterId: 'another' });
      f.state.selfInfo.status = 1;
      f.call.receive('next', 1, '');
    }
    finish(stage === '失败' ? Promise.reject(new Error('发起失败')) : undefined);
    await pending;
    await f.cancelOutgoing('dial');
    const expected = ['失败', '切号', '来电'].includes(stage) ? 0 : 1;
    assert.equal(f.ops.filter(op => op === 'hangup').length, expected, stage);
    if (expected) assert.equal(f.view.router, 'none');
  }
});

test('鸿蒙本机关页后重拨等待真实撤销结果，失败也不重复挂断', async () => {
  for (const confirmed of [true, false]) {
    const f = fixture();
    assert.equal(await f.waitForHangup(), true);
    Object.assign(f.state.activeCall, { callId: '', inviterId: 'self', mediaType: 1, inviteeIds: ['peer'] });
    f.state.selfInfo.status = 0;
    await f.start({ requestId: 'dial', userIds: ['peer'], mediaType: 'video' }, async () => {});
    await f.cancelOutgoing('dial');
    assert.equal(f.view.router, 'none');
    let done = false;
    const waiting = f.waitForHangup().then(value => { done = true; return value; });
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(done, false);
    if (confirmed) f.ack();
    else f.fail();
    assert.equal(await waiting, confirmed);
    assert.equal(f.ops.filter(op => op === 'hangup').length, 1);
    assert.equal(await f.waitForHangup(), true);
  }
});

test('鸿蒙二次权限确认期间取消不提交邀请', async () => {
  let allow;
  const f = fixture({ authorize: () => new Promise(resolve => { allow = resolve; }) });
  f.state.selfInfo.status = 0;
  let submitted = false;
  const start = f.start({ requestId: 'dial', userIds: ['peer'] }, async () => { submitted = true; });
  await f.cancelOutgoing('dial');
  allow(true);
  await start;
  assert.equal(submitted, false);
  assert.equal(f.ops.includes('hangup'), false);
});

test('鸿蒙群主叫取消呼出，挂断信令未确认也只结算一条本人的取消记录', async () => {
  const f = fixture();
  f.state.selfInfo.status = 0;
  Object.assign(f.state.activeCall, { callId: '', inviterId: 'self', chatGroupId: 'group', inviteeIds: ['peer'] });
  const results = [];
  f.listenToChatStatus((_, id, status, data, details) => {
    if (status === 'groupResult') results.push([id, details.get('user'), details.get('reason')]);
  });
  await f.submit(['peer'], { chatGroupId: 'group' }, async () => {
    f.state.activeCall.callId = 'cancelled';
    f.state.selfInfo.status = 1;
    f.call.start('cancelled', 1);
  });
  f.hangup();
  assert.deepEqual(results, [['cancelled', 'self', 6]]);
  f.ack();
  f.call.end('cancelled', 1, 1, 'peer');
  assert.equal(results.length, 1);
});

test('鸿蒙取消尚未取得场次的呼出，迟到回包和正式场次不能恢复通话', async () => {
  const f = fixture();
  f.state.selfInfo.status = 0;
  f.state.activeCall.callId = '';
  f.state.activeCall.inviterId = 'self';
  const events = [];
  f.listenToChatStatus((_, id, status) => events.push(status));
  await f.submit(['peer'], {}, async () => {
    f.state.selfInfo.status = 1;
    f.call.start('', 1);
    f.hangup();
    f.state.activeCall.callId = 'assigned';
    f.call.start('assigned', 1);
    f.status(1);
  });
  assert.equal(f.view.router, 'none');
  assert.deepEqual(f.bells, ['拨号']);
  assert.equal(events.includes('directRinging'), false);
  f.ack();
});

test('鸿蒙设备开启晚于挂断时补关，下一通正在使用时不关闭新设备', async () => {
  for (const next of [false, true]) {
    const f = fixture();
    f.state.activeCall.chatGroupId = 'group';
    f.call.start('old', 1);
    let opened;
    f.devices.openLocalCamera = () => new Promise(resolve => { opened = resolve; });
    const overlay = f.presentation();
    const operation = overlay.groupDevice('first', 'old', 'camera', true);
    await new Promise(resolve => setImmediate(resolve));
    f.hangup();
    if (next) {
      f.state.activeCall.callId = 'next';
      f.call.start('next', 1);
    }
    opened();
    assert.equal(await operation, false);
    assert.equal(f.ops.filter(op => op === 'cameraOff').length, next ? 1 : 2);
    f.ack();
  }
});

test('鸿蒙准备页权限通道只申请所选媒体的设备权限', async () => {
  const f = fixture();
  const media = [];
  const authorize = async (_context, type) => {
    media.push(type);
    return type === 0;
  };
  assert.equal(await f.authorizeOutgoing('audio', authorize), true);
  assert.equal(await f.authorizeOutgoing('video', authorize), false);
  await assert.rejects(f.authorizeOutgoing('unknown', authorize), code => code === 'INVALID_ARGUMENT');
  assert.deepEqual(media, [0, 1]);
  assert.deepEqual(f.ops, []);
});

test('鸿蒙清理账号前只读复核忙线，保留本机已挂断但未回包时的重拨能力', async () => {
  const f = fixture();
  const check = () => f.authorizeOutgoing('video', () => assert.fail('只读复核不能申请权限'), true);
  f.state.selfInfo.status = 0;
  assert.equal(await check(), true);
  f.state.selfInfo.status = 1;
  assert.equal(await check(), false);
  f.state.selfInfo.status = 2;
  assert.equal(await check(), false);
  assert.deepEqual(f.ops, []);

  f.state.activeCall.inviterId = 'self';
  f.call.start('old', 1);
  f.hangup();
  assert.equal(await check(), true);
  f.ack();
});

test('鸿蒙仅对带准备页请求标识的发起透传进房超时码', async () => {
  const f = fixture();
  f.state.activeCall.callId = '';
  f.state.selfInfo.status = 0;
  for (const [requestId, code] of [['dial', '-3307'], ['', 'CALL_FAILED']]) {
    const reply = await f.start({ userIds: ['peer'], requestId }, async () => {
      throw Object.assign(new Error('Request timeout.'), { code: -3307 });
    });
    assert.deepEqual(reply, { code, message: 'Request timeout.' });
  }
  assert.equal(f.ops.includes('hangup'), false);
});

test('鸿蒙发起保留 SDK 忙线码，其他错误仍使用原有失败协议', async () => {
  const f = fixture();
  f.state.activeCall.callId = '';
  f.state.selfInfo.status = 0;
  const args = { userIds: ['peer'], chatGroupId: 'group' };
  for (const [sdkCode, code] of [[-1203, '-1203'], [-1204, '-1204'], [101008, '101008'], [-1406, 'CALL_FAILED']]) {
    assert.deepEqual(await f.start(args, async () => {
      throw Object.assign(new Error('SDK 呼叫失败'), { code: sdkCode });
    }), { code, message: 'SDK 呼叫失败' });
  }
});

test('鸿蒙单聊对方忙线先关闭真实通话页再显示原忙线文案', () => {
  const f = fixture();
  f.state.activeCall.chatGroupId = '';
  f.state.activeCall.inviteeIds = ['peer'];
  f.state.activeCall.inviterId = 'self';
  f.call.end(f.state.activeCall.callId, 1, 5, 'peer');
  assert.deepEqual(f.ops.slice(-2), ['close', 'TUICallKit.lineBusy']);
});

test('通知重复拒接只提交一次，上一轮失败不能影响下一轮', async () => {
  const f = fixture();
  f.state.selfInfo.status = 1;
  f.call.receive('old', 1, '{}');
  f.notify('reject', 'old');
  f.notify('reject', 'old');
  assert.deepEqual(f.ops, ['reject']);
  f.call.end('old', 1, 2, 'self');
  f.call.receive('old', 1, '{}');
  f.fail();
  await new Promise(resolve => setImmediate(resolve));
  f.notify('accept', 'old');
  assert.deepEqual(f.ops, ['reject', 'close', 'accept']);
  f.call.end('old', 1, 1, 'self');
});

test('同场重复投递不重建来电，本机离场后可复用同一标识再次受邀', () => {
  const f = fixture();
  const events = [];
  f.listenToChatStatus((_, id, status) => {
    if (status === 'invited') events.push(id);
  });
  f.state.selfInfo.status = 1;
  f.state.activeCall.chatGroupId = 'group';
  f.call.receive('old', 1, '{}');
  f.call.receive('old', 1, '{}');
  assert.deepEqual(events, ['old']);
  f.call.end('old', 1, 2, 'self');
  f.call.receive('old', 1, '{}');
  assert.deepEqual(events, ['old', 'old']);
  f.call.end('old', 1, 2, 'self');
});

test('拒接打断尚未完成的授权，过期接听不展开新一轮来电', async () => {
  const events = [];
  let allow;
  const permission = new Promise(resolve => { allow = resolve; });
  const store = {
    state: { selfInfo: { id: 'self', status: 1 }, activeCall: { callId: 'same', inviterId: 'peer' } },
    async accept() { events.push('接听'); },
    async reject() { events.push('拒接'); },
  };
  const { FlutterCallPresentation } = load('components/plugin/FlutterCallPresentation.ets', {
    atomicxcore: { CallStore: { shared: () => store }, CallParticipantStatus: { waiting: 1, accept: 2 },
      CallMediaType: { audio: 0 } },
    Logger: { Logger: { info() {}, warn() {} } },
    Permission: { Permission: { hasPermission: () => permission } },
    ViewState: { ViewState: () => ({ router: 'banner' }), CallRoute: { none: 'none' } },
    CallingBellFeature: { CallingBellFeature: { shared: () => ({ stopAll() { events.push('停铃'); } }) } },
    CallingVibratorFeature: { CallingVibratorFeature: { shared: () => ({ stop() { events.push('停振'); } }) } },
    RouterManager: { RouterManager: { showCallingView() { events.push('展开'); } } },
    CallEndedFlag: { CallEndedFlag: () => ({ markSelfEnded() {}, clear() {} }) },
  });
  const presentation = new FlutterCallPresentation({}, {}, false);
  presentation.presentationId = 'first';
  const pending = presentation.action('first', 'accept');
  await presentation.action('first', 'end');
  allow(true);
  await pending;
  assert.deepEqual(events, ['停铃', '停振', '拒接']);
  presentation.presentationId = 'second';
  await presentation.action('second', 'accept');
  assert.deepEqual(events.slice(3), ['接听', '停铃', '停振', '展开']);
});

test('锁屏通知接听无需等待界面刷新，仅在本机确实接通时升级任务', async () => {
  for (const acceptUpdatesStatus of [true, false]) {
    const f = fixture({ acceptUpdatesStatus });
    f.state.selfInfo.status = 1;
    f.call.receive('old', 0, '{}');
    f.notify('accept', 'old');
    await new Promise(resolve => setImmediate(resolve));
    assert.deepEqual(f.sessions, acceptUpdatesStatus
      ? [['voice_call', true], '接通'] : [['voice_call', true]]);
    f.call.end('old', 0, 1, 'self');
  }
});

test('鸿蒙被叫本机接通才升级振铃任务，旧场次和其他设备接听不会升级', () => {
  for (const media of [0, 1]) {
    const type = media ? 'video_call' : 'voice_call';
    for (const reason of [1, 2, 3, 7]) {
      const f = fixture();
      f.state.selfInfo.status = 1;
      f.call.receive('old', media, '{}');
      f.call.receive('old', media, '{}');
      f.call.end('old', media, reason, 'self');
      f.state.selfInfo.status = 2;
      f.status(2);
      assert.deepEqual(f.sessions, [[type, true], '停止']);
    }
    const f = fixture();
    f.state.activeCall.chatGroupId = 'group';
    f.state.selfInfo.status = 1;
    f.call.receive('old', media, '{}');
    f.status(2);
    assert.deepEqual(f.sessions, [[type, true]]);
    f.state.selfInfo.status = 2;
    f.status(2);
    f.call.end('old', media, 1, 'self');
    assert.deepEqual(f.sessions, [[type, true], '接通', '停止']);
    // 系统来电已接通时，后到的邀请不能把任务降回振铃。
    f.state.activeCall.callId = 'next';
    f.call.receive('next', media, '{}');
    assert.deepEqual(f.sessions.at(-1), [type, false]);
    f.call.end('next', media, 1, 'self');
  }
});

test('鸿蒙接通只透传当前账号的媒体房间和主叫身份，不能拿信令标识补缺失房间', () => {
  const f = fixture();
  const events = [];
  f.listenToChatStatus((account, id, status, raw, details) => {
    if (status === 'connected') events.push([account, id, details.get('roomId'), details.get('caller')]);
  });
  f.state.activeCall.inviterId = 'self';
  f.state.activeCall.roomId = '00123';
  f.status(2);
  f.state.activeCall = { ...f.state.activeCall, callId: 'new', inviterId: 'peer', roomId: '' };
  f.status(2);
  // 切换账号后的旧 SDK 快照及接通早于本人状态的回调均不可触发设备绑定。
  f.state.selfInfo.id = 'other';
  f.status(2);
  f.state.selfInfo = { id: 'self', status: 1 };
  f.status(2);
  assert.deepEqual(events, [['self', 'old', '00123', true], ['self', 'new', '', false]]);
});

test('鸿蒙原主叫主动重新加入既有群通话，只转发接通，不认作再次发起', async t => {
  const f = fixture({ onJoin: async () => { f.state.selfInfo.status = 2; } });
  t.after(() => f.newLogin());
  Object.assign(f.state.activeCall, { chatGroupId: 'group', inviterId: 'self', roomId: 'room' });
  f.state.selfInfo.status = 0;
  const events = [];
  f.listenToChatStatus((account, id, status, raw, details) => {
    if (status === 'connected') events.push([id, details.get('roomId'), details.get('caller')]);
  });
  await f.join({ callId: 'old', mediaType: 'video' });
  f.status(2);
  assert.deepEqual(events, [['old', 'room', false]]);
});

test('鸿蒙将另一台设备接听及本机接通分别转发给聊天', () => {
  const f = fixture();
  const events = [];
  f.listenToChatStatus((account, callId, status, raw, details) => {
    // 单聊在补齐来电资料时可重复同步振铃，但同场接听和结束各只能发布一次。
    if (status === 'directRinging') {
      assert.equal(details.get('peerId'), 'peer');
      assert.equal(details.get('caller'), false);
      if (events.at(-1)?.[2] === status) {
        assert.deepEqual(events.at(-1), [account, callId, status]);
        return;
      }
    }
    events.push([account, callId, status]);
  });
  f.state.selfInfo.status = 1;
  f.call.receive('old', 1, '{"oaCallAttemptId":"0123456789abcdef0123456789abcdef"}');
  f.call.end('old', 1, 7, 'self');
  f.state.activeCall.callId = 'next';
  f.state.selfInfo.status = 2;
  f.status(2);
  assert.deepEqual(events, [
    ['self', 'old', 'invited'],
    ['self', 'old', 'directRinging'],
    ['self', 'old', 'acceptedElsewhere'],
    ['self', 'old', 'ended'],
    ['self', 'next', 'connected'],
  ]);
});

for (const [group, data] of [['group', '{}'], ['', '{"zdoaCallScene":"multi","version":1}']]) {
  test(`鸿蒙${group ? '群' : '临时多人'}来电先于资料，收起来电后仍只上报一次真实拒接`, () => {
    const f = fixture();
    const events = [];
    f.listenToChatStatus((account, id, status, raw, details) => {
      if (details && ['groupBegin', 'groupProgress', 'groupResult'].includes(status)) {
        events.push({ account, id, status, raw, details: Object.fromEntries(details) });
      }
    });
    f.state.selfInfo.status = 1;
    f.state.activeCall.callId = '';
    f.call.receive('old', 1, data);
    f.state.activeCall.callId = 'old';
    f.state.activeCall.chatGroupId = group;
    f.status(1);
    f.state.selfInfo.status = 0;
    f.status(0);
    assert.equal(f.view.router, 'none');
    assert.equal(events.some(e => e.status === 'groupResult'), false);
    f.call.end('old', 1, 2, 'self');
    f.call.end('old', 1, 2, 'self');
    assert.deepEqual(events.map(e => e.status), ['groupBegin', 'groupProgress', 'groupResult']);
    assert.equal(events.every(e => e.account === 'self' && e.id === 'old' && e.details.atMs > 0), true);
    assert.equal(events[0].details.group, group);
    assert.equal(events[0].raw, data);
    assert.equal(events[2].details.reason, 2);
  });
}

test('鸿蒙只有布尔旧标记的单受邀来电接通后按多人发布结果', () => {
  const f = fixture();
  const events = [];
  const userData = '{"oaMultiCall":true,"oaCallAttemptId":"0123456789abcdef0123456789abcdef"}';
  f.listenToChatStatus((_, id, status, raw, details) => {
    if (status === 'groupBegin') events.push([id, status, raw]);
    if (status === 'groupResult') events.push([id, status, details.get('reason')]);
  });
  f.state.selfInfo.status = 1;
  f.call.receive('old', 0, userData);
  assert.equal(f.view.temporaryMulti, true);
  f.state.selfInfo.status = 2;
  f.status(2);
  f.call.end('old', 0, 1, 'self');
  f.call.end('old', 0, 1, 'self');
  assert.deepEqual(events, [['old', 'groupBegin', userData], ['old', 'groupResult', 1]]);
});

test('鸿蒙临时多人旧标记忽略非布尔真值', () => {
  for (const userData of ['{}', '{"oaMultiCall":false}', '{"oaMultiCall":"true"}',
    '{"oaMultiCall":1}', '{"oaMultiCall":null}']) {
    const f = fixture();
    f.state.selfInfo.status = 1;
    const events = [];
    f.listenToChatStatus((_, id, status) => events.push([id, status]));
    f.call.receive('old', 0, userData);
    assert.equal(f.view.temporaryMulti, false, userData);
    assert.equal(events.some(([, status]) => status === 'groupBegin'), false, userData);
  }
});

test('鸿蒙主叫快速取消时以 SDK 结束回调补齐空的初始场次，不重复发送记录', async () => {
  const f = fixture();
  f.state.selfInfo.status = 0;
  f.state.activeCall.callId = '';
  f.state.activeCall.inviterId = 'self';
  const events = [];
  f.listenToChatStatus((account, id, status, raw, details) => {
    if (details) events.push([id, status, details.get('reason')]);
  });
  await f.submit(['peer'], { chatGroupId: 'g', userData: '' }, async () => {
    f.call.start('', 1);
    f.call.end('sdk-id', 1, 6, 'self');
  });
  f.call.end('sdk-id', 1, 6, 'self');
  assert.deepEqual(events, [['sdk-id', 'groupBegin', undefined], ['sdk-id', 'groupResult', 6]]);
});

test('鸿蒙主叫先进入房间时保持等待，第一位被叫接通后才切换气泡', async () => {
  const f = fixture();
  f.state.selfInfo.status = 0;
  f.state.activeCall.callId = '';
  f.state.activeCall.inviterId = 'self';
  const states = [];
  const banners = [];
  f.listenToChatStatus((account, id, status, raw, details) => {
    if (status === 'groupProgress') states.push(details.get('connected'));
    if (status === 'groupBanner') banners.push([id, details.get('group'), details.get('caller')]);
  });
  await f.submit(['peer'], { chatGroupId: 'g', userData: '' }, async () => {
    // SDK 开始拨号时可能尚无群资料与场次 ID，主叫横幅仍有本次发起的来源。
    f.state.selfInfo.status = 1;
    f.call.start('', 1);
    f.state.activeCall.callId = 'g-call';
    f.state.activeCall.chatGroupId = 'g';
    f.state.activeCall.mediaType = 1;
    f.state.selfInfo.status = 2;
    f.state.allParticipants = [{ id: 'peer', status: 1 }];
    f.status(2);
  });
  f.state.allParticipants[0].status = 2;
  f.status(2);
  f.call.end('g-call', 1, 1, 'self');
  assert.deepEqual(banners[0], ['', 'g', 'self']);
  assert.deepEqual(banners.at(-1), ['g-call', 'g', 'self']);
  assert.deepEqual(states, [false, true]);
});

for (const groupId of ['', 'group']) {
  test(`鸿蒙${groupId ? '群通话' : '临时多人'}用正式场次发布两位成员的接听状态`, async t => {
    const f = fixture();
    t.after(() => f.newLogin());
    const room = 'room-local';
    const callId = 'signaling-call';
    const attempt = { oaCallAttemptId: '0123456789abcdef0123456789abcdef' };
    const userData = JSON.stringify(groupId ? attempt : { ...attempt, zdoaCallScene: 'multi', version: 1 });
    f.state.selfInfo.status = 0;
    f.state.activeCall.callId = '';
    const events = [];
    f.listenToChatStatus((account, id, status, raw, details) => {
      if (status === 'groupBegin') events.push([id, status, raw]);
      if (status === 'groupProgress') events.push([id, status, details.get('connected'), [...details.get('joined')]]);
      if (status === 'groupResult') events.push([id, status, details.get('reason')]);
    });

    await f.submit(['peer', 'other'], { chatGroupId: groupId, userData }, async () => {
      Object.assign(f.state.activeCall, { callId: room, roomId: room, chatGroupId: groupId,
        inviterId: 'self', inviteeIds: ['peer', 'other'], mediaType: 1 });
      f.state.selfInfo.status = 1;
      f.call.start(room, 1);
    });
    assert.deepEqual(events, []);

    f.state.selfInfo.status = 2;
    f.state.allParticipants = [{ id: 'peer', status: 2 }, { id: 'other', status: 1 }];
    // 其他房间的状态不能消费本次邀请。
    Object.assign(f.state.activeCall, { callId: 'other-call', roomId: 'other-room' });
    f.status(2);
    assert.deepEqual(events, []);

    // 同一媒体房间补齐正式场次后，只有实际接听的成员进入气泡状态。
    Object.assign(f.state.activeCall, { callId, roomId: room });
    f.status(2);
    f.state.allParticipants[1].status = 2;
    f.status(2);
    f.call.end(callId, 1, 1, 'self');
    assert.deepEqual(events, [
      [callId, 'groupBegin', userData],
      [callId, 'groupProgress', true, ['peer']],
      [callId, 'groupProgress', true, ['peer', 'other']],
      [callId, 'groupResult', 1],
    ]);
  });
}

test('鸿蒙在正式场次补齐前取消仍保留原邀请并只结算一次', async t => {
  const f = fixture();
  t.after(() => f.newLogin());
  f.state.selfInfo.status = 0;
  f.state.activeCall.callId = '';
  const room = 'room-local';
  const events = [];
  f.listenToChatStatus((account, id, status, raw, details) => {
    if (status === 'groupBegin') events.push([id, status, raw]);
    if (status === 'groupResult') events.push([id, status, details.get('reason')]);
  });
  await f.submit(['peer'], { chatGroupId: 'group', userData: '{}' }, async () => {
    Object.assign(f.state.activeCall, { callId: room, roomId: room, chatGroupId: 'group', inviterId: 'self' });
    f.state.selfInfo.status = 1;
    f.call.start(room, 1);
  });
  assert.deepEqual(events, []);

  f.state.selfInfo.status = 0;
  f.call.end(room, 1, 6, 'self');
  f.call.end(room, 1, 6, 'self');
  assert.deepEqual(events, [[room, 'groupBegin', '{}'], [room, 'groupResult', 6]]);
});

test('鸿蒙群通话挂断后主动重入，发起事件早于或晚于加入回包均不拨号', async t => {
  for (const media of [0, 1]) {
    for (const caller of ['self', 'peer']) {
      const f = fixture({ onJoin: async id => {
        assert.equal(id, 'old');
        if (media === 0) f.call.start(id, media);
        f.state.selfInfo.status = 2;
        f.status(2);
      } });
      t.after(() => f.newLogin());
      Object.assign(f.state.activeCall, { chatGroupId: 'group', inviterId: caller, mediaType: media });
      f.state.selfInfo.status = 0;
      f.call.end('old', media, 1, 'self');

      // 使用真实的鸿蒙桥入口，覆盖接通状态先于发起事件的顺序。
      await f.join({ callId: 'old', mediaType: media ? 'video' : 'audio' });
      if (media === 1) f.call.start('old', media);
      assert.equal(f.view.router, 'full');
      assert.deepEqual(f.bells, []);

      // 同场离开后收到新的邀请，仍要正常响铃。
      f.state.selfInfo.status = 0;
      f.call.end('old', media, 1, 'self');
      f.state.activeCall.inviterId = 'peer';
      f.state.selfInfo.status = 1;
      f.call.receive('old', media, '{}');
      assert.deepEqual(f.bells, ['来电']);
    }
  }
});

test('鸿蒙主动加入失败后同场重试静默，新呼叫正常拨号', async t => {
  let failed = false;
  const f = fixture({ onJoin: async id => {
    if (!failed) {
      failed = true;
      throw new Error('模拟加入失败');
    }
    f.call.start(id, 0);
    f.state.selfInfo.status = 2;
  } });
  t.after(() => f.newLogin());
  f.state.activeCall.chatGroupId = 'group';
  f.state.selfInfo.status = 0;
  const args = { callId: 'old', mediaType: 'audio' };
  await assert.rejects(f.join(args), code => code === 'JOIN_FAILED');
  // 加入失败后，SDK 重新送达的普通发起回调不再受上次请求影响。
  f.call.start('old', 0);
  assert.deepEqual(f.bells, ['拨号']);
  f.call.end('old', 0, 1, 'self');
  await f.join(args);
  assert.deepEqual(f.bells, ['拨号']);

  f.state.selfInfo.status = 0;
  f.call.end('old', 0, 1, 'self');
  await f.submit(['peer'], { chatGroupId: 'group' }, async () => {
    Object.assign(f.state.activeCall, { callId: 'next', inviterId: 'self' });
    f.state.selfInfo.status = 1;
    f.call.start('next', 1);
  });
  assert.deepEqual(f.bells, ['拨号', '拨号']);
});

test('鸿蒙主动加入只静默本次登录的同场回调', async t => {
  const f = fixture({ onJoin: async () => { f.state.selfInfo.status = 2; } });
  t.after(() => f.newLogin());
  f.state.activeCall.chatGroupId = 'group';
  f.state.selfInfo.status = 0;
  await f.join({ callId: 'old', mediaType: 'video' });
  f.call.start('next', 1);
  assert.deepEqual(f.bells, ['拨号']);
  f.newLogin();
  f.call.start('old', 1);
  assert.deepEqual(f.bells, ['拨号', '拨号']);
});

test('鸿蒙横幅在本机忙线时不申请权限，空闲后透传 SDK 账号占用并允许重试', async t => {
  let permissions = 0;
  let joins = 0;
  const f = fixture({
    authorize: async () => { permissions++; return true; },
    onJoin: async id => {
      if (++joins === 1) throw Object.assign(new Error(''), { code: 101008 });
      f.state.activeCall.callId = id;
      f.state.selfInfo.status = 2;
    },
  });
  t.after(() => f.newLogin());
  const args = { callId: 'target', mediaType: 'audio' };
  await assert.rejects(f.join(args), code => code === '-1203');
  assert.equal(permissions, 0);
  assert.equal(joins, 0);
  assert.equal(f.state.activeCall.callId, 'old');
  assert.deepEqual(f.ops, []);
  f.state.selfInfo.status = 0;
  await assert.rejects(f.join(args), code => code === '101008');
  assert.equal(f.view.router, 'none');
  await f.join(args);
  assert.equal(joins, 2);
  assert.equal(f.view.router, 'full');
});

test('鸿蒙横幅授权期间收到其他场次的异端接听，停止加入和接听', async () => {
  for (const status of [0, 1]) {
    const f = fixture({
      authorize: async () => {
        f.call.end('pc', 1, 7, 'self');
        return true;
      },
      onJoin: async () => assert.fail('不应加入'),
      onAccept: async () => assert.fail('不应接听'),
    });
    f.state.selfInfo.status = status;
    f.state.activeCall.chatGroupId = 'group';
    await f.join({ callId: 'old', mediaType: 'video' });
    assert.equal(f.view.router, 'none');
    assert.equal(f.ops.filter(op => op === '已在其它设备接听').length, 1);
    assert.equal(f.ops.includes('accept'), false);
  }
});

test('鸿蒙仅有群名单时提示账号已参会，已在本机接通则恢复窗口', async () => {
  const f = fixture();
  f.state.selfInfo.status = 0;
  f.state.activeCall.callId = '';
  const args = { callId: 'pc-call', mediaType: 'audio', activeParticipantAccount: 'self' };
  await f.join(args);
  assert.deepEqual(f.ops, ['当前账号已在通话中']);
  assert.equal(f.view.router, 'none');

  f.state.activeCall.callId = 'pc-call';
  f.state.selfInfo.status = 2;
  await f.join(args);
  assert.deepEqual(f.ops, ['当前账号已在通话中']);
  assert.equal(f.view.router, 'full');
});

test('鸿蒙群来电只在本机未接通时用 SDK 原因 7 提示跨设备接听', async t => {
  for (const acceptedHere of [true, false]) {
    const f = fixture();
    t.after(() => f.newLogin());
    f.state.activeCall.chatGroupId = 'group';
    f.state.selfInfo.status = 1;
    const events = [];
    f.listenToChatStatus((_, callId, status) => {
      if (['connected', 'acceptedElsewhere', 'ended'].includes(status)) events.push([callId, status]);
    });
    f.call.receive('old', 1, '{}');
    if (acceptedHere) {
      await f.join({ callId: 'old', mediaType: 'audio' });
      f.status(2);
    }
    f.call.end('old', 1, 7, 'self');
    if (acceptedHere) {
      assert.deepEqual(f.ops, ['accept']);
      assert.equal(f.view.router, 'full');
      assert.deepEqual(events, [['old', 'connected']]);
      f.state.selfInfo.status = 0;
      f.call.end('old', 1, 1, 'self');
      assert.deepEqual(events, [['old', 'connected'], ['old', 'ended']]);
      assert.equal(f.view.router, 'none');
    } else {
      assert.deepEqual(f.ops, ['已在其它设备接听', 'close']);
      assert.deepEqual(events, [['old', 'acceptedElsewhere'], ['old', 'ended']]);
    }
  }
});

test('鸿蒙仅在本轮跨端接听的离场确认后允许重新加入', async t => {
  const joins = [];
  const f = fixture({ onJoin: async id => {
    joins.push(id);
    if (joins.length === 1) throw new Error('第一次重入失败');
    f.state.selfInfo.status = 2;
  } });
  t.after(() => f.newLogin());
  f.state.activeCall.chatGroupId = 'group';
  let revision;
  f.listenToChatStatus((account, id, status, raw, details) => {
    if (status === 'acceptedElsewhere') revision = details.get('acceptanceRevision');
  });
  // PC 同场接听两次，第一轮的离场确认不能放行第二轮。
  function answerOnPc() {
    f.state.selfInfo.status = 1;
    f.call.receive('old', 1, '{}');
    f.call.end('old', 1, 7, 'self');
    f.state.selfInfo.status = 0;
  }
  answerOnPc();
  const args = { callId: 'old', mediaType: 'video' };
  await f.join(args);
  const stale = { ...args, departureAccount: 'self', departureRevision: revision };
  answerOnPc();
  assert.notEqual(revision, stale.departureRevision);
  await f.join(stale);
  await assert.rejects(f.join({ ...args, departureRevision: revision }), code => code === 'INVALID_ARGUMENT');
  assert.deepEqual(joins, []);
  await assert.rejects(f.join({ ...stale, departureRevision: revision }), code => code === 'JOIN_FAILED');
  await f.join(args);
  assert.deepEqual(joins, ['old']);
  await f.join({ ...stale, departureRevision: revision });
  assert.deepEqual(joins, ['old', 'old']);
});

test('鸿蒙群横幅在属性出现前提供本机邀请，并由加入入口接听原邀请', async () => {
  const f = fixture({ acceptUpdatesStatus: false });
  const banners = [];
  f.listenToChatStatus((account, id, status, raw, details) => {
    if (status === 'groupBanner') banners.push([account, id, details.get('group'), details.get('joined')]);
    if (status === 'groupBannerIdle') banners.push([account, id, 'idle']);
  });
  f.state.activeCall.chatGroupId = 'group';
  f.state.activeCall.mediaType = 1;
  f.state.selfInfo.status = 1;
  f.call.receive('old', 1, '{}');
  assert.deepEqual(banners.at(-1), ['self', 'old', 'group', false]);
  await f.join({ callId: 'old', mediaType: 'video' });
  assert.deepEqual(f.ops, ['accept']);
  // SDK 成功结果先于状态回调，窗口也应先进入全屏。
  const routeAfterAnswer = f.view.router;
  f.state.selfInfo.status = 2;
  f.status(2);
  assert.deepEqual(banners.at(-1), ['self', 'old', 'group', true]);
  f.call.end('old', 1, 1, 'self');
  assert.equal(routeAfterAnswer, 'full');
  assert.deepEqual(banners.at(-1), ['self', 'old', 'idle']);
});

test('鸿蒙群横幅接听回包晚于同场结束，不重新打开全屏', async () => {
  let acceptStarted;
  const started = new Promise(resolve => { acceptStarted = resolve; });
  let acknowledgeAccept;
  const accepted = new Promise(resolve => { acknowledgeAccept = resolve; });
  const f = fixture({
    acceptUpdatesStatus: false,
    onAccept: () => {
      acceptStarted();
      return accepted;
    },
  });
  f.state.activeCall.chatGroupId = 'group';
  f.state.activeCall.mediaType = 1;
  f.state.selfInfo.status = 1;
  f.call.receive('old', 1, '{}');
  const joining = f.join({ callId: 'old', mediaType: 'video' });
  await started;
  // 结束事件可能先收起界面，Store 仍保留原邀请直到下一帧。
  f.call.end('old', 1, 1, 'peer');
  acknowledgeAccept();
  await joining;
  assert.equal(f.view.router, 'none');
});

for (const [mediaType, label] of [[0, '语音'], [1, '视频']]) {
  test(`鸿蒙接听外部电话时只挂断当前已接通的${label}`, () => {
    const f = fixture();
    const ringing = 1;
    const dialing = 2;
    const answered = 3;
    const connected = 4;
    f.state.activeCall.mediaType = mediaType;
    f.call.start('old', mediaType);
    f.attach();

    f.phone(dialing);
    f.phone(connected);
    f.phone(ringing);
    assert.deepEqual(f.ops, []);

    // 先响铃的卡槽只关联原场次，换场后迟到的接听事件不能结束新通话。
    f.state.activeCall.callId = 'new';
    f.call.start('new', mediaType);
    f.phone(answered);
    f.phone(connected);
    assert.deepEqual(f.ops, []);

    f.phone(ringing, 1);
    f.phone(answered, 1);
    f.phone(connected, 1);
    assert.deepEqual(f.ops, ['hangup']);
    f.ack();
    f.call.end('new', mediaType, 1, 'self');
    assert.deepEqual(f.ops, ['hangup', 'close']);
    f.detach();
  });
}

test('运营商只提供基础摘机状态时，拒接继续通话，接听仅中断本场一次', () => {
  const f = fixture();
  const events = [];
  f.listenToChatStatus((_, id, status, data, detail) => {
    if (status === 'groupResult') events.push(detail.get('reason'));
  });
  f.state.activeCall.chatGroupId = 'group';
  f.state.activeCall.mediaType = 1;
  f.state.activeCall.inviterId = 'peer';
  f.call.receive('old', 1, '');
  f.state.selfInfo.status = 2;
  f.status(2);
  f.attach();
  f.basicPhone(1);
  f.basicPhone(0);
  f.basicPhone(2);
  assert.deepEqual(f.ops, []);
  f.basicPhone(1, 1);
  f.basicPhone(2, 1);
  f.phone(3, 1);
  assert.deepEqual(f.ops, ['hangup']);
  f.ack();
  f.call.end('old', 1, 1, 'self');
  assert.deepEqual(events, [0]);
  f.detach();
});

test('SDK 先清空已接通场次，互踢仍挂断并立即关页，宿主等信令后注销', async () => {
  const f = fixture();
  f.call.start('old', 1);
  f.state.activeCall.callId = '';
  f.state.selfInfo.status = 0;
  f.kick();
  const logout = f.logout();
  assert.deepEqual(f.ops, ['hangup', 'close', 'micOff', 'cameraOff']);
  f.ack();
  await logout;
  assert.equal(f.ops.at(-1), 'logout');

  // 同一账号重新登录后，上一场的迟到结束不能收起新场次。
  f.newLogin();
  f.state.activeCall.callId = 'new';
  f.state.selfInfo.status = 2;
  f.call.start('new', 1);
  f.kick();
  f.call.end('old', 1, 1, 'peer');
  assert.equal(f.view.router, 'full');
});

test('宿主先退出、随后收到互踢，待接来电只拒接一次，拒接失败也完成注销', async () => {
  const f = fixture();
  f.state.selfInfo.status = 1;
  f.call.receive('old', 1, '');
  const logout = f.logout();
  f.kick();
  f.fail();
  await logout;
  assert.deepEqual(f.ops, ['reject', 'close', 'micOff', 'cameraOff', 'logout']);
});

test('挂断没有回包时仍完成注销，旧回包不再操作设备或页面', async () => {
  const f = fixture();
  f.call.start('old', 1);
  await f.logout();
  f.ack();
  assert.deepEqual(f.ops, ['hangup', 'close', 'micOff', 'cameraOff', 'logout']);
});

test('主叫资料未补齐且先回空闲时，仍等 SDK 确认无人接听', () => {
  const f = fixture();
  // 原生先发起，再补齐发起人；本机空闲通知不能提前清除主叫快照。
  f.state.activeCall.inviterId = '';
  f.state.selfInfo.status = 1;
  f.call.start('old', 1);
  f.status(1);
  f.state.selfInfo.status = 0;
  f.status(0);
  assert.equal(f.view.router, 'full');
  f.call.end('old', 1, 3, 'self');
  assert.deepEqual(f.unanswered, ['old']);
  assert.equal(f.view.router, 'none');
});

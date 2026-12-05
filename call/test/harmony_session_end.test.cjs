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

test('群通话追加邀请复核实际账号、场次和等待成员占位', async () => {
  const state = {
    activeCall: { callId: 'call', chatGroupId: 'group', mediaType: 0 },
    selfInfo: { id: 'self', status: 2 },
    allParticipants: [
      { id: 'peer', status: 2 },
      { id: 'waiting', status: 1 },
      { id: 'left', status: 0 },
    ],
  };
  const requests = [];
  const store = { state, invite: async ids => requests.push(Array.from(ids)) };
  const { FlutterCallPresentation } = load('components/plugin/FlutterCallPresentation.ets', {
    atomicxcore: {
      CallStore: { shared: () => store },
      LoginStore: { shared: () => ({ state: { loginUserInfo: { userID: 'self' } } }) },
      CallParticipantStatus: { none: 0, waiting: 1, accept: 2 },
    },
    ViewState: { ViewState: () => ({ router: 'full' }), CallRoute: { none: 'none' } },
  });
  const presentation = new FlutterCallPresentation({}, {}, false);
  presentation.presentationId = 'full-view';
  const invite = ids => presentation.invite('full-view', 'call', 'self', ids);
  assert.equal(await presentation.invite('full-view', 'old-call', 'self', ['other']), 101002);
  assert.equal(await presentation.invite('full-view', 'call', 'old-user', ['other']), 101002);
  assert.equal(await invite(['self', 'peer', 'waiting']), 101002);
  assert.equal(await invite(['a', 'b', 'c', 'd', 'e', 'f', 'g']), 101010);
  assert.equal(await invite(['waiting', 'left', 'left', 'new']), 0);
  assert.deepEqual(requests, [['left', 'new']]);
});

/** 从原生 SDK 回调及 Flutter 方法通道驱动同一通话，以操作序列核对关页与注销顺序。 */
function fixture() {
  const basicPhoneListeners = new Map();
  const ops = [];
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
  const store = { state, addListener: listener => { callListener = listener; },
    hangup: () => signal('hangup'), reject: () => signal('reject'), callExperimentalAPI: async () => {} };
  const login = { state: { loginUserInfo: { userID: 'self' } },
    loginEventEmitter: { unsubscribe() {}, subscribe: (_, cb) => { onLoginEvent = cb; } },
    logout: async () => { ops.push('logout'); } };
  const resource = { init() {}, start() {}, startDialing() {}, startRinging() {}, publish() {},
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
      DeviceStore: { shared: () => ({
        closeLocalMicrophone: () => ops.push('micOff'), closeLocalCamera: () => ops.push('cameraOff'),
      }) },
      CallMediaType: { audio: 0, video: 1 },
      CallParticipantStatus: { none: 0, waiting: 1, accept: 2 }, LoginEvent: { KICKED_OFFLINE: 0 }, LoginStatus: { UNLOGIN: 0 }, CallDirection: { missed: 1 },
      CallEndReason: { unknown: 0, hangup: 1, noResponse: 3, offline: 4, otherDeviceAccepted: 7 }, CallEventListener: class {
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
    Permission: { Permission: { hasPermission: async () => true } },
    Localized: { setLocalizedContext() {} }, Preferences: { Preferences: resource },
    Constants: { Constants: {}, FrameworkConstants: {} }, Logger: { Logger: { info() {}, warn() {} } },
    AVSessionManager: { AVSessionManager: class { start() {} stop() {} } },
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
  modules.CallEndedFlag = load('state/CallEndedFlag.ets', modules);
  modules.GroupCallRecordEvents = load('feature/GroupCallRecordEvents.ets', modules);
  modules.TUICallKit = load('TUICallKit.ets', modules);
  const kit = modules.TUICallKit.TUICallKit.createInstance({});
  kit.beginLoginSession();
  const Plugin = load('components/plugin/TencentCallsUikitPlugin.ets', modules).default;
  const plugin = new Plugin();
  plugin.onAttachedToAbility({ getAbility: () => ({ context: {} }) });
  const firstKick = onLoginEvent;
  return { state, view, ops, unanswered, status: onCallStatus, call: callListener, kick: () => firstKick(0),
    ack: () => acknowledge(), fail: () => fail(new Error('失效账号')),
    attach: () => kit.attach({}), detach: () => kit.detach(),
    submit: (ids, params, onCalls) => {
      store.calls = onCalls;
      return kit.calls(ids, 1, params);
    },
    listenToChatStatus: listener => kit.setChatCallStatusListener(listener),
    basicPhone: (state, slot = 0) => basicPhoneListeners.get(slot)?.({ state }),
    phone: (state, slot = 0) => phoneListeners.get(slot)?.(state),
    newLogin: () => kit.beginLoginSession(),
    join: args => new Promise((success, error) => plugin.onMethodCall({
      method: 'harmonyJoin', argument: key => args[key],
    }, { success, error })),
    start: (args, onCalls) => {
      store.calls = onCalls;
      return new Promise(resolve => plugin.onMethodCall({
        method: 'harmonyCalls', argument: key => args[key],
      }, { success: resolve, error: (code, message) => resolve({ code, message }) }));
    },
    logout: () => new Promise((success, error) => plugin.onMethodCall({ method: 'harmonyLogout' }, { success, error })),
  };
}

test('鸿蒙发起保留 SDK 忙线码，其他错误仍使用原有失败协议', async () => {
  const f = fixture();
  f.state.activeCall.callId = '';
  f.state.selfInfo.status = 0;
  const args = { userIds: ['peer'], chatGroupId: 'group' };
  for (const [sdkCode, code] of [[-1203, '-1203'], [-1204, '-1204'], [-1406, 'CALL_FAILED']]) {
    assert.deepEqual(await f.start(args, async () => {
      throw Object.assign(new Error('SDK 呼叫失败'), { code: sdkCode });
    }), { code, message: 'SDK 呼叫失败' });
  }
});

test('鸿蒙将另一台设备接听及本机接通分别转发给聊天', () => {
  const f = fixture();
  const events = [];
  f.listenToChatStatus((account, callId, status) => events.push([account, callId, status]));
  f.state.selfInfo.status = 1;
  f.call.receive('old', 1, '{"oaCallAttemptId":"0123456789abcdef0123456789abcdef"}');
  f.call.end('old', 1, 7, 'self');
  f.state.activeCall.callId = 'next';
  f.state.selfInfo.status = 2;
  f.status(2);
  assert.deepEqual(events, [
    ['self', 'old', 'invited'],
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
      if (details) events.push({ account, id, status, raw, details: Object.fromEntries(details) });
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
  f.listenToChatStatus((account, id, status, raw, details) => {
    if (status === 'groupProgress') states.push(details.get('connected'));
  });
  await f.submit(['peer'], { chatGroupId: 'g', userData: '' }, async () => {
    f.state.activeCall.callId = 'g-call';
    f.state.selfInfo.status = 2;
    f.state.allParticipants = [{ id: 'peer', status: 1 }];
    f.call.start('g-call', 1);
  });
  f.state.allParticipants[0].status = 2;
  f.status(2);
  f.call.end('g-call', 1, 1, 'self');
  assert.deepEqual(states, [false, true]);
});

test('鸿蒙加入 PC 发起的同账号通话时提示跨端接听，已在本机接通则恢复窗口', async () => {
  const f = fixture();
  f.state.selfInfo.status = 0;
  f.state.activeCall.callId = '';
  const args = { callId: 'pc-call', mediaType: 'audio', activeParticipantAccount: 'self' };
  await f.join(args);
  assert.deepEqual(f.ops, ['已在其它设备接听']);
  assert.equal(f.view.router, 'none');

  f.state.activeCall.callId = 'pc-call';
  f.state.selfInfo.status = 2;
  await f.join(args);
  assert.deepEqual(f.ops, ['已在其它设备接听']);
  assert.equal(f.view.router, 'full');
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

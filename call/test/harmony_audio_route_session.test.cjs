const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const ts = require('typescript');

test('群语音及临时多人语音接通使用听筒，同场快照保留后续手动外放', async () => {
  const source = fs.readFileSync(
    path.join(__dirname, '../ohos/src/main/ets/components/plugin/FlutterCallPresentation.ets'),
    'utf8',
  );
  const view = { router: 1, temporaryMulti: false };
  const routes = [];
  const modules = {
    '@tencentcloud/atomicxcore': {
      AudioRoute: { earpiece: 1, speakerphone: 2 },
      CallMediaType: { audio: 'audio', video: 'video' },
      CallParticipantStatus: { accept: 'accept' },
      DeviceStore: { shared: () => ({ setAudioRoute: (target) => routes.push(target) }) },
    },
    '../../state/ViewState': { ViewState: () => view },
  };
  const exports = {};
  const js = ts.transpile(source, { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 });
  vm.runInNewContext(js, { exports, require: (name) => modules[name] ?? {} });
  for (const [chatGroupId, inviteeIds, temporaryMulti, mediaType, expected] of [
    ['group', ['self'], false, 'audio', 1],
    ['', ['self', 'other'], false, 'audio', 1],
    ['', ['self'], true, 'audio', 1],
    ['group', ['self'], false, 'video', 2],
  ]) {
    const presentation = new exports.FlutterCallPresentation({ invokeMethod() {} }, {}, false);
    presentation.presentationId = '1';
    view.temporaryMulti = temporaryMulti;
    const state = {
      selfInfo: { id: 'self', status: 'accept' },
      activeCall: { callId: 'incoming', inviterId: 'peer', chatGroupId, inviteeIds, mediaType },
    };
    routes.length = 0;
    presentation.initializeFullViewMedia(state);
    presentation.initializeFullViewMedia(state);
    assert.deepEqual(routes, [expected]);

    // 放大通话页前已有手动选择时，接通阶段也保留该路由。
    presentation.initializedId = '';
    presentation.audioOutputSelected = true;
    presentation.initializeFullViewMedia(state);
    assert.deepEqual(routes, [expected]);
  }
});

/** 运行真实的会话队列，记录新旧系统收到的任务参数及退后台回调。 */
function sessionFixture(api, { failUpdate = false, failActivation = false, initial = '前台',
  readProcess, beforeStart } = {}) {
  const source = fs.readFileSync(
    path.join(__dirname, '../ohos/src/main/ets/manager/AVSessionManager.ets'),
    'utf8',
  );
  const ops = [];
  const tasks = [];
  let listener;
  let nextId = 40;
  const modes = request => Array.isArray(request) ? [...request] :
    [...request.backgroundTaskModes, ...request.backgroundTaskSubmodes];
  const context = {
    getApplicationContext: () => ({
      on(_, callback) { listener = callback; },
      off() { listener = undefined; },
      // 辅助进程保持相反状态，验证只有当前进程决定是否需要通话任务。
      getRunningProcessInformation: readProcess ?? (async () => [
        { pid: 24, state: initial === '后台' ? '前台' : '后台' }, { pid: 42, state: initial },
      ]),
    }),
    abilityInfo: { name: 'EntryAbility' },
  };
  const modules = {
    '@ohos.process': { pid: 42 },
    '@ohos.app.ability.appManager': { ProcessState: {
      STATE_FOREGROUND: '前台', STATE_ACTIVE: '活跃', STATE_BACKGROUND: '后台',
    } },
    '@ohos.deviceInfo': { sdkApiVersion: api },
    '@ohos.bundle.bundleManager': { BundleFlag: {}, getBundleInfoForSelfSync: () => ({ name: 'oa' }) },
    '@ohos.app.ability.wantAgent': {
      OperationType: {}, WantAgentFlags: {}, getWantAgent: async () => ({}),
    },
    '@ohos.resourceschedule.backgroundTaskManager': {
      ...(api < 22 ? {} : {
        ContinuousTaskRequest: class {},
        BackgroundTaskMode: { MODE_AV_PLAYBACK_AND_RECORD: 12 },
        BackgroundTaskSubmode: { SUBMODE_AUDIO_PLAYBACK_NORMAL_NOTIFICATION: 4,
          SUBMODE_AVSESSION_AUDIO_PLAYBACK: 5, SUBMODE_VOICE_CHAT_NORMAL_NOTIFICATION: 8 },
      }),
      async startBackgroundRunning(_, request) {
        tasks.push(['申请', ...modes(request)]);
        if (beforeStart) await beforeStart();
        return api >= 15 ? { continuousTaskId: ++nextId } : {};
      },
      async updateBackgroundRunning(_, request) {
        tasks.push(['更新', request.continuousTaskId, ...modes(request)]);
        if (failUpdate) throw new Error('模拟系统回收后台任务');
      },
      async stopBackgroundRunning(_, id) { tasks.push(['停止', id]); },
    },
    '@ohos.multimedia.avsession': {
      async createAVSession(_, __, type) {
        ops.push(type);
        return {
          async activate() {
            ops.push('activate');
            if (failActivation) throw new Error('模拟系统拒绝激活媒体会话');
          },
          deactivate: async () => {
            ops.push('deactivate');
            throw new Error('模拟通话结束时系统已停用会话');
          },
          destroy: async () => ops.push('destroy'),
        };
      },
    },
  };
  const exports = {};
  const js = ts.transpile(source, {
    module: ts.ModuleKind.CommonJS,
    target: ts.ScriptTarget.ES2020,
    esModuleInterop: true,
  });
  vm.runInNewContext(js, {
    exports,
    require: (name) => modules[name] ?? {},
    getContext: () => context,
    console: { error() {}, warn() {} },
  });
  const manager = new exports.AVSessionManager();
  return { manager, ops, tasks, background: () => listener.onApplicationBackground(),
    foreground: () => listener.onApplicationForeground(), currentListener: () => listener };
}

test('视频路由会话只为同场创建一次，并在下一通前销毁', async () => {
  const { manager, ops, tasks } = sessionFixture(24, { initial: '后台' });
  // 两次开始与结束都在首个系统会话完成前排队，复现加入回调和页面清理乱序。
  await Promise.all([
    manager.start('video_call'),
    manager.start('video_call'),
    manager.stop(),
    manager.start('voice_call'),
  ]);
  assert.deepEqual(ops, ['video_call', 'activate', 'deactivate', 'destroy', 'voice_call', 'activate']);
  assert.deepEqual(tasks, [['申请', 12, 8], ['停止', 41], ['申请', 12, 8]]);
});

test('媒体会话激活失败时仍只申请普通播放，结束后释放振铃任务', async () => {
  const { manager, tasks, ops } = sessionFixture(22, { failActivation: true, initial: '后台' });
  await manager.start('voice_call', true);
  await manager.stop();
  assert.deepEqual(ops, ['voice_call', 'activate', 'deactivate', 'destroy']);
  assert.deepEqual(tasks, [['申请', 12, 4], ['停止', 41]]);
});

for (const api of [12, 21, 22, 24, 26]) {
  test(`鸿蒙 API ${api} 前台主被叫及应用内小窗无任务，退后台申请并在返回时释放`, async () => {
    for (const incoming of [true, false]) {
      const { manager, tasks, ops, foreground, background } = sessionFixture(api, {
        initial: incoming ? '前台' : '活跃',
      });
      const talking = api >= 22 ? [12, 8] : ['audioRecording', 'audioPlayback'];
      await manager.start('voice_call', incoming);
      if (incoming) await manager.acceptIncoming();
      await manager.start('voice_call');
      assert.deepEqual(tasks, []);
      background();
      await manager.transition;
      assert.deepEqual(tasks, [['申请', ...talking]]);
      foreground();
      await manager.transition;
      assert.deepEqual(tasks.at(-1), ['停止', api >= 22 ? 41 : undefined]);
      assert.deepEqual(ops, ['voice_call', 'activate']);
      background();
      await manager.stop();
      assert.deepEqual(tasks.slice(2), [['申请', ...talking], ['停止', api >= 22 ? 42 : undefined]]);
    }
  });

  test(`鸿蒙 API ${api} 被叫待接退后台仍只播放，本机接通原地升级，挂断不重启`, async () => {
    const { manager, tasks, ops, background } = sessionFixture(api);
    const id = api >= 22 ? 41 : undefined;
    const ringing = api >= 22 ? [12, 5] : ['audioPlayback'];
    const talking = api >= 22 ? [12, 8] : ['audioRecording', 'audioPlayback'];
    await manager.start('video_call', true);
    background();
    await Promise.all([manager.acceptIncoming(), manager.acceptIncoming()]);
    background();
    const end = manager.stop();
    // 注销监听之前到达的退后台事件必须排在停止之后，不能复活旧通知。
    background();
    await end;
    await manager.acceptIncoming();
    assert.deepEqual(tasks, [
      ['申请', ...ringing], ['更新', id, ...talking],
      ['更新', id, ...talking], ['停止', id],
    ]);
    assert.deepEqual(ops, ['video_call', 'activate', 'deactivate', 'destroy']);
  });

  test(`鸿蒙 API ${api} 振铃任务已被回收时按接通阶段重建，挂断清理新任务`, async () => {
    const { manager, tasks } = sessionFixture(api, { failUpdate: true, initial: '后台' });
    await Promise.all([manager.start('voice_call', true), manager.acceptIncoming(), manager.stop()]);
    const id = api >= 22 ? 41 : undefined;
    const talking = api >= 22 ? [12, 8] : ['audioRecording', 'audioPlayback'];
    assert.deepEqual(tasks, [
      ['申请', ...(api >= 22 ? [12, 5] : ['audioPlayback'])],
      ['更新', id, ...talking], ['停止', id], ['申请', ...talking], ['停止', api >= 22 ? 42 : undefined],
    ]);
  });
}

test('后台来电回前台后接听不再申请，重拨忽略上次监听和已撤销的切换', async () => {
  const { manager, tasks, foreground, background, currentListener } = sessionFixture(26, { initial: '后台' });
  await manager.start('video_call', true);
  const first = currentListener();
  foreground();
  await manager.acceptIncoming();
  background();
  foreground();
  await manager.stop();
  assert.deepEqual(tasks, [['申请', 12, 5], ['停止', 41]]);
  await manager.start('voice_call');
  first.onApplicationForeground();
  await manager.transition;
  assert.deepEqual(tasks.slice(2), [['申请', 12, 8]]);
  await manager.stop();
});

test('前后台回调早于初始进程快照时，以最新的界面状态为准', async () => {
  let finish;
  const { manager, tasks, background } = sessionFixture(26, {
    readProcess: () => new Promise(resolve => { finish = resolve; }),
  });
  const starting = manager.start('voice_call');
  await new Promise(resolve => setImmediate(resolve));
  background();
  finish([{ pid: 42, state: '前台' }]);
  await starting;
  assert.deepEqual(tasks, [['申请', 12, 8]]);
  await manager.stop();
});

test('退后台申请尚未完成就回前台，迟到的任务立即撤下且不销毁通话会话', async () => {
  let finish;
  const { manager, tasks, ops, background, foreground } = sessionFixture(26, {
    beforeStart: () => new Promise(resolve => { finish = resolve; }),
  });
  await manager.start('video_call');
  background();
  await new Promise(resolve => setImmediate(resolve));
  foreground();
  finish();
  await manager.transition;
  assert.deepEqual(tasks, [['申请', 12, 8], ['停止', 41]]);
  assert.deepEqual(ops, ['video_call', 'activate']);
  await manager.stop();
});

test('锁屏来电读取进程失败仍保障铃声，返回前台撤下任务', async () => {
  const { manager, tasks, foreground } = sessionFixture(26, {
    readProcess: async () => { throw new Error('进程查询不可用'); },
  });
  await manager.start('voice_call', true);
  foreground();
  await manager.transition;
  assert.deepEqual(tasks, [['申请', 12, 5], ['停止', 41]]);
  await manager.stop();
});

test('菜单切换系统输出，通话结束后恢复原有音频会话', async () => {
  const source = fs.readFileSync(
    path.join(__dirname, '../ohos/src/main/ets/components/plugin/FlutterCallPresentation.ets'),
    'utf8',
  );
  const speaker = 2;
  const earpiece = 1;
  const defaultDevice = 1000;
  const ops = [];
  const microphoneOps = [];
  let current = speaker;
  let external = false;
  let active = true;
  const session = {
    isAudioSessionActivated: () => active,
    setAudioSessionScene: (scene) => assert.equal(scene, 2),
    async activateAudioSession() {
      active = true;
      ops.push(['activate']);
    },
    getDefaultOutputDevice: () => current,
    async setDefaultOutputDevice(target) {
      ops.push(['system', target]);
      current = target;
    },
    async deactivateAudioSession() {
      active = false;
      ops.push(['deactivate']);
    },
  };
  const devices = {
    state: { currentAudioRoute: speaker, microphoneStatus: 'on' },
    closeLocalMicrophone() {
      microphoneOps.push('close');
      this.state.microphoneStatus = 'off';
    },
    async openLocalMicrophone() {
      microphoneOps.push('open');
      this.state.microphoneStatus = 'on';
    },
    // 模拟 SDK 接受调用，但其状态仍旧，只有系统 API 才改变实际输出。
    setAudioRoute: (target) => ops.push(['sdk', target]),
  };
  const call = { mediaType: 'audio' };
  const modules = {
    '@kit.AudioKit': {
      audio: {
        DeviceType: { EARPIECE: earpiece, SPEAKER: speaker, DEFAULT: defaultDevice },
        AudioSessionScene: { AUDIO_SESSION_SCENE_VOICE_COMMUNICATION: 2 },
        AudioConcurrencyMode: { CONCURRENCY_MIX_WITH_OTHERS: 1 },
        DeviceUsage: { CALL_OUTPUT_DEVICES: 2 },
        StreamUsage: { STREAM_USAGE_VOICE_COMMUNICATION: 2, STREAM_USAGE_VIDEO_COMMUNICATION: 17 },
        getAudioManager: () => ({
          getSessionManager: () => session,
          getRoutingManager: () => ({
            getAvailableDevices: () => external ? [{ deviceType: 7 }] : [],
            getPreferredOutputDeviceForRendererInfoSync: ({ usage }) => {
              assert.equal(usage, call.mediaType === 'audio' ? 2 : 17);
              return [{ deviceType: external ? 7 : current }];
            },
          }),
        }),
      },
    },
    '@tencentcloud/atomicxcore': {
      AudioRoute: { earpiece, speakerphone: speaker },
      CallMediaType: { audio: 'audio', video: 'video' },
      CallParticipantStatus: { accept: 'accept', waiting: 'waiting', none: 'none' },
      CallStore: { shared: () => ({ state: { activeCall: call, selfInfo: { status: 'accept' } } }) },
      DeviceStatus: { on: 'on' },
      DeviceStore: { shared: () => devices },
    },
    '../../common/utils/Logger': { Logger: { info() {}, warn() {} } },
    '../../common/utils/Permission': { Permission: { hasPermission: async () => true } },
    '../../state/ViewState': { CallRoute: { none: 0, fullView: 1 }, ViewState: () => ({ router: 1 }) },
  };
  const media = {};
  const sourceMedia = fs.readFileSync(path.join(__dirname, '../ohos/src/main/ets/common/utils/WaitingCallMedia.ets'), 'utf8');
  vm.runInNewContext(ts.transpile(sourceMedia, { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }),
    { exports: media, require: name => modules[name] ?? {} });
  modules['../../common/utils/WaitingCallMedia'] = media;
  const exports = {};
  const js = ts.transpile(source, { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 });
  vm.runInNewContext(js, { exports, require: (name) => modules[name] ?? {} });

  const presentation = new exports.FlutterCallPresentation({ invokeMethod() {} }, {}, false);
  presentation.presentationId = '1';
  await presentation.action('1', 'selectEarpiece');
  assert.deepEqual(ops, [['sdk', earpiece], ['system', earpiece]]);
  assert.equal(presentation.audioOutputs('1').get('current'), 'earpiece');
  assert.equal(presentation.isSpeakerActive('audio'), false);

  // 本端关闭和重开采集后，输出仍从系统听筒读取，麦克风动作不提交路由。
  await presentation.action('1', 'microphone');
  await presentation.action('1', 'microphone');
  assert.deepEqual(microphoneOps, ['close', 'open']);
  assert.deepEqual(ops, [['sdk', earpiece], ['system', earpiece]]);
  assert.equal(presentation.isSpeakerActive('audio'), false);

  call.mediaType = 'video';
  external = true;
  await assert.rejects(presentation.action('1', 'selectSpeaker'), /正在使用外接音频设备/);
  assert.equal(presentation.audioOutputs('1').get('current'), 'external');

  // 旧菜单可能在通话结束时才派发点击，清理仍须恢复原默认输出。
  external = false;
  const late = presentation.action('1', 'selectEarpiece');
  presentation.present(0);
  await late;
  await presentation.audioOutputTransition;
  assert.deepEqual(ops.slice(2), [['sdk', speaker], ['system', speaker], ['system', speaker]]);
  assert.equal(active, true);

  // 下一场没有预先激活的音频会话，退出后必须清除默认设备并停用本场会话。
  active = false;
  ops.length = 0;
  presentation.presentationId = '2';
  await presentation.action('2', 'selectEarpiece');
  presentation.present(0);
  await presentation.audioOutputTransition;
  assert.deepEqual(ops, [
    ['activate'], ['sdk', earpiece], ['system', earpiece], ['system', defaultDevice], ['deactivate'],
  ]);
});

// 让系统首选设备与播放器实际设备独立变化，复现系统先确认外放、原音轨仍在听筒的情况。
async function waitingCall({ follow = false, stuck = false, legacy = false, hidden = false,
  mediaType = 'audio', incoming = false, screenOn = true, background = false, delayFile } = {}) {
  const state = {
    activeCall: { callId: 'a', mediaType, inviterId: incoming ? 'peer' : 'me' },
    selfInfo: { status: 'waiting', id: 'me' },
  };
  const players = [];
  const routes = [];
  let preferred = 1;
  const session = {
    isAudioSessionActivated: () => true,
    getDefaultOutputDevice: () => preferred,
    async setDefaultOutputDevice(target) {
      preferred = target;
      if (follow) players.at(-1).change(target);
    },
  };
  const routing = {
    getAvailableDevices: () => [],
    getPreferredOutputDeviceForRendererInfoSync: () => [{ deviceType: preferred }],
  };
  const audio = {
    DeviceType: { EARPIECE: 1, SPEAKER: 2 },
    DeviceUsage: { CALL_OUTPUT_DEVICES: 2 },
    StreamUsage: { STREAM_USAGE_VOICE_COMMUNICATION: 2, STREAM_USAGE_VIDEO_COMMUNICATION: 17 },
    getAudioManager: () => ({
      getSessionManager: () => legacy ? {} : session,
      getRoutingManager: () => routing,
      getStreamManager: () => ({
        // 鸿蒙真机上腾讯音轨随设备重建，外放用途为 17，听筒为 2。
        getCurrentAudioRendererInfoArraySync: () => hidden ? [] : [
          { streamId: 88 + preferred, rendererInfo: { usage: preferred === 2 ? 17 : 2 },
            deviceDescriptors: [{ deviceType: preferred }] },
          ...players.filter(p => p.playing).map(p => ({
            streamId: p.id, rendererInfo: p.audioRendererInfo, deviceDescriptors: [{ deviceType: p.output }],
          })),
        ],
      }),
    }),
  };
  // 保留注销后的回调，模拟旧息屏事件与下一通来电交错。
  const screen = { listeners: new Set(), background, screenOn };
  const event = 'usual.event.SCREEN_OFF';
  const modules = {
    '@kit.BasicServicesKit': {
      power: { isActive: () => screen.screenOn },
      commonEventManager: {
        Support: { COMMON_EVENT_SCREEN_OFF: event },
        createSubscriberSync(info) {
          assert.equal(info.events[0], event);
          return {};
        },
        subscribe(subscriber, callback) {
          subscriber.off = () => callback(null, { event });
          screen.listeners.add(subscriber);
        },
        unsubscribe(subscriber) { screen.listeners.delete(subscriber); },
      },
    },
    '@kit.AudioKit': { audio },
    '@ohos.deviceInfo': { default: { sdkApiVersion: legacy ? 12 : 24 } },
    '@kit.MediaKit': { media: { async createAVPlayer() {
      const listeners = {};
      const player = {
        id: players.length + 1, currentTime: 610, duration: 2000,
        on(name, cb) { listeners[name] = cb; },
        off(name) { delete listeners[name]; },
        set fdSrc(_) { queueMicrotask(() => listeners.stateChange?.('initialized')); },
        async prepare() { listeners.stateChange('prepared'); },
        seek(ms) { this.position = ms; },
        async play() {
          this.output = stuck ? 1 : preferred;
          this.playing = true;
          this.state = 'playing';
          listeners.stateChange('playing');
        },
        change(deviceType) {
          this.output = deviceType;
          listeners.audioOutputDeviceChangeWithInfo?.({ devices: [{ deviceType }] });
        },
        async release() { this.playing = false; },
      };
      players.push(player);
      return player;
    } } },
    '@tencentcloud/atomicxcore': {
      AudioRoute: { earpiece: 1, speakerphone: 2 },
      CallMediaType: { audio: 'audio', video: 'video' },
      CallParticipantStatus: { waiting: 'waiting', accept: 'accept', none: 'none' },
      CallStore: { shared: () => ({ state }) },
      DeviceStore: { shared: () => ({
        state: { currentAudioRoute: preferred },
        setAudioRoute(target) {
          routes.push(target);
          if (legacy) preferred = target;
        },
      }) },
    },
    '../common/Constants': { Constants: { DEFAULT_DIALING_FILE: 'dial.mp3' } },
    '../state/GlobalState': { GlobalState: () => ({ enableMuteMode: false }) },
    './AppStateObserver': { AppStateObserver: () => ({
      isBackground: () => screen.background,
      addListener(cb) { screen.change = cb; return () => { screen.change = undefined; }; },
    }) },
    './CallStatusObserver': { CallStatusObserver: () => ({ addListener() {} }) },
    '../../state/ViewState': { CallRoute: { none: 0 }, ViewState: () => ({ router: 1 }) },
  };
  modules['../../common/utils/Logger'] = modules['../common/utils/Logger'] =
    { Logger: { info() {}, warn() {}, error() {} } };
  // 两个真实的鸿蒙模块共用一场呼叫，只替换系统音频接口和腾讯设备状态。
  function load(file) {
    const source = fs.readFileSync(path.join(__dirname, '../ohos/src/main/ets', file), 'utf8');
    const js = ts.transpile(source, { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 });
    const exports = {};
    vm.runInNewContext(js, { exports, require: name => modules[name] ?? {}, setTimeout, clearTimeout });
    return exports;
  }
  const feature = load('feature/CallingBellFeature.ets');
  modules['../../feature/CallingBellFeature'] = feature;
  const bell = feature.CallingBellFeature.shared();
  bell.init({ resourceManager: { getRawFd: async () => {
    if (delayFile) await delayFile;
    return { fd: 5, offset: 0, length: 100 };
  } } });
  const { FlutterCallPresentation } = load('components/plugin/FlutterCallPresentation.ets');
  const view = new FlutterCallPresentation({}, {}, false);
  view.presentationId = '1';
  if (incoming) bell.startRinging();
  else bell.startDialing();
  await new Promise(setImmediate);
  return { state, view, players, routes, bell, screen };
}

for (const mediaType of ['audio', 'video']) {
  test(`鸿蒙 ${mediaType} 息屏只停当前铃声，亮屏不补响，旧回调不能静音重邀`, async () => {
    const { bell, state, screen, players } = await waitingCall({ incoming: true, mediaType });
    const [first] = screen.listeners;
    assert.equal(players[0].playing, true);
    first.off();
    assert.equal(players[0].playing, false);
    assert.equal(state.selfInfo.status, 'waiting');
    assert.equal(screen.listeners.size, 0);
    bell.syncWithCallState();
    await new Promise(setImmediate);
    assert.equal(players.length, 1);

    // 同一群通话允许再次邀请，旧订阅不能影响第二轮。
    bell.stopAll();
    bell.startRinging();
    await new Promise(setImmediate);
    first.off();
    assert.equal(players[1].playing, true);
    const [second] = screen.listeners;
    state.selfInfo.status = 'accept';
    second.off();
    assert.equal(players[1].playing, true);
    bell.stopAll();
    assert.equal(screen.listeners.size, 0);
  });
}

test('鸿蒙快速息屏覆盖准备阶段，主叫及原本在后台的新来电不受影响', async () => {
  const early = await waitingCall({ incoming: true, screenOn: false });
  assert.ok(early.players.every(player => !player.playing));
  assert.equal(early.screen.listeners.size, 0);
  const outgoing = await waitingCall({ screenOn: false });
  assert.equal(outgoing.screen.listeners.size, 0);
  assert.equal(outgoing.players[0].playing, true);
  outgoing.bell.stopAll();

  const { screen, players, bell } = await waitingCall({ incoming: true, background: true });
  assert.equal(screen.listeners.size, 0);
  assert.equal(players.length, 0);
  screen.background = false;
  screen.change(false);
  await new Promise(setImmediate);
  assert.equal(players[0].playing, true);
  bell.stopAll();
});

test('鸿蒙息屏后音源才就绪，不遗留监听或恢复铃声', async () => {
  let finish;
  const delayFile = new Promise(resolve => { finish = resolve; });
  const { screen, players } = await waitingCall({ incoming: true, delayFile });
  const [listener] = screen.listeners;
  listener.off();
  finish();
  await new Promise(setImmediate);
  assert.equal(screen.listeners.size, 0);
  assert.equal(players[0].playing, false);
});

test('主叫语音等待时系统先报外放，重建拨号音并保留进度和手动选择', async () => {
  const { view, players, routes } = await waitingCall();
  assert.equal(players[0].output, 1);
  const selection = view.action('1', 'selectSpeaker');
  await new Promise(setImmediate);
  assert.equal(view.isSpeakerActive('audio'), false);
  assert.equal(view.audioOutputs('1').get('current'), 'earpiece');
  await selection;
  assert.equal(players[0].playing, false);
  assert.equal(players[1].output, 2);
  assert.equal(players[1].audioRendererInfo.usage, 17);
  assert.equal(players[1].position, 610);
  assert.equal(view.isSpeakerActive('audio'), true);
  await view.action('1', 'selectEarpiece');
  assert.deepEqual(routes, [1, 2, 1]);
  assert.equal(players.at(-1).output, 1);
  assert.equal(players.at(-1).audioRendererInfo.usage, 2);
  assert.equal(players.filter(p => p.playing).length, 1);
});

test('复现真机设备回执已是扬声器但旧音轨仍走听筒，按目标用途重建并跳过重复选择', async () => {
  const { view, players, state } = await waitingCall({ follow: true });
  await view.action('1', 'selectSpeaker');
  assert.equal(view.isSpeakerActive('audio'), true);
  await view.action('1', 'selectSpeaker');
  await view.action('1', 'selectEarpiece');
  await view.action('1', 'selectSpeaker');
  assert.deepEqual(players.map(p => p.audioRendererInfo.usage), [2, 17, 2, 17]);
  assert.deepEqual(players.map(p => p.playing), [false, false, false, true]);
  assert.equal(state.activeCall.mediaType, 'audio');
  players.at(-1).change(7);
  assert.equal(view.isSpeakerActive('audio'), false);
});

test('耳机在切换期间接管拨号音，保留外设并跳过重建', async () => {
  const { view, players } = await waitingCall();
  const selected = view.action('1', 'selectSpeaker');
  await new Promise(setImmediate);
  players[0].change(7);
  await assert.rejects(selected, /外接音频设备/);
  assert.equal(view.isSpeakerActive('audio'), false);
  assert.equal(players.length, 1);
});

test('接通或取消时停止等待中的路由补偿，不恢复拨号音', async () => {
  for (const status of ['accept', 'none']) {
    const { view, state, players, bell } = await waitingCall();
    const selection = view.action('1', 'selectSpeaker');
    await new Promise(setImmediate);
    state.selfInfo.status = status;
    bell.stopAll();
    await selection;
    assert.equal(players.length, 1);
    assert.equal(players[0].playing, false);
  }
});

test('重试后音轨仍在听筒时返回失败，不能按系统首选设备点亮扬声器', async () => {
  const { view, players } = await waitingCall({ stuck: true });
  await assert.rejects(view.action('1', 'selectSpeaker'), /拨号音/);
  assert.equal(view.isSpeakerActive('audio'), false);
  assert.equal(players.length, 2);
});

test('旧系统没有应用级默认设备接口时，保留主叫语音的 SDK 选择并检查拨号音', async () => {
  const { view, players } = await waitingCall({ legacy: true });
  await view.action('1', 'selectSpeaker');
  assert.equal(players.at(-1).output, 2);
});

test('没有音轨回读或设备事件时不误报外放，迟到的播放器回执仍可确认', async () => {
  const { view, players } = await waitingCall({ hidden: true });
  await assert.rejects(view.action('1', 'selectSpeaker'), /拨号音/);
  assert.equal(view.isSpeakerActive('audio'), false);
  assert.equal(view.audioOutputs('1').has('current'), false);
  players.at(-1).change(2);
  assert.equal(view.isSpeakerActive('audio'), true);
});

test('旧播放器释放期间挂断并重拨，旧场次不能为新通话补播或开启外放', async () => {
  const { view, players, state, bell } = await waitingCall();
  let finish;
  const releasing = new Promise(resolve => {
    players[0].release = () => new Promise(done => {
      finish = done;
      resolve();
    });
  });
  const selection = view.action('1', 'selectSpeaker');
  await releasing;
  bell.stopAll();
  view.presentationId = '2';
  state.activeCall.callId = 'b';
  bell.startDialing();
  await new Promise(setImmediate);
  players.at(-1).change(1);
  finish();
  await selection;
  assert.equal(players.length, 2);
  assert.equal(view.audioOutputs('2').get('current'), 'earpiece');
});

test('视频拨号音和被叫铃声保留外放初始值，不触发语音主叫补播', async () => {
  for (const options of [{ mediaType: 'video' }, { incoming: true }]) {
    const { view, players, routes, bell } = await waitingCall(options);
    assert.deepEqual(routes, [2]);
    assert.equal(players[0].audioRendererInfo?.usage, options.incoming ? undefined : 17);
    await view.action('1', 'selectEarpiece');
    assert.equal(players.length, 1);
    bell.stopAll();
    assert.equal(players[0].playing, false);
  }
});

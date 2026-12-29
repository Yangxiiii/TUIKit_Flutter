const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const ts = require('typescript');

const code = ts.transpile(fs.readFileSync(
  path.join(__dirname, '../ohos/src/main/ets/manager/PipManager.ets'), 'utf8',
), { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 });
const tick = () => new Promise(resolve => setImmediate(resolve));

/** 运行实际 ArkTS 控制器，只替换通话状态、系统窗口和依赖设备的渲染节点。 */
function fixture() {
  const state = {
    selfInfo: { status: 'waiting' },
    activeCall: { callId: 'a', mediaType: 'video', inviteeIds: ['peer'] },
    allParticipants: [],
  };
  const actions = [];
  const controllers = [];
  const options = { enabled: true, background: false, delay: null, failure: false };
  let changed, foreground;
  const states = ['ABOUT_TO_START', 'STARTED', 'ABOUT_TO_STOP', 'STOPPED', 'ABOUT_TO_RESTORE', 'ERROR'];
  const pip = {
    PiPState: Object.fromEntries(states.map(s => [s, s])),
    PiPTemplateType: { VIDEO_CALL: 1 },
    isPiPEnabled: () => options.enabled,
    async create(config) {
      assert.ok(config.componentController && config.customUIController);
      if (options.failure) throw Error('拒绝授权');
      const controller = {
        on(_, callback) { this.emit = callback; },
        off() { actions.push('解绑'); },
        setAutoStartEnabled(value) { actions.push(value); },
        async stopPiP() { actions.push('停止'); this.emit('ABOUT_TO_STOP'); },
      };
      controllers.push(controller);
      await options.delay;
      return controller;
    },
  };
  const modules = {
    '@kit.ArkUI': { PiPWindow: pip },
    atomicxcore: {
      CallStore: { shared: () => ({ state, hangup: () => actions.push('挂断') }) },
      CallParticipantStatus: { accept: 'accept' }, CallMediaType: { video: 'video', audio: 'audio' },
    },
    Logger: { Logger: { warn() {} } },
    ViewState: {
      CallRoute: { none: 'none' },
      ViewState: () => ({ temporaryMulti: options.multi, router: options.closed ? 'none' : 'full' }),
    },
    CallStatusObserver: { CallStatusObserver: () => ({
      addListener(cb) { changed = cb; return () => { changed = undefined; }; },
    }) },
    AppStateObserver: { AppStateObserver: () => ({
      isBackground: () => options.background,
      addListener(cb) { foreground = cb; return () => { foreground = undefined; }; },
    }) },
    CallPipContent: { CallPipSource: class {
      constructor(_, id, ready) {
        this.controller = { id };
        this.content = { release: () => actions.push('释放视频') };
        this.mount = ready;
      }
      dispose() { actions.push('移除'); }
    } },
  };
  const exports = {};
  vm.runInNewContext(code, { exports, canIUse: () => true,
    require: name => modules[path.basename(name)] });
  const manager = exports.PipManager();
  manager.init({}, { getMainWindowSync: () => ({ getUIContext: () => ({}) }) });
  const seen = [];
  manager.onStateChange(value => seen.push(value));
  return { manager, options, state, actions, controllers, seen, types: exports.PipState,
    async accept() { state.selfInfo.status = 'accept'; changed?.(); await tick(); },
    async resume() { options.background = false; foreground?.(false); await tick(); } };
}

test('鸿蒙仅接通后启用，单聊语音除外，群聊和临时多人语音保留布局', async () => {
  for (const mode of ['视频', '语音', '群聊', '临时多人', '无标识', '不支持']) {
    const f = fixture();
    assert.equal(f.controllers.length, 0);
    if (['语音', '群聊', '临时多人'].includes(mode)) f.state.activeCall.mediaType = 'audio';
    if (mode === '群聊') f.state.activeCall.chatGroupId = 'group';
    if (mode === '临时多人') f.options.multi = true;
    if (mode === '无标识') f.state.activeCall.callId = '';
    if (mode === '不支持') f.options.enabled = false;
    await f.accept();
    await f.resume();
    assert.deepEqual(f.actions, ['视频', '群聊', '临时多人'].includes(mode) ? [true] : []);
  }
});

test('鸿蒙本机挂断后即使 SDK 仍显示接通，回到前台也不能重建旧画中画', async () => {
  const f = fixture();
  await f.accept();
  f.options.closed = true;
  await f.manager.destroy();
  await f.resume();
  assert.equal(f.controllers.length, 1);
  f.state.activeCall.callId = 'next';
  f.options.closed = false;
  await f.accept();
  assert.equal(f.controllers.length, 2);
});

test('鸿蒙锁屏接听不抢窗口，拒绝后保留通话，回到前台可重新准备', async () => {
  const f = fixture();
  f.options.background = true;
  await f.accept();
  assert.equal(f.controllers.length, 0);
  f.options.failure = true;
  await f.resume();
  assert.deepEqual(f.actions, ['移除']);
  f.options.failure = false;
  await f.resume();
  assert.deepEqual(f.actions, ['移除', true]);
});

test('鸿蒙还原、关闭及挂断回收不额外提交挂断，销毁后不再监听', async () => {
  const f = fixture();
  await f.accept();
  const c = f.controllers[0];
  for (const event of ['ABOUT_TO_START', 'STARTED', 'ABOUT_TO_RESTORE', 'ABOUT_TO_STOP', 'STOPPED']) c.emit(event);
  assert.ok(f.seen.includes(f.types.restoring));
  assert.equal(f.seen.at(-1), f.types.stopped);
  c.emit('STARTED');
  await f.manager.destroy(true);
  c.emit('ABOUT_TO_RESTORE');
  await f.resume();
  assert.deepEqual(f.actions, [true, '释放视频', false, '解绑', '停止', '移除']);
  assert.equal(f.seen.at(-1), f.types.stopped);
});

test('鸿蒙创建期间挂断并重拨，旧回执不得覆盖新场次', async () => {
  const f = fixture();
  let release;
  f.options.delay = new Promise(resolve => { release = resolve; });
  await f.accept();
  await f.manager.destroy();
  f.state.activeCall.callId = 'b';
  f.options.delay = null;
  await f.accept();
  release();
  await tick();
  assert.deepEqual(f.actions, ['移除', true]);
  assert.equal(f.controllers[0].emit, undefined);
  f.controllers[1].emit('ERROR');
  assert.deepEqual(f.actions, ['移除', true, false, '解绑', '移除']);
});

test('鸿蒙系统还原迟于 SDK 换场，不展开新通话也不提交挂断', async () => {
  const f = fixture();
  await f.accept();
  f.controllers[0].emit('STARTED');
  f.state.activeCall.callId = 'next';
  f.controllers[0].emit('ABOUT_TO_RESTORE');
  await tick();
  assert.equal(f.seen.includes(f.types.restoring), false);
  assert.deepEqual(f.actions, [true, false, '解绑', '停止', '移除']);
  await f.resume();
  assert.equal(f.actions.at(-1), true);
});

/** 直接运行原生画中画使用的区域计算，按 Android 测试相同的画布换算坐标。 */
function regions(ids, self = '本机') {
  const layout = ts.transpile(fs.readFileSync(
    path.join(__dirname, '../ohos/src/main/ets/manager/CallPipLayout.ets'), 'utf8',
  ), { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 });
  const exports = {};
  vm.runInNewContext(layout, { exports });
  return Array.from(exports.callPipRegions(ids, self), ({ id, x, y, scale }) =>
    [id, x * 270, y * 480, scale * 270, scale * 480]);
}

test('鸿蒙双人远端铺满，本机叠在右上，空标识、重复和缺本人不改变画面', () => {
  const expected = [['对端', 0, 0, 270, 480], ['本机', 175.5, 24, 90, 160]];
  assert.deepEqual(regions(['本机', '', '对端', '对端']), expected);
  assert.deepEqual(regions(['对端']), expected);
  assert.deepEqual(regions(['对端', '本机']), expected);
  assert.deepEqual(regions([], ''), []);
});

test('鸿蒙三人底排居中、四人四格、其余九格且至多九人', () => {
  for (const count of [3, 4, 5, 9, 10, 1]) {
    const ids = Array.from({ length: count - 1 }, (_, i) => '成员' + i);
    const actual = regions(ids);
    ids.push('本机');
    assert.equal(actual.length, Math.min(count, 9));
    actual.forEach((rect, i) => {
      const bounds = count === 3 && i === 2 ? [67.5, 240, 135, 240] :
        count === 3 || count === 4 ? [(i % 2) * 135, Math.floor(i / 2) * 240, 135, 240] :
          [(i % 3) * 90, Math.floor(i / 3) * 160, 90, 160];
      assert.deepEqual(rect, [ids[i], ...bounds]);
    });
  }
});

test('鸿蒙接通后源表面完全位于主窗口外，仍能加载并交付系统控制器', () => {
  // 单独执行源节点构建函数，记录实际传给 ArkUI 的位置和尺寸，不加载摄像头。
  const source = fs.readFileSync(
    path.join(__dirname, '../ohos/src/main/ets/manager/CallPipContent.ets'), 'utf8',
  );
  const builder = source.slice(source.indexOf('const pipSourceWidth:')).replace('@Builder', '');
  const attributes = {};
  const view = {};
  for (const name of ['width', 'height', 'position', 'hitTestBehavior', 'onLoad']) {
    view[name] = value => {
      attributes[name] = value;
      return view;
    };
  }
  let ready = false;
  const anchor = { id: '本场', controller: {}, ready: () => { ready = true; } };
  vm.runInNewContext(ts.transpile(builder, { target: ts.ScriptTarget.ES2020 }) +
    '\nbuildPipSource(anchor);', {
    anchor, XComponentType: { SURFACE: '原生表面' }, HitTestMode: { None: '不拦截' },
    XComponent(options) {
      assert.equal(options.controller, anchor.controller);
      assert.equal(options.type, '原生表面');
      return view;
    },
  });
  assert.ok(attributes.width > 0 && attributes.height > 0);
  assert.ok(attributes.position.x + attributes.width < 0);
  assert.equal(attributes.hitTestBehavior, '不拦截');
  assert.equal(ready, false);
  attributes.onLoad();
  assert.equal(ready, true);
});

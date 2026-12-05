const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('typescript');

// 运行实际的选集与导出代码，替换设备文件接口和时钟以模拟大文件与超时。
function picker() {
  const calls = [];
  const timers = new Map();
  const opened = new Map();
  const removed = [];
  let nextFd = 0;
  const modules = {
    '@kit.ImageKit': { image: { createImageSource: file => ({
      getImageInfo: async () => ({ size: { width: 16384, height: file.includes('square') ? 16384 : 1080 } }),
      release: async () => {},
    }) } },
    '@kit.MediaKit': {},
    './AlbumImageRenderer': {},
  };
  const fileIo = {
    OpenMode: { READ_ONLY: 0, CREATE: 1, WRITE_ONLY: 2, TRUNC: 4 },
    open: async (file, mode) => {
      calls.push(mode ? '打开目标' : '打开来源');
      const fd = ++nextFd;
      opened.set(fd, file);
      return { fd };
    },
    access: async () => true,
    stat: async () => ({ size: 256 * 1024 * 1024 }),
    copyFile: async (source, dest) => {
      calls.push('复制');
      assert.ok(opened.has(source));
      assert.ok(opened.has(dest));
    },
    close: async ({ fd }) => assert.ok(opened.delete(fd)),
    unlink: async file => { removed.push(file); },
  };
  modules['@kit.CoreFileKit'] = { fileIo };
  modules['@ohos.file.fs'] = { default: fileIo };

  function load(name, edit = source => source) {
    const file = path.join(__dirname, '../src/main/ets/albumpicker', name + '.ets');
    const source = edit(fs.readFileSync(file, 'utf8'));
    const { outputText } = ts.transpileModule(source, {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 },
    });
    const exports = {};
    vm.runInNewContext(outputText, {
      exports, require: module => modules[module],
      setTimeout: (callback, ms) => {
        const timer = { callback, ms };
        timers.set(timer, callback);
        return timer;
      },
      clearTimeout: timer => timers.delete(timer),
      console: { ...console, error: () => {} },
    });
    modules['./' + name] = exports;
    return exports;
  }

  const helper = load('AlbumPickerHelper').default;
  const { AlbumPickerOutput: output } = load('AlbumPickerOutput');
  helper.completeVideoMetadata = async item => {
    calls.push('封面');
    item.videoThumbnailPath = item.filePath + '.jpg';
  };
  output.compressImage = async () => { calls.push('压图'); return true; };
  output.compressVideo = async () => { calls.push('转码'); return true; };
  const context = { getApplicationContext: () => ({ cacheDir: '/cache' }) };

  return {
    output, helper, context, fileIo, calls, removed, opened, load,
    expire: ms => {
      const timer = [...timers.keys()].find(timer => timer.ms === ms);
      assert.ok(timer, '缺少超时计时器');
      timers.delete(timer);
      timer.callback();
    },
  };
}

test('混选确认只打开来源并保留顺序，复制和编解码延后，原图保留开关', async () => {
  for (const original of [false, true]) {
    const { output, context, calls, opened } = picker();
    const [image, video] = await output.prepare(['a.jpg', 'b.mp4'], original, context);
    assert.deepEqual(calls, ['打开来源', '打开来源']);
    assert.equal(image.media.fileName, 'a.jpg');
    assert.equal(video.media.fileName, 'b.mp4');
    assert.equal(image.sourceSize, 256 * 1024 * 1024);
    assert.equal(image.media.filePath, '');
    assert.equal(video.media.filePath, '');
    await output.finishMedia(image);
    await output.finishMedia(video);
    assert.deepEqual(calls.slice(2), original
      ? ['打开目标', '复制', '打开目标', '复制', '封面']
      : ['打开目标', '复制', '压图', '打开目标', '复制', '封面', '转码']);
    assert.ok(image.media.filePath.endsWith('_a.jpg'));
    assert.ok(video.media.videoThumbnailPath.endsWith('_b.mp4.jpg'));
    assert.equal(image.isOriginal, original);
    assert.equal(video.isOriginal, original);
    assert.equal(opened.size, 0);
  }
});

test('聊天大 JPEG 与长视频按各自元数据跳过压缩，其他选项仍压缩', async () => {
  const { output, context, calls, fileIo } = picker();
  const limit = 100 * 1024 * 1024;
  fileIo.stat = async () => ({ size: limit * 5 });
  const items = await output.prepare(
    ['large.jpg', 'long.mp4', 'short.mp4', 'large.png', 'edited.jpg', 'square.jpg', 'unknown.mp4'],
    false, context);
  const [, long, short, , edited] = items;
  long.media.durationMs = 1200_000;
  short.media.durationMs = 60_000;
  edited.sourceName = undefined;
  for (const selection of items) {
    await output.finishMedia(selection, limit);
  }
  assert.deepEqual(Array.from(items, item => item.isOriginal),
    [true, true, false, false, false, false, false]);
  assert.equal(calls.filter(call => call === '压图').length, 3);
  assert.equal(calls.filter(call => call === '转码').length, 2);
});

test('读取失败和超时允许重选，旧任务完成后只关闭自己的描述符', async () => {
  const { output, context, fileIo, opened, expire } = picker();
  const open = fileIo.open;
  let finishOpen;
  fileIo.open = (file, mode) => {
    if (file === 'old.mp4') {
      return new Promise(resolve => { finishOpen = () => resolve(open(file, mode)); });
    }
    if (file === 'gone.jpg') return Promise.reject(new Error('读取失败'));
    return open(file, mode);
  };
  const first = output.prepare(['old.mp4'], true, context);
  expire(30000);
  await assert.rejects(first, /超时/);
  await assert.rejects(output.prepare(['good.jpg', 'gone.jpg'], true, context), /读取失败/);
  const retry = await output.prepare(['new.jpg'], true, context);
  finishOpen();
  await new Promise(setImmediate);
  assert.deepEqual([...opened.values()], ['new.jpg']);
  await output.discard(retry);
  assert.equal(opened.size, 0);
});

test('编辑稿已删除时继续从已打开的描述符复制，保持编辑稿身份', async () => {
  const { output, context, fileIo, calls } = picker();
  const [selection] = await output.prepare(['/cache/edit.jpg'], true, context);
  selection.sourceName = undefined;
  selection.sourceSize = undefined;
  const open = fileIo.open;
  fileIo.open = (file, mode) => {
    assert.notEqual(file, '/cache/edit.jpg');
    assert.notEqual(mode, 0);
    return open(file, mode);
  };
  await output.finishMedia(selection);
  assert.deepEqual(calls, ['打开来源', '打开目标', '复制']);
  assert.equal(selection.isOriginal, false);
});

test('复制或封面失败释放文件，超时任务的描述符和副本在迟到后回收', async () => {
  const { output, helper, context, fileIo, removed, opened, expire } = picker();
  const copy = fileIo.copyFile;
  const [bad] = await output.prepare(['bad.jpg'], true, context);
  fileIo.copyFile = async () => { throw new Error('空间不足'); };
  await assert.rejects(output.finishMedia(bad), /复制失败/);
  assert.ok(removed.some(file => file.endsWith('_bad.jpg')));
  assert.equal(opened.size, 0);
  fileIo.copyFile = copy;

  const [video, slow] = await output.prepare(['bad.mp4', 'slow.jpg'], true, context);
  helper.completeVideoMetadata = async () => { throw new Error('封面失败'); };
  await assert.rejects(output.finishMedia(video), /封面失败/);
  assert.ok(removed.some(file => file.endsWith('_bad.mp4')));

  let finishCopy;
  fileIo.copyFile = async () => new Promise(resolve => { finishCopy = resolve; });
  const expired = output.finishMedia(slow);
  await new Promise(setImmediate);
  expire(90000);
  await assert.rejects(expired, /超时/);
  assert.equal(opened.size, 2);
  finishCopy();
  await new Promise(setImmediate);
  assert.equal(opened.size, 0);
  assert.ok(removed.some(file => file.endsWith('_slow.jpg')));
});

test('相册关闭后先回传确认再复制，失败项结束后继续其余选项', async () => {
  const { output, helper, context, calls, load } = picker();
  // 跳过 Node 无法解释的 ArkUI 布局，直接运行原生弹层退出与事件交付逻辑。
  const { default: AlbumPicker } = load('AlbumPicker', source => source.replace(
    /@Builder\nfunction buildAlbumPicker[\s\S]*?(?=interface AlbumPickerSession)/, '',
  ));
  const bridge = Object.create(AlbumPicker.prototype);
  const emitted = [];
  bridge.mediaIdCounter = 0;
  bridge.eventSink = { success: event => { calls.push(event.type); emitted.push(event); } };
  helper.completeVideoMetadata = async () => { throw new Error('封面失败'); };
  const selection = await output.prepare(['bad.mp4', 'good.jpg'], true, context);
  const session = {
    id: 'selected',
    selection,
    includeSourceMetadata: true,
    content: { dispose: () => { calls.push('关闭相册'); } },
    restoreSystemBars: async () => {},
  };
  bridge.activePicker = session;
  await bridge.finishPicker(session);

  assert.deepEqual(calls.slice(2), [
    '关闭相册', 'onPickConfirm', '打开目标', '复制', 'onMediaProcessing',
    '打开目标', '复制', 'onMediaProcessing', 'onMediaProcessed',
  ]);
  const [video, image] = emitted[0].pickedAlbumMedias;
  assert.equal(video.mediaPath, '');
  assert.equal(video.sourceFileSize, 256 * 1024 * 1024);
  assert.equal(image.mediaPath, '');
  assert.equal(emitted[1].data.id, video.id);
  assert.equal(emitted[1].data.mediaPath, '');
  assert.equal(emitted[1].error, true);
  assert.equal(emitted[2].data.id, image.id);
  assert.ok(emitted[2].data.mediaPath.endsWith('_good.jpg'));
  assert.equal(emitted[2].error, false);
});

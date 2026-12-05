const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const ts = require('typescript');

test('鸿蒙手机文件先返回完整元数据，确认时复制，磁盘写满后可重试', async () => {
  const limit = 10 * 1024 ** 3;
  const uri = 'file://docs/archive.zip';
  let selection = [uri];
  let sourceSize = limit;
  let destinationSize;
  let diskFull = false;
  let copies = 0;
  const handles = new Set();
  const cached = new Set();

  // 仅模拟系统选择器和文件描述符，直接运行工程内的 ArkTS 流程。
  const fileSystem = {
    OpenMode: { READ_ONLY: 0, CREATE: 1, WRITE_ONLY: 2, TRUNC: 4 },
    access: async () => true,
    open: async (filePath, mode) => {
      const fd = mode === 0 ? 1 : 2;
      handles.add(fd);
      if (fd === 2) cached.add(filePath);
      return { fd };
    },
    close: async ({ fd }) => handles.delete(fd),
    stat: async fd => ({ size: fd === 1 ? sourceSize : destinationSize }),
    copyFile: async () => {
      copies++;
      if (diskFull) throw Error('ENOSPC');
      destinationSize = sourceSize;
    },
    unlink: async filePath => cached.delete(filePath),
  };
  const modules = {
    '@ohos.file.fs': { default: fileSystem },
    '@ohos.file.picker': { default: { DocumentViewPicker: class {
      async select() { return selection; }
    } } },
  };
  const source = fs.readFileSync(path.join(__dirname,
    '../ohos/src/main/ets/filepicker/FilePickerHelper.ets'), 'utf8');
  const js = ts.transpile(source, { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 });
  const exports = {};
  vm.runInNewContext(js, { exports, require: name => modules[name], console });
  const picker = exports.default;

  for (sourceSize of [limit - 1, limit, limit + 1]) {
    const [file] = await picker.pickFiles(10, '/cache', true);
    assert.equal(file.filePath, uri);
    assert.equal(file.fileName, 'archive.zip');
    assert.equal(file.fileSize, sourceSize);
    assert.equal(handles.size, 0);
  }
  assert.equal(copies, 0);
  assert.equal(cached.size, 0);

  // 首次准备失败不能留下半份文件或占用描述符；重试仍使用原授权。
  sourceSize = limit;
  diskFull = true;
  await assert.rejects(picker.copyPickedDocument(uri, '/cache'));
  assert.equal(cached.size, 0);
  assert.equal(handles.size, 0);
  diskFull = false;
  assert.ok(cached.has(await picker.copyPickedDocument(uri, '/cache')));
  assert.equal(destinationSize, limit);
  assert.equal(handles.size, 0);
  selection = [];
  assert.equal((await picker.pickFiles(10, '/cache', true)).length, 0);
  assert.equal(copies, 2);
});

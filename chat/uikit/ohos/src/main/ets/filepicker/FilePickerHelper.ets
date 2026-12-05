import { BusinessError } from '@kit.BasicServicesKit';
import fs from '@ohos.file.fs';
import picker from '@ohos.file.picker';

/**
 * 系统文档选择结果。延迟复制时路径是授权 URI，不能直接交给 IM SDK。
 */

export interface PickerResult {
  filePath: string;
  fileName: string;
  fileSize: number;
  extension: string;
}

/** 为鸿蒙文档选择页读取元数据，并为需要本地路径的发送流程创建沙盒副本。 */
export default class FilePickerHelper {
  private static readonly TAG = 'ChatUiKit.FilePickerHelper';
  private static readonly DEFAULT_MAX_COUNT = 9;
  private static readonly SANDBOX_SUBDIR = 'file_picker';

  /** 独立选择页先展示元数据；其他入口仍在返回时取得可读副本。 */
  static async pickFiles(maxCount: number, cacheDir: string | null, deferSandboxCopy: boolean): Promise<PickerResult[]> {
    const max = maxCount > 0 ? maxCount : FilePickerHelper.DEFAULT_MAX_COUNT;
    try {
      const documentPicker = new picker.DocumentViewPicker();
      const options: picker.DocumentSelectOptions = { maxSelectNumber: max };
      const uris = await documentPicker.select(options);
      if (!uris || uris.length === 0) {
        return [];
      }

      // 展示列表只需要文件名和字节数；取消、取消勾选和超限拒绝均无需复制内容。
      if (deferSandboxCopy) {
        const entries: PickerResult[] = [];
        for (const uri of uris) {
          const name = FilePickerHelper.getFileNameFromPath(uri);
          const file = await fs.open(uri, fs.OpenMode.READ_ONLY);
          try {
            const stat = await fs.stat(file.fd);
            entries.push({ filePath: uri, fileName: name, fileSize: stat.size,
              extension: FilePickerHelper.getFileExtension(name) });
          } finally {
            await fs.close(file);
          }
        }
        return entries;
      }

      const sandboxDir = await FilePickerHelper.ensureSandboxDir(cacheDir);
      if (sandboxDir === null) {
        console.error(`${FilePickerHelper.TAG} no cacheDir available, aborting`);
        return [];
      }

      const results: PickerResult[] = [];
      // 保留完整选择结果，由Dart统一拒绝超量，不能静默丢弃后续文件。
      for (const uri of uris) {
        const fileName = FilePickerHelper.getFileNameFromPath(uri);
        const extension = FilePickerHelper.getFileExtension(fileName);

        const sandboxPath = await FilePickerHelper.copyToSandbox(uri, sandboxDir, fileName);
        if (sandboxPath === null) {
          console.warn(`${FilePickerHelper.TAG} skip file: copy failed for ${uri}`);
          continue;
        }

        let size = 0;
        try {
          const stat = await fs.stat(sandboxPath);
          size = stat.size;
        } catch (statErr) {
          console.warn(`${FilePickerHelper.TAG} stat failed for ${sandboxPath}`,
            (statErr as BusinessError).message);
        }
        results.push({
          filePath: sandboxPath,
          fileName: fileName,
          fileSize: size,
          extension: extension,
        });
      }
      return results;
    } catch (e) {
      const err = e as BusinessError;
      console.error(`${FilePickerHelper.TAG} pickFiles failed code=${err.code}, msg=${err.message}`);
      if (deferSandboxCopy) {
        throw new Error(err.message);
      }
      return [];
    }
  }

  /** 发送前凭系统选择器授予的只读权限复制文档，返回 SDK 可访问的绝对路径。 */
  static async copyPickedDocument(uri: string, cacheDir: string | null): Promise<string> {
    const sandbox = await FilePickerHelper.ensureSandboxDir(cacheDir);
    if (sandbox === null) {
      throw new Error('文件缓存目录不可用');
    }
    const path = await FilePickerHelper.copyToSandbox(uri, sandbox, FilePickerHelper.getFileNameFromPath(uri));
    if (path === null) {
      throw new Error('无法读取文档或写入缓存');
    }
    return path;
  }

  /** 确保 ${cacheDir}/file_picker 存在,返回子目录绝对路径。 */
  private static async ensureSandboxDir(cacheDir: string | null): Promise<string | null> {
    if (cacheDir === null || cacheDir.length === 0) {
      return null;
    }
    const subDir = `${cacheDir}/${FilePickerHelper.SANDBOX_SUBDIR}`;
    try {
      const exists = await fs.access(subDir);
      if (!exists) {
        await fs.mkdir(subDir, true);
      }
      return subDir;
    } catch (e) {
      console.error(`${FilePickerHelper.TAG} ensureSandboxDir failed ${subDir}`,
        (e as BusinessError).message);
      return null;
    }
  }

  /**
   * 把 SAF URI 内容拷贝到沙盒。用 fd 方式,兼容 file://docs/... URI:
   *   1. fs.open(srcUri, READ_ONLY) 借当前 ArkTS 授权拿到 fd
   *   2. fs.open(dstPath, CREATE|WRITE_ONLY|TRUNC) 拿目标 fd
   *   3. fs.copyFile(srcFd, dstFd) 走 fd → fd 拷贝
   * 目标文件名前缀 timestamp+rand,避免同 App 多次选中同名文件冲突。
   */
  private static async copyToSandbox(
    srcUri: string,
    sandboxDir: string,
    fileName: string,
  ): Promise<string | null> {
    const suffix = `${Date.now()}_${Math.floor(Math.random() * 1e6)}`;
    const dstPath = `${sandboxDir}/${suffix}_${fileName}`;
    let srcFile: fs.File | null = null;
    let dstFile: fs.File | null = null;
    try {
      srcFile = await fs.open(srcUri, fs.OpenMode.READ_ONLY);
      dstFile = await fs.open(
        dstPath,
        fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC,
      );
      await fs.copyFile(srcFile.fd, dstFile.fd);
      // 只有完整副本才能交给 SDK；截断文件和磁盘写满都走同一清理路径。
      if ((await fs.stat(dstFile.fd)).size !== (await fs.stat(srcFile.fd)).size) {
        throw new Error('文件复制不完整');
      }
      return dstPath;
    } catch (e) {
      console.error(`${FilePickerHelper.TAG} copyToSandbox failed src=${srcUri}`,
        (e as BusinessError).message);
      if (dstFile !== null) {
        await fs.unlink(dstPath);
      }
      return null;
    } finally {
      if (srcFile !== null) {
        try {
          await fs.close(srcFile);
        } catch (closeErr) {
          console.warn(`${FilePickerHelper.TAG} close(src) failed`,
            (closeErr as BusinessError).message);
        }
      }
      if (dstFile !== null) {
        try {
          await fs.close(dstFile);
        } catch (closeErr) {
          console.warn(`${FilePickerHelper.TAG} close(dst) failed`,
            (closeErr as BusinessError).message);
        }
      }
    }
  }

  private static getFileNameFromPath(filePath: string): string {
    const idx = filePath.lastIndexOf('/');
    const segment = idx >= 0 ? filePath.substring(idx + 1) : filePath;
    try {
      // 文档 URI 的末段可能编码了中文；解码后仍须是单个安全路径段。
      const name = decodeURIComponent(segment);
      return name === '.' || name === '..' || /[\/\\\x00-\x1f]/.test(name) ? segment : name;
    } catch (_) {
      return segment;
    }
  }

  private static getFileExtension(fileName: string): string {
    const idx = fileName.lastIndexOf('.');
    if (idx > 0 && idx < fileName.length - 1) {
      return fileName.substring(idx + 1).toLowerCase();
    }
    return '';
  }
}

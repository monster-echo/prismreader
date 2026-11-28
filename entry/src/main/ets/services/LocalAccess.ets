import { fileShare } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

/** 一次性提交太多 uri 会拖慢系统侧授权，分批走。 */
const CHUNK: number = 50;

/**
 * 本机书籍 / 文件夹的访问授权。
 *
 * 用户在系统文件选择器里选中的文件与目录，授权是临时的；persistPermission 把它固化下来，
 * 之后每次启动都要 activatePermission 重新激活，否则重启后文件夹书库全部打不开。
 */
export class LocalAccess {
  private static policies(uris: string[]): fileShare.PolicyInfo[] {
    const list: fileShare.PolicyInfo[] = [];
    for (let i = 0; i < uris.length; i++) {
      const info: fileShare.PolicyInfo = { uri: uris[i], operationMode: fileShare.OperationMode.READ_MODE };
      list.push(info);
    }
    return list;
  }

  /** 首次导入 / 授权文件夹时调用：把这次选择换来的临时授权固化下来。 */
  static async persist(uris: string[]): Promise<void> {
    if (uris.length === 0) return;
    for (let start = 0; start < uris.length; start += CHUNK) {
      const slice: string[] = uris.slice(start, start + CHUNK);
      try {
        await fileShare.persistPermission(LocalAccess.policies(slice));
      } catch (e) {
        hilog.warn(0x0001, 'PrismLocalAccess', 'persist failed: %{public}s', JSON.stringify(e));
      }
    }
  }

  /** 每次启动都要调用：把已固化的授权重新激活，否则访问会被系统拒绝。 */
  static async activate(uris: string[]): Promise<void> {
    if (uris.length === 0) return;
    for (let start = 0; start < uris.length; start += CHUNK) {
      const slice: string[] = uris.slice(start, start + CHUNK);
      try {
        await fileShare.activatePermission(LocalAccess.policies(slice));
      } catch (e) {
        hilog.debug(0x0001, 'PrismLocalAccess', 'activate skipped: %{public}s', JSON.stringify(e));
      }
    }
  }
}

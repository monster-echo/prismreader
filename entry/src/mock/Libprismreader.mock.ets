/** 预览 / 单测用的 native 桩：不触达真实文件系统。 */
export function listDirectoryFd(_fd: number): string[] | null {
  return null;
}

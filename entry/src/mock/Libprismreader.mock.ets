/** 预览 / 单测用的 native 桩：不触达真实文件系统与 GL Surface。 */
export function listDirectoryFd(_fd: number): string[] | null {
  return null;
}

export function uploadPageCurl(
  _left: ArrayBuffer,
  _right: ArrayBuffer,
  _front: ArrayBuffer,
  _back: ArrayBuffer,
  _width: number,
  _height: number,
  _stride?: number,
  _singlePage?: boolean,
  _darkMode?: boolean,
  _isBgra?: boolean,
  _paperR?: number,
  _paperG?: number,
  _paperB?: number,
  _topPadFrac?: number,
  _botPadFrac?: number
): boolean {
  return false;
}

export function setCurlState(_progress: number, _settleWave: number, _backward: boolean, _touchYNorm?: number): void {}
export function setCurlProgress(_progress: number): void {}
export function releasePageCurl(): void {}
export function setCurlBackward(_backward: boolean): void {}

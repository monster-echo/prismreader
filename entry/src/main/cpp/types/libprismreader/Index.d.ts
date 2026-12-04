/** 通过已打开的目录 fd 列举直接子项名称；非目录 / 无法枚举时返回 null。 */
export const listDirectoryFd: (fd: number) => string[] | null;

export const uploadPageCurl: (
  left: ArrayBuffer,
  right: ArrayBuffer,
  front: ArrayBuffer,
  back: ArrayBuffer,
  width: number,
  height: number,
  stride?: number,
  singlePage?: boolean,
  darkMode?: boolean,
  isBgra?: boolean,
  paperR?: number,
  paperG?: number,
  paperB?: number,
  topPadFrac?: number,
  botPadFrac?: number
) => boolean;
export const setCurlState: (progress: number, settleWave: number, backward: boolean, touchYNorm?: number) => void;
export const setCurlProgress: (progress: number) => void;
export const releasePageCurl: () => void;
export const setCurlBackward: (backward: boolean) => void;

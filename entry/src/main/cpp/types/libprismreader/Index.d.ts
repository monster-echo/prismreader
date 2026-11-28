/** 通过已打开的目录 fd 列举直接子项名称；非目录 / 无法枚举时返回 null。 */
export const listDirectoryFd: (fd: number) => string[] | null;

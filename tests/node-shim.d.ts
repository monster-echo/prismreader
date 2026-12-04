/** 单测里只用到 node 的几个内置模块；仓库不装 @types/node，这里给最小声明。 */
declare const require: (id: string) => any;
declare const process: { argv: string[]; cwd(): string; exit(code: number): void; exitCode?: number };

interface TestBuffer {
  length: number;
  readUInt32LE(offset: number): number;
  readUInt16LE(offset: number): number;
  toString(encoding: string, start?: number, end?: number): string;
  subarray(start: number, end: number): TestBuffer;
}
declare type Buffer = TestBuffer;

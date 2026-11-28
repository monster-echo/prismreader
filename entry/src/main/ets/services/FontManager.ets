import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { drawing, text } from '@kit.ArkGraphics2D';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CustomFont } from '../book/Model';

const TAG = 'PrismFont';

/** 可选字体：系统默认 / 随系统附带的字体族 / 用户导入的字体文件（Pro）。 */
export interface FontOption {
  /** 内置字体用族名；自定义字体用 custom:<id> */
  id: string;
  name: string;
  /** 是否 Pro 专属 */
  pro: boolean;
}

/** 系统自带、适合中文阅读的字体族候选；实际是否可用在运行时核对。 */
const BUILTIN_CANDIDATES: FontOption[] = [
  { id: '', name: '系统默认', pro: false },
  { id: 'HarmonyOS Sans SC', name: '鸿蒙黑体', pro: false },
  { id: 'HarmonyOS Sans TC', name: '鸿蒙黑体（繁）', pro: false },
  { id: 'HarmonyOS Sans Condensed', name: '鸿蒙窄体', pro: false },
  { id: 'Noto Serif', name: 'Noto Serif', pro: false }
];

export class FontManager {
  private static typefaces: Map<string, drawing.Typeface> = new Map();

  /** 这台设备上真实存在的内置字体。 */
  static async builtinOptions(): Promise<FontOption[]> {
    let names: string[] = [];
    try {
      names = await text.getSystemFontFullNamesByType(text.SystemFontType.ALL);
    } catch (e) {
      hilog.warn(0x0001, TAG, 'font list failed: %{public}s', e instanceof Error ? e.message : JSON.stringify(e));
      names = [];
    }
    const out: FontOption[] = [];
    for (let i = 0; i < BUILTIN_CANDIDATES.length; i++) {
      const opt = BUILTIN_CANDIDATES[i];
      if (!opt.id) {
        out.push(opt);
        continue;
      }
      for (let k = 0; k < names.length; k++) {
        if (names[k] === opt.id || names[k].indexOf(opt.id + ' ') === 0) {
          out.push(opt);
          break;
        }
      }
    }
    return out;
  }

  static customOptions(fonts: CustomFont[]): FontOption[] {
    const out: FontOption[] = [];
    for (let i = 0; i < fonts.length; i++) {
      const opt: FontOption = { id: `custom:${fonts[i].id}`, name: fonts[i].displayName, pro: false };
      out.push(opt);
    }
    return out;
  }

  /** 设置里存的字体 id → 自定义字体记录；内置字体返回 null。 */
  static customById(fonts: CustomFont[], id: string): CustomFont | null {
    if (id.indexOf('custom:') !== 0) return null;
    const want = id.substring(7);
    for (let i = 0; i < fonts.length; i++) {
      if (fonts[i].id === want) return fonts[i];
    }
    return null;
  }

  /** 加载字体文件对应的 Typeface（按路径缓存）。 */
  static typefaceOf(path: string): drawing.Typeface | null {
    const hit = FontManager.typefaces.get(path);
    if (hit) return hit;
    try {
      if (!fs.accessSync(path)) return null;
      const tf = drawing.Typeface.makeFromFile(path);
      if (tf) {
        FontManager.typefaces.set(path, tf);
      }
      return tf;
    } catch (e) {
      hilog.warn(0x0001, TAG, 'makeFromFile failed: %{public}s', e instanceof Error ? e.message : JSON.stringify(e));
      return null;
    }
  }

  static isCustom(id: string): boolean {
    return id.indexOf('custom:') === 0;
  }

  /** 系统文件选择器导入一个 TTF / OTF（Pro）。取消或不是可用字体返回 null。 */
  static async importPicked(ctx: common.UIAbilityContext): Promise<CustomFont | null> {
    let uris: string[] = [];
    try {
      const docPicker = new picker.DocumentViewPicker(ctx);
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      options.fileSuffixFilters = ['字体文件|.ttf,.otf'];
      uris = await docPicker.select(options);
    } catch (e) {
      hilog.info(0x0001, TAG, 'font picker closed: %{public}s', JSON.stringify(e));
      return null;
    }
    if (!uris || uris.length === 0) return null;
    const uri = uris[0];
    let name = uri;
    try {
      name = decodeURIComponent(uri);
    } catch (_e) {
      name = uri;
    }
    const slash = name.lastIndexOf('/');
    const fileName = slash >= 0 ? name.substring(slash + 1) : name;
    const dot = fileName.lastIndexOf('.');
    const ext = dot >= 0 ? fileName.substring(dot + 1).toLowerCase() : '';
    if (ext !== 'ttf' && ext !== 'otf') return null;
    const dir = `${ctx.filesDir}/fonts`;
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (_e) {
      // ignore
    }
    const id = `f_${Date.now()}`;
    const path = `${dir}/${id}.${ext}`;
    try {
      const src = await fs.open(uri, fs.OpenMode.READ_ONLY);
      const dst = await fs.open(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        const buffer = new ArrayBuffer(1024 * 1024);
        while (true) {
          const n = await fs.read(src.fd, buffer);
          if (n <= 0) break;
          await fs.write(dst.fd, buffer, { length: n });
        }
      } finally {
        fs.closeSync(src.fd);
        fs.closeSync(dst.fd);
      }
      const tf = FontManager.typefaceOf(path);
      if (!tf) {
        fs.unlinkSync(path);
        return null;
      }
      const font: CustomFont = {
        id: id,
        displayName: (dot >= 0 ? fileName.substring(0, dot) : fileName).replace(/[_]+/g, ' '),
        family: tf.getFamilyName(),
        path: path
      };
      return font;
    } catch (e) {
      hilog.warn(0x0001, TAG, 'import font failed: %{public}s', e instanceof Error ? e.message : JSON.stringify(e));
      try {
        if (fs.accessSync(path)) {
          fs.unlinkSync(path);
        }
      } catch (_e2) {
        // ignore
      }
      return null;
    }
  }

  static deleteCustom(font: CustomFont): void {
    FontManager.typefaces.delete(font.path);
    try {
      if (font.path && fs.accessSync(font.path)) {
        fs.unlinkSync(font.path);
      }
    } catch (_e) {
      // ignore
    }
  }
}

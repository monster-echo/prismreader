import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { buildVariantDict, VariantDict, VariantMode } from '../book/Variant';

const TAG = 'PrismVariant';

interface RawVariantDict {
  chars: Record<string, string>;
  phrases: Record<string, string>;
}

/**
 * 繁简字表：随包放在 rawfile/dict（OpenCC 数据，等长映射）。
 * 按需加载并缓存，切换方向时只读一次 60–280KB 的 JSON。
 */
export class VariantService {
  private static context: common.UIAbilityContext | null = null;
  private static cache: Map<string, VariantDict> = new Map();

  static init(context: common.UIAbilityContext): void {
    VariantService.context = context;
  }

  static dictFor(mode: VariantMode): VariantDict | null {
    if (mode === 'off') {
      return null;
    }
    const ctx = VariantService.context;
    if (!ctx) {
      return null;
    }
    const cached = VariantService.cache.get(mode);
    if (cached) {
      return cached;
    }
    const name = mode === 't2s' ? 'dict/variant-t2s.json' : 'dict/variant-s2t.json';
    try {
      const raw: Uint8Array = ctx.resourceManager.getRawFileContentSync(name);
      const text: string = util.TextDecoder.create('utf-8').decodeToString(raw);
      const parsed = JSON.parse(text) as RawVariantDict;
      const dict = buildVariantDict(parsed.chars, parsed.phrases);
      VariantService.cache.set(mode, dict);
      return dict;
    } catch (e) {
      hilog.warn(0x0001, TAG, 'load %{public}s failed: %{public}s', name, JSON.stringify(e));
      return null;
    }
  }
}

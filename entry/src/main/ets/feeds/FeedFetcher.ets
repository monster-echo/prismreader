/**
 * 订阅抓取。只负责 HTTP：条件请求、超时、大小上限、错误归一化。
 * 解析在 FeedParser，落库在 FeedStore。
 */
import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG = 'PrismFeedFetch';
const UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
/** 源最大 8MB；文章页最大 6MB。超过的源本身就不正常。 */
const MAX_FEED_BYTES = 8 * 1024 * 1024;
const MAX_PAGE_BYTES = 6 * 1024 * 1024;
const MAX_IMAGE_BYTES = 8 * 1024 * 1024;

export interface FeedFetchResult {
  ok: boolean;
  notModified: boolean;
  status: number;
  body: string;
  contentType: string;
  etag: string;
  lastModified: string;
  error: string;
}

function headerOf(resp: http.HttpResponse): Record<string, string> {
  try {
    return resp.header as Record<string, string>;
  } catch (_e) {
    return {};
  }
}

function headerValue(h: Record<string, string>, name: string): string {
  const lower = name.toLowerCase();
  const keys = Object.keys(h);
  for (let i = 0; i < keys.length; i++) {
    if (keys[i].toLowerCase() === lower) return h[keys[i]] || '';
  }
  return '';
}

function errText(e: Object): string {
  if (e instanceof Error) return e.message;
  const be = e as BusinessError;
  return be && be.message ? be.message : JSON.stringify(e);
}

export class FeedFetcher {
  static async fetchText(url: string, etag: string, lastModified: string,
    accept: string = 'application/rss+xml, application/atom+xml, application/feed+json, application/json, text/xml, text/html;q=0.9, */*;q=0.8'): Promise<FeedFetchResult> {
    const out: FeedFetchResult = {
      ok: false, notModified: false, status: 0, body: '', contentType: '', etag: '', lastModified: '', error: ''
    };
    const req = http.createHttp();
    try {
      const header: Record<string, string> = {
        'User-Agent': UA,
        'Accept': accept,
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.6'
      };
      if (etag) header['If-None-Match'] = etag;
      if (lastModified) header['If-Modified-Since'] = lastModified;
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        header: header,
        connectTimeout: 15000,
        readTimeout: 20000,
        expectDataType: http.HttpDataType.STRING,
        maxLimit: MAX_FEED_BYTES,
        usingCache: false
      });
      out.status = resp.responseCode;
      const h = headerOf(resp);
      out.contentType = headerValue(h, 'content-type');
      out.etag = headerValue(h, 'etag');
      out.lastModified = headerValue(h, 'last-modified');
      if (resp.responseCode === 304) {
        out.ok = true;
        out.notModified = true;
        return out;
      }
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        out.error = `服务器返回 ${resp.responseCode}`;
        return out;
      }
      out.body = typeof resp.result === 'string' ? resp.result : '';
      out.ok = out.body.length > 0;
      if (!out.ok) out.error = '响应为空';
      return out;
    } catch (e) {
      out.error = FeedFetcher.friendly(errText(e));
      hilog.warn(0x0001, TAG, 'fetch failed %{public}s: %{public}s', url, out.error);
      return out;
    } finally {
      req.destroy();
    }
  }

  /** 文章页：比源更宽松的 Accept，返回原始 HTML。 */
  static async fetchPage(url: string): Promise<FeedFetchResult> {
    return FeedFetcher.fetchText(url, '', '', 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8');
  }

  static async fetchBytes(url: string, referer: string = ''): Promise<ArrayBuffer | null> {
    const req = http.createHttp();
    try {
      const header: Record<string, string> = {
        'User-Agent': UA,
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8'
      };
      if (referer) header['Referer'] = referer;
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        header: header,
        connectTimeout: 15000,
        readTimeout: 25000,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        maxLimit: MAX_IMAGE_BYTES,
        usingCache: false
      });
      if (resp.responseCode < 200 || resp.responseCode >= 300) return null;
      return resp.result instanceof ArrayBuffer ? resp.result as ArrayBuffer : null;
    } catch (e) {
      hilog.warn(0x0001, TAG, 'image failed %{public}s: %{public}s', url, errText(e));
      return null;
    } finally {
      req.destroy();
    }
  }

  private static friendly(msg: string): string {
    if (msg.indexOf('2300028') >= 0) return '连接超时，请检查网络或订阅地址';
    if (msg.indexOf('2300007') >= 0) return '域名无法解析';
    if (msg.indexOf('2300060') >= 0) return '证书校验失败';
    if (msg.indexOf('2300035') >= 0) return '响应超过大小上限';
    if (msg.indexOf('2300036') >= 0) return '响应读取失败';
    return msg || '网络请求失败';
  }
}

import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { connection, socket } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { parseHttpRequestHeader, sanitizeUploadFilename } from '../book/SyncProtocol';
import { BookFiles, BookImporter } from './BookImporter';
import { AppStore } from './AppStore';

const TAG = 'PrismWifi';

const UPLOAD_HTML = `<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>棱镜阅读器 · Wi-Fi 传书</title>
<style>
body{font-family:-apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif;background:#f5f4f0;color:#1f2328;margin:0;padding:24px;}
.card{max-width:520px;margin:24px auto;background:#fff;border-radius:16px;padding:24px;box-shadow:0 8px 28px rgba(0,0,0,.07);}
h1{font-size:20px;margin:0 0 6px;} p{font-size:13px;color:#656d76;margin:0 0 18px;}
.drop{border:2px dashed #c8cfd8;border-radius:12px;padding:34px 16px;text-align:center;cursor:pointer;background:#faf9f6;}
.drop.over{border-color:#2563eb;background:#eff6ff;}
input[type=file]{display:none;}
.btn{display:inline-block;margin-top:10px;padding:9px 18px;border-radius:8px;background:#2563eb;color:#fff;font-size:14px;border:0;cursor:pointer;}
.log{margin-top:16px;font-size:13px;line-height:1.7;white-space:pre-wrap;color:#1f2328;}
</style></head><body><div class="card">
<h1>棱镜阅读器 · 局域网传书</h1>
<p>支持 EPUB / TXT / PDF / Markdown / CBZ / MOBI，可一次选多个文件。</p>
<label class="drop" id="drop">把电子书拖到这里，或点击选择文件
<input type="file" id="picker" multiple accept=".epub,.txt,.pdf,.md,.markdown,.cbz,.mobi">
<div><span class="btn">选择文件上传</span></div></label>
<div class="log" id="log"></div></div>
<script>
const log=document.getElementById('log'),picker=document.getElementById('picker'),drop=document.getElementById('drop');
async function send(files){
  for(const f of files){
    log.textContent+='正在上传 '+f.name+' ...\\n';
    try{
      const r=await fetch('/upload?name='+encodeURIComponent(f.name),{method:'POST',body:f});
      const j=await r.json();
      log.textContent+=(j.ok?'✅ ':'❌ ')+f.name+'：'+j.message+'\\n';
    }catch(e){log.textContent+='❌ '+f.name+' 上传失败\\n';}
  }
}
picker.onchange=e=>send(e.target.files);
drop.ondragover=e=>{e.preventDefault();drop.classList.add('over');};
drop.ondragleave=()=>drop.classList.remove('over');
drop.ondrop=e=>{e.preventDefault();drop.classList.remove('over');send(e.dataTransfer.files);};
</script></body></html>`;

/**
 * 局域网 Wi-Fi 传书轻量 HTTP 服务：基于系统 TCPSocketServer 监听本地端口，
 * 提供网页拖拽上传入口并将接收到的电子书直接写入沙盒后导入书架。
 */
@ObservedV2
export class WifiTransfer {
  private static instance: WifiTransfer | null = null;

  @Trace running: boolean = false;
  @Trace url: string = '';
  @Trace receivedCount: number = 0;
  @Trace lastBook: string = '';
  @Trace error: string = '';

  private server: socket.TCPSocketServer | null = null;
  private encoder: util.TextEncoder = util.TextEncoder.create('utf-8');

  static getInstance(): WifiTransfer {
    if (!WifiTransfer.instance) {
      WifiTransfer.instance = new WifiTransfer();
    }
    return WifiTransfer.instance;
  }

  localLanIp(): string {
    try {
      const net = connection.getDefaultNetSync();
      const props = connection.getConnectionPropertiesSync(net);
      const addrs = props.linkAddresses || [];
      for (let i = 0; i < addrs.length; i++) {
        const ip = addrs[i].address ? addrs[i].address.address : '';
        if (ip && ip.indexOf(':') < 0 && ip !== '127.0.0.1') {
          return ip;
        }
      }
    } catch (_e) {
      // ignore
    }
    return '127.0.0.1';
  }

  async start(ctx: common.UIAbilityContext, store: AppStore): Promise<void> {
    if (this.running) return;
    this.error = '';
    this.receivedCount = 0;
    this.lastBook = '';
    const srv = socket.constructTCPSocketServerInstance();
    this.server = srv;
    try {
      try {
        await srv.listen({ address: '0.0.0.0', port: 18080, family: 1 });
      } catch (_e) {
        await srv.listen({ address: '0.0.0.0', port: 0, family: 1 });
      }
      const bound = await srv.getLocalAddress();
      const ip = this.localLanIp();
      const port = bound.port || 18080;
      this.url = `http://${ip}:${port}`;
      this.running = true;
      srv.on('connect', (conn: socket.TCPSocketConnection): void => {
        this.handleClient(conn, ctx, store);
      });
    } catch (e) {
      this.error = e instanceof Error ? e.message : '无法启动本地传书服务';
      hilog.warn(0x0001, TAG, 'start failed: %{public}s', this.error);
      this.running = false;
    }
  }

  async stop(): Promise<void> {
    this.running = false;
    if (this.server) {
      const s = this.server;
      this.server = null;
      try {
        s.off('connect');
        await s.close();
      } catch (_e) {
        // ignore
      }
    }
  }

  private handleClient(conn: socket.TCPSocketConnection, ctx: common.UIAbilityContext, store: AppStore): void {
    let headerParsed = false;
    let method = 'GET';
    let path = '/';
    let fileName = '';
    let contentLength = 0;
    let receivedBody = 0;
    let headerBuf: number[] = [];
    let outFd: number = -1;
    let tmpPath = '';
    let finished = false;

    const closeConn = (): void => {
      try {
        conn.off('message');
        conn.close().catch((): void => {});
      } catch (_e) {
        // ignore
      }
    };

    const reply = (status: string, contentType: string, bodyText: string): void => {
      if (finished) return;
      finished = true;
      const bodyBytes = this.encoder.encodeInto(bodyText);
      const head =
        `HTTP/1.1 ${status}\r\n` +
        `Content-Type: ${contentType}\r\n` +
        `Content-Length: ${bodyBytes.byteLength}\r\n` +
        'Connection: close\r\n\r\n';
      const headBytes = this.encoder.encodeInto(head);
      const packet = new Uint8Array(headBytes.byteLength + bodyBytes.byteLength);
      packet.set(headBytes, 0);
      packet.set(bodyBytes, headBytes.byteLength);
      conn.send({ data: packet.buffer }).then((): void => closeConn()).catch((): void => closeConn());
    };

    const finishUpload = async (): Promise<void> => {
      if (outFd >= 0) {
        try { fs.closeSync(outFd); } catch (_e) {}
        outFd = -1;
      }
      if (!fileName || !BookImporter.formatOf(fileName)) {
        BookFiles.unlink(tmpPath);
        reply('400 Bad Request', 'application/json; charset=utf-8',
          JSON.stringify({ ok: false, message: '不支持的格式' }));
        return;
      }
      const outcome = await BookImporter.importOne(ctx, store, tmpPath, false);
      BookFiles.unlink(tmpPath);
      if (outcome === 'added' || outcome === 'relinked') {
        this.receivedCount++;
        this.lastBook = fileName;
        reply('200 OK', 'application/json; charset=utf-8',
          JSON.stringify({ ok: true, message: '已加入书架' }));
      } else if (outcome === 'skipped') {
        reply('200 OK', 'application/json; charset=utf-8',
          JSON.stringify({ ok: true, message: '这本书已经在书架里了' }));
      } else {
        reply('500 Internal Server Error', 'application/json; charset=utf-8',
          JSON.stringify({ ok: false, message: '导入失败，请确认文件未损坏' }));
      }
    };

    conn.on('message', (info: socket.SocketMessageInfo): void => {
      if (finished) return;
      const chunk = new Uint8Array(info.message);
      if (!headerParsed) {
        for (let i = 0; i < chunk.length; i++) headerBuf.push(chunk[i]);
        const arr = new Uint8Array(headerBuf);
        const hdr = parseHttpRequestHeader(arr);
        if (!hdr) {
          if (headerBuf.length > 16384) {
            reply('400 Bad Request', 'text/plain; charset=utf-8', 'Header too large');
          }
          return;
        }
        headerParsed = true;
        method = hdr.method;
        path = hdr.path;
        fileName = sanitizeUploadFilename(hdr.queryName || 'upload.bin');
        contentLength = hdr.contentLength;
        headerBuf = [];

        if (method === 'GET' && (path === '/' || path === '/index.html')) {
          reply('200 OK', 'text/html; charset=utf-8', UPLOAD_HTML);
          return;
        }
        if (method !== 'POST' || path !== '/upload') {
          reply('404 Not Found', 'text/plain; charset=utf-8', 'Not Found');
          return;
        }
        const dir = `${ctx.cacheDir}/wifi`;
        BookFiles.ensureDir(dir);
        tmpPath = `${dir}/${Date.now()}_${fileName}`;
        try {
          const f = fs.openSync(tmpPath, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
          outFd = f.fd;
        } catch (_e) {
          reply('500 Internal Server Error', 'application/json; charset=utf-8',
            JSON.stringify({ ok: false, message: '无法创建临时文件' }));
          return;
        }
        const initialBody = arr.subarray(hdr.headerBytes);
        if (initialBody.length > 0 && outFd >= 0) {
          const copy = new Uint8Array(initialBody).buffer;
          fs.writeSync(outFd, copy);
          receivedBody += initialBody.length;
        }
        if (receivedBody >= contentLength) {
          finishUpload().catch((): void => {});
        }
      } else if (outFd >= 0) {
        fs.writeSync(outFd, info.message);
        receivedBody += chunk.length;
        if (receivedBody >= contentLength) {
          finishUpload().catch((): void => {});
        }
      }
    });

    conn.on('error', (): void => {
      if (outFd >= 0) {
        try { fs.closeSync(outFd); } catch (_e) {}
        outFd = -1;
      }
      if (tmpPath) BookFiles.unlink(tmpPath);
      closeConn();
    });
  }
}

// HTTP 抓取：net.http + 移动端 UA + Cookie 池 + 重试
// 注意：移植版鸿蒙 legado 的 HTTPS 栈有已知异常（详见 v4/v6 实测），
// 因此对 http:// 与 https:// 一视同仁走系统 net.http；书源 URL 由用户导入决定。

import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Consts } from '../common/Constants';
import { HttpResp } from '../model/Models';
import { isBlank } from '../utils/JsCompat';

// 简易 Cookie 池：origin → "k=v; k2=v2"
class CookieJar {
  private map: Map<string, string> = new Map();

  keyOf(url: string): string {
    const m = /^https?:\/\/[^/]+/.exec(url);
    return m ? m[0] : url;
  }

  getCookie(url: string): string {
    return this.map.get(this.keyOf(url)) ?? '';
  }

  // 从响应头 set-cookie 更新（可能是 string 或 string[]）
  updateFromHeader(url: string, header: Object): void {
    const h = header as Record<string, Object>;
    const sc = h['set-cookie'] ?? h['Set-Cookie'];
    if (sc === undefined) {
      return;
    }
    const items: string[] = Array.isArray(sc) ? (sc as string[]) : [String(sc)];
    const key = this.keyOf(url);
    const cur = this.parsePairs(this.map.get(key) ?? '');
    for (const item of items) {
      const pair = item.split(';')[0];
      const eq = pair.indexOf('=');
      if (eq <= 0) {
        continue;
      }
      const name = pair.substring(0, eq).trim();
      const value = pair.substring(eq + 1).trim();
      if (name.length === 0) {
        continue;
      }
      if (value.length === 0 || value === 'deleted' || value === '""') {
        cur.delete(name);
      } else {
        cur.set(name, value);
      }
    }
    let out = '';
    cur.forEach((v: string, k: string) => {
      out += (out.length > 0 ? '; ' : '') + k + '=' + v;
    });
    this.map.set(key, out);
  }

  private parsePairs(s: string): Map<string, string> {
    const m = new Map<string, string>();
    for (const p of s.split(';')) {
      const t = p.trim();
      const eq = t.indexOf('=');
      if (eq > 0) {
        m.set(t.substring(0, eq), t.substring(eq + 1));
      }
    }
    return m;
  }
}

const jar: CookieJar = new CookieJar();

// 书源自定义 header（JSON 字符串）解析
export function parseHeaderJson(header: string): Record<string, string> {
  const out: Record<string, string> = {};
  if (isBlank(header)) {
    return out;
  }
  try {
    const obj = JSON.parse(header) as Record<string, string>;
    Object.keys(obj).forEach((k: string) => {
      out[k] = String(obj[k]);
    });
  } catch (e) {
    // header 非 JSON：按行 k:v 解析
    for (const line of header.split(/\r?\n/)) {
      const eq = line.indexOf(':');
      if (eq > 0) {
        out[line.substring(0, eq).trim()] = line.substring(eq + 1).trim();
      }
    }
  }
  return out;
}

export interface FetchOptions {
  url: string;
  headerJson?: string;
  method?: string; // GET / POST / PUT / DELETE
  body?: string;
  cookieJar?: boolean;
}

function toHttpMethod(method: string): http.RequestMethod {
  if (method === 'POST') {
    return http.RequestMethod.POST;
  }
  if (method === 'PUT') {
    return http.RequestMethod.PUT;
  }
  if (method === 'DELETE') {
    return http.RequestMethod.DELETE;
  }
  if (method === 'OPTIONS') {
    return http.RequestMethod.OPTIONS;
  }
  if (method === 'TRACE') {
    return http.RequestMethod.TRACE;
  }
  if (method === 'CONNECT') {
    return http.RequestMethod.CONNECT;
  }
  if (method === 'HEAD') {
    return http.RequestMethod.HEAD;
  }
  return http.RequestMethod.GET;
}

function fail(status: number, err: string, url: string): HttpResp {
  const r: HttpResp = { ok: false, status, body: '', finalUrl: url, error: err };
  return r;
}

export async function fetchPage(opts: FetchOptions): Promise<HttpResp> {
  const u = (opts.url ?? '').trim();
  if (u.length === 0 || !/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(u)) {
    // 空 URL 或无协议：直接失败，报错清晰可读（net.http 的 2300003 不直观）
    return fail(0, 'URL 无效（缺少协议头）: ' + u, u);
  }
  opts = { url: u, headerJson: opts.headerJson, method: opts.method, body: opts.body, cookieJar: opts.cookieJar };
  const method = (opts.method ?? 'GET').toUpperCase();
  let lastErr = '';
  for (let attempt = 0; attempt <= Consts.MAX_RETRY; attempt++) {
    const req = http.createHttp();
    try {
      const headers: Record<string, string> = {};
      headers['User-Agent'] = Consts.UA;
      headers['Accept'] = 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8';
      headers['Accept-Language'] = 'zh-CN,zh;q=0.9,en;q=0.8';
      const custom = parseHeaderJson(opts.headerJson ?? '');
      Object.keys(custom).forEach((k: string) => {
        headers[k] = custom[k];
      });
      if (opts.cookieJar ?? true) {
        const ck = jar.getCookie(opts.url);
        if (ck.length > 0) {
          headers['Cookie'] = ck;
        }
      }
      const options: http.HttpRequestOptions = {
        method: toHttpMethod(method),
        header: headers,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: Consts.TIMEOUT_CONNECT,
        readTimeout: Consts.TIMEOUT_READ,
        usingCache: false
      };
      if ((method === 'POST' || method === 'PUT' || method === 'DELETE') && !isBlank(opts.body)) {
        options.extraData = opts.body;
        if (headers['Content-Type'] === undefined) {
          const trimmedBody = (opts.body ?? '').trim();
          if (trimmedBody.startsWith('{') || trimmedBody.startsWith('[')) {
            headers['Content-Type'] = 'application/json;charset=UTF-8';
          } else if (method === 'PUT') {
            headers['Content-Type'] = 'application/json';
          } else {
            headers['Content-Type'] = 'application/x-www-form-urlencoded';
          }
        }
      }
      const resp = await req.request(opts.url, options);
      const code = resp.responseCode;
      if (code >= 200 && code < 300) {
        if (opts.cookieJar ?? true) {
          jar.updateFromHeader(opts.url, resp.header);
        }
        const body = typeof resp.result === 'string' ? resp.result : '';
        if (body.length > Consts.MAX_BODY_CHARS) {
          // 超大响应（常见于内联 JS 的跳转壳页）：继续解析必然打爆共享堆，按失败处理
          return fail(code, '响应过大(' + Math.round(body.length / 1024) + 'KB)，疑似无效页面', opts.url);
        }
        const okResp: HttpResp = { ok: true, status: code, body, finalUrl: opts.url, error: '' };
        return okResp;
      }
      lastErr = 'HTTP ' + code;
      if (code >= 400 && code < 500) {
        return fail(code, lastErr, opts.url); // 4xx 不重试
      }
    } catch (e) {
      const be = e as BusinessError;
      lastErr = (be && be.code ? String(be.code) + ' ' : '') + (be && be.message ? be.message : String(e));
    } finally {
      req.destroy();
    }
  }
  return fail(0, lastErr, opts.url);
}

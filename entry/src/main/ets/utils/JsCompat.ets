// JS 兼容工具：ArkTS 禁 eval，这里显式实现规则引擎所需子集

export function isBlank(s: string | undefined | null): boolean {
  return s === undefined || s === null || s.trim().length === 0;
}

export function nvl(s: string | undefined, def: string): string {
  return s === undefined || s === null || s.length === 0 ? def : s;
}

export function safeRegExp(pattern: string, flags: string): RegExp | undefined {
  try {
    return new RegExp(pattern, flags);
  } catch (e) {
    return undefined;
  }
}

export function reReplace(text: string, pattern: string, repl: string): string {
  const re = safeRegExp(pattern, 'g');
  if (!re) {
    return text;
  }
  try {
    return text.replace(re, repl);
  } catch (e) {
    return text;
  }
}

// legado ## 替换语法：##regex@@replacement## 或 ##regex##（删除）
export function applyReplace(text: string, ruleBody: string): string {
  // ruleBody 形如  regex  或  regex@@repl
  const at = ruleBody.indexOf('@@');
  if (at >= 0) {
    const pattern = ruleBody.slice(0, at);
    const repl = ruleBody.slice(at + 2);
    return reReplace(text, pattern, repl);
  }
  return reReplace(text, ruleBody, '');
}

// 处理替换串里的 $1 $2 引用
function applyDollarRefs(m: RegExpExecArray, repl: string): string {
  let out = repl;
  for (let i = m.length - 1; i >= 1; i--) {
    const g = m[i];
    out = out.split('$' + i).join(g !== undefined ? g : '');
  }
  return out;
}

// 带捕获组引用的替换（v6 书源 ##book/$1/## 依赖 $1）
export function regexReplaceRefs(text: string, expr: string): string {
  if (expr.length === 0) {
    return text;
  }
  let pattern = expr;
  let repl = '';
  const idx = expr.indexOf('@@');
  if (idx >= 0) {
    pattern = expr.substring(0, idx);
    repl = expr.substring(idx + 2);
  }
  const re = safeRegExp(pattern, 'g');
  if (!re) {
    return text;
  }
  let out = '';
  let last = 0;
  let m: RegExpExecArray | null = re.exec(text);
  while (m !== null) {
    out += text.substring(last, m.index);
    out += applyDollarRefs(m, repl);
    last = m.index + m[0].length;
    if (m[0].length === 0) {
      re.lastIndex++;
    }
    m = re.exec(text);
  }
  out += text.substring(last);
  return out;
}

// 去 HTML 标签 + 解码常用实体 + 空白规整
export function cleanText(raw: string): string {
  let s = raw;
  s = s.replace(/<[^>]+>/g, '');
  s = decodeEntities(s);
  s = s.replace(/\r\n/g, '\n');
  s = s.replace(/[ \t\u00a0]+/g, ' ');
  s = s.replace(/\n{3,}/g, '\n\n');
  return s.trim();
}

const ENTITY_MAP: Record<string, string> = {
  'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'",
  'nbsp': ' ', 'ensp': ' ', 'emsp': ' ', 'ldquo': '“', 'rdquo': '”',
  'lsquo': '‘', 'rsquo': '’', 'hellip': '…', 'middot': '·',
  'mdash': '—', 'ndash': '–', 'copy': '©', 'reg': '®', 'deg': '°'
};

export function decodeEntities(s: string): string {
  if (s.indexOf('&') < 0) {
    return s;
  }
  // 数字实体（分号可省：jsoup 对中文站点常见漏写 ; 的 &#39 / &#x4e2d 容错）
  s = s.replace(/&#x([0-9a-fA-F]+);?/g, (m: string, hex: string) => {
    try {
      return String.fromCodePoint(parseInt(hex, 16));
    } catch (e) {
      return m;
    }
  });
  s = s.replace(/&#(\d+);?/g, (m: string, d: string) => {
    try {
      return String.fromCodePoint(parseInt(d, 10));
    } catch (e) {
      return m;
    }
  });
  // 命名实体
  s = s.replace(/&([a-zA-Z]+);/g, (m: string, name: string) => {
    const v = ENTITY_MAP[name.toLowerCase()];
    return v === undefined ? m : v;
  });
  return s;
}

// 按 url 拼接相对链接
export function resolveUrl(baseUrl: string, href: string): string {
  const h = href.trim();
  if (h.length === 0) {
    return baseUrl;
  }
  if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(h)) {
    return h; // 已有协议
  }
  if (h.startsWith('//')) {
    const m = baseUrl.match(/^([a-zA-Z]+:)\/\//);
    return (m ? m[1] : 'http:') + h;
  }
  const m = baseUrl.match(/^(https?:\/\/[^/]+)/);
  const origin = m ? m[1] : baseUrl;
  if (h.startsWith('/')) {
    return origin + h;
  }
  const dir = baseUrl.slice(0, baseUrl.lastIndexOf('/'));
  return dir + '/' + h;
}

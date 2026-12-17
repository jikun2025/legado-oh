// 容错 HTML 解析 + DOM 树 + 选择器（Jsoup 子集）
// 支持：未闭合标签、void 标签、script/style raw text、注释、doctype、
//       带引号/不带引号/无值属性、属性名含冒号(property=og:novel:*)

export const VOID_TAGS: Set<string> = new Set([
  'area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input', 'link',
  'meta', 'param', 'source', 'track', 'wbr'
]);
export const RAW_TAGS: Set<string> = new Set(['script', 'style', 'textarea', 'title']);

// 开始标签名匹配：sticky(y) 从 lastIndex 处精确匹配，避免每个标签都 slice 整段剩余 HTML
// （旧写法 /^</.exec(t.s.slice(t.i)) 在大目录页会对上千个标签各复制一份剩余全文，
// 导致 OOM 闪退——见 0.2.2 changelog）
const NAME_RE = /<([a-zA-Z][a-zA-Z0-9:-]*)/y;

export class HAttr {
  name: string;
  value: string;

  constructor(name: string, value: string) {
    this.name = name;
    this.value = value;
  }
}

export class HNode {
  tag: string; // '' 表示文本节点
  text: string; // 文本节点内容
  attrs: HAttr[] = [];
  children: HNode[] = [];
  parent: HNode | null = null;

  constructor(tag: string) {
    this.tag = tag;
    this.text = '';
  }

  attr(name: string): string {
    const lower = name.toLowerCase();
    for (const a of this.attrs) {
      if (a.name === lower) {
        return a.value;
      }
    }
    return '';
  }

  hasClass(c: string): boolean {
    const cv = this.attr('class');
    if (cv.length === 0) {
      return false;
    }
    for (const p of cv.split(/\s+/)) {
      if (p === c) {
        return true;
      }
    }
    return false;
  }

  id(): string {
    return this.attr('id');
  }

  // 纯文本（含后代文本，block 标签后补换行）
  textContent(): string {
    let out = '';
    this.collectText((s: string) => {
      out += s;
    });
    return out;
  }

  private collectText(push: (s: string) => void): void {
    if (this.tag === '') {
      push(this.text);
      return;
    }
    if (this.tag === 'br') {
      push('\n');
      return;
    }
    if (RAW_TAGS.has(this.tag) && this.tag !== 'textarea' && this.tag !== 'title') {
      return; // script/style 内容不进文本
    }
    for (const c of this.children) {
      c.collectText(push);
    }
    if (this.tag === 'p' || this.tag === 'div' || this.tag === 'li' ||
      this.tag === 'h1' || this.tag === 'h2' || this.tag === 'h3' ||
      this.tag === 'h4' || this.tag === 'h5' || this.tag === 'h6' ||
      this.tag === 'tr' || this.tag === 'section' || this.tag === 'article') {
      push('\n');
    }
  }

  // 直接文本子节点（legado @textNodes 语义）
  textNodes(): string[] {
    const out: string[] = [];
    for (const c of this.children) {
      if (c.tag === '' && c.text.trim().length > 0) {
        out.push(c.text);
      }
    }
    return out;
  }

  // 内部 HTML（简化序列化，legado @html 语义近似）
  innerHtml(): string {
    let out = '';
    for (const c of this.children) {
      if (c.tag === '') {
        out += c.text;
      } else {
        out += '<' + c.tag + this.attrsStr() + '>';
        out += c.innerHtml();
        if (!VOID_TAGS.has(c.tag)) {
          out += '</' + c.tag + '>';
        }
      }
    }
    return out;
  }

  private attrsStr(): string {
    let s = '';
    for (const a of this.attrs) {
      s += ' ' + a.name + '="' + a.value + '"';
    }
    return s;
  }

  outerHtml(): string {
    if (this.tag === '') {
      return this.text;
    }
    let s = '<' + this.tag + this.attrsStr() + '>';
    s += this.innerHtml();
    if (!VOID_TAGS.has(this.tag)) {
      s += '</' + this.tag + '>';
    }
    return s;
  }

  // 直接子元素（按标签名）
  childByTag(tag: string): HNode | null {
    for (const c of this.children) {
      if (c.tag === tag) {
        return c;
      }
    }
    return null;
  }
}

class RawTok {
  s: string;
  i: number = 0;

  constructor(s: string) {
    this.s = s;
  }

  eof(): boolean {
    return this.i >= this.s.length;
  }
}

// 属性解析
function parseAttrs(src: string): HAttr[] {
  const attrs: HAttr[] = [];
  const re = /([^\s"'=<>\/]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>`]*)))?/g;
  let m: RegExpExecArray | null;
  while ((m = re.exec(src)) !== null) {
    const name = (m[1] ?? '').toLowerCase();
    if (name.length === 0) {
      continue;
    }
    let value = '';
    if (m[2] !== undefined) {
      value = m[2];
    } else if (m[3] !== undefined) {
      value = m[3];
    } else if (m[4] !== undefined) {
      value = m[4];
    }
    attrs.push(new HAttr(name, value));
  }
  return attrs;
}

export class HtmlParser {
  // 解析整段 HTML 返回根节点（根为虚拟 html 节点）
  static parse(html: string): HNode {
    const root = new HNode('html');
    const stack: HNode[] = [root];
    const t = new RawTok(html);

    while (!t.eof()) {
      const lt = t.s.indexOf('<', t.i);
      if (lt < 0) {
        HtmlParser.addText(stack, t.s.slice(t.i));
        break;
      }
      if (lt > t.i) {
        HtmlParser.addText(stack, t.s.slice(t.i, lt));
      }
      t.i = lt;

      // 注释 / doctype / CDATA
      if (t.s.startsWith('<!--', t.i)) {
        const end = t.s.indexOf('-->', t.i + 4);
        t.i = end < 0 ? t.s.length : end + 3;
        continue;
      }
      if (t.s.startsWith('<!', t.i) || t.s.startsWith('<?', t.i)) {
        const end = t.s.indexOf('>', t.i);
        t.i = end < 0 ? t.s.length : end + 1;
        continue;
      }

      // 结束标签
      if (t.s.startsWith('</', t.i)) {
        const end = t.s.indexOf('>', t.i);
        if (end < 0) {
          break;
        }
        const name = t.s.slice(t.i + 2, end).trim().toLowerCase().replace(/[^a-z0-9].*$/, '');
        HtmlParser.closeTag(stack, name);
        t.i = end + 1;
        continue;
      }

      // 开始标签：找到标签名（sticky 直接在原串上匹配，不复制剩余全文）
      NAME_RE.lastIndex = t.i;
      const nameM = NAME_RE.exec(t.s);
      if (!nameM) {
        // 裸 < 字符当文本
        HtmlParser.addText(stack, '<');
        t.i += 1;
        continue;
      }
      const tag = nameM[1].toLowerCase();
      // 找到标签结束 >（跳过属性里的引号）
      // 鲁棒性：仅把「紧跟 = 之后」的引号当作属性值定界符（与 HTML5 一致）。
      // 否则（如 href="x""> 的游离引号）不进入引号态，避免吞掉后续文档。
      let j = t.i + nameM[0].length;
      let quote = '';
      let selfClose = false;
      let lastWasEquals = false;
      while (j < t.s.length) {
        const ch = t.s.charAt(j);
        if (quote.length > 0) {
          if (ch === quote) {
            quote = '';
          }
        } else if ((ch === '"' || ch === "'") && lastWasEquals) {
          quote = ch;
          lastWasEquals = false;
        } else if (ch === '>') {
          break;
        } else if (ch === '<') {
          break; // 病态 HTML：隐式结束
        } else if (ch === '=') {
          lastWasEquals = true;
        } else if (ch !== ' ' && ch !== '\t' && ch !== '\n' && ch !== '\r' && ch !== '\f') {
          // 空白保留 lastWasEquals（= 与引号之间允许空白）；其余字符复位
          lastWasEquals = false;
        }
        j++;
      }
      let attrSrc = t.s.slice(t.i + nameM[0].length, j);
      if (attrSrc.endsWith('/')) {
        selfClose = true;
        attrSrc = attrSrc.slice(0, -1);
      }
      const node = new HNode(tag);
      node.attrs = parseAttrs(attrSrc);
      HtmlParser.insertNode(stack, node);
      t.i = (j < t.s.length && t.s.charAt(j) === '>') ? j + 1 : j;

      if (RAW_TAGS.has(tag) && !selfClose) {
        // raw text 元素：吞到匹配结束标签
        const closeIdx = HtmlParser.findRawClose(t.s, tag, t.i);
        const raw = t.s.slice(t.i, closeIdx);
        node.children.push(HtmlParser.makeText(raw));
        t.i = closeIdx;
        const endGt = t.s.indexOf('>', t.i);
        t.i = endGt < 0 ? t.s.length : endGt + 1;
        continue;
      }
      if (!VOID_TAGS.has(tag) && !selfClose) {
        stack.push(node);
      }
    }
    return root;
  }

  private static findRawClose(s: string, tag: string, from: number): number {
    // 用 global regex（lastIndex 作为扫描起点向前搜索），不对每个 raw 块复制剩余全文
    // 注意不能用 y(sticky)：那要求恰好从 from 处开始匹配，会漏掉后面的结束标签
    const re = new RegExp('</\\s*' + tag + '\\s*>', 'gi');
    re.lastIndex = from;
    const m = re.exec(s);
    return m ? m.index : s.length;
  }

  private static makeText(raw: string): HNode {
    const n = new HNode('');
    n.text = raw;
    return n;
  }

  private static addText(stack: HNode[], raw: string): void {
    if (raw.trim().length === 0 && raw.length > 0) {
      // 保留纯空白文本（影响 textNodes，但量小）
      stack[stack.length - 1].children.push(HtmlParser.makeText(raw));
      return;
    }
    stack[stack.length - 1].children.push(HtmlParser.makeText(raw));
  }

  private static insertNode(stack: HNode[], node: HNode): void {
    const top = stack[stack.length - 1];
    node.parent = top;
    top.children.push(node);
  }

  private static closeTag(stack: HNode[], name: string): void {
    if (stack.length <= 1) {
      return;
    }
    // 从栈顶往下找匹配标签；中间的全部弹出（容忍未闭合）
    for (let i = stack.length - 1; i >= 1; i--) {
      if (stack[i].tag === name) {
        stack.length = i;
        return;
      }
    }
    // 找不到匹配：忽略该结束标签
  }
}

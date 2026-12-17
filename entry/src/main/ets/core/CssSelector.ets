// CSS 选择器子集：tag, .class, #id, [attr], [attr=v], [attr*=v], [attr^=v],
// [attr$=v], [attr~=v], 后代(空格), 子级(>), 逗号分组
// legado 别名: class.x == .x, tag.a == a, id.y == #y
// 伪类: :eq(n) 第 n 个匹配(可为负), :first-child/:last-child, :nth-of-type(n)
// 覆盖 legado 书源常用选择器（含 class*=_chapterItem_ 这类构建哈希类名）

import { HNode, HAttr } from './HtmlNode';

// 单个简单选择器（compound），如 a.chapterItem[href*=x]
class Simple {
  tag: string = '';
  classes: string[] = [];
  id: string = '';
  attrs: SimpleAttr[] = [];
  pseudo: SimplePseudo[] = [];
}

// 伪类（:eq(n) / :first-child / :last-child / :nth-of-type(n)）
class SimplePseudo {
  name: string; // eq / first-child / last-child / nth-of-type
  arg: number;  // eq / nth-of-type 的参数；first/last 不用

  constructor(name: string, arg: number) {
    this.name = name;
    this.arg = arg;
  }
}

class SimpleAttr {
  name: string;
  op: string; // '', '=', '*=', '^=', '$=', '~='
  value: string;

  constructor(name: string, op: string, value: string) {
    this.name = name;
    this.op = op;
    this.value = value;
  }
}

// 复合选择器链（以组合符分隔的 Simple 序列）
class Compound {
  parts: Simple[] = [];
  combinators: string[] = []; // 与 parts 对应：parts[0] 无 combinator；combinators[i] 对应 parts[i] (i>=1)，' ' 或 '>'
}

class SelectorParser {
  s: string;
  i: number = 0;

  constructor(s: string) {
    this.s = s.trim();
  }

  eof(): boolean {
    return this.i >= this.s.length;
  }

  peek(): string {
    return this.i < this.s.length ? this.s.charAt(this.i) : '';
  }

  skipWs(): number {
    let ws = 0;
    while (!this.eof() && /\s/.test(this.peek())) {
      this.i++;
      ws++;
    }
    return ws;
  }

  parseCompound(): Compound | null {
    const c = new Compound();
    let hadWs = this.skipWs();
    let first = this.parseSimple();
    if (!first) {
      return null;
    }
    c.parts.push(first);
    while (true) {
      const ws = this.skipWs();
      let combinator = '';
      if (this.peek() === '>') {
        this.i++;
        this.skipWs();
        combinator = '>';
      } else if (ws > 0 && !this.eof() && this.peek() !== ',' && this.peek() !== '') {
        combinator = ' ';
      } else {
        if (ws > 0 && (this.eof() || this.peek() === ',')) {
          // 尾随空白
        }
        break;
      }
      const next = this.parseSimple();
      if (!next) {
        break;
      }
      c.combinators.push(combinator);
      c.parts.push(next);
    }
    return c;
  }

  parseSimple(): Simple | null {
    const sp = new Simple();
    let matched = false;
    while (!this.eof()) {
      const ch = this.peek();
      // legado 别名前缀 tag. / class. / id.
      const rest = this.s.slice(this.i);
      let alias: RegExpExecArray | null = /^(tag|class|id)\.([a-zA-Z][a-zA-Z0-9_-]*)/.exec(rest);
      if (alias) {
        this.i += alias[0].length;
        const kind = alias[1];
        const name = alias[2];
        if (kind === 'tag') {
          sp.tag = name.toLowerCase();
        } else if (kind === 'class') {
          sp.classes.push(name);
        } else {
          sp.id = name;
        }
        matched = true;
        continue;
      }
      if (ch === '*') {
        // * 通配标签
        this.i++;
        sp.tag = '*';
        matched = true;
      } else if (ch === ':') {
        // 伪类 :eq(n) / :first-child / :last-child / :nth-of-type(n)
        const pm = /^:(eq|first-child|last-child|nth-of-type|nth-child)\((-?\d+)?\)/.exec(rest);
        if (pm) {
          this.i += pm[0].length;
          const arg = pm[2] !== undefined ? parseInt(pm[2]) : -999;
          sp.pseudo.push(new SimplePseudo(pm[1], arg));
          matched = true;
        } else {
          break;
        }
      } else if (/[a-zA-Z]/.test(ch)) {
        const m = /^[a-zA-Z][a-zA-Z0-9-]*/.exec(this.s.slice(this.i));
        if (m) {
          sp.tag = m[0].toLowerCase();
          this.i += m[0].length;
          matched = true;
        }
      } else if (ch === '.') {
        this.i++;
        const m = /^[^\s.,>+~[(]+/.exec(this.s.slice(this.i));
        if (m) {
          sp.classes.push(m[0]);
          this.i += m[0].length;
        }
        matched = true;
      } else if (ch === '#') {
        this.i++;
        const m = /^[^\s.,>+~[(]+/.exec(this.s.slice(this.i));
        if (m) {
          sp.id = m[0];
          this.i += m[0].length;
        }
        matched = true;
      } else if (ch === '[') {
        this.i++;
        const m = /^\s*([^\s=^$*~|]+?)\s*(?:([~^$*]?=)\s*(?:"([^"]*)"|'([^']*)'|([^\]]*)))?\s*\]/.exec(this.s.slice(this.i));
        if (m) {
          const name = m[1].toLowerCase();
          let op = '';
          let value = '';
          if (m[2]) {
            op = m[2];
            value = m[3] !== undefined ? m[3] : (m[4] !== undefined ? m[4] : (m[5] !== undefined ? m[5] : ''));
          }
          sp.attrs.push(new SimpleAttr(name, op, value));
          this.i += m[0].length;
        }
        matched = true;
      } else {
        break;
      }
    }
    return matched ? sp : null;
  }
}

export class CssSelector {
  private compounds: Compound[] = [];

  constructor(selector: string) {
    // 逗号分组
    const groups = selector.split(',');
    for (const g of groups) {
      const p = new SelectorParser(g);
      const c = p.parseCompound();
      if (c && c.parts.length > 0) {
        this.compounds.push(c);
      }
    }
  }

  // 在 root 内查找所有匹配元素（文档序，去重）
  select(root: HNode): HNode[] {
    const out: HNode[] = [];
    const seen: Set<HNode> = new Set();
    const all: HNode[] = [];
    HtmlWalker.collect(root, all);
    for (const c of this.compounds) {
      const last = c.parts[c.parts.length - 1];
      const eq = last.pseudo.find((p: SimplePseudo): boolean => p.name === 'eq');
      const matched: HNode[] = [];
      for (const n of all) {
        if (n.tag === '' || seen.has(n)) {
          continue;
        }
        if (this.matchChain(c, c.parts.length - 1, n, true)) {
          matched.push(n);
        }
      }
      if (eq !== undefined) {
        let pick = eq.arg;
        if (pick < 0) {
          pick = matched.length + pick;
        }
        if (pick >= 0 && pick < matched.length) {
          seen.add(matched[pick]);
          out.push(matched[pick]);
        }
      } else {
        for (const n of matched) {
          seen.add(n);
          out.push(n);
        }
      }
    }
    // 按文档序排序（all 已是文档序，按 index 重排）
    const order: Map<HNode, number> = new Map();
    let idx = 0;
    for (const n of all) {
      order.set(n, idx++);
    }
    out.sort((a: HNode, b: HNode) => (order.get(a) ?? 0) - (order.get(b) ?? 0));
    return out;
  }

  selectOne(root: HNode): HNode | null {
    const r = this.select(root);
    return r.length > 0 ? r[0] : null;
  }

  // chain 中从 partIdx 开始向前匹配节点 n
  private matchChain(c: Compound, partIdx: number, n: HNode, isLast: boolean): boolean {
    const sp = c.parts[partIdx];
    if (!this.matchSimple(sp, n)) {
      return false;
    }
    if (partIdx === 0) {
      return true;
    }
    const comb = c.combinators[partIdx - 1];
    if (comb === '>') {
      const p = n.parent;
      return p !== null && p.tag !== '' && this.matchChain(c, partIdx - 1, p, false);
    }
    // 后代：任意祖先
    let p = n.parent;
    while (p !== null && p.tag !== '') {
      if (this.matchChain(c, partIdx - 1, p, false)) {
        return true;
      }
      p = p.parent;
    }
    return false;
  }

  private matchSimple(sp: Simple, n: HNode): boolean {
    if (sp.tag !== '' && sp.tag !== '*' && n.tag !== sp.tag) {
      return false;
    }
    if (sp.id.length > 0 && n.id() !== sp.id) {
      return false;
    }
    for (const cls of sp.classes) {
      if (!n.hasClass(cls)) {
        return false;
      }
    }
    for (const a of sp.attrs) {
      const v = n.attr(a.name);
      if (a.op === '') {
        if (v.length === 0 && !n.attrs.some((x: HAttr) => x.name === a.name)) {
          return false;
        }
      } else if (a.op === '=') {
        if (v !== a.value) {
          return false;
        }
      } else if (a.op === '*=') {
        if (a.value.length === 0 || v.indexOf(a.value) < 0) {
          return false;
        }
      } else if (a.op === '^=') {
        if (!v.startsWith(a.value)) {
          return false;
        }
      } else if (a.op === '$=') {
        if (!v.endsWith(a.value)) {
          return false;
        }
      } else if (a.op === '~=') {
        let hit = false;
        for (const p of v.split(/\s+/)) {
          if (p === a.value) {
            hit = true;
            break;
          }
        }
        if (!hit) {
          return false;
        }
      }
    }
    return true;
  }
}

class HtmlWalker {
  static collect(root: HNode, out: HNode[]): void {
    if (root.tag === '') {
      return;
    }
    out.push(root);
    for (const c of root.children) {
      HtmlWalker.collect(c, out);
    }
  }
}

// 便捷：选择器元素列表缓存辅助类
export class ParsedDoc {
  root: HNode;

  constructor(root: HNode) {
    this.root = root;
  }
}

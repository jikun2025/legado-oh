# legado-oh 书源引擎修复说明（v0.1.0 ~ v0.1.8）

> 目的：沉淀「legado 3.x 书源 JSON 兼容」过程中踩过的引擎级坑与修法，下次遇到
> 「书源可用率低 / 发现页解析 0 本」类问题可直接按本文排查复用。
> 适用代码：`entry/src/main/ets/core/{RuleEngine,HtmlNode,CssSelector,JsonRules,BookSourceManager,HttpEngine}.ets`、
> `entry/src/main/ets/utils/{UrlUtils,JsCompat}.ets`。

---

## 一、引擎级修复清单（按影响面排序）

### 1. analyzeElements 链式列表规则 bug（影响面最大）
**症状**：大量源「发现页可访问但解析 0 本」。凡是 `bookList` 形如
`id.sitebox@tag.dl`、`class.l@tag.ul@tag.li`、`.tabs-content@.book-large.rank-book`
的**链式规则（含 @ 后缀）**全部命中此坑。
**根因**：旧 `analyzeElements` 遇到 `selector@seg1@seg2` 直接 `return [root]`，从不走链——
返回根节点伪装成「1 条」，name/bookUrl 子规则自然取不到值。
**修法**（RuleEngine.ets）：
```ts
function chainSelectElements(start: HNode[], seg: string): HNode[] {
  const sp = splitRuleOnAt(stripRulePrefix(seg));   // selector + suffix 链
  let current = start;
  if (!isBlank(sp.selector)) {
    const sel = sp.selector.trim();
    current = sel.startsWith('/') ? xpathSelect(current, sel)
                                  : selectWithIndex(current, sp.selector);
  }
  for (const sub of sp.suffixes) {
    if (sub.trim().length === 0) continue;
    current = selectWithIndex(current, sub);
    if (current.length === 0) return [];            // 中间段断链即空
  }
  return current;
}
```
外层 `analyzeElements` 支持 `||` 回退、`%%` 随机选一支。
**受益源示例**：新笔趣阁 30 本、BL书阁 30 本、奇书网络 15 本、QQ阅读/企鹅阅读 20 本。

### 2. HtmlParser 病态标签吞文档 bug（全站级）
**症状**：个别站点（去读书 qudushu/quduwx）解析树只剩个位数节点，页面明明有书目。
**根因**：标签结束扫描器把任意 `"` / `'` 当引号态起点。遇
`<a href="http://...1.html"">全本`（游离引号）进入引号态后一路吞到文档结尾。
**修法**（HtmlNode.ets，`HtmlParser.parse` 内标签结束扫描）：仅 **`=` 之后
（允许空白间隔）**的引号才算属性值定界符（HTML5 语义）：
```ts
let quote = ''; let lastWasEquals = false;
while (j < t.s.length) {
  const ch = t.s.charAt(j);
  if (quote.length > 0) { if (ch === quote) quote = ''; }
  else if ((ch === '"' || ch === "'") && lastWasEquals) { quote = ch; lastWasEquals = false; }
  else if (ch === '>' || ch === '<') break;         // 第二个 '<' = 病态 HTML 隐式结束标签
  else if (ch === '=') lastWasEquals = true;
  else if (ch !== ' ' && ch !== '\t' && ch !== '\n' && ch !== '\r' && ch !== '\f') lastWasEquals = false;
  j++;
}
```
注意 `=` 与引号之间可能有空白，空白字符不能复位 `lastWasEquals`。
**受益**：去读书 0 → 15 本；所有含病态标签的站受益。

### 3. xpath 子集 + `//` 首段递归 bug
**症状**：wrlwx/4020xs 系（四零二零/双零电子/桃花小说/二电子书）规则
`//div[5]/div[2]/div/ul/li` 解析 0 本。
**实现**（RuleEngine.ets）：支持 `//tag[n]/tag/m[n]` 子集——
- `//` 首段 = 递归后代收集；
- `[n]` = **同类同名兄弟的 1 基位置**（`siblingPos`，legado 老式语义）；
- 属性谓词（`[@id='x']`）等复杂语法不支持，返回空（不抛异常）。
**踩过的二次坑**：`st.rec` 最初写成 `(i === 1 && r.startsWith('//'))`，导致
`//div[5]/...` 首步没走递归——首步 `i` 是 0。改为「首步且 `//` 开头即递归」。
**教训**：xpath `[n]` 按「同名兄弟序号」而非「全部子节点序号」；先用 DOM dump 工具
（按同名兄弟计数打印 div 树）核对再下「站点改版」结论——曾误判 4020xs 改版，
实际 body 下第 5 个 div 恰是列表容器。

### 4. 链式 selectWithIndex 的 `.N` / `:eq(n)` 索引
`selectWithIndex` 支持 `tag.a.0@text`、`class.item:eq(2)` 形式；链式每段独立走该函数。
未支持（影响搜索不影响发现页）：`tr!0`（去尾行）后缀。

### 5. 书源 URL 缺协议补全
**症状**：`www.xbiquge.la#onede` 这类无协议 bookSourceUrl → HttpEngine 报
「URL 无效（缺少协议头）」。
**修法**（BookSourceManager.normalizeSource）：加载时若不匹配 `^[a-zA-Z][a-zA-Z0-9+.-]*://`
则补 `https://`。
**遗留坑**：墨辰源里有 `http://www.xbiquge.lacookie`（源作者笔误，`#` 丢了）——
这是**源数据本身坏了**，引擎无法修；import 时可用启发式：host 出现 `域名 + 已知 fragment`
连写（如 `la`+`cookie`）时提示用户修源。

### 6. originOf 不得把 `#` / `?` 吃进 origin
**症状**：一站 OK 一站 0 本，两源规则逐字节相同。
**根因**：`originOf('https://book.sfacg.com#')` 的旧正则 `[^/]+` 把尾部裸 `#` 吃进
origin → `resolveUrl` 拼出 `https://book.sfacg.com#/List/...` → 服务器返回首页。
**修法**（UrlUtils.originOf）：`clean = url.split('#')[0].split('?')[0]` 后再取 origin。
回归用例：`#🎃`、`#乃星`、`#cookie` 尾巴的 bookSourceUrl 都要过。

### 7. exploreUrl 相对路径补全
`exploreBookPage`：exploreUrl 无协议时 `resolveUrl(src.bookSourceUrl, url)` 补全
（legado 行为对齐）；`{page}`/`{{page}}` 模板已在 applyTemplateText 支持。

### 8. JSON 分支引擎（JsonRules.ets）
`ruleExplore.ruleType=1`（JSON 源）：bookList 支持 `$.a.b[*].c` 子集，
BookSourceManager 五处（search/bookinfo/toc/content/explore）按 ruleType 分流。

---

## 二、HTTP / 站点级判定（不是引擎 bug，别再浪费时间）

| 判定 | 例子 | 说明 |
|---|---|---|
| 站点迁移（curl -L 看新域） | qudushu.org→quduwx.net；95shubao.la→95dushu(.info/.net)；xqishuta.com→.org；xbiquge.la→ibiqugu.net；wrlwx.com→4020xs.com；iwurexs.com→4020xs.com(同源) | 书源里旧域名靠重定向仍活，批测以最终域为准 |
| 站点改版规则过期 | 言情港网（无 border3/flex）、九五书包首页（无 alistbox） | 不可引擎修；镜像站（95shubao.cc）可能仍 OK |
| 站死/404 | sou78.com→/404.html、bsxiaoshuo.com→404 | 判死 |
| 强制 gzip | 鸿蒙 @ohos.net.http 无内存 gunzip（56pinshu 实测批测却 OK，curl 需 --compressed，结论以真机批测为准） | curl 抓样本站点务必带 `--compressed`，否则存的是 gzip 裸流（1f8b 头），后续解析全空是假象 |
| SSL/超时/DNS | 批测 FAIL 消息分类：SSL 15、404 15、超时 3、DNS 2 | 网络侧问题，与引擎无关 |

---

## 三、离线验证台（jtest）——先离线复现再改引擎

`_dev/jtest/`：把引擎 4 文件（HtmlNode/CssSelector/RuleEngine/JsonRules）+ utils
（JsCompat/UrlUtils）复制成 .ts：
```bash
cd _dev/jtest
for f in HtmlNode CssSelector RuleEngine JsonRules; do cp ../../legado-oh/entry/src/main/ets/core/$f.ets core/$f.ts; done
cp ../../legado-oh/entry/src/main/ets/utils/{JsCompat,UrlUtils}.ets utils/
npx tsc --module commonjs --target es2020 --skipLibCheck --esModuleInterop --rootDir . --outDir out core/RuleEngine.ts core/HtmlNode.ts core/CssSelector.ts core/JsonRules.ts
node diag_explore.js   # 真实引擎对 _dev/samples/*.html 跑 analyzeElements + 子规则
```
要点：
- **tsc 必须带文件参数**且 `--rootDir .`，否则产物路径漂移（out/UrlUtils.js）。
- 节点字段名是 `tag`/`attrs`（数组 {name,value}），不是 tagName；写诊断脚本前先看编译产物。
- 样本页一律 `curl -sL --compressed -A "Mozilla/5.0 ..."` 抓取，存完 `xxd | head -2` 确认不是 gzip。
- 「解析 1 条」要警惕是旧 analyzeElements 的 `[root]` 假阳性（见 §一.1）。
- DOM 结构核对工具：打印 tag 树 + **同名兄弟序号**（xpath `[n]` 判定用），见 `diag_4020b.js`。

---

## 四、真机批量测试链路（hilog）

1. 触发：uitest 点「书源 178」(1200,189) → 「批量测试」(900,183)。
2. 收集：`hilog -x -T srcTest` 是**一次性 dump**，会随缓冲轮换丢行。用轮询快照去重：
```bash
for i in $(seq 1 80); do
  hdc shell hilog -x -T srcTest | grep -E "RES (OK|FAIL)|BATCH_START|BATCH_END" | sort -u > $OUT.tmp
  # 只当变多才覆盖 $OUT；出现 BATCH_END 即停
  sleep 15
done
```
3. 判定以 `BATCH_END ok=N total=178` 为准（RES 行可能丢）；两轮并集消网络抖动。
4. 日志格式：`RES OK|FAIL | 名称 | url | 消息`；compare 脚本按 `名称|url` 作 key
   （`_dev/compare_v018.js`），并集统计 + FLIP-OK 明细。
5. 版本升级：AppScope/app.json5 的 versionCode/versionName → hvigor 构建 →
   `hdc install -r entry/build/default/outputs/default/entry-default-unsigned.hap`。

## 五、可用率基线备忘

- 174 推荐源（178 条含镜像变体）：**v0.1.8 单轮 = 121/178（68%）**；与上一轮（109/178）取两轮并集 = **130/178（73%）**。基线演进：86 → 116（JSON 分支+fragment 修复）→ 121。
- 本轮（规则不匹配 18 源 / 28 条含变体）批测 **FLIP-OK 13 条**：去读书×3、wrlwx/4020xs 系 4 条、二电子书、奇书网络、新笔趣阁(xbiquge.la#cookie)、九五书包×2、BL书阁、56书库（此前判「强制 gzip 不可修」被真机批测推翻——再次印证 §二 结论以真机批测为准）。
- 仍 FAIL 判死/改版：搜小说 sou78（站死 404）、笔尚×3（404）、言情港网（改版 0 本）、`www.xbiquge.lacookie`（源数据笔误，见 §一.5）、`www.xbiquge.la#onede`（缺协议补全疑似被持久化旧源绕过，导入路径待查）；站点抖动待观察：女生文学 dmx5、企鹅阅读 ubook.reader.qq.com（离线 20 本 / 真机 0 本）。

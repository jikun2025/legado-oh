# 鸿蒙版书源兼容性详细说明

> 面向书源作者 / 搬运者 / 使用者：解释 legado 书源在鸿蒙版（本项目）上的**真实支持范围**，
> 逐条列出「安卓能用、鸿蒙不能用」的根因，以及**书源侧怎么改写能修好**、
> **引擎侧我们修了什么**。所有结论都来自 178 源真机批量测试 + 离线复现校准，不是猜测。
>
> 适用版本：v0.2.6（规则引擎 `core/RuleEngine.ets`、`core/HtmlNode.ets`、`core/CssSelector.ets`、
> `core/JsonRules.ets`、`core/BookSourceManager.ets`、`core/HttpEngine.ets`）。
> 历史沿革见文末「引擎级修复日志」。

---

## 〇、一句话结论

鸿蒙版**没有 JS 引擎**（ArkTS 禁 `eval`，也不嵌入 Rhino/JSC 跑书源脚本）。
书源里凡是真正执行 JavaScript 的语法（`@js:`、`<js>`、`@js:` 变体、`java:`）一律不支持；
其余 legado「选择器 + 取值后缀 + 替换链」的声明式规则是**按 jsoup 真实行为重实现**的，
绝大多数书源无需修改即可运行。剩余不兼容点分四类，每类在第二节给出修法。

---

## 一、支持矩阵（v0.2.6 实测）

### 书源顶层字段

| 字段 | 支持 | 说明 |
|---|---|---|
| `bookSourceUrl` / `bookSourceName` / `bookSourceGroup` / `bookSourceComment` | ✅ | URL 尾部 `#xxx` fragment（legado 用户常拿它当备注/防重复标记）不会影响解析 |
| `bookSourceType` | ✅ | 0 文本 / 1 音频（音频按文本处理显示） |
| `bookSourceUrl` 缺协议 | ✅ | 加载时自动补 `https://`（与 legado 一致） |
| `searchUrl` | ✅ | 含 `{{key}}` `{{page}}` `{{...表达式}}` 模板；支持 `URL,{options}` 语法（POST / body / headers / method / charset）；无 key 占位时按 `key/searchKey/keyword/q/wd/s...` 常见参数名回退重试 |
| `exploreUrl` | ✅ | `名称::URL` 多榜单、`&&` 分页组、`{page}` 模板、相对路径自动补全、`&` 换行分组 |
| `header` | ✅ | JSON 字符串或按行 `k: v`；**但见 §四.4：乱设 UA 会被 WAF 拦** |
| `enabledCookieJar` | ✅ | 内置 Cookie 池按 origin 存取 `set-cookie` |
| `ruleSearch` / `ruleExplore` / `ruleBookInfo` / `ruleToc` / `ruleContent` | ✅ | 字段名与 legado 3.x 完全一致 |
| `ruleContent.ruleRegex`（数组） | ⚠️ | 仅识别 `sourceRegex` / `replaceRegex` 两条 |
| `ruleBookInfo.init` | ✅ | 支持其中 `@put:` 预存变量 |
| `ruleBookInfo.tocUrl` | ✅ | **见 §二.1：大量"目录为空"是源缺这个字段** |
| `ruleToc.nextTocUrl` | ⚠️ | 字段可导入，**目录分页续接未实现**（见 §二.4） |
| `ruleExplore.ruleType` / 各规则 `ruleType: 1` | ✅ | JSON 源分支（见 §三） |
| `customOrder` / `weight` / `checkKeyWord` | ✅ | |

### 规则 DSL 语法

| 语法 | 支持 | 说明 |
|---|---|---|
| CSS 选择器 | ✅ | `tag`、`.class`、`#id`、`[attr]`、`[attr=v]`、`[attr*=v]`、`[attr^=v]`、`[attr$=v]`、`[attr~=v]`、后代（空格）、子级 `>`、逗号分组 |
| legado 别名 | ✅ | `class.x` ≡ `.x`、`tag.a` ≡ `a`、`id.y` ≡ `#y` |
| 伪类 | ✅ | `:eq(n)`（可为负）、`:first-child`、`:last-child`、`:nth-of-type(n)` |
| 索引 | ✅ | `p.0`（0 基）、`a.1`、`text.关键字`（按文本内容选元素） |
| `!N` 排除 | ✅ | `.content!0` = 取列表但去掉第 0 个 |
| 取值后缀 | ✅ | `@text`、`@html`（自动净化，见 §二.3）、`@textNodes`、`@ownText`、`@href`、`@src`、`@content`（正文智能提取）、`@innerHTML`、`@outerHTML`、`@任意属性名` |
| 裸方法名 | ✅ | `chapterUrl: "href"`（不带 `@`）按 legado 惯用写法识别为取值后缀，不当 CSS 标签——**这是 v0.2.4 修的最大的一个坑，见 §二.2** |
| 链式规则 | ✅ | `id.sitebox@tag.dl`、`.other@object@a:nth-of-type(1)@text`：每段独立选择，中间断链即空 |
| `||` 回退 | ✅ | 左值空则取右支（支持链式元素级回退） |
| `&&` 拼接 | ✅ | 多规则结果全部拼接 |
| `%%` 随机 | ✅ | 随机取一支（防反爬常用） |
| `##` 替换链 | ✅ | `##regex@@replacement##`、`##regex##`（删除），替换串支持 `$1` 引用；多次链式 |
| xpath 子集 | ⚠️ | 支持 `//tag[n]/tag/m`（`[n]` = **同名兄弟 1 基位置**，legado 老式语义）；复杂谓词（`[@id='x']`、`text()`、`contains()` 等）不支持，返回空 |
| `@css:` / `+@css:` 前缀 | ✅ | 剥前缀后按 CSS 走 |
| `@put:{name:"rule"}` / `@get:{name}` | ✅ | 条目级变量池：先求 `name`（含 put），其余字段 `@get:` 取（与 legado 执行顺序一致） |
| `@js:` / `<js>` / `java:` | ❌ | **不支持**。批量测试会明确报「使用了鸿蒙版不支持的规则 @js:」。改写思路见 §二.4 |
| `@js:xxx` 之外的 Rhino 隐式调用（如 `@json:`, `Element.class` 反射） | ❌ | 同上 |

### JSON 源（`ruleType: 1`）

`bookList` 支持 `$.data.list[*].book` 路径子集（`$` 根、`.` 层级、`[*]` 数组展开、`[n]` 下标）；
五处（search / explore / bookinfo / toc / content）按 `ruleType` 自动分流。
JSON 源内的 `@js:` 同样不支持。

---

## 二、症状 → 根因 → 修法（书源作者自查清单）

按出现频率排序。每一条都是引擎**已修复的 bug** 或**已对齐的行为**——列出是为了让你知道
旧版为什么坏、以及你的书源里哪些写法值得顺手改掉（对 legado 安卓版也无害）。

### 1. 「发现页/详情页正常，点开书目录为空、无法阅读」

**根因**：`ruleBookInfo` 缺 `tocUrl`。legado 缺省把**详情页当目录页**抓，
而很多站详情页只列「最新章节」十几条、有的干脆没有 `<a>` 列表 → 目录必空。
安卓 legado 上这类源往往"看起来能用"是因为作者把目录规则同时塞进了详情页能蒙中的选择器。

**修法（源侧，一行）**：在 `ruleBookInfo` 补 `tocUrl` 指向真正的目录页：

```json
"ruleBookInfo": {
  "tocUrl": ".download a.0@href",
  ...
}
```

取不到独立目录页时，用 `@put:` 从详情页 URL 推导：
`"init": "@put:{tocUrl:'{{bookUrl}}catalog/'}"` + `"tocUrl": "@get:{tocUrl}"`。

> 起点 m.qidian.com 站实测：补 `tocUrl: ".chapter-box a@href"`（或直接
> `bookUrl` + `/catalog/`）后目录 283 章全出。

### 2. 「大部分源正文解析为空」（v0.2.4 最大宗根因）

**根因**：`chapterUrl: "href"`（裸 `href`/`text`，不带 `@`）这类 legado 社区高频写法，
早期被当成 CSS 标签选择器（找 `<href>` 标签）→ 取空 → 章节 URL 回退成目录页 → 正文必空。
174 源里 **79 条**踩这个坑。

**引擎已修**：`applyElementRule` 识别裸内置方法名（`href`/`text`/`textNodes`…）转为取值后缀；
另加 `firstDescendantHref` 兜底（条目内第一个后代 `<a>` 的 href）。

**作者建议**：规范写法仍是 `chapterUrl: "@href"` 或 `"a@href"`；裸 `href` 能用但依赖引擎宽容。

### 3. 「正文夹杂一堆 `<div>`、`<script>`、乱码实体」

**根因**：`ruleContent.content` 用 `@html` 的源（174 源里 115 条），旧引擎原样返回 HTML 串。

**引擎已修（v0.2.4）**：`@html` 结果命中 HTML 特征时自动走 `htmlToPlainText()`：
去 script/style → 块级标签转换行 → 剥标签 → 实体解码 → 空白折叠。

**作者建议**：优先 `@text` / `@textNodes` / `@content`；`@content`（`@@` 前段选择器 + 智能正文提取）
在小说站效果最好。安卓上 `@html` 也走清洗，两版行为现已一致。

### 4. 「规则里有 `@js:` 的源不工作」

**引擎明确不支持**（批量测试报错带提示）。常见 JS 用法与鸿蒙版改写对照：

| 原 JS 写法 | 声明式替代（鸿蒙版/legado 都支持） |
|---|---|
| `content: "<js>result = ...拼接...</js>"` | `content: '.content@textNodes&&.foot@text'` 用 `&&` 拼接 |
| `bookUrl: "@js:result = ''+baseUrl+m.url"` | `bookUrl: 'm.url'`，相对路径引擎自动按 `bookSourceUrl` 绝对化（legado 同行为） |
| `searchUrl: "@js:...拼URL..."` | 直接模板：`/search.html?key={{key}}&p={{page}}` |
| `chapterUrl: "@js:取第N页章节"` | 用 `ruleBookInfo.tocUrl` 直达完整目录页 |
| `nextTocUrl: "@js:翻页"` | ⚠️ `nextTocUrl` 声明式字段鸿蒙版**目录分页未实现**（见下），能改成单页全目录就改成单页 |
| `@js:` 做 UA/cookie 魔术 | 用 `header` 字段 + `enabledCookieJar: true` |
| `coverUrl: "@js:...正则..."` | `##` 替换链：`coverUrl: '.pic img@src##@@/small/##/big/'` |

> **`nextTocUrl`（目录分页）现状**：字段可导入，续接逻辑未实现（低优先待办）。
> 依赖它的源（如抖音系 `option@value`）目录只出第一页。
> 源侧可用 `tocUrl` 指向「全部目录」页规避；正文的 `nextContentUrl` 已支持（见 §二.5）。

### 5. 「正文只有第一段，后面的章节分页内容没了」

**根因**：小说站把长章拆成 `xxx_2.html`、`xxx_3.html`。安卓 legado 靠 `nextContentUrl` 续接。

**引擎已修（v0.2.4）**：`nextContentUrl` 支持自动翻页拼接（≤5 页、visited 去环、
前 120 字符重复检测防死循环）。

**作者写法**：

```json
"ruleContent": {
  "content": ".content@textNodes",
  "nextContentUrl": "text.下一页@href"
}
```

`text.下一页` = 按可见文本选元素（v0.2.4 新增），对应 `<a>下一页</a>` 这类无 class 链接。
没有语义文本的站点用 `select` 属性谓词或 xpath 子集定位。

### 6. 「发现页能开但解析 0 本」（v0.1.x 最大宗根因）

**根因**：链式列表规则 `bookList: "id.sitebox@tag.dl"`、`"class.l@tag.ul@tag.li"` 早期实现
遇 `@` 直接返回根节点（假阳性"1 条"），子规则取不到值。

**引擎已修（v0.1.8）**：链式每段独立选择元素（`chainSelectElements`），中间断链即空。

**受益**：新笔趣阁 / BL书阁 / 奇书网络 / QQ阅读 等 20-30 本/页全恢复。

### 7. 「个别站整页解析不出任何东西」

**根因 A（HTML 解析器）**：站点输出病态标签，如 `<a href="http://x.html"">全本`（游离引号）。
旧标签扫描把任意 `"` 当引号态起点，一路吞到文档结尾。
**已修**：仅 `=` 之后的引号才算属性值定界符（HTML5 语义）。去读书系 0 → 15 本。

**根因 B（xpath `[n]` 语义）**：`//div[5]/div[2]/...` 这类 wrlwx/4020xs 系老规则，
`[n]` 按「同名兄弟序号」数（不是全部子节点）。
**已修**：`siblingPos` 语义实现。排查这类问题先 dump DOM 按同名兄弟计数核对，别急着怪站点改版。

**根因 C（origin 计算）**：`bookSourceUrl` 带尾部 `#`（如 `https://book.sfacg.com#`）时，
旧 `originOf` 把 `#` 吃进 origin → 拼接出非法 URL → 服务器返回首页。
**已修**（v0.1.7）：先剥 `#` / `?` 再取 origin。

### 8. 「同一套规则，一个站 OK 一个站空」

检查 `bookSourceUrl` 尾部 fragment（`#🎃`、`#cookie`、`#onede`）——引擎现已兼容；
但**源数据本身笔误**引擎救不了：如墨辰系曾有 `http://www.xbiquge.lacookie`
（`la` 后 fragment 连写，丢了 `#`）。导入报「URL 无效」先肉眼看 URL 拼没拼错。

### 9. 「正文有乱码 / 中文变问号方块」

GBK/GB2312 站点：鸿蒙 `@ohos.net.http` 以 STRING 返回，**依赖站点响应头 charset 或 UTF-8**。
无 charset 声明的 GBK 老站可能乱码——源侧修法：优先选有 `charset` 头或已转 UTF-8 的镜像域名；
或在 `header` 里加 `Accept-Charset: utf-8`（部分站会转）。
数字实体漏分号（`&#19996` 不带 `;`）已容错（v0.2.4）。

### 10. 「批量测试 FAIL：SSL / 404 / 超时 / DNS」

**不是引擎问题**。判死前先 `curl -I` 核对：站点迁移（qudushu.org→quduwx.net、
xbiquge.la→ibiqugu.net、wrlwx.com→4020xs.com 等一大批换域）书源里旧域名靠 301 仍活，
**建议直接把 `bookSourceUrl` 改成最终域**，减少握手与超时。

---

## 三、HTTP / 站点层陷阱（改源前先确认不是站的事）

1. **gzip 假象**：抓样本自查时 `curl` 必须带 `--compressed`，否则存回的是 gzip 裸流（`1f 8b` 头），
   后续解析全空是假象。鸿蒙 `@ohos.net.http` 会自动处理 `Content-Encoding: gzip`，
   批测以真机为准（曾被推翻的案例：56书库离线判死、真机 OK）。
2. **自定义 header 反噬**：起点系实测设自定义 UA 导致发现页整体超时——**能不设 `header` 就不设**，
   引擎默认带移动端 UA。
3. **WAF 挑战页**：www.qidian.com 对程序化请求返回 `202 + probe.js`（响应头 `X-WAF-UUID`）。
   换 m 域（m.qidian.com 返回纯服务端渲染 HTML）或在 `exploreUrl` 里只挂不被 WAF 拦的路径。
4. **跳转壳页**：`<script>location=...</script>` 空壳页（响应体几百 KB 内联混淆 JS）。
   引擎对超大响应（>2MB 级）直接报「响应过大，疑似无效页面」防 OOM；
   这类站点需要找**服务端渲染**的路径写源（`noscript` 里的链接、`?only=html` 之类参数）。
5. **重定向与相对 URL**：`resolveUrl` 按 `bookSourceUrl` 的 origin 补全相对链接，与 legado 一致；
   协议相对 `//host/path` 自动补协议。

---

## 四、离线复现方法（修自己的源之前，先复现）

本项目开发时用的离线验证思路，任何人都可以复刻：

1. 抓页面存本地：`curl -sL --compressed -A "Mozilla/5.0 ..." 'https://站点/list/1.html' > sample.html`
   （存完 `xxd | head -2` 确认不是 gzip）。
2. 用浏览器/编辑器核对 DOM 结构：列表容器真实 class/id、同名兄弟序号（xpath `[n]` 用）、
   章节 `<a>` 的 href 形态（绝对 / 相对 / 协议相对 / JS 跳转）。
3. 对照本文支持矩阵写规则；链式规则**从第一段开始逐段加**，每加一段跑一次批量测试看变化。
4. 应用内「书源管理 → 批量测试」输出 `OK/FAIL + 消息`，两轮取并集消网络抖动。
   日志 tag `legado-oh`（hilog：`[toc]` / `[content]` 前缀）可定位是哪一步取空。

---

## 五、引擎级修复日志（为什么你现在看到的规则「古怪但能用」）

按版本记录引擎对齐 legado 的全部动作，方便回溯某条规则在旧版为什么坏：

| 版本 | 修复 | 影响 |
|---|---|---|
| v0.1.2 | 书源 URL 缺协议补全 | 无协议 bookSourceUrl 可用 |
| v0.1.3 | JSON 分支（`ruleType:1`）| JSON 源全线打通 |
| v0.1.7 | `originOf` 剥 `#`/`?`；exploreUrl 相对补全 | sfacg 等 0 本源转 OK |
| v0.1.8 | 链式 `analyzeElements` 断链修复；xpath 子集 + `//` 首段递归；HTML 引号态修复；`selectWithIndex` 索引 | 可用率 86 → 121/178（两轮并集 130） |
| v0.2.4 | 裸方法名后缀（79 源）；`@html` 净化（115 源）；`text.关键字` 选择器；`!N` 排除；`nextContentUrl` 分页续接；实体漏分号容错；**坏目录缓存自愈**（旧引擎解析的坏 TOC——章节 URL 全部等于目录页——检测到即强制重解析） | 「正文解析为空」类投诉清零；《瘸子的剑》等自动分页拼接 |
| v0.2.5 | 死源清退基准（112 条复检 29 条判死） | 整合测试集 174 → 142 |

**可用率基线**（发现页批量测试）：v0.1.0 首测 86/178 → v0.1.8 单轮 121/178（68%）、两轮并集 130/178（73%）→ v0.2.4 后规则不匹配类清零、剩余 FAIL 全部为站点侧（死站/改版/WAF/证书）。

---

## 六、给 legado 上游的兼容性说明（为什么这些修改不需要上游跟进）

本文件列出的全部「引擎级修复」都是把**自研 ArkTS 引擎拉齐到 legado(jsoup+Rhino) 语义**，
不引入任何 legado 没有的语法。也就是说：**按本矩阵写的书源在安卓 legado 上同样工作**；
鸿蒙版只是对「社区常见偷懒写法」（裸 `href`、`@html`、缺 `tocUrl`）更宽容或更严格到什么程度的差别。
写源时以 legado 官方文档为准绳、以本文为差异清单，即可双端通吃。

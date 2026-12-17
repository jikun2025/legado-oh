# 阅库（legado-oh）

鸿蒙原生阅读 —— 用 **ArkTS 原生实现**的 HarmonyOS（NEXT / API 12+）阅读器，规则引擎与书源 JSON 格式兼容安卓开源阅读 [Legado](https://github.com/gedoor/legado) 3.x。

A native HarmonyOS (ArkTS) reader compatible with Legado 3.x book-source JSON rules. No JavaScript engine: the rule DSL is re-implemented from scratch in ArkTS.

> **本项目不提供、不内置、不发布任何书源或书籍内容。** 它是一个"读书工具"，书源需使用者自行导入。工程 `rawfile` 中的占位示例源仅指向本机开发反代（`10.0.2.2`），对普通用户无效。

---

## 缘起与致谢

- **[gedoor/legado](https://github.com/gedoor/legado)**（安卓"开源阅读"，GPL-3.0）：本项目**书源 JSON 字段与规则 DSL 完全以其 3.x 格式为基准**。规则引擎（选择器 / `@text` 后缀 / `||` 回退 / `##` 替换链 / `@put`/`@get` 等）的语义均按 legado（jsoup + Rhino）的实际行为逆向对齐，过程中做了大量真机批量测试校准。本项目为**格式兼容的原创重实现**，未移植 legado 代码；依其精神同样采用 GPL-3.0 发布。
- **[mgz0227/legado-Harmony](https://github.com/mgz0227/legado-Harmony)**：社区较早的鸿蒙 ArkTS 原生移植（闭源、仅分发 HAP）。最初我是它的用户，在 HarmonyOS 7.0 真机上反馈过书源解析与听书保活问题（issue [#441](https://github.com/mgz0227/legado-Harmony/issues/441)）。由于上游暂停维护、修复无法落地，决定另起炉灶，把"书源兼容性"这件事从头做扎实——这是本项目的主要差异点。

## 功能一览

| 模块 | 说明 |
|---|---|
| 书源 | legado 3.x 书源 JSON 导入（本地文件 / URL）、批量测试、书源管理（搜索/置顶/分组） |
| 发现 / 搜索 | 发现页榜单（含分页）、多源聚合搜索（并发限流）、书源内搜索 |
| 书籍 | 详情页（简介/目录/缓存）、一键换源（阅读进度自动迁移）、章节缓存 + 预取 + 整本缓存 |
| 阅读 | 翻页动画（仿真/覆盖/滑动）、字体/行距/边距、亮度、自动翻页、状态栏沉浸策略 |
| 听书 | 系统 TTS（CoreSpeechKit）+ **本地离线 TTS**（嵌入 [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) 鸿蒙 HAR：vits / matcha / kokoro / piper 语音包 zip 导入）、悬浮播放小窗、句间停顿/语速/音调 |
| 本地书 | TXT（自动目录规则）、EPUB；OPDS 书库浏览 |
| 其他 | 阅读/听书历史、书架、备份目录导出、关于页更新日志 |

除 `sherpa_onnx`（官方鸿蒙 HAR，含 arm64/x86_64 预编译 .so）外**零第三方依赖**，纯系统 API（`@ohos.net.http`、ArkUI、关系型数据库、文件 IO）。

## 窗口与状态栏策略

- 默认**非沉浸式**：系统让出状态栏与底部手势条，所有界面 UI 结构上不可能与手机信息栏重叠。
- **仅小说正文阅读页**进入时切真全屏（文字延伸到屏幕边缘），退出自动恢复；阅读期间打开的子页面按 `avoidArea` 自动避让。
- 阅读页可设置"隐藏状态栏"（纯阅读全屏）。

## 构建

环境：DevEco Studio（API 26 SDK，compatibleSdkVersion `5.0.0(12)`），Node（DevEco 自带即可）。

```bash
ohpm install                       # 拉取 sherpa_onnx HAR
hvigorw assembleHap --mode module -p product=default --no-daemon
```

产物：`entry/build/default/outputs/default/entry-default-unsigned.hap`（未签名）。

## 安装

未签名 HAP 不能直接安装，需先完成**调试签名**，任选其一：

1. DevEco Studio 打开本工程 → File > Project Structure > Signing Configs 勾选 **Automatically generate signature**（登录华为账号），再 `Build Hap`；
2. 手机上安装"小白 App 调试助手"一类调试工具，登录同一华为账号后把未签名 HAP 推给手机，由其走云端自动签名安装。

书源导入：`我的 → 书源管理 → 导入`（本地文件 / URL）。

## 书源兼容性（重点）

鸿蒙版没有 JS 引擎，legado 规则中依赖 Rhino 的部分无法原样运行；同时自研规则引擎要覆盖 jsoup 选择器的真实方言。两者差异就是"书源在安卓能用、鸿蒙不能用"的全部原因。

- 引擎级兼容性修复的完整清单、原理与代码级说明： **[docs/booksource-compat.md](docs/booksource-compat.md)**
- 如果你是书源作者/维护者，遇到"发现页 0 本 / 正文解析为空 / 正文夹杂网页代码"等症状，按该文档的**症状 → 根因 → 修法**逐项排查，绝大多数书源可以不改规则、或只做很小的规则改写就能在鸿蒙版工作。

## 许可

GPL-3.0-only（见 [LICENSE](LICENSE)）。书源格式版权归 legado 项目；本项目不验证、不分发任何第三方书源。

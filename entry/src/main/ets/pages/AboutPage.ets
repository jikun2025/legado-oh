// 关于页：应用标识 + 版本号（取自 bundleManager，与 app.json5 一致）+ 历史更新记录
// 顶部深棕栏与「我的」页一致；更新记录按版本时间线排列，最新在前

import { router } from '@kit.ArkUI';
import { bundleManager } from '@kit.AbilityKit';
import { ttsControl } from '../tts/TtsControl';

const BROWN: string = '#795548';
const RED: string = '#E53935';
const T1: string = '#212121';
const T2: string = '#616161';
const T3: string = '#9E9E9E';

class LogVer {
  ver: string = '';
  date: string = '';
  items: string[] = [];

  constructor(ver: string, date: string, items: string[]) {
    this.ver = ver;
    this.date = date;
    this.items = items;
  }
}

// 历史更新记录（与每次交付装机对应，最新在前）
const CHANGELOG: LogVer[] = [
  new LogVer('0.2.6', '2026-12-16', [
    '窗口策略重构：应用界面整体不再占用手机顶部状态栏区域——书架/发现/搜索/我的及全部二级页面由系统让出状态栏与手势条，内容不可能再与信息栏重叠',
    '仅小说正文阅读页进入时切换真全屏（文字延伸到屏幕边缘、利用状态栏区域），退出阅读自动恢复常规布局',
    '阅读页打开的语音/朗读设置等子页面在全屏期间正确避让状态栏',
    '「起点🎃(镜像v7)」书源在最新版上全链路复检通过（发现/详情/目录/正文/翻页），并整合进整合测试书源文件（142 → 143 个）'
  ]),
  new LogVer('0.2.5', '2026-12-16', [
    '发现页书源列表新增搜索框：按名称 / 分组 / URL 即时过滤',
    '发现页书源支持置顶：置顶优先排序，取消置顶，标记跨重启持久保存',
    '修复书籍详情页「换源」「缓存管理」弹窗跑到屏幕顶部、与手机状态栏重叠的问题：弹窗改为贴底弹出，并避让底部手势条',
    '整合测试书源清退 32 个失效源（连接重置 / 证书异常 / 超时），174 → 142 个'
  ]),
  new LogVer('0.2.4', '2026-12-16', [
    '正文解析引擎大修：支持裸方法名规则（如 chapterUrl:"href"），修复大量书源「正文解析为空」',
    '正文 HTML 自动净化：去标签/脚本/样式、实体解码、段落换行，正文不再夹杂网页代码符号',
    '新增 text.关键字 选择器（如 text.下一页@href）与 !N 排除语法（如 .content!0）',
    '正文分页续接：支持 nextContentUrl，一页正文自动翻页拼全',
    '实体解码容错：兼容漏写分号的数字实体（中文小说站常见）；目录条目链接解析失败时跳过而非回退目录页',
    '旧版坏目录缓存自愈：检测到全部章节链接相同的历史坏数据时自动重新解析目录；详情页「刷新目录」改为强制重解析'
  ]),
  new LogVer('0.2.3', '2026-12-16', [
    '应用图标再次更换：金色圆盘翻书+书签+光弧徽标（用户提供设计稿），桌面/启动窗全链路适配'
  ]),
  new LogVer('0.2.2', '2026-12-16', [
    '修复换源后刷新目录闪退：HTML 解析器大页面内存爆炸（slice 复制全文），改为零拷贝扫描',
    '搜索/换源多源并发限流（同时最多 6 源），超大响应页拦截报错不再拖垮进程'
  ]),
  new LogVer('0.2.1', '2026-12-16', [
    '应用中文名正式定为「阅库」：桌面名称、关于页同步更新'
  ]),
  new LogVer('0.2.0', '2026-12-16', [
    '书架点书先进入书籍详情页：可看简介/目录/缓存，支持一键换源（并发检索其它源，阅读进度自动迁移）',
    '朗读进行中自动显示悬浮小窗（仿番茄）：可暂停/停止/切句/收缩为小圆徽，回到听书页自动收起',
    '应用图标全新设计'
  ]),
  new LogVer('0.1.9', '2026-12-15', [
    'TTS 语速改为可拖动滑杆（0.5–2.0 连续调节），保留快捷档位',
    '阅读布局新增上/下边距设置；修复部分页面最末一行文字被裁掉的问题',
    '翻页动画全面重做：仿真翻页两段缓动，封面/滑动增加前缘阴影与底层压暗过渡',
    '书架封面改为 3:4 书籍比例，圆角投影与无封面渐变书封美化',
    'OPDS 书库提速：目录缓存、HTTP/2、下一页后台预取',
    '新增「关于」页（本页面）；合并 112 个可用书源'
  ]),
  new LogVer('0.1.8', '2026-12-15', [
    '收尾修复剩余规则不匹配源：链式 bookList 解析等引擎 bug',
    '178 源批量测试重跑，通过数提升至 121'
  ]),
  new LogVer('0.1.7', '2026-12-15', [
    '书源 JSON 规则全链路打通（搜索/发现/详情/目录/正文）',
    'originOf 相对路径修复：安轻小说等 0 本源转 OK',
    '两轮批量测试并集报告：116/178 可用'
  ]),
  new LogVer('0.1.6', '2026-12-15', [
    '书源 JSON 导入分支崩溃修复'
  ]),
  new LogVer('0.1.5', '2026-12-14', [
    '174 源批量测试闭环：导入→批量测试→失败根因分类报告'
  ]),
  new LogVer('0.1.4', '2026-12-14', [
    'TTS 朗读提示与稳定性修复；起点镜像书源直连版导出'
  ]),
  new LogVer('0.1.3', '2026-12-14', [
    '起点镜像 v7 发现页打通；POST 源端到端验证（UI 自动化导入+搜索）'
  ]),
  new LogVer('0.1.2', '2026-12-14', [
    'POST 搜索表单源支持（options/表单体），30 个 POST 源受益'
  ]),
  new LogVer('0.1.1', '2026-12-13', [
    '签名与模拟器/真机安装流程打通；阅读页细节修复'
  ]),
  new LogVer('0.1.0', '2026-12-12', [
    '首个版本：书架、书源管理、搜索、发现、阅读、TTS 朗读基础框架'
  ])
];

@Entry
@Component
struct AboutPage {
  @StorageProp('safeTopVp') safeTop: number = 0;
  @StorageProp('safeBottomVp') safeBottom: number = 0;
  @State verName: string = '';
  @State verCode: number = 0;

  aboutToAppear(): void {
    ttsControl.autoFloatShow(); // 朗读中进入设置类页面：自动弹出悬浮小窗
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      this.verName = info.versionName;
      this.verCode = info.versionCode;
    } catch (e) {
      // 取不到时留空，界面显示「—」
    }
  }

  @Builder
  logBlock(lv: LogVer, isLatest: boolean) {
    Column({ space: 7 }) {
      Row({ space: 8 }) {
        Text('v' + lv.ver)
          .fontSize(14).fontWeight(FontWeight.Bold)
          .fontColor(isLatest ? RED : T1)
        Text(lv.date).fontSize(11).fontColor(T3)
        if (isLatest) {
          Text('当前版本')
            .fontSize(10).fontColor('#FFFFFF')
            .backgroundColor(RED).borderRadius(9)
            .padding({ left: 8, right: 8, top: 2, bottom: 2 })
        }
      }
      .width('100%')

      ForEach(lv.items, (it: string) => {
        Row({ space: 7 }) {
          Circle().width(4).height(4).fill(isLatest ? RED : '#C9C1B4')
          Text(it)
            .fontSize(12).fontColor(T2).lineHeight(18)
            .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }, (it: string) => it)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 16, right: 16, top: 13, bottom: 13 })
    .backgroundColor('#FFFFFF')
    .borderRadius(10)
    .border({ width: isLatest ? 1 : 0, color: '#F3D9D9' })
  }

  build() {
    Column() {
      // 顶栏：与「我的」页同款深棕
      Row({ space: 10 }) {
        Text('‹')
          .fontSize(26).fontColor('#FFFFFF')
          .padding({ left: 4, right: 4, top: 2 })
          .onClick(() => {
            router.back();
          })
        Text('关于').fontSize(19).fontWeight(FontWeight.Medium).fontColor('#FFFFFF')
      }
      .width('100%')
      .height(52 + this.safeTop)
      .padding({ left: 10, right: 16, top: this.safeTop })
      .backgroundColor(BROWN)

      Scroll() {
        Column() {
          // ===== 应用标识 =====
          Column({ space: 9 }) {
            Stack() {
              Column()
                .width(76).height(76).borderRadius(18)
                .linearGradient({ angle: 135, colors: [[BROWN, 0.0], ['#A1887F', 1.0]] })
                .shadow({ radius: 12, color: 'rgba(0,0,0,0.20)', offsetY: 4 })
              Text('阅').fontSize(38).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
            }
            Text('阅库').fontSize(21).fontWeight(FontWeight.Bold).fontColor(T1)
            Text('版本 ' + (this.verName.length > 0 ? this.verName : '—')
              + (this.verCode > 0 ? ('（' + this.verCode + '）') : ''))
              .fontSize(12).fontColor(T3)
            Text('原生鸿蒙离线小说阅读器 · 兼容 legado 书源生态')
              .fontSize(11).fontColor(T3)
          }
          .width('100%')
          .padding({ top: 26, bottom: 22 })
          .alignItems(HorizontalAlign.Center)

          // ===== 更新记录 =====
          Text('历史更新记录')
            .fontSize(12).fontColor(RED).fontWeight(FontWeight.Bold)
            .width('100%')
            .padding({ left: 4, bottom: 8 })
          Column({ space: 10 }) {
            ForEach(CHANGELOG, (lv: LogVer, idx: number) => {
              this.logBlock(lv, idx === 0)
            }, (lv: LogVer) => lv.ver)
          }
          .width('100%')

          // ===== 底部信息 =====
          Column({ space: 4 }) {
            Text('本应用为个人学习项目，书源与内容版权归属原站点')
              .fontSize(10).fontColor(T3)
            Text('HarmonyOS · ArkTS · API 12+')
              .fontSize(10).fontColor('#BDBDBD')
          }
          .width('100%')
          .alignItems(HorizontalAlign.Center)
          .padding({ top: 20 })

          Row().width('100%').height(30 + this.safeBottom)
        }
        .width('100%')
        .padding({ left: 16, right: 16 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
    }
    .width('100%').height('100%')
    .backgroundColor('#F7F4EF')
  }
}

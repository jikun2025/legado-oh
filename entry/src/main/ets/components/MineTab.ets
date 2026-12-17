// 「我的」页：与安卓版 legado 5.x 的「我的」结构一致
// 结构：深棕顶栏（我的 + ？）→ 白色行列表（红色线性图标 + 标题 + 灰色副标题 + 右箭头）
//       → 红色分组标题「设置 / 其他」→ 底部 Tab（由 Index 提供）
// 参照高保真原型 legado-reader-full.html 的 mineScene（真机截图 05_me.png）

import { promptAction, router } from '@kit.ArkUI';
import { clearAllCache } from '../core/CacheStore';
import { prefGetString } from '../core/AppContext';

class ExtraArg {
  kind: string = 'replace';

  constructor(k: string) {
    this.kind = k;
  }
}

function openExtra(kind: string): void {
  router.pushUrl({ url: 'pages/ExtraSettingsPage', params: new ExtraArg(kind) });
}

const BROWN: string = '#795548';
const RED: string = '#E53935';
const T1: string = '#212121';
const T3: string = '#9E9E9E';
const LINE: string = '#F0F0F0';

@Component
export struct MineTab {
  @State webOn: boolean = false;
  @State themeMode: string = '跟随系统';
  @State replaceCount: number = 0;
  @State markCount: number = 0;
  @StorageProp('safeTopVp') safeTop: number = 0;
  @StorageProp('safeBottomVp') safeBottom: number = 0;

  aboutToAppear(): void {
    this.refreshCounts();
  }

  onPageShow(): void {
    this.refreshCounts();
  }

  async refreshCounts(): Promise<void> {
    const r = await prefGetString('replace_rules', '');
    if (r.length > 0) {
      try {
        this.replaceCount = (JSON.parse(r) as Object[]).length;
      } catch (e) {
        this.replaceCount = 0;
      }
    } else {
      this.replaceCount = 0;
    }
    const m = await prefGetString('all_bookmarks', '');
    if (m.length > 0) {
      try {
        this.markCount = (JSON.parse(m) as Object[]).length;
      } catch (e) {
        this.markCount = 0;
      }
    } else {
      this.markCount = 0;
    }
    this.themeMode = await prefGetString('theme_mode', '跟随系统');
  }

  replaceSub(): string {
    return this.replaceCount > 0 ? ('已启用 ' + this.replaceCount + ' 条规则') : '配置正文替换规则';
  }

  markSub(): string {
    return this.markCount > 0 ? ('共 ' + this.markCount + ' 条书签') : '查看全部书签';
  }

  async confirmClearCache(): Promise<void> {
    const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
      title: '清空缓存',
      message: '将删除所有章节正文缓存（书架与目录保留，重新联网可读）。确定吗？',
      buttons: [
        { text: '取消', color: T3 },
        { text: '清空', color: RED }
      ]
    });
    if (res.index === 1) {
      clearAllCache();
      promptAction.showToast({ message: '已清空正文缓存' });
    }
  }

  private todo(name: string): void {
    promptAction.showToast({ message: name + '：鸿蒙版暂未实现该设置项' });
  }

  // 行：图标 +（标题 / 副标题）+ 右侧附件
  @Builder
  cell(icon: string, title: string, sub: string, action: () => void) {
    Row({ space: 13 }) {
      Text(icon)
        .fontSize(19).fontColor(RED).width(26).textAlign(TextAlign.Center)
      Column({ space: 3 }) {
        Text(title).fontSize(14).fontColor(T1).fontWeight(FontWeight.Medium)
        if (sub.length > 0) {
          Text(sub).fontSize(11).fontColor(T3)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Text('›').fontSize(16).fontColor('#BDBDBD')
    }
    .width('100%')
    .constraintSize({ minHeight: 58 })
    .padding({ left: 16, right: 16, top: 11, bottom: 11 })
    .backgroundColor('#FFFFFF')
    .border({ width: { bottom: 1 }, color: LINE })
    .onClick(action)
  }

  @Builder
  groupLabel(title: string) {
    Text(title)
      .fontSize(12).fontColor(RED).fontWeight(FontWeight.Bold)
      .width('100%')
      .padding({ left: 14, right: 14, top: 8, bottom: 8 })
      .backgroundColor('#F5F5F5')
  }

  // 行：图标 +（标题 / 副标题）+ 右侧胶囊值（主题模式）
  @Builder
  cellPill(icon: string, title: string, sub: string, pill: string, action: () => void) {
    Row({ space: 13 }) {
      Text(icon)
        .fontSize(19).fontColor(RED).width(26).textAlign(TextAlign.Center)
      Column({ space: 3 }) {
        Text(title).fontSize(14).fontColor(T1).fontWeight(FontWeight.Medium)
        Text(sub).fontSize(11).fontColor(T3)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Text(pill)
        .fontSize(11).fontColor('#424242')
        .backgroundColor('#E0E0E0')
        .borderRadius(12)
        .padding({ left: 10, right: 10, top: 4, bottom: 4 })
    }
    .width('100%')
    .constraintSize({ minHeight: 58 })
    .padding({ left: 16, right: 16, top: 11, bottom: 11 })
    .backgroundColor('#FFFFFF')
    .border({ width: { bottom: 1 }, color: LINE })
    .onClick(action)
  }

  // 行：图标 +（标题 / 副标题）+ 右侧开关
  @Builder
  cellSwitch(icon: string, title: string, sub: string) {
    Row({ space: 13 }) {
      Text(icon)
        .fontSize(19).fontColor(RED).width(26).textAlign(TextAlign.Center)
      Column({ space: 3 }) {
        Text(title).fontSize(14).fontColor(T1).fontWeight(FontWeight.Medium)
        Text(sub).fontSize(11).fontColor(T3)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Stack({ alignContent: this.webOn ? Alignment.End : Alignment.Start }) {
        Row()
          .width(38).height(21).borderRadius(11)
          .backgroundColor(this.webOn ? RED : '#CFCFCF')
        Circle()
          .width(17).height(17).fill('#FFFFFF')
          .margin({ left: 2, right: 2 })
      }
      .width(38).height(21)
    }
    .width('100%')
    .constraintSize({ minHeight: 58 })
    .padding({ left: 16, right: 16, top: 11, bottom: 11 })
    .backgroundColor('#FFFFFF')
    .border({ width: { bottom: 1 }, color: LINE })
    .onClick(() => {
      this.webOn = !this.webOn;
      promptAction.showToast({ message: this.webOn ? 'Web 服务已开启（仅界面示意）' : 'Web 服务已关闭' });
    })
  }

  build() {
    Column() {
      // 顶栏：深棕 + 白色标题 + 右侧帮助
      Row() {
        Text('我的').fontSize(19).fontWeight(FontWeight.Medium).fontColor('#FFFFFF')
        Blank()
        Text('?')
          .fontSize(19).fontColor('#FFFFFF')
          .padding({ left: 10, right: 4 })
          .onClick(() => {
            this.todo('帮助');
          })
      }
      .width('100%')
      .height(52 + this.safeTop)
      .padding({ left: 16, right: 8, top: this.safeTop })
      .backgroundColor(BROWN)

      Scroll() {
        Column() {
          // ===== 书源与规则 =====
          this.cell('▤', '书源管理', '创建/导入/编辑/管理书源', () => {
            router.pushUrl({ url: 'pages/BookSourcePage' });
          })
          this.cell('≡', 'TXT 目录规则', '配置 TXT 分章正则', () => {
            openExtra('txtToc');
          })
          this.cell('▤', 'OPDS 书库', '接入 Calibre-Web / COPS 等标准书库', () => {
            router.pushUrl({ url: 'pages/OpdsPage' });
          })
          this.cell('♫', '语音包', '离线合成音色（sherpa-onnx 本地引擎）', () => {
            router.pushUrl({ url: 'pages/VoicePage' });
          })
          this.cell('⇄', '替换', this.replaceSub(), () => {
            openExtra('replace');
          })
          this.cell('文', '词典规则', '字词映射（简繁/异体字）', () => {
            openExtra('dict');
          })
          this.cellPill('◐', '主题模式', '选择你喜欢的主题', this.themeMode, () => {
            openExtra('theme');
          })
          this.cellSwitch('◎', 'Web 服务', '网页编辑书源与阅读')

          // ===== 设置 =====
          this.groupLabel('设置')
          this.cell('⇩', '备份与还原', 'WebDAV 设置/导入旧数据', () => {
            router.pushUrl({ url: 'pages/BackupPage' });
          })
          this.cell('◑', '主题设置', '界面与颜色相关设置', () => {
            openExtra('theme');
          })
          this.cell('❖', '其他设置', '自动缓存/音量键翻页等', () => {
            openExtra('other');
          })
          this.cell('⌫', '清空正文缓存', '保留书架与目录，仅删章节文件', () => {
            this.confirmClearCache();
          })

          // ===== 其他 =====
          this.groupLabel('其他')
          this.cell('▥', '书签', this.markSub(), () => {
            openExtra('bookmark');
          })
          this.cell('ⓘ', '关于', '版本信息与历史更新记录', () => {
            router.pushUrl({ url: 'pages/AboutPage' });
          })

          Row().width('100%').height(56 + this.safeBottom)   // 底部留白：避开 Tab 栏与手势条

        }
        .width('100%')
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
    }
    .width('100%').height('100%')
    .backgroundColor('#FFFFFF')
  }
}

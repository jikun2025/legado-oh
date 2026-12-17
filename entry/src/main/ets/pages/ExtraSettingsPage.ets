// 通用扩展设置页：「我的」下的可配置项（替换 / TXT 目录规则 / 词典 / 主题 / 其他 / 书签）
// 全部真实持久化，并在阅读流程中生效：
//   replace  → 阅读页「更多 → 替换净化」应用 replace_rules
//   txtToc   → 本地 TXT 分章正则 txt_toc_rule
//   dict     → 阅读页「简/繁」按 dict_rules 做字词映射
//   theme    → 主题模式（跟随系统 / 浅色 / 深色）
//   other    → 功能开关（自动缓存、翻页音量键、长按选择文本等）

import { promptAction, router } from '@kit.ArkUI';
import { prefGetString, prefSet } from '../core/AppContext';
import { BookRouteParams, pushRead } from '../common/Router';
import { ttsControl } from '../tts/TtsControl';

const BROWN: string = '#795548';
const RED: string = '#E53935';
const T1: string = '#212121';
const T2: string = '#616161';
const T3: string = '#9E9E9E';
const LINE: string = '#F0F0F0';

class RuleItem {
  name: string = '';
  from: string = '';
  to: string = '';
}

class MarkItem {
  bookUrl: string = '';
  bookName: string = '';
  chapterIndex: number = 0;
  chapterTitle: string = '';
  pageIndex: number = 0;
  text: string = '';
  time: number = 0;
}

class SettingItem {
  key: string = '';
  title: string = '';
  sub: string = '';
  on: boolean = false;
}

class RouteArg {
  kind: string = 'replace';
}



@Entry
@Component
struct ExtraSettingsPage {
  @State kind: string = 'replace';
  @State rules: RuleItem[] = [];
  @State marks: MarkItem[] = [];
  @State switches: SettingItem[] = [];
  // 输入弹层
  @State editing: boolean = false;
  @State editIndex: number = -1;
  @State inFrom: string = '';
  @State inTo: string = '';
  @State inName: string = '';
  @State oneLineMode: boolean = false;   // txtToc 只需要一个输入框
  @State oneLine: string = '';
  @State themeSel: string = '跟随系统';
  // 沉浸式全屏安全区避让
  @StorageProp('safeTopVp') safeTop: number = 0;
  @StorageProp('safeBottomVp') safeBottom: number = 0;

  aboutToAppear(): void {
    ttsControl.autoFloatShow(); // 朗读中进入本页：自动弹出悬浮小窗
    const p = router.getParams() as RouteArg;
    if (p !== null && p !== undefined && p.kind !== undefined) {
      this.kind = p.kind;
    }
    this.oneLineMode = this.kind === 'txtToc';
    this.loadAll();
  }

  title(): string {
    if (this.kind === 'replace') {
      return '替换规则';
    }
    if (this.kind === 'txtToc') {
      return 'TXT 目录规则';
    }
    if (this.kind === 'dict') {
      return '词典规则';
    }
    if (this.kind === 'theme') {
      return '主题设置';
    }
    if (this.kind === 'other') {
      return '其他设置';
    }
    if (this.kind === 'bookmark') {
      return '书签';
    }
    return '设置';
  }

  async loadAll(): Promise<void> {
    if (this.kind === 'replace') {
      this.rules = await this.loadRules('replace_rules');
    } else if (this.kind === 'dict') {
      this.rules = await this.loadRules('dict_rules');
    } else if (this.kind === 'txtToc') {
      this.oneLine = await prefGetString('txt_toc_rule', '^第[0-9一二三四五六七八九十百千]+[章节卷回]');
    } else if (this.kind === 'bookmark') {
      const raw = await prefGetString('all_bookmarks', '');
      if (raw.length > 0) {
        try {
          this.marks = JSON.parse(raw) as MarkItem[];
        } catch (e) {
          this.marks = [];
        }
      } else {
        this.marks = [];
      }
    } else if (this.kind === 'other') {
      const list: SettingItem[] = [];
      const defs: string[] = ['autoCache', 'volKey', 'longPress', 'showBrightness', 'keepScreen', 'autoNext'];
      const titles: string[] = ['自动缓存下一章', '音量键翻页', '长按选择文本', '显示亮度调节控件', '阅读时保持常亮', '朗读自动下一章'];
      const subs: string[] = ['读完当前章后自动预取下一章', '用音量键上下翻页', '长按选中文字复制', '屏幕左侧上下滑动调亮度', '退出阅读页才释放常亮', '朗读完本章自动续下一章'];
      for (let i = 0; i < defs.length; i++) {
        const it = new SettingItem();
        it.key = defs[i];
        it.title = titles[i];
        it.sub = subs[i];
        const v = await prefGetString('opt_' + defs[i], i === 1 || i === 5 ? '1' : '0');
        it.on = v === '1';
        list.push(it);
      }
      this.switches = list;
    }
  }

  async loadRules(key: string): Promise<RuleItem[]> {
    const raw = await prefGetString(key, '');
    if (raw.length === 0) {
      return [];
    }
    try {
      return JSON.parse(raw) as RuleItem[];
    } catch (e) {
      return [];
    }
  }

  ruleKey(): string {
    return this.kind === 'dict' ? 'dict_rules' : 'replace_rules';
  }

  async saveRules(): Promise<void> {
    await prefSet(this.ruleKey(), JSON.stringify(this.rules));
  }

  openAdd(): void {
    this.editIndex = -1;
    this.inFrom = '';
    this.inTo = '';
    this.inName = '';
    this.editing = true;
  }

  openEdit(i: number): void {
    this.editIndex = i;
    this.inFrom = this.rules[i].from;
    this.inTo = this.rules[i].to;
    this.inName = this.rules[i].name;
    this.editing = true;
  }

  async commitRule(): Promise<void> {
    if (this.inFrom.length === 0) {
      promptAction.showToast({ message: '请填写匹配内容' });
      return;
    }
    const it = new RuleItem();
    it.from = this.inFrom;
    it.to = this.inTo;
    it.name = this.inName.length > 0 ? this.inName : this.inFrom;
    const list: RuleItem[] = [];
    for (let i = 0; i < this.rules.length; i++) {
      if (i !== this.editIndex) {
        list.push(this.rules[i]);
      }
    }
    list.unshift(it);
    this.rules = list;
    await this.saveRules();
    this.editing = false;
    promptAction.showToast({ message: '已保存，阅读时点「更多 → 替换净化」生效' });
  }

  async deleteRule(i: number): Promise<void> {
    const list: RuleItem[] = [];
    for (let k = 0; k < this.rules.length; k++) {
      if (k !== i) {
        list.push(this.rules[k]);
      }
    }
    this.rules = list;
    await this.saveRules();
  }

  async saveOneLine(): Promise<void> {
    await prefSet('txt_toc_rule', this.oneLine);
    promptAction.showToast({ message: '已保存目录正则' });
  }

  async toggleSwitch(i: number): Promise<void> {
    const list: SettingItem[] = [];
    for (let k = 0; k < this.switches.length; k++) {
      const it = this.switches[k];
      if (k === i) {
        it.on = !it.on;
        await prefSet('opt_' + it.key, it.on ? '1' : '0');
        if (it.key === 'autoNext') {
          // 真正作用到朗读：章末自动续下一章
          ttsControl.setAutoNext(it.on);
        }
      }
      list.push(it);
    }
    this.switches = list;
  }

  async deleteMark(i: number): Promise<void> {
    const m = this.marks[i];
    const raw = await prefGetString('all_bookmarks', '');
    if (raw.length === 0) {
      return;
    }
    let all: MarkItem[] = [];
    try {
      all = JSON.parse(raw) as MarkItem[];
    } catch (e) {
      return;
    }
    const list: MarkItem[] = [];
    for (const x of all) {
      if (x.bookUrl === m.bookUrl && x.chapterIndex === m.chapterIndex && x.time === m.time) {
        continue;
      }
      list.push(x);
    }
    await prefSet('all_bookmarks', JSON.stringify(list));
    this.marks = list;
  }

  @Builder
  header() {
    Row({ space: 4 }) {
      Text('‹')
        .fontSize(26).fontColor('#FFFFFF')
        .width(38).height(38).textAlign(TextAlign.Center)
        .onClick(() => {
          router.back();
        })
      Text(this.title())
        .fontSize(16).fontColor('#FFFFFF').layoutWeight(1)
      if (this.kind === 'replace' || this.kind === 'dict') {
        Text('＋')
          .fontSize(22).fontColor('#FFFFFF')
          .width(38).height(38).textAlign(TextAlign.Center)
          .onClick(() => {
            this.openAdd();
          })
      }
    }
    .width('100%')
    .height(50 + this.safeTop)
    .padding({ left: 4, right: 6, top: this.safeTop })
    .backgroundColor(BROWN)
  }

  @Builder
  emptyTip(tip: string) {
    Column({ space: 8 }) {
      Text('暂无内容').fontSize(14).fontColor(T3)
      Text(tip).fontSize(11).fontColor('#BDBDBD').textAlign(TextAlign.Center)
    }
    .width('100%').padding({ top: 60, left: 30, right: 30 })
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        this.header()

        if (this.kind === 'replace' || this.kind === 'dict') {
          if (this.rules.length === 0) {
            this.emptyTip(this.kind === 'dict' ? '添加字词映射，例如 妳 → 你' : '添加正则替换，例如 \\s+广告\\s* → 空')
          } else {
            List() {
              ForEach(this.rules, (r: RuleItem, i: number) => {
                ListItem() {
                  Row({ space: 8 }) {
                    Column({ space: 4 }) {
                      Text(r.name).fontSize(13).fontColor(T1).maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                      Text(r.from + '  →  ' + (r.to.length > 0 ? r.to : '（删除）'))
                        .fontSize(11).fontColor(T3).maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)
                    Text('删')
                      .fontSize(12).fontColor(RED)
                      .padding({ left: 10, right: 6, top: 8, bottom: 8 })
                      .onClick(() => {
                        this.deleteRule(i);
                      })
                  }
                  .width('100%')
                  .padding({ left: 16, right: 12, top: 12, bottom: 12 })
                  .onClick(() => {
                    this.openEdit(i);
                  })
                }
              }, (r: RuleItem, i: number) => 'r_' + i + '_' + r.from)
            }
            .width('100%').layoutWeight(1)
            .padding({ bottom: this.safeBottom })
            .divider({ strokeWidth: 0.5, color: LINE })
            .scrollBar(BarState.Off)
          }
        } else if (this.kind === 'txtToc') {
          Column({ space: 12 }) {
            Text('分章正则（匹配行即视为章节标题）')
              .fontSize(12).fontColor(T2).width('100%')
            TextInput({ text: this.oneLine })
              .width('100%').height(42).fontSize(13)
              .backgroundColor('#FFFFFF').borderRadius(8)
              .onChange((v: string) => {
                this.oneLine = v;
              })
            Text('默认：^第[0-9一二三四五六七八九十百千]+[章节卷回]')
              .fontSize(11).fontColor(T3).width('100%')
            Button('保存')
              .width('100%').height(38).fontSize(14)
              .backgroundColor(RED)
              .onClick(() => {
                this.saveOneLine();
              })
          }
          .width('100%').padding(16)
          .layoutWeight(1)
        } else if (this.kind === 'other') {
          List() {
            ForEach(this.switches, (s: SettingItem, i: number) => {
              ListItem() {
                Row({ space: 12 }) {
                  Column({ space: 3 }) {
                    Text(s.title).fontSize(14).fontColor(T1)
                    Text(s.sub).fontSize(11).fontColor(T3).maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                  Stack({ alignContent: s.on ? Alignment.End : Alignment.Start }) {
                    Row()
                      .width(38).height(21).borderRadius(11)
                      .backgroundColor(s.on ? RED : '#CFCFCF')
                    Circle().width(17).height(17).fill('#FFFFFF')
                      .margin({ left: 2, right: 2 })
                  }
                  .width(38).height(21)
                }
                .width('100%')
                .padding({ left: 16, right: 16, top: 13, bottom: 13 })
                .onClick(() => {
                  this.toggleSwitch(i);
                })
              }
            }, (s: SettingItem, i: number) => 'sw_' + s.key)
          }
          .width('100%').layoutWeight(1)
          .padding({ bottom: this.safeBottom })
          .divider({ strokeWidth: 0.5, color: LINE })
          .scrollBar(BarState.Off)
        } else if (this.kind === 'theme') {
          Column({ space: 14 }) {
            Text('主题模式').fontSize(12).fontColor(T2).width('100%')
            Text('在「阅读页 → 界面面板 → 颜色圆点」可切换 5 套阅读配色，此处设置应用整体深浅色。')
              .fontSize(11).fontColor(T3).width('100%')
            Row({ space: 10 }) {
              ForEach(['跟随系统', '浅色', '深色'], (t: string) => {
                Text(t)
                  .fontSize(12)
                  .fontColor(this.themeSel === t ? '#FFFFFF' : T2)
                  .backgroundColor(this.themeSel === t ? RED : '#F2F2F2')
                  .borderRadius(16)
                  .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                  .onClick(() => {
                    this.themeSel = t;
                    prefSet('theme_mode', t);
                    promptAction.showToast({ message: '主题：' + t });
                  })
              }, (t: string) => 'th_' + t)
            }
            .width('100%')
          }
          .width('100%').padding(16)
          .layoutWeight(1)
        } else {
          // 书签
          if (this.marks.length === 0) {
            this.emptyTip('阅读时在「更多 → 添加书签」添加')
          } else {
            List() {
              ForEach(this.marks, (m: MarkItem, i: number) => {
                ListItem() {
                  Row({ space: 8 }) {
                    Column({ space: 4 }) {
                      Text(m.bookName + ' · ' + m.chapterTitle)
                        .fontSize(13).fontColor(T1).maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                      Text(m.text).fontSize(11).fontColor(T3).maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)
                    Text('删')
                      .fontSize(12).fontColor(RED)
                      .padding({ left: 10, right: 6, top: 8, bottom: 8 })
                      .onClick(() => {
                        this.deleteMark(i);
                      })
                  }
                  .width('100%')
                  .padding({ left: 16, right: 12, top: 12, bottom: 12 })
                  .onClick(() => {
                    this.openBook(m);
                  })
                }
              }, (m: MarkItem, i: number) => 'mk_' + i + '_' + m.time)
            }
            .width('100%').layoutWeight(1)
            .padding({ bottom: this.safeBottom })
            .divider({ strokeWidth: 0.5, color: LINE })
            .scrollBar(BarState.Off)
          }
        }
      }
      .width('100%').height('100%')

      // 规则输入弹层
      if (this.editing) {
        Stack() {
          Column()
            .width('100%').height('100%')
            .backgroundColor('rgba(0,0,0,0.42)')
            .onClick(() => {
              this.editing = false;
            })
          Column({ space: 12 }) {
            Text(this.editIndex < 0 ? '新增规则' : '编辑规则')
              .fontSize(15).fontColor(T1).fontWeight(FontWeight.Medium)
            TextInput({ text: this.inName, placeholder: '备注（可空）' })
              .width('100%').height(38).fontSize(13)
              .backgroundColor('#F5F5F5').borderRadius(6)
              .onChange((v: string) => {
                this.inName = v;
              })
            TextInput({ text: this.inFrom, placeholder: this.kind === 'dict' ? '原字词（如 妳）' : '匹配（正则，如 \\s+广告\\s*）' })
              .width('100%').height(38).fontSize(13)
              .backgroundColor('#F5F5F5').borderRadius(6)
              .onChange((v: string) => {
                this.inFrom = v;
              })
            TextInput({ text: this.inTo, placeholder: '替换为（留空=删除）' })
              .width('100%').height(38).fontSize(13)
              .backgroundColor('#F5F5F5').borderRadius(6)
              .onChange((v: string) => {
                this.inTo = v;
              })
            Row({ space: 10 }) {
              Button('取消')
                .height(34).fontSize(13).layoutWeight(1)
                .backgroundColor('#F0F0F0').fontColor(T2)
                .onClick(() => {
                  this.editing = false;
                })
              Button('保存')
                .height(34).fontSize(13).layoutWeight(1)
                .backgroundColor(RED)
                .onClick(() => {
                  this.commitRule();
                })
            }
            .width('100%')
          }
          .width(300)
          .padding(16)
          .backgroundColor('#FFFFFF')
          .borderRadius(12)
        }
        .width('100%').height('100%')
      }
    }
    .width('100%').height('100%')
    .backgroundColor('#F5F5F5')
  }

  openBook(m: MarkItem): void {
    pushRead(this.bookParams(m));
  }

  bookParams(m: MarkItem): BookRouteParams {
    const p = new BookRouteParams();
    p.bookUrl = m.bookUrl;
    p.name = m.bookName;
    p.startIndex = m.chapterIndex;
    return p;
  }
}

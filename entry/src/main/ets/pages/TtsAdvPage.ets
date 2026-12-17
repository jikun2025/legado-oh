// 朗读高级设置页：音调 / 句间停顿 / 断句规则 / 读音纠正（多音字）
// ------------------------------------------------------------------
// 说明：断句与读音替换都在应用层完成（两个引擎共用），音调在系统引擎走原生 pitch，
//      在本地引擎用「降速合成 + 重采样升调」实现（净语速不变）。

import { promptAction, router } from '@kit.ArkUI';
import { ttsControl } from '../tts/TtsControl';
import { globalTts } from '../tts/TtsEngine';
import { ttsSettings } from '../tts/TtsPrefs';
import { ReadRule, DEFAULT_SPLIT, splitSentences, applyRules } from '../tts/TtsTypes';

const BROWN: string = '#795548';
const RED: string = '#E53935';
const T1: string = '#212121';
const T2: string = '#616161';
const T3: string = '#9E9E9E';
const LINE: string = '#EEEEEE';

const PITCHES: number[] = [0.85, 0.95, 1.0, 1.05, 1.15];
const PAUSES: number[] = [0, 60, 150, 300];
const MIN_LENS: number[] = [6, 12, 20, 36];
const MAX_LENS: number[] = [60, 120, 200, 300];
const SAMPLE: string = '重庆银行的董事长重新调整了重要文件，他说这事儿还得再商量。';

// 标点开关芯片：@Prop 响应状态变化（@Builder 值传递在 ArkUI 里不会刷新）
@Component
struct MarkChip {
  @Prop label: string = '';
  @Prop on: boolean = false;
  onTap: () => void = () => {
  };

  build() {
    Text(this.label)
      .fontSize(12)
      .fontColor(this.on ? '#FFFFFF' : '#424242')
      .backgroundColor(this.on ? BROWN : '#F0F0F0')
      .borderRadius(14)
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      .onClick(() => {
        this.onTap();
      })
  }
}

@Entry
@Component
struct TtsAdvPage {
  @State pitch: number = 1.0;
  @State pauseMs: number = 60;
  @State marks: string = DEFAULT_SPLIT.marks;
  @State minLen: number = DEFAULT_SPLIT.minLen;
  @State maxLen: number = DEFAULT_SPLIT.maxLen;
  @State rules: ReadRule[] = [];
  @State fromTxt: string = '';
  @State toTxt: string = '';
  @State engine: string = 'system';
  @State busy: string = '';
  @State preview: string = '';
  // 沉浸式全屏安全区避让
  @StorageProp('safeTopVp') safeTop: number = 0;
  @StorageProp('safeBottomVp') safeBottom: number = 0;

  aboutToAppear(): void {
    ttsControl.autoFloatShow(); // 朗读中进入本页：自动弹出悬浮小窗
    this.reload();
  }

  async reload(): Promise<void> {
    if (!ttsSettings.loaded) {
      await ttsSettings.load();
    }
    this.pitch = ttsSettings.pitch;
    this.pauseMs = ttsSettings.pauseMs;
    this.marks = ttsSettings.split.marks;
    this.minLen = ttsSettings.split.minLen;
    this.maxLen = ttsSettings.split.maxLen;
    this.rules = ttsSettings.rules.slice(0);
    // 从偏好读真实引擎（getEngine 只在会话中才更新）
    this.engine = await ttsControl.syncEnginePref();
  }

  // 句末标点：单个切换
  markOn(m: string): boolean {
    return this.marks.indexOf(m) >= 0;
  }

  async toggleMark(m: string): Promise<void> {
    let next = this.marks;
    if (next.indexOf(m) >= 0) {
      next = next.split(m).join('');
    } else {
      next = next + m;
    }
    if (next.length === 0) {
      promptAction.showToast({ message: '至少要保留一个句末标点' });
      return;
    }
    this.marks = next;
    await ttsSettings.setMarks(next);
    this.previewSentence();
  }

  // 一组标点同时开关（如「。！？」整体）
  allOn(set: string): boolean {
    for (const c of set.split('')) {
      if (this.marks.indexOf(c) < 0) {
        return false;
      }
    }
    return true;
  }

  async toggleSet(set: string): Promise<void> {
    let next = this.marks;
    if (this.allOn(set)) {
      for (const c of set.split('')) {
        next = next.split(c).join('');
      }
    } else {
      for (const c of set.split('')) {
        if (next.indexOf(c) < 0) {
          next = next + c;
        }
      }
    }
    if (next.length === 0) {
      promptAction.showToast({ message: '至少要保留一个句末标点' });
      return;
    }
    this.marks = next;
    await ttsSettings.setMarks(next);
    this.previewSentence();
  }

  // 用当前设置试切一句，直观看到结果
  previewSentence(): void {
    const sents = splitSentences(applyRules(SAMPLE, this.rules), ttsSettings.split);
    let head = '';
    for (let i = 0; i < sents.length && i < 3; i++) {
      head += (i > 0 ? ' ｜ ' : '') + sents[i];
    }
    this.preview = '切分结果（前 3 句）：' + head + (sents.length > 3 ? ' … 共 ' + sents.length + ' 句' : '');
  }

  async doPreview(): Promise<void> {
    this.busy = '正在合成试听…';
    try {
      ttsControl.pausePlay();
      if (this.engine === 'sherpa') {
        await globalTts.localEngine().ensureEngine();
      }
      const t0 = Date.now();
      await globalTts.preview(applyRules(SAMPLE, ttsSettings.rules));
      promptAction.showToast({ message: '试听完成（' + (Date.now() - t0) + ' ms）' });
    } catch (e) {
      promptAction.showToast({ message: '试听失败：' + (e instanceof Error ? e.message : String(e)), duration: 4000 });
    } finally {
      this.busy = '';
    }
  }

  async addRule(): Promise<void> {
    const f = this.fromTxt.trim();
    if (f.length === 0) {
      promptAction.showToast({ message: '请填写原词（要纠正读音的词）' });
      return;
    }
    await ttsSettings.addRule(f, this.toTxt.trim());
    this.rules = ttsSettings.rules.slice(0);
    this.fromTxt = '';
    this.toTxt = '';
    await ttsControl.refreshReadingRules();
    this.previewSentence();
  }

  async delRule(i: number): Promise<void> {
    await ttsSettings.removeRule(i);
    this.rules = ttsSettings.rules.slice(0);
    await ttsControl.refreshReadingRules();
    this.previewSentence();
  }

  async clearRules(): Promise<void> {
    await ttsSettings.clearRules();
    this.rules = [];
    await ttsControl.refreshReadingRules();
    this.previewSentence();
  }

  @Builder
  chip(text: string, on: boolean, cb: () => void) {
    Text(text)
      .fontSize(12)
      .fontColor(on ? '#FFFFFF' : '#424242')
      .backgroundColor(on ? BROWN : '#F0F0F0')
      .borderRadius(14)
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      .onClick(() => {
        cb();
      })
  }

  @Builder
  sectionTitle(t: string, sub: string) {
    Column({ space: 2 }) {
      Text(t).fontSize(13).fontColor(T1).fontWeight(FontWeight.Medium)
      if (sub.length > 0) {
        Text(sub).fontSize(10).fontColor(T3)
      }
    }
    .width('100%').alignItems(HorizontalAlign.Start)
    .padding({ left: 14, right: 14, top: 14, bottom: 6 })
  }

  @Builder
  topBar() {
    Row() {
      Text('‹')
        .fontSize(26).fontColor('#FFFFFF')
        .width(40).height(40).textAlign(TextAlign.Center)
        .onClick(() => {
          router.back();
        })
      Column({ space: 1 }) {
        Text('朗读设置').fontSize(16).fontColor('#FFFFFF')
        Text('断句 · 读音 · 音调 · 停顿').fontSize(10).fontColor('#E8DCD4')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Text('试听')
        .fontSize(13).fontColor('#FFFFFF')
        .padding({ left: 10, right: 12 })
        .onClick(() => {
          this.doPreview();
        })
    }
    .width('100%').height(52 + this.safeTop).padding({ left: 6, right: 6, top: this.safeTop })
    .backgroundColor(BROWN)
  }

  build() {
    Column() {
      this.topBar()
      Scroll() {
        Column({ space: 0 }) {
          // ===== 音调 =====
          Column({ space: 2 }) {
            Text('音调').fontSize(13).fontColor(T1).fontWeight(FontWeight.Medium)
            Text(this.engine === 'sherpa'
              ? '本地引擎：降速合成 + 重采样升调（净语速不变，极端值会有金属感）'
              : '系统引擎：透传原生 pitch 参数')
              .fontSize(10).fontColor(T3)
          }
          .width('100%').alignItems(HorizontalAlign.Start)
          .padding({ left: 14, right: 14, top: 14, bottom: 6 })
          Row({ space: 8 }) {
            ForEach(PITCHES, (p: number) => {
              this.chip(p === 1.0 ? '原始' : (p > 1 ? '↑' : '↓') + p.toFixed(2), Math.abs(this.pitch - p) < 0.005, () => {
                this.pitch = p;
                ttsSettings.setPitch(p);
                ttsControl.setPitch(p);
              })
            }, (p: number) => 'p' + p + (Math.abs(this.pitch - p) < 0.005 ? '_a' : '_b'))
          }
          .width('100%').padding({ left: 14, right: 14 })

          // ===== 句间停顿 =====
          this.sectionTitle('句间停顿', '上一句播完后插入的静音时长（只作用于本地引擎）')
          Row({ space: 8 }) {
            ForEach(PAUSES, (ms: number) => {
              this.chip(ms === 0 ? '不留' : ms + 'ms', this.pauseMs === ms, () => {
                this.pauseMs = ms;
                ttsSettings.setPauseMs(ms);
                ttsControl.setPauseMs(ms);
              })
            }, (ms: number) => 'ps' + ms + (this.pauseMs === ms ? '_a' : '_b'))
            Text(this.pauseMs + ' ms').fontSize(11).fontColor(T3)
          }
          .width('100%').padding({ left: 14, right: 14 })

          // ===== 断句 =====
          this.sectionTitle('句末标点', '朗读按这些标点切句；逗号也可切入（更碎、更易跟读）')
          ForEach([this.marks], (mk: string) => {
          Row({ space: 8 }) {
            MarkChip({ label: '。！？', on: this.allOn('。！？'), onTap: () => {
              this.toggleSet('。！？');
            } })
            MarkChip({ label: '；', on: this.markOn('；'), onTap: () => {
              this.toggleMark('；');
            } })
            MarkChip({ label: '…', on: this.markOn('…'), onTap: () => {
              this.toggleMark('…');
            } })
            MarkChip({ label: '，', on: this.markOn('，'), onTap: () => {
              this.toggleMark('，');
            } })
          }
          .width('100%').padding({ left: 14, right: 14 })
          }, (mk: string) => 'mk_' + mk)

          this.sectionTitle('最短成句字数', '不足该长度不与上一句合并切分，避免出现「好。」这类残句')
          Row({ space: 8 }) {
            ForEach(MIN_LENS, (n: number) => {
              this.chip(n + ' 字', this.minLen === n, () => {
                this.minLen = n;
                ttsSettings.setMinLen(n);
                this.previewSentence();
              })
            }, (n: number) => 'mn' + n + (this.minLen === n ? '_a' : '_b'))
          }
          .width('100%').padding({ left: 14, right: 14 })

          this.sectionTitle('单句最长字数', '超长句强制切分，防止单次合成超时/听感拖沓')
          Row({ space: 8 }) {
            ForEach(MAX_LENS, (n: number) => {
              this.chip(n + ' 字', this.maxLen === n, () => {
                this.maxLen = n;
                ttsSettings.setMaxLen(n);
                this.previewSentence();
              })
            }, (n: number) => 'mx' + n + (this.maxLen === n ? '_a' : '_b'))
          }
          .width('100%').padding({ left: 14, right: 14 })

          if (this.preview.length > 0) {
            Text(this.preview).fontSize(10).fontColor(T3)
              .width('100%').padding({ left: 14, right: 14, top: 8 })
          }

          // ===== 读音纠正 =====
          this.sectionTitle('读音纠正（多音字）',
            '引擎按词典取音，应用无法改词典；这里用「替换成同音写法」实现纠正，两种引擎都生效')
          Column({ space: 8 }) {
            Row({ space: 8 }) {
              TextInput({ text: this.fromTxt, placeholder: '原词，如 重庆' })
                .fontSize(12).height(36).layoutWeight(1)
                .onChange((s: string) => {
                  this.fromTxt = s;
                })
              TextInput({ text: this.toTxt, placeholder: '读作，如 崇庆' })
                .fontSize(12).height(36).layoutWeight(1)
                .onChange((s: string) => {
                  this.toTxt = s;
                })
            }.width('100%')
            Row({ space: 10 }) {
              Button('添加规则').height(32).fontSize(12).backgroundColor(RED)
                .onClick(() => {
                  this.addRule();
                })
              Text('留空「读作」= 删除该词（读字之间断开）').fontSize(10).fontColor(T3)
              Blank()
              if (this.rules.length > 0) {
                Text('清空').fontSize(11).fontColor(T3)
                  .onClick(() => {
                    this.clearRules();
                  })
              }
            }.width('100%')
          }
          .width('100%').padding({ left: 14, right: 14 })

          if (this.rules.length === 0) {
            Text('暂无规则。示例：重庆 → 崇庆，银行 → 银航，重要 → 众要')
              .fontSize(10).fontColor('#BDBDBD')
              .width('100%').padding({ left: 14, right: 14, top: 8 })
          } else {
            ForEach(this.rules, (r: ReadRule, i: number) => {
              Row() {
                Text(r.from).fontSize(12).fontColor(T1)
                Text(' → ').fontSize(12).fontColor(T3)
                Text(r.to.length > 0 ? r.to : '（断开/删除）').fontSize(12).fontColor(T2).layoutWeight(1)
                Text('删除').fontSize(11).fontColor(T3)
                  .onClick(() => {
                    this.delRule(i);
                  })
              }
              .width('100%').padding({ left: 14, right: 14, top: 9, bottom: 9 })
              .border({ width: { top: 1 }, color: LINE })
            }, (r: ReadRule, i: number) => r.from + '_' + i)
          }

          // ===== 生效说明 =====
          Column({ space: 4 }) {
            Text('生效范围')
              .fontSize(11).fontColor(T2)
            Text('· 断句、读音规则：对「重新开始朗读 / 切到下一章」的文本生效，当前已切好的句子不变。')
              .fontSize(10).fontColor(T3)
            Text('· 音调、停顿：立即生效，无需重新开始。')
              .fontSize(10).fontColor(T3)
            Text('· 段落边界（换行）始终切句，不受上面标点设置影响。')
              .fontSize(10).fontColor(T3)
          }
          .width('100%').alignItems(HorizontalAlign.Start)
          .padding({ left: 14, right: 14, top: 16, bottom: 24 + this.safeBottom })

          if (this.busy.length > 0) {
            Text(this.busy).fontSize(11).fontColor(RED)
              .width('100%').padding({ left: 14, right: 14, bottom: 16 })
          }
        }
        .width('100%')
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%').height('100%')
    .backgroundColor('#FFFFFF')
  }
}

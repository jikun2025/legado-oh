// 听书悬浮小窗（非模态子窗口的内容页）：跨页面持续显示播放状态与操作。
// 状态经 AppStorage 与 TtsPage 同步；点击卡片主体可回到主窗口的听书页。
// 两种形态（TTS_FLOAT_COLLAPSED）：展开=横条卡片；收缩=56vp 小圆徽（点击展开）。
// 窗口几何与 TtsControl.applyFloatMask 的 alpha 遮罩严格对应，改动需两侧同步：
//   展开态卡片必须贴窗顶、高 84vp；收缩态圆徽 56vp、左边距 12vp、垂直居中。
// 视觉与阅读页「朗读控制面板」（AudioPanel）同一语言：矢量图标（Rect/Polygon，
// 避免 Emoji 彩色不一致）+ 朗读主题红 #C0392B + 书首字封面块 + 句进度条。

import { common } from '@kit.AbilityKit';
import { getAbilityContext } from '../core/AppContext';
import { ttsControl, TTS_ACTIVE, TTS_PLAYING, TTS_BOOK, TTS_CHAPTER, TTS_SENT, TTS_SENT_TOTAL, TTS_TIMER, TTS_FLOAT_COLLAPSED } from '../tts/TtsControl';

const ACCENT_RED: string = '#C0392B';
const ICON_DARK: string = '#4E4E4E';
const ICON_FAINT: string = '#9E9E9E';

@Entry
@Component
struct TtsFloatPage {
  @StorageLink(TTS_ACTIVE) active: boolean = false;
  @StorageLink(TTS_PLAYING) playing: boolean = false;
  @StorageLink(TTS_BOOK) bookName: string = '';
  @StorageLink(TTS_CHAPTER) chapterTitle: string = '';
  @StorageLink(TTS_SENT) sent: number = -1;
  @StorageLink(TTS_SENT_TOTAL) sentTotal: number = 0;
  @StorageLink(TTS_TIMER) timerTxt: string = '未设置';
  @StorageLink(TTS_FLOAT_COLLAPSED) collapsed: boolean = false;

  // 句进度百分比（与 ReadPage.audioPct 同式）
  pct(): number {
    if (this.sentTotal <= 0) {
      return 0;
    }
    const p = Math.round(((this.sent + 1) / this.sentTotal) * 100);
    return p < 0 ? 0 : (p > 100 ? 100 : p);
  }

  openMain(): void {
    // 通过启动自身 Ability 回主窗口（EntryAbility 单例：会把已有主窗带到前台）
    try {
      const ctx: common.UIAbilityContext = getAbilityContext();
      ctx.startAbility({
        bundleName: 'com.yuedu.app',
        abilityName: 'EntryAbility'
      });
    } catch (e) {
      // ignore
    }
  }

  // 矢量三角图标（与 ReadPage 朗读栏同款：避免 ⏮/⏭/▶ 字符被渲染成彩色 Emoji）
  @Builder
  TriRight(size: number, color: string) {
    Polygon({ width: size, height: size })
      .points([[0, 0], [size, size / 2], [0, size]])
      .fill(color)
  }

  @Builder
  TriLeft(size: number, color: string) {
    Polygon({ width: size, height: size })
      .points([[size, 0], [0, size / 2], [size, size]])
      .fill(color)
  }

  build() {
    Stack({ alignContent: Alignment.BottomStart }) {
      if (!this.active) {
        Column()
          .width('100%').height('100%')
          .backgroundColor('#00000000')
      } else if (!this.collapsed) {
        // 展开态：卡片贴窗顶（84vp），底部 12vp 透明留白；
        // 其余区域由 TtsControl.applyFloatMask 的 alpha 遮罩裁成透明（不可见也不可点）。
        // 布局：卡片(84vp) + 弹性空白 —— 与遮罩条带（0..84vp）位置一致。
        // 三段式（与阅读页 AudioPanel 同语言）：书信息行 / 进度条 / 播控行。
        Column() {
          Column() {
            // ── 书信息行（30vp）：书首字块 + 书名/章节 + 收缩/关闭
            Row({ space: 8 }) {
              Column() {
                Text(this.bookName.length > 0 ? this.bookName.substring(0, 1) : '书')
                  .fontSize(13).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
              }
              .width(30).height(30)
              .justifyContent(FlexAlign.Center)
              .backgroundColor('#B39D8F').borderRadius(6)
              .onClick(() => {
                this.openMain();
              })
              Column({ space: 1 }) {
                Text(this.bookName)
                  .fontSize(12.5).fontWeight(FontWeight.Medium).fontColor('#212121')
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(this.chapterTitle)
                  .fontSize(9.5).fontColor('#8A8A8A')
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              .onClick(() => {
                this.openMain();
              })
              // 收缩为小圆徽（横线矢量）
              Row() {
                Row().width(11).height(2).borderRadius(1).backgroundColor('#8A8A8A')
              }
              .width(24).height(24)
              .justifyContent(FlexAlign.Center)
              .onClick(() => {
                void ttsControl.setFloatCollapsed(true);
              })
              // 仅收起悬浮窗（叉矢量：两条 45° 细线）
              Stack() {
                Rect().width(11).height(1.7).radius(0.8).fill(ICON_FAINT)
                  .rotate({ angle: 45 })
                Rect().width(11).height(1.7).radius(0.8).fill(ICON_FAINT)
                  .rotate({ angle: -45 })
              }
              .width(24).height(24)
              .onClick(() => {
                // 仅收起悬浮窗（朗读继续）；本会话内不再自动弹出
                ttsControl.dismissFloat();
              })
            }
            .width('100%')
            .height(30)

            // ── 进度条（4vp）
            Stack({ alignContent: Alignment.Start }) {
              Row().width('100%').height(3.5).borderRadius(2).backgroundColor('#E3E3E3')
              Row().width(this.pct() + '%').height(3.5).borderRadius(2).backgroundColor(ACCENT_RED)
            }
            .width('100%').height(3.5)
            .margin({ top: 6 })

            // ── 播控行（34vp）：句计数 + 上一句 / 播放 / 下一句 / 停止
            Row() {
              Text(this.sentTotal > 0 ? (this.sent + 1) + ' / ' + this.sentTotal + ' 句' :
                (this.timerTxt !== '未设置' ? '定时 · ' + this.timerTxt : '朗读中'))
                .fontSize(10).fontColor(ICON_FAINT)
                .maxLines(1)
              Blank()
              // 上一句
              Row({ space: 2 }) {
                Rect().width(2).height(10).radius(1).fill(ICON_DARK)
                this.TriLeft(9, ICON_DARK)
              }
              .height(34).width(38).justifyContent(FlexAlign.Center)
              .onClick(() => {
                ttsControl.jumpSentence(-1);
              })
              // 播放/暂停（主题红圆钮）
              Stack() {
                if (this.playing) {
                  Row({ space: 3.5 }) {
                    Rect().width(3.6).height(13).radius(1.4).fill('#FFFFFF')
                    Rect().width(3.6).height(13).radius(1.4).fill('#FFFFFF')
                  }
                } else {
                  // 右指向三角形质心偏包围盒中线约 size/6，左移补正落回圆心
                  Row() {
                    this.TriRight(13, '#FFFFFF')
                  }
                  .padding({ left: 4 })
                }
              }
              .width(34).height(34).borderRadius(17)
              .backgroundColor(this.playing ? '#D97B6E' : ACCENT_RED)
              .shadow({ radius: 8, color: 'rgba(192,57,43,0.35)', offsetY: 2 })
              .onClick(() => {
                ttsControl.togglePlay();
              })
              // 下一句
              Row({ space: 2 }) {
                this.TriRight(9, ICON_DARK)
                Rect().width(2).height(10).radius(1).fill(ICON_DARK)
              }
              .height(34).width(38).justifyContent(FlexAlign.Center)
              .onClick(() => {
                ttsControl.jumpSentence(1);
              })
              // 停止朗读（stopSession 内部会一并收起悬浮窗）
              Row() {
                Rect().width(11).height(11).radius(2.5).fill(ACCENT_RED)
              }
              .height(34).width(34).justifyContent(FlexAlign.Center)
              .onClick(() => {
                ttsControl.stopSession();
              })
            }
            .width('100%')
            .height(34)
            .margin({ top: 4 })
          }
          .width('100%')
          .height(84)
          .padding({ left: 12, right: 8, top: 8, bottom: 8 })
          .backgroundColor('#FFFFFF')
          .borderRadius(18)
          .shadow({ radius: 16, color: 'rgba(0,0,0,0.16)', offsetY: 3 })
          Column()
            .layoutWeight(1)
            .backgroundColor('#00000000')
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#00000000')
      } else {
        // 收缩态：56vp 小圆徽，左边距 12vp，在窗口内垂直居中（遮罩圆心=(40vp, mh/2)）。
        // 注意 Column 必须 alignItems(Start)：默认 Center 会把圆徽水平居中，
        // 与 applyFloatMask 的圆形遮罩（靠左、圆心 x=40vp）错位导致圆徽落在透明区。
        Column() {
          Column()
            .layoutWeight(1)
            .backgroundColor('#00000000')
          // 书首字 + 播放指示点（与展开态同一视觉语言）
          Stack() {
            Text(this.bookName.length > 0 ? this.bookName.substring(0, 1) : '书')
              .fontSize(21).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
            if (this.playing) {
              Column()
                .width(7).height(7)
                .backgroundColor('#FFD54F')
                .borderRadius(3.5)
                .position({ x: 39, y: 5 })
            }
          }
          .width(56).height(56)
          .borderRadius(28)
          .backgroundColor(ACCENT_RED)
          // Stack 子节点默认居中（align 默认 Center），无需 justifyContent——
          // StackAttribute 上没有该属性，写了会编译失败
          .shadow({ radius: 14, color: 'rgba(0,0,0,0.25)', offsetY: 2 })
          .onClick(() => {
            void ttsControl.setFloatCollapsed(false);
          })
          Column()
            .layoutWeight(1)
            .backgroundColor('#00000000')
        }
        .width('100%')
        .height('100%')
        .padding({ left: 12 })
        .alignItems(HorizontalAlign.Start)
        .backgroundColor('#00000000')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#00000000')
  }
}

// 听书悬浮小窗（TYPE_DIALOG 子窗口的内容页）：跨页面持续显示播放状态与操作。
// 状态经 AppStorage 与 TtsPage 同步；点击卡片主体可回到主窗口的听书页。
// 两种形态（TTS_FLOAT_COLLAPSED）：展开=横条卡片；收缩=56vp 小圆徽（点击展开）。
// 窗口几何与 TtsControl.applyFloatMask 的 alpha 遮罩严格对应，改动需两侧同步。

import { common } from '@kit.AbilityKit';
import { getAbilityContext } from '../core/AppContext';
import { ttsControl, TTS_ACTIVE, TTS_PLAYING, TTS_BOOK, TTS_CHAPTER, TTS_SENT, TTS_SENT_TOTAL, TTS_FLOAT_COLLAPSED } from '../tts/TtsControl';

@Entry
@Component
struct TtsFloatPage {
  @StorageLink(TTS_ACTIVE) active: boolean = false;
  @StorageLink(TTS_PLAYING) playing: boolean = false;
  @StorageLink(TTS_BOOK) bookName: string = '';
  @StorageLink(TTS_CHAPTER) chapterTitle: string = '';
  @StorageLink(TTS_SENT) sent: number = -1;
  @StorageLink(TTS_SENT_TOTAL) sentTotal: number = 0;
  @StorageLink(TTS_FLOAT_COLLAPSED) collapsed: boolean = false;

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
        Column() {
          Row({ space: 8 }) {
            // 封面符号
            Text('📖')
              .fontSize(19)
              .width(34).height(34)
              .textAlign(TextAlign.Center)
              .borderRadius(17)
              .backgroundColor('#EFE9DE')
              .onClick(() => {
                this.openMain();
              })
            Column({ space: 2 }) {
              Text(this.bookName)
                .fontSize(13).fontWeight(FontWeight.Medium).fontColor('#212121')
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              Text(this.chapterTitle + (this.sentTotal > 0 ? '  ' + (this.sent + 1) + '/' + this.sentTotal : ''))
                .fontSize(10).fontColor('#757575')
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            .onClick(() => {
              this.openMain();
            })
            Text('⏮')
              .fontSize(17).fontColor('#333333')
              .onClick(() => {
                ttsControl.jumpSentence(-1);
              })
            Text(this.playing ? '⏸' : '▶')
              .fontSize(17)
              .fontColor('#FFFFFF')
              .width(34).height(34)
              .textAlign(TextAlign.Center)
              .borderRadius(17)
              .backgroundColor(this.playing ? '#7A8FA6' : '#2E66A8')
              .onClick(() => {
                ttsControl.togglePlay();
              })
            Text('⏭')
              .fontSize(17).fontColor('#333333')
              .onClick(() => {
                ttsControl.jumpSentence(1);
              })
            Text('⏹')
              .fontSize(15).fontColor('#C62828')
              .onClick(() => {
                // 停止朗读：stopSession 内部会一并收起悬浮窗
                ttsControl.stopSession();
              })
            Text('▂')
              .fontSize(15).fontColor('#616161')
              .width(22).height(22)
              .textAlign(TextAlign.Center)
              .onClick(() => {
                void ttsControl.setFloatCollapsed(true);
              })
            Text('✕')
              .fontSize(14).fontColor('#9E9E9E')
              .onClick(() => {
                // 仅收起悬浮窗（朗读继续）；本会话内不再自动弹出
                ttsControl.dismissFloat();
              })
          }
          .width('100%')
          .height(84)
          .padding({ left: 12, right: 10 })
          .backgroundColor('#FFFFFF')
          .borderRadius(20)
          .shadow({ radius: 16, color: 'rgba(0,0,0,0.18)', offsetY: 3 })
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
          Row() {
            Text('📖')
              .fontSize(22)
              .textAlign(TextAlign.Center)
          }
          .width(56).height(56)
          .borderRadius(28)
          .backgroundColor('#2E66A8')
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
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

// 独立听书页（仿番茄小说 UI）：大字书名/章节、居中圆形播放键、
// 上一句/下一句、上一章/下一章、倍速、定时、系统音色、引擎切换、语音包、悬浮小窗。
// 播放状态全部来自 ttsControl + AppStorage（本页不直接碰 globalTts）。

import { router } from '@kit.ArkUI';
import { BookRouteParams, routeParams, pushRead } from '../common/Router';
import {
  ttsControl, TTS_ACTIVE, TTS_PLAYING, TTS_BOOK, TTS_CHAPTER, TTS_IDX, TTS_TOTAL,
  TTS_SENT, TTS_SENT_TOTAL, TTS_SPEED, TTS_ENGINE, TTS_PERSON, TTS_TIMER, TTS_MODELS, TTS_AUTO_NEXT,
  TTS_PITCH, TTS_RULES
} from '../tts/TtsControl';
import { ChipV } from '../components/ChipV';

const PERSONS: number[] = [0, 1, 2];
const PERSON_NAMES: string[] = ['默认女声', '男声', '温柔女声'];

@Entry
@Component
struct TtsPage {
  @State p: BookRouteParams = new BookRouteParams();
  @State starting: boolean = false;
  @State startError: string = '';
  @State panel: string = ''; // '' | 'timer' | 'voice'
  @StorageLink(TTS_ACTIVE) active: boolean = false;
  @StorageLink(TTS_PLAYING) playing: boolean = false;
  @StorageLink(TTS_BOOK) bookName: string = '';
  @StorageLink(TTS_CHAPTER) chapterTitle: string = '';
  @StorageLink(TTS_IDX) idx: number = 0;
  @StorageLink(TTS_TOTAL) total: number = 0;
  @StorageLink(TTS_SENT) sent: number = -1;
  @StorageLink(TTS_SENT_TOTAL) sentTotal: number = 0;
  @StorageLink(TTS_SPEED) speed: number = 1.0;
  @StorageLink(TTS_PITCH) pitch: number = 1.0;
  @StorageProp(TTS_RULES) rulesCnt: number = 0;
  @StorageLink(TTS_ENGINE) engine: string = 'system';
  @StorageLink(TTS_PERSON) person: number = 0;
  @StorageLink(TTS_TIMER) timerTxt: string = '未设置';
  @StorageLink(TTS_MODELS) modelsTxt: string = '无';
  @StorageLink(TTS_AUTO_NEXT) autoNext: boolean = true;
  // 沉浸式全屏安全区避让
  @StorageProp('safeTopVp') safeTop: number = 0;
  @StorageProp('safeBottomVp') safeBottom: number = 0;

  aboutToAppear(): void {
    this.p = routeParams();
    this.boot();
  }

  onPageShow(): void {
    // 听书页自带完整播控：进入时收起悬浮小窗
    ttsControl.autoFloatHide();
  }

  async boot(): Promise<void> {
    if (this.starting) {
      return;
    }
    this.starting = true;
    this.startError = '';
    try {
      await ttsControl.startSession(this.p, true);
    } catch (e) {
      this.startError = e instanceof Error ? e.message : String(e);
    }
    this.starting = false;
  }

  speedLabel(): string {
    return this.speed === 1.0 ? '原速' : this.speed.toFixed(2).replace(/0+$/, '').replace(/\.$/, '') + 'x';
  }
  @Builder
  Chip(text: string, on: boolean, cb: () => void) {
    Text(text)
      .fontSize(13)
      .fontColor(on ? '#FFFFFF' : '#333333')
      .backgroundColor(on ? '#2E66A8' : '#F0F0F0')
      .borderRadius(15)
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      .onClick(() => {
        cb();
      })
  }

  @Builder
  RoundBtn(icon: string, label: string, cb: () => void) {
    Column({ space: 6 }) {
      Text(icon)
        .fontSize(22)
        .fontColor('#333333')
        .width(52)
        .height(52)
        .textAlign(TextAlign.Center)
        .borderRadius(26)
        .backgroundColor('#FFFFFF')
        .shadow({ radius: 8, color: 'rgba(0,0,0,0.10)', offsetY: 2 })
      Text(label)
        .fontSize(11)
        .fontColor('#757575')
    }
    .onClick(() => {
      cb();
    })
  }

  @Builder
  TimerPanel() {
    Column({ space: 10 }) {
      Text('定时停止播放').fontSize(15).fontWeight(FontWeight.Medium)
      Row({ space: 8 }) {
        this.Chip('15 分钟', this.timerTxt === '15 分钟', () => {
          ttsControl.setTimerMin(15);
        })
        this.Chip('30 分钟', this.timerTxt === '30 分钟', () => {
          ttsControl.setTimerMin(30);
        })
        this.Chip('45 分钟', this.timerTxt === '45 分钟', () => {
          ttsControl.setTimerMin(45);
        })
        this.Chip('60 分钟', this.timerTxt === '60 分钟', () => {
          ttsControl.setTimerMin(60);
        })
      }
      Row({ space: 8 }) {
        this.Chip('本章结束', this.timerTxt === '本章结束', () => {
          ttsControl.setTimerChapterEnd();
        })
        this.Chip('取消定时', this.timerTxt === '未设置', () => {
          ttsControl.clearTimer();
        })
      }
      Text('当前定时：' + this.timerTxt).fontSize(12).fontColor('#757575')
      Text('音调').fontSize(15).fontWeight(FontWeight.Medium).margin({ top: 6 })
      ForEach([this.pitch], (pv: number) => {
      Row({ space: 8 }) {
        ChipV({ label: '偏低', on: this.pitch < 0.98, hue: '#795548', onTap: () => {
          ttsControl.setPitch(0.9);
        } })
        ChipV({ label: '原始', on: Math.abs(this.pitch - 1.0) < 0.02, hue: '#795548', onTap: () => {
          ttsControl.setPitch(1.0);
        } })
        ChipV({ label: '偏高', on: this.pitch > 1.02, hue: '#795548', onTap: () => {
          ttsControl.setPitch(1.1);
        } })
      }
      }, (pv: number) => 'pv_' + pv)
      Row({ space: 8 }) {
        Text('断句 / 多音字 / 停顿' + (this.rulesCnt > 0 ? '（读音规则 ' + this.rulesCnt + ' 条）' : ''))
          .fontSize(12).fontColor('#795548')
          .onClick(() => {
            this.panel = '';
            router.pushUrl({ url: 'pages/TtsAdvPage' });
          })
        Blank()
        Button('关闭').height(32).fontSize(13).backgroundColor('#E8E8E8').fontColor('#333333')
          .onClick(() => {
            this.panel = '';
          })
      }.width('100%').margin({ top: 4 })
    }
    .width('100%')
    .padding(16)
    .borderRadius({ topLeft: 16, topRight: 16 })
    .backgroundColor('#FFFFFF')
  }
  @Builder
  VoicePanel() {
    Column({ space: 10 }) {
      Text('TTS 引擎').fontSize(15).fontWeight(FontWeight.Medium)
      Row({ space: 8 }) {
        this.Chip('系统引擎', this.engine === 'system', () => {
          ttsControl.setEngine('system');
        })
        this.Chip('本地引擎 sherpa-onnx', this.engine === 'sherpa', () => {
          ttsControl.setEngine('sherpa');
        })
      }
      Text(this.engine === 'sherpa'
        ? '本地引擎需 HAP 内置 OHOS 版 .so + 模型（当前未编译，播放自动降级系统引擎）'
        : '调用手机自带 TTS（CoreSpeechKit，离线）')
        .fontSize(12).fontColor('#757575')
      Divider()
      Text('系统音色').fontSize(15).fontWeight(FontWeight.Medium)
      Row({ space: 8 }) {
        ForEach(PERSONS, (pe: number, i: number) => {
          this.Chip(PERSON_NAMES[i], this.person === pe, () => {
            ttsControl.setPerson(pe);
          })
        }, (pe: number) => 'per_' + pe)
      }
      Divider()
      Text('本地语音包（tts_models/）').fontSize(15).fontWeight(FontWeight.Medium)
      Text('已检测：' + this.modelsTxt).fontSize(12).fontColor('#757575')
      Row({ space: 8 }) {
        Button('导入模型文件')
          .height(32).fontSize(13).backgroundColor('#2E66A8')
          .onClick(() => {
            ttsControl.importVoicePack();
          })
        Button('重新检测')
          .height(32).fontSize(13).backgroundColor('#E8E8E8').fontColor('#333333')
          .onClick(() => {
            ttsControl.detectModels();
          })
      }
      Divider()
      Row() {
        Text('自动下一章').fontSize(14)
        Blank()
        Toggle({ type: ToggleType.Switch, isOn: this.autoNext })
          .onChange((v: boolean) => {
            ttsControl.setAutoNext(v);
          })
      }
      .width('100%')
      Text('音调').fontSize(15).fontWeight(FontWeight.Medium).margin({ top: 6 })
      Row({ space: 8 }) {
        ChipV({ label: '偏低', on: this.pitch < 0.98, hue: '#795548', onTap: () => {
          ttsControl.setPitch(0.9);
        } })
        ChipV({ label: '原始', on: Math.abs(this.pitch - 1.0) < 0.02, hue: '#795548', onTap: () => {
          ttsControl.setPitch(1.0);
        } })
        ChipV({ label: '偏高', on: this.pitch > 1.02, hue: '#795548', onTap: () => {
          ttsControl.setPitch(1.1);
        } })
      }
      Row({ space: 8 }) {
        Text('断句 / 多音字 / 停顿' + (this.rulesCnt > 0 ? '（读音规则 ' + this.rulesCnt + ' 条）' : ''))
          .fontSize(12).fontColor('#795548')
          .onClick(() => {
            this.panel = '';
            router.pushUrl({ url: 'pages/TtsAdvPage' });
          })
        Blank()
        Button('关闭').height(32).fontSize(13).backgroundColor('#E8E8E8').fontColor('#333333')
          .onClick(() => {
            this.panel = '';
          })
      }.width('100%').margin({ top: 4 })
    }
    .width('100%')
    .padding(16)
    .borderRadius({ topLeft: 16, topRight: 16 })
    .backgroundColor('#FFFFFF')
  }

  @Builder
  SpeedPanel() {
    Column({ space: 10 }) {
      Text('播放速度').fontSize(15).fontWeight(FontWeight.Medium)
      // 语速滑杆 0.5–2.0（步进 0.05）：拖动中实时同步（不写持久化），抬手落盘
      Row({ space: 8 }) {
        Slider({
          value: Math.round(this.speed * 20), min: 10, max: 40, step: 1,
          style: SliderStyle.OutSet
        })
          .layoutWeight(1)
          .selectedColor('#D9483B')
          .blockColor('#D9483B')
          .onChange((v: number, mode: SliderChangeMode) => {
            const sp = Math.round(v) / 20;
            if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
              ttsControl.setSpeedLive(sp);
            } else {
              ttsControl.setSpeed(sp);
            }
          })
        Text(this.speed === 1.0 ? '原速' : this.speed.toFixed(2).replace(/0+$/, '').replace(/\.$/, '') + 'x')
          .fontSize(13).fontColor('#D9483B').width(44).textAlign(TextAlign.Center)
      }
      .width('100%')
      // 快捷档位（ChipV 为 @Prop 组件，选中态随 speed 自动刷新）
      Row({ space: 8 }) {
        ChipV({ label: '0.8×', on: Math.abs(this.speed - 0.8) < 0.01, onTap: () => {
          ttsControl.setSpeed(0.8);
        } })
        ChipV({ label: '1.0×', on: Math.abs(this.speed - 1.0) < 0.01, onTap: () => {
          ttsControl.setSpeed(1.0);
        } })
        ChipV({ label: '1.25×', on: Math.abs(this.speed - 1.25) < 0.01, onTap: () => {
          ttsControl.setSpeed(1.25);
        } })
        ChipV({ label: '1.5×', on: Math.abs(this.speed - 1.5) < 0.01, onTap: () => {
          ttsControl.setSpeed(1.5);
        } })
        ChipV({ label: '2.0×', on: Math.abs(this.speed - 2.0) < 0.01, onTap: () => {
          ttsControl.setSpeed(2.0);
        } })
        Blank()
      }
      .width('100%')
      Text('音调').fontSize(15).fontWeight(FontWeight.Medium).margin({ top: 6 })
      Row({ space: 8 }) {
        ChipV({ label: '偏低', on: this.pitch < 0.98, hue: '#795548', onTap: () => {
          ttsControl.setPitch(0.9);
        } })
        ChipV({ label: '原始', on: Math.abs(this.pitch - 1.0) < 0.02, hue: '#795548', onTap: () => {
          ttsControl.setPitch(1.0);
        } })
        ChipV({ label: '偏高', on: this.pitch > 1.02, hue: '#795548', onTap: () => {
          ttsControl.setPitch(1.1);
        } })
      }
      Row({ space: 8 }) {
        Text('断句 / 多音字 / 停顿' + (this.rulesCnt > 0 ? '（读音规则 ' + this.rulesCnt + ' 条）' : ''))
          .fontSize(12).fontColor('#795548')
          .onClick(() => {
            this.panel = '';
            router.pushUrl({ url: 'pages/TtsAdvPage' });
          })
        Blank()
        Button('关闭').height(32).fontSize(13).backgroundColor('#E8E8E8').fontColor('#333333')
          .onClick(() => {
            this.panel = '';
          })
      }.width('100%').margin({ top: 4 })
    }
    .width('100%')
    .padding(16)
    .borderRadius({ topLeft: 16, topRight: 16 })
    .backgroundColor('#FFFFFF')
  }
  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
      // 顶栏
      Row() {
        Text('‹').fontSize(26).fontColor('#333333')
          .onClick(() => {
            router.back();
          })
        Blank()
        Text('听书').fontSize(17).fontWeight(FontWeight.Medium).fontColor('#333333')
        Blank()
        Text('悬浮窗')
          .fontSize(13).fontColor('#2E66A8')
          .onClick(() => {
            ttsControl.showFloatWindow();
          })
      }
      .width('100%').height(48 + this.safeTop).padding({ left: 16, right: 16, top: this.safeTop })

      if (this.starting) {
        Column({ space: 10 }) {
          LoadingProgress().width(44).height(44)
          Text('正在准备听书…').fontSize(13).fontColor('#757575')
        }
        .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (this.startError.length > 0) {
        Column({ space: 12 }) {
          Text(this.startError).fontSize(14).fontColor('#C0392B')
          Button('重试').height(36).backgroundColor('#2E66A8')
            .onClick(() => {
              this.boot();
            })
        }
        .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      } else {
        // 书名 + 章节（番茄式大字居中）
        Column({ space: 12 }) {
          Text(this.bookName)
            .fontSize(26).fontWeight(FontWeight.Bold).fontColor('#333333')
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.chapterTitle)
            .fontSize(16).fontColor('#757575')
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.sentTotal > 0) {
            Text('第 ' + (this.sent + 1) + ' / ' + this.sentTotal + ' 句 · ' +
              (this.idx + 1) + ' / ' + this.total + ' 章')
              .fontSize(12).fontColor('#9E9E9E')
          }
        }
        .width('100%')
        .padding({ top: 26, bottom: 26, left: 28, right: 28 })

        // 播放区
        Column({ space: 26 }) {
          // 章节与句跳跃行
          Row({ space: 26 }) {
            this.RoundBtn('⏮', '上一章', () => {
              ttsControl.gotoChapter(this.idx - 1, this.playing);
            })
            this.RoundBtn('⟨', '上一句', () => {
              ttsControl.jumpSentence(-1);
            })
            this.RoundBtn('⟩', '下一句', () => {
              ttsControl.jumpSentence(1);
            })
            this.RoundBtn('⏭', '下一章', () => {
              ttsControl.gotoChapter(this.idx + 1, this.playing);
            })
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)

          // 主播放键
          Text(this.playing ? '⏸' : '▶')
            .fontSize(44)
            .fontColor('#FFFFFF')
            .width(96)
            .height(96)
            .textAlign(TextAlign.Center)
            .borderRadius(48)
            .backgroundColor(this.playing ? '#7A8FA6' : '#2E66A8')
            .shadow({ radius: 14, color: 'rgba(46,102,168,0.35)', offsetY: 4 })
            .onClick(() => {
              ttsControl.togglePlay();
            })

          Row({ space: 18 }) {
            Text('速度 ' + this.speedLabel())
              .fontSize(13).fontColor('#333333')
              .padding({ left: 14, right: 14, top: 7, bottom: 7 })
              .borderRadius(16).backgroundColor('#FFFFFF')
              .onClick(() => {
                this.panel = 'speed';
              })
            Text('定时 ' + this.timerTxt)
              .fontSize(13).fontColor('#333333')
              .padding({ left: 14, right: 14, top: 7, bottom: 7 })
              .borderRadius(16).backgroundColor('#FFFFFF')
              .onClick(() => {
                this.panel = 'timer';
              })
            Text('音色 ' + (this.engine === 'sherpa' ? '本地' : PERSON_NAMES[Math.min(Math.max(this.person, 0), 2)]))
              .fontSize(13).fontColor('#333333')
              .padding({ left: 14, right: 14, top: 7, bottom: 7 })
              .borderRadius(16).backgroundColor('#FFFFFF')
              .onClick(() => {
                this.panel = 'voice';
              })
          }
          .justifyContent(FlexAlign.Center)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)

        // 底部：继续看书 / 停止
        Row({ space: 14 }) {
          Button('继续看书')
            .height(42).fontSize(14).backgroundColor('#FFFFFF').fontColor('#2E66A8')
            .layoutWeight(1)
            .onClick(() => {
              const q = new BookRouteParams();
              q.bookUrl = this.p.bookUrl;
              q.tocUrl = this.p.tocUrl;
              q.sourceUrl = this.p.sourceUrl;
              q.name = this.p.name;
              q.startIndex = this.idx;
              pushRead(q);
            })
          Button('停止听书')
            .height(42).fontSize(14).backgroundColor('#F3D9D6').fontColor('#C0392B')
            .layoutWeight(1)
            .onClick(() => {
              ttsControl.stopSession();
              router.back();
            })
        }
        .width('100%')
        .padding({ left: 24, right: 24, bottom: 24 + this.safeBottom })
      }
      }
      .width('100%').height('100%')
      .backgroundColor('#F6F3EE')

      // 半屏弹层（定时 / 音色引擎 / 速度）——Stack 覆盖层
      if (this.panel.length > 0) {
        Column() {
          Blank()
            .onClick(() => {
              this.panel = '';
            })
          if (this.panel === 'timer') {
            this.TimerPanel()
          } else if (this.panel === 'voice') {
            this.VoicePanel()
          } else {
            this.SpeedPanel()
          }
        }
        .width('100%').height('100%')
        .backgroundColor('rgba(0,0,0,0.35)')
      }
    }
    .width('100%').height('100%')
    .backgroundColor('#F6F3EE')
  }
}




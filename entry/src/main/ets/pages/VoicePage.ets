// 离线语音包管理页（本地引擎 sherpa-onnx）
// ------------------------------------------------------------------
// 能力：引擎切换（系统 / 本地）、已装语音包列表与选择、.zip 导入、
//      直链下载安装、试听、删除；并显示加载耗时/采样率/说话人数，便于排障。
// 语音包来源（示例）：sherpa-onnx 官方 tts-models 发布包（VITS / Matcha / Kokoro）。

import { promptAction, router } from '@kit.ArkUI';
import { ttsControl } from '../tts/TtsControl';
import { globalTts } from '../tts/TtsEngine';
import {
  LocalVoice, scanVoices, installZipFromPicker, installFromUrl, deleteVoice,
  setActiveVoiceId, activeVoiceId, voicesRoot, removeTree
} from '../tts/VoiceStore';

const BROWN: string = '#795548';
const RED: string = '#E53935';
const T1: string = '#212121';
const T2: string = '#616161';
const T3: string = '#9E9E9E';
const LINE: string = '#EEEEEE';

@Entry
@Component
struct VoicePage {
  @State voices: LocalVoice[] = [];
  @State activeId: string = '';
  @State engine: string = 'system';
  @State busy: string = '';
  @State notice: string = '';
  @State url: string = '';
  @State showUrl: boolean = false;
  @State pct: number = 0;
  // 沉浸式全屏安全区避让
  @StorageProp('safeTopVp') safeTop: number = 0;
  @StorageProp('safeBottomVp') safeBottom: number = 0;

  aboutToAppear(): void {
    this.refresh();
  }

  onPageShow(): void {
    this.refresh();
    // 朗读进行中：语音设置页属于"其它界面"，自动弹出悬浮小窗
    ttsControl.autoFloatShow();
  }

  async refresh(): Promise<void> {
    this.voices = scanVoices();
    this.engine = await ttsControl.syncEnginePref();
    try {
      this.activeId = await activeVoiceId();
    } catch (e) {
      this.activeId = '';
    }
    if (this.activeId.length === 0 && this.voices.length > 0) {
      for (const v of this.voices) {
        if (v.broken.length === 0) {
          this.activeId = v.id;
          await setActiveVoiceId(v.id);
          break;
        }
      }
    }
  }

  async choose(v: LocalVoice): Promise<void> {
    if (v.broken.length > 0) {
      promptAction.showToast({ message: '该语音包不可用：' + v.broken, duration: 3000 });
      return;
    }
    this.busy = '正在加载语音包：' + v.name;
    try {
      await setActiveVoiceId(v.id);
      this.activeId = v.id;
      // 立即验证能否加载（失败即报错，不留到播放时才发现）
      await globalTts.localEngine().ensureEngine(true, v.id);
      const lp = globalTts.localEngine();
      this.notice = '已加载 ' + v.name + '：' + lp.sampleRate() + ' Hz，' + lp.numSpeakers() + ' 个说话人，耗时 ' + lp.loadMs + ' ms';
      if (this.engine !== 'sherpa') {
        await ttsControl.setEngine('sherpa');
        this.engine = ttsControl.getEngine();
      }
      ttsControl.refreshVoiceCache();
    } catch (e) {
      this.notice = '加载失败：' + (e instanceof Error ? e.message : String(e));
      promptAction.showToast({ message: this.notice, duration: 4000 });
    } finally {
      this.busy = '';
    }
  }

  async preview(v: LocalVoice): Promise<void> {
    this.busy = '正在合成试听（首次加载模型较慢）…';
    try {
      ttsControl.pausePlay();
      const lp = globalTts.localEngine();
      await lp.ensureEngine(true, v.id);
      const t0 = Date.now();
      await lp.speakOnce('这是离线语音包的试听音频。开源阅读，可以加载任意自定义音色。');
      this.notice = '试听完成：合成+播放 ' + (Date.now() - t0) + ' ms（' + lp.sampleRate() + ' Hz）';
    } catch (e) {
      this.notice = '试听失败：' + (e instanceof Error ? e.message : String(e));
      promptAction.showToast({ message: this.notice, duration: 4000 });
    } finally {
      this.busy = '';
    }
  }

  async importZip(): Promise<void> {
    this.busy = '正在导入压缩包…';
    try {
      const before = this.voices.length;
      const all = await installZipFromPicker();
      this.voices = all;
      await this.refresh();
      if (this.voices.length === before) {
        this.notice = '未发现新的语音包：压缩包内需包含 *.onnx 与 tokens.txt（中文模型还需 lexicon.txt 或 espeak-ng-data/）';
      } else {
        this.notice = '导入完成，共 ' + this.voices.length + ' 个语音包';
      }
    } catch (e) {
      this.notice = '导入失败：' + (e instanceof Error ? e.message : String(e));
    } finally {
      this.busy = '';
    }
  }

  async installUrl(): Promise<void> {
    const u = this.url.trim();
    if (u.length === 0) {
      promptAction.showToast({ message: '请填写 zip 直链' });
      return;
    }
    this.busy = '正在下载…';
    this.pct = 0;
    try {
      const all = await installFromUrl(u, (p: number, got: number, total: number) => {
        this.pct = p;
        this.busy = total > 0
          ? '正在下载 ' + p + '%（' + Math.round(got / 1048576) + '/' + Math.round(total / 1048576) + ' MB）'
          : '正在下载 ' + Math.round(got / 1048576) + ' MB';
      });
      this.voices = all;
      await this.refresh();
      this.notice = '下载并解压完成，共 ' + this.voices.length + ' 个语音包';
      this.showUrl = false;
    } catch (e) {
      this.notice = '安装失败：' + (e instanceof Error ? e.message : String(e));
    } finally {
      this.busy = '';
      this.pct = 0;
    }
  }

  async remove(v: LocalVoice): Promise<void> {
    this.busy = '正在删除…';
    try {
      const wasActive = v.id === this.activeId;
      await globalTts.localEngine().release();
      deleteVoice(v);
      if (wasActive) {
        await setActiveVoiceId('');
      }
      this.voices = scanVoices();
      await this.refresh();
      this.notice = '已删除：' + v.name;
      ttsControl.refreshVoiceCache();
    } catch (e) {
      this.notice = '删除失败：' + (e instanceof Error ? e.message : String(e));
    } finally {
      this.busy = '';
    }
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
        Text('语音包').fontSize(16).fontColor('#FFFFFF')
        Text('本地离线合成 · sherpa-onnx').fontSize(10).fontColor('#E8DCD4')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Text('↻')
        .fontSize(17).fontColor('#FFFFFF')
        .width(36).height(36).textAlign(TextAlign.Center)
        .onClick(() => {
          this.refresh();
          promptAction.showToast({ message: '已重新扫描 ' + this.voices.length + ' 个语音包' });
        })
    }
    .width('100%').height(52 + this.safeTop).padding({ left: 6, right: 6, top: this.safeTop })
    .backgroundColor(BROWN)
  }

  @Builder
  engineCard() {
    Column({ space: 8 }) {
      Text('合成引擎').fontSize(12).fontColor(T3).width('100%')
      Row({ space: 8 }) {
        this.chip('系统 TTS', 'system')
        this.chip('本地引擎', 'sherpa')
      }
      .width('100%')
      Text(this.engine === 'sherpa'
        ? '当前使用本地引擎：音频完全在本机合成，不联网、不受系统音色限制。'
        : '当前使用系统引擎（CoreSpeechKit）：零体积，音色由系统和设置中的语音包决定。')
        .fontSize(11).fontColor(T3).width('100%').lineHeight(16)
    }
    .width('100%').padding(14)
    .backgroundColor('#FFFFFF')
    .border({ width: { bottom: 8 }, color: '#F2F2F2' })
  }

  @Builder
  chip(label: string, kind: string) {
    Text(label)
      .fontSize(12)
      .fontColor(this.engine === kind ? '#FFFFFF' : T2)
      .backgroundColor(this.engine === kind ? RED : '#F5F5F5')
      .borderRadius(14)
      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
      .onClick(async () => {
        await ttsControl.setEngine(kind);
        this.engine = ttsControl.getEngine();
      })
  }

  @Builder
  voiceRow(v: LocalVoice) {
    Row({ space: 10 }) {
      Column({ space: 4 }) {
        Row({ space: 6 }) {
          Text(v.name).fontSize(14).fontColor(T1).maxLines(1)
            .layoutWeight(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(v.kind.toUpperCase())
            .fontSize(9).fontColor('#8D6E63').backgroundColor('#EFEBE9')
            .borderRadius(4).padding({ left: 4, right: 4, top: 1, bottom: 1 })
          if (v.id === this.activeId) {
            Text('使用中')
              .fontSize(9).fontColor('#FFFFFF').backgroundColor(RED)
              .borderRadius(4).padding({ left: 4, right: 4, top: 1, bottom: 1 })
          }
        }
        .width('100%')
        Text(v.sizeMb + ' MB' + (v.dataDir.length > 0 ? ' · espeak' : '') +
          (v.lexicon.length > 0 ? ' · 词典' : '') +
          (v.ruleFsts.length > 0 ? ' · 文本正则' : ''))
          .fontSize(10).fontColor(T3)
        if (v.broken.length > 0) {
          Text('⚠ ' + v.broken).fontSize(10).fontColor('#C62828')
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      // 只让信息区响应“选用”，避免点击试听/删除时事件冒泡到整行
      .onClick(() => {
        this.choose(v);
      })

      Text('试听')
        .fontSize(11).fontColor('#5D4037').backgroundColor('#EFEBE9')
        .borderRadius(12).padding({ left: 10, right: 10, top: 6, bottom: 6 })
        .onClick(() => {
          this.preview(v);
        })
      Text('删除')
        .fontSize(11).fontColor('#C62828').backgroundColor('#FFEBEE')
        .borderRadius(12).padding({ left: 10, right: 10, top: 6, bottom: 6 })
        .onClick(() => {
          this.remove(v);
        })
    }
    .width('100%').padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .backgroundColor(v.id === this.activeId ? '#FFFAF7' : '#FFFFFF')
    .border({ width: { top: 1 }, color: LINE })
  }

  build() {
    Column() {
      this.topBar()
      Scroll() {
        Column({ space: 0 }) {
          this.engineCard()

          // 朗读设置入口（断句 / 读音 / 音调 / 停顿）
          Row() {
            Text('朗读设置').fontSize(13).fontColor(T1)
            Text('断句 · 多音字 · 音调 · 停顿').fontSize(10).fontColor(T3).margin({ left: 8 })
            Blank()
            Text('›').fontSize(15).fontColor(T3)
          }
          .width('100%').padding({ left: 14, right: 14, top: 12, bottom: 12 })
          .backgroundColor('#FAFAFA')
          .border({ width: { top: 1, bottom: 1 }, color: LINE })
          .onClick(() => {
            router.pushUrl({ url: 'pages/TtsAdvPage' });
          })

          Row({ space: 6 }) {
            Text('已安装语音包').fontSize(12).fontColor(T3)
            Text(String(this.voices.length)).fontSize(12).fontColor(RED)
            Blank()
            Text('＋ 导入')
              .fontSize(12).fontColor('#5D4037')
              .onClick(() => {
                this.importZip();
              })
            Text('⇩ 链接')
              .fontSize(12).fontColor('#5D4037').margin({ left: 12 })
              .onClick(() => {
                this.showUrl = !this.showUrl;
              })
          }
          .width('100%').padding({ left: 14, right: 14, top: 12, bottom: 8 })

          if (this.voices.length === 0) {
            Column({ space: 8 }) {
              Text('未安装语音包').fontSize(14).fontColor(T2)
              Text('本地引擎需要语音包（VITS / Matcha / Kokoro 模型）。\n可用 .zip 导入，或填官方直链下载安装。')
                .fontSize(11).fontColor(T3).textAlign(TextAlign.Center)
              Text('包内需含：*.onnx + tokens.txt\n中文模型另需 lexicon.txt 或 espeak-ng-data/')
                .fontSize(10).fontColor('#BDBDBD').textAlign(TextAlign.Center)
            }
            .width('100%').padding({ top: 24, bottom: 24 })
          } else {
            ForEach(this.voices, (v: LocalVoice) => {
              this.voiceRow(v)
            }, (v: LocalVoice) => v.id + v.sizeMb)
          }

          if (this.showUrl) {
            Column({ space: 8 }) {
              TextInput({ text: this.url, placeholder: 'https://…/model.zip' })
                .fontSize(12).height(38)
                .onChange((s: string) => {
                  this.url = s;
                })
              Row({ space: 10 }) {
                Button('开始安装').height(34).fontSize(13).backgroundColor(RED)
                  .onClick(() => {
                    this.installUrl();
                  })
                Text('支持带重定向的 https 直链').fontSize(10).fontColor(T3)
              }
              .width('100%')
            }
            .width('100%').padding(14)
            .backgroundColor('#FAFAFA')
            .border({ width: { top: 1 }, color: LINE })
          }

          if (this.busy.length > 0) {
            Row({ space: 8 }) {
              LoadingProgress().width(16).height(16).color(RED)
              Text(this.busy).fontSize(11).fontColor(T2).layoutWeight(1)
            }
            .width('100%').padding({ left: 14, right: 14, top: 10, bottom: 10 })
            .backgroundColor('#FFF8E1')
          }

          if (this.notice.length > 0) {
            Text(this.notice)
              .fontSize(11).fontColor('#5D4037')
              .width('100%').padding(12)
              .backgroundColor('#EFEBE9')
          }

          Column({ space: 6 }) {
            Text('目录：' + voicesRoot()).fontSize(10).fontColor(T3).width('100%')
            Text('提示：用 hdc 把模型目录推到上述路径后，点右上角 ↻ 即可识别；\n删除语音包会一并删除其模型文件。')
              .fontSize(10).fontColor('#BDBDBD').width('100%').lineHeight(15)
          }
          .width('100%').padding(14)

          Row().height(24 + this.safeBottom)
        }
        .width('100%')
      }
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
    }
    .width('100%').height('100%')
    .backgroundColor('#F7F7F7')
  }
}

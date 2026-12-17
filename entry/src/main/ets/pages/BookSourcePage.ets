// 书源管理页：列表（启用开关 / 删除）+ 导入四通道（剪贴板 / URL / 内置示例 / 本地 JSON 文件）
// 书源 JSON 与安卓版 legado 3.x 兼容，导入走 parseBookSources + upsertBookSource

import { promptAction, router } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { picker } from '@kit.CoreFileKit';
import { BookSource } from '../model/Models';
import { loadBookSources, upsertBookSource, deleteBookSource, setSourceEnabled } from '../core/DbHelper';
import { ttsControl } from '../tts/TtsControl';
import { parseBookSources, testBookSource, SourceTestResult } from '../core/BookSourceManager';
import { fetchPage } from '../core/HttpEngine';
import { getAbilityContext } from '../core/AppContext';
import { Consts, Theme } from '../common/Constants';

@Entry
@Component
struct BookSourcePage {
  @State sources: BookSource[] = [];
  @State loading: boolean = true;
  @State busy: string = '';
  @State importUrl: string = '';
  @State notice: string = '';
  // 沉浸式全屏安全区避让
  @StorageProp('safeTopVp') safeTop: number = 0;
  @StorageProp('safeBottomVp') safeBottom: number = 0;
  // 搜索过滤 + 多选批量管理
  @State keyword: string = '';
  @State multiMode: boolean = false;
  @State selectedUrls: string[] = [];
  // 书源连通性测试
  @State testingUrl: string = '';
  // 批量测试（结果逐条打 hilog tag=srcTest，电脑端 hilog 收集分析）
  @State batchRunning: boolean = false;
  @State batchDone: number = 0;
  @State batchTotal: number = 0;
  @State batchOkCount: number = 0;

  async testAllSources(): Promise<void> {
    if (this.batchRunning) {
      return;
    }
    const list = this.filtered().filter((s: BookSource): boolean => s.enabled !== false);
    if (list.length === 0) {
      promptAction.showToast({ message: '没有可测试的启用书源' });
      return;
    }
    this.batchRunning = true;
    this.batchDone = 0;
    this.batchTotal = list.length;
    this.batchOkCount = 0;
    hilog.info(0x0000, 'srcTest', 'BATCH_BEGIN total=%{public}d', list.length);
    for (let i = 0; i < list.length; i++) {
      const s = list[i];
      this.notice = '批量测试 ' + (i + 1) + '/' + list.length + '：' + s.bookSourceName;
      let msg = '';
      let ok = false;
      try {
        const r: SourceTestResult = await testBookSource(s);
        ok = r.ok;
        msg = r.message;
      } catch (e) {
        msg = 'EXCEPTION ' + (e instanceof Error ? e.message : String(e));
      }
      if (ok) {
        this.batchOkCount++;
      }
      hilog.info(0x0000, 'srcTest', 'RES %{public}s | %{public}s | %{public}s | %{public}s',
        ok ? 'OK' : 'FAIL', s.bookSourceName, s.bookSourceUrl, msg.replace(/\n/g, ' '));
      this.batchDone = i + 1;
    }
    hilog.info(0x0000, 'srcTest', 'BATCH_END ok=%{public}d total=%{public}d', this.batchOkCount, this.batchTotal);
    this.notice = '批量测试完成：' + this.batchOkCount + '/' + this.batchTotal + ' 可用（结果已写日志 tag=srcTest）';
    promptAction.showToast({ message: this.notice, duration: 5000 });
    this.batchRunning = false;
  }

  async testSource(s: BookSource): Promise<void> {
    if (this.testingUrl.length > 0) {
      return;
    }
    this.testingUrl = s.bookSourceUrl;
    this.notice = '正在测试「' + s.bookSourceName + '」…';
    try {
      const r: SourceTestResult = await testBookSource(s);
      this.notice = (r.ok ? '✓ ' : '✗ ') + s.bookSourceName + '：' + r.message;
      promptAction.showToast({ message: this.notice, duration: 5000 });
    } catch (e) {
      this.notice = '测试异常: ' + (e instanceof Error ? e.message : String(e));
      promptAction.showToast({ message: this.notice, duration: 4000 });
    }
    this.testingUrl = '';
  }

  filtered(): BookSource[] {
    const k = this.keyword.trim().toLowerCase();
    if (k.length === 0) {
      return this.sources;
    }
    return this.sources.filter((s: BookSource): boolean =>
      s.bookSourceName.toLowerCase().includes(k)
        || s.bookSourceUrl.toLowerCase().includes(k)
        || (s.bookSourceGroup ?? '').toLowerCase().includes(k));
  }

  isSelected(url: string): boolean {
    return this.selectedUrls.indexOf(url) >= 0;
  }

  toggleSelect(url: string): void {
    const i = this.selectedUrls.indexOf(url);
    if (i >= 0) {
      this.selectedUrls.splice(i, 1);
    } else {
      this.selectedUrls.push(url);
    }
    this.selectedUrls = this.selectedUrls.slice();
  }

  allSelected(): boolean {
    const list = this.filtered();
    return list.length > 0 && this.selectedUrls.length >= list.length;
  }

  toggleSelectAll(): void {
    if (this.allSelected()) {
      this.selectedUrls = [];
    } else {
      this.selectedUrls = this.filtered().map((s: BookSource): string => s.bookSourceUrl);
    }
  }

  exitMulti(): void {
    this.multiMode = false;
    this.selectedUrls = [];
  }

  async confirmDeleteBatch(): Promise<void> {
    const urls = this.selectedUrls.slice();
    if (urls.length === 0) {
      promptAction.showToast({ message: '请先勾选要删除的书源' });
      return;
    }
    const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
      title: '批量删除书源',
      message: '确定删除选中的 ' + urls.length + ' 个书源？其缓存的书籍与目录不会自动删除。',
      buttons: [
        { text: '取消', color: Theme.LIGHT_SUB },
        { text: '删除', color: Theme.DANGER }
      ]
    });
    if (res.index === 1) {
      let n = 0;
      for (const u of urls) {
        try {
          await deleteBookSource(u);
          n++;
        } catch (e) {
          // 单条失败继续
        }
      }
      this.notice = '已删除 ' + n + ' 个书源';
      this.exitMulti();
      await this.reload();
    }
  }

  aboutToAppear(): void {
    ttsControl.autoFloatShow(); // 朗读中进入本页：自动弹出悬浮小窗
    this.reload();
  }

  async reload(): Promise<void> {
    this.loading = true;
    try {
      this.sources = await loadBookSources(false);
    } catch (e) {
      this.notice = '读取书源失败: ' + (e instanceof Error ? e.message : String(e));
    }
    this.loading = false;
  }

  // 通用导入：解析 → 逐条入库（同 bookSourceUrl 覆盖）
  async importJson(text: string, from: string): Promise<void> {
    let list: BookSource[] = [];
    try {
      list = parseBookSources(text);
    } catch (e) {
      this.notice = '解析失败：不是有效的书源 JSON';
      promptAction.showToast({ message: this.notice, duration: 3000 });
      return;
    }
    if (list.length === 0) {
      this.notice = from + '：未解析到任何书源（需 legado 3.x 书源 JSON 数组）';
      promptAction.showToast({ message: this.notice, duration: 3500 });
      return;
    }
    let n = 0;
    for (const s of list) {
      try {
        await upsertBookSource(s);
        n++;
      } catch (e) {
        // 单条失败继续
      }
    }
    this.notice = '已从' + from + '导入 ' + n + ' 个书源';
    promptAction.showToast({ message: this.notice, duration: 3000 });
    await this.reload();
  }

  async importFromClipboard(): Promise<void> {
    this.busy = 'clipboard';
    try {
      const data = await pasteboard.getSystemPasteboard().getPasteData();
      const text = data.getPrimaryText();
      if (text.length === 0) {
        this.notice = '剪贴板为空（先在浏览器里复制书源 JSON 文本）';
        promptAction.showToast({ message: this.notice, duration: 3000 });
      } else {
        await this.importJson(text, '剪贴板');
      }
    } catch (e) {
      this.notice = '读取剪贴板失败: ' + (e instanceof Error ? e.message : String(e));
      promptAction.showToast({ message: this.notice, duration: 3000 });
    }
    this.busy = '';
  }

  async importFromUrl(): Promise<void> {
    const u = this.importUrl.trim();
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      this.notice = '请输入 http(s):// 开头的书源集合地址';
      promptAction.showToast({ message: this.notice, duration: 3000 });
      return;
    }
    this.busy = 'url';
    try {
      const resp = await fetchPage({ url: u });
      if (!resp.ok) {
        this.notice = '抓取失败 HTTP ' + resp.status + ' ' + resp.error;
        promptAction.showToast({ message: this.notice, duration: 3500 });
      } else {
        await this.importJson(resp.body, 'URL');
        this.importUrl = '';
      }
    } catch (e) {
      this.notice = '抓取失败: ' + (e instanceof Error ? e.message : String(e));
      promptAction.showToast({ message: this.notice, duration: 3500 });
    }
    this.busy = '';
  }

  async importSeed(): Promise<void> {
    this.busy = 'seed';
    try {
      const raw = await getAbilityContext().resourceManager.getRawFileContent(Consts.SEED_SOURCE_FILE);
      const json = util.TextDecoder.create('utf-8').decodeToString(raw);
      await this.importJson(json, '内置示例（起点镜像 v6）');
    } catch (e) {
      this.notice = '读取内置示例失败: ' + (e instanceof Error ? e.message : String(e));
      promptAction.showToast({ message: this.notice, duration: 3000 });
    }
    this.busy = '';
  }

  // 本地 JSON 文件导入：系统文件选择器 → 读取文本 → importJson
  async importFromFile(): Promise<void> {
    this.busy = 'file';
    try {
      const docPicker = new picker.DocumentViewPicker(getAbilityContext());
      const opts = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 1;
      opts.fileSuffixFilters = ['.json'];
      const uris = await docPicker.select(opts);
      if (uris.length === 0) {
        this.busy = '';
        return;
      }
      const text = this.readTextFromUri(uris[0]);
      if (text.length === 0) {
        this.notice = '文件内容为空或无法读取';
        promptAction.showToast({ message: this.notice, duration: 3000 });
      } else {
        await this.importJson(text, '本地文件');
      }
    } catch (e) {
      this.notice = '本地导入失败: ' + (e instanceof Error ? e.message : String(e));
      promptAction.showToast({ message: this.notice, duration: 3000 });
    }
    this.busy = '';
  }

  readTextFromUri(uri: string): string {
    try {
      const file = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      try {
        const stat = fs.statSync(file.fd);
        const buf = new ArrayBuffer(stat.size);
        const len = fs.readSync(file.fd, buf);
        return util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf, 0, len));
      } finally {
        fs.closeSync(file);
      }
    } catch (e) {
      return '';
    }
  }

  async confirmDelete(s: BookSource): Promise<void> {
    const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
      title: '删除书源',
      message: '确定删除「' + s.bookSourceName + '」？其缓存的书籍与目录不会自动删除。',
      buttons: [
        { text: '取消', color: Theme.LIGHT_SUB },
        { text: '删除', color: Theme.DANGER }
      ]
    });
    if (res.index === 1) {
      await deleteBookSource(s.bookSourceUrl);
      await this.reload();
    }
  }

  build() {
    Column() {
      // 顶栏（普通模式 / 多选模式两套操作）
      Row({ space: 8 }) {
        if (this.multiMode) {
          Text('‹').fontSize(24).fontColor(Theme.LIGHT_TEXT)
            .onClick(() => {
              this.exitMulti();
            })
          Text('已选 ' + this.selectedUrls.length + ' 个')
            .fontSize(18).fontWeight(FontWeight.Medium).fontColor(Theme.LIGHT_TEXT)
          Blank()
          Text(this.allSelected() ? '取消全选' : '全选')
            .fontSize(14).fontColor(Theme.ACCENT)
            .onClick(() => {
              this.toggleSelectAll();
            })
          Button('删除')
            .height(30).fontSize(13).backgroundColor(Theme.DANGER)
            .enabled(this.selectedUrls.length > 0)
            .onClick(() => {
              this.confirmDeleteBatch();
            })
        } else {
          Text('‹').fontSize(24).fontColor(Theme.LIGHT_TEXT)
            .onClick(() => {
              router.back();
            })
          Text('书源管理').fontSize(18).fontWeight(FontWeight.Medium).fontColor(Theme.LIGHT_TEXT)
          Blank()
          Text(this.batchRunning ? ('测试中 ' + this.batchDone + '/' + this.batchTotal) : (this.sources.length > 0 ? '批量测试' : ''))
            .fontSize(14).fontColor(Theme.ACCENT)
            .visibility(this.sources.length > 0 ? Visibility.Visible : Visibility.Hidden)
            .onClick(() => {
              this.testAllSources();
            })
          Text(this.sources.length > 0 ? '管理' : '')
            .fontSize(14).fontColor(Theme.ACCENT)
            .visibility(this.sources.length > 0 ? Visibility.Visible : Visibility.Hidden)
            .onClick(() => {
              this.multiMode = true;
              this.selectedUrls = [];
            })
          Text('共 ' + this.sources.length + ' 个').fontSize(13).fontColor(Theme.LIGHT_SUB)
        }
      }
      .width('100%').height(44 + this.safeTop).padding({ left: 12, right: 12, top: this.safeTop })

      // 搜索过滤（名称 / 分组 / URL）
      Row({ space: 8 }) {
        Search({ placeholder: '搜索书源名称 / 分组 / URL', value: this.keyword })
          .height(36).layoutWeight(1)
          .onChange((v: string) => {
            this.keyword = v;
            // 过滤结果变化后清理不在当前列表内的选中项
            if (this.multiMode) {
              const visible = this.filtered().map((s: BookSource): string => s.bookSourceUrl);
              this.selectedUrls = this.selectedUrls.filter((u: string): boolean => visible.indexOf(u) >= 0);
            }
          })
      }
      .width('100%').padding({ left: 12, right: 12, bottom: 8 })

      // 导入区
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Button(this.busy === 'clipboard' ? '读取中…' : '📋 剪贴板导入')
            .height(34).fontSize(13).backgroundColor(Theme.ACCENT)
            .enabled(this.busy === '')
            .onClick(() => {
              this.importFromClipboard();
            })
          Button(this.busy === 'seed' ? '导入中…' : '🌰 内置示例')
            .height(34).fontSize(13).backgroundColor(Theme.ACCENT)
            .enabled(this.busy === '')
            .onClick(() => {
              this.importSeed();
            })
          Button(this.busy === 'file' ? '选择中…' : '📁 本地文件')
            .height(34).fontSize(13).backgroundColor(Theme.ACCENT)
            .enabled(this.busy === '')
            .onClick(() => {
              this.importFromFile();
            })
        }
        Row({ space: 8 }) {
          TextInput({ placeholder: '书源集合 URL（legado 3.x JSON 数组）' })
            .height(36).fontSize(13).layoutWeight(1)
            .onChange((v: string) => {
              this.importUrl = v;
            })
          Button(this.busy === 'url' ? '抓取中…' : 'URL 导入')
            .height(36).fontSize(13).backgroundColor(Theme.ACCENT)
            .enabled(this.busy === '')
            .onClick(() => {
              this.importFromUrl();
            })
        }
        if (this.notice.length > 0) {
          Text(this.notice).fontSize(12).fontColor(Theme.LIGHT_SUB).width('100%')
        }
      }
      .width('100%').padding({ left: 12, right: 12, bottom: 8 })

      // 书源列表
      if (this.loading) {
        Column() {
          LoadingProgress().width(36).height(36)
        }
        .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (this.sources.length === 0) {
        Column({ space: 8 }) {
          Text('暂无书源').fontSize(15).fontColor(Theme.LIGHT_SUB)
          Text('用上方任一方式导入 legado 书源 JSON').fontSize(12).fontColor(Theme.LIGHT_SUB)
        }
        .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (this.filtered().length === 0) {
        Column({ space: 8 }) {
          Text('没有匹配的书源').fontSize(15).fontColor(Theme.LIGHT_SUB)
          Text('关键字「' + this.keyword + '」未命中名称、分组或 URL').fontSize(12).fontColor(Theme.LIGHT_SUB)
        }
        .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      } else {
        List({ space: 6 }) {
          ForEach(this.filtered(), (s: BookSource) => {
            ListItem() {
              Row({ space: 10 }) {
                if (this.multiMode) {
                  Checkbox()
                    .select(this.isSelected(s.bookSourceUrl))
                    .selectedColor(Theme.ACCENT)
                    .onClick(() => {
                      this.toggleSelect(s.bookSourceUrl);
                    })
                }
                Column({ space: 3 }) {
                  Text(s.bookSourceName)
                    .fontSize(15).fontColor(Theme.LIGHT_TEXT)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text((s.bookSourceGroup ?? '').length > 0 ? s.bookSourceGroup ?? '' : '未分组')
                    .fontSize(11).fontColor(Theme.LIGHT_SUB)
                  Text(s.bookSourceUrl)
                    .fontSize(10).fontColor('#9E9E9E')
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                if (this.multiMode) {
                  Text(this.isSelected(s.bookSourceUrl) ? '已选' : '')
                    .fontSize(12).fontColor(Theme.ACCENT)
                } else {
                  Button(this.testingUrl === s.bookSourceUrl ? '测试中…' : '测')
                    .height(28).fontSize(12).backgroundColor('transparent')
                    .fontColor(Theme.ACCENT)
                    .borderColor(Theme.ACCENT).borderWidth(1)
                    .enabled(this.testingUrl.length === 0)
                    .onClick(() => {
                      this.testSource(s);
                    })
                  Toggle({ type: ToggleType.Switch, isOn: s.enabled !== false })
                    .onChange((v: boolean) => {
                      setSourceEnabled(s.bookSourceUrl, v).then(() => {
                        this.reload();
                      });
                    })
                  Button('删')
                    .height(28).fontSize(12).backgroundColor('transparent')
                    .fontColor(Theme.DANGER)
                    .borderColor(Theme.DANGER).borderWidth(1)
                    .onClick(() => {
                      this.confirmDelete(s);
                    })
                }
              }
              .width('100%').padding(10)
              .backgroundColor(Theme.LIGHT_CARD).borderRadius(8)
              .onClick(() => {
                if (this.multiMode) {
                  this.toggleSelect(s.bookSourceUrl);
                }
              })
            }
          }, (s: BookSource) => s.bookSourceUrl + '_' + (s.enabled !== false) + '_'
            + (this.multiMode ? (this.isSelected(s.bookSourceUrl) ? '1' : '0') : 'n'))
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 12, right: 12, bottom: this.safeBottom })
      }
    }
    .width('100%').height('100%')
    .backgroundColor(Theme.LIGHT_BG)
  }
}

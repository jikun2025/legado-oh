// 备份还原页：本地文件导出/导入 + WebDAV 上传/下载
// 备份内容：书源 + 书架（含阅读进度）+ 章节目录；不含章节正文缓存

import { promptAction, router } from '@kit.ArkUI';
import { fileIo as fs } from '@kit.CoreFileKit';
import { picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { Theme, Consts } from '../common/Constants';
import { getAbilityContext, prefGetString, prefSet } from '../core/AppContext';
import { ttsControl } from '../tts/TtsControl';
import {
  writeWorkBackup, readWorkBackupText, applyBackupJson, looksLikeBackupJson,
  webdavUpload, webdavDownload, BackupResult
} from '../core/BackupStore';

@Entry
@Component
struct BackupPage {
  @State busy: string = '';
  @State notice: string = '';
  @State wdUrl: string = '';
  @State wdUser: string = '';
  @State wdPass: string = '';
  @State wdFile: string = '';
  // 沉浸式全屏安全区避让
  @StorageProp('safeTopVp') safeTop: number = 0;
  @StorageProp('safeBottomVp') safeBottom: number = 0;

  async aboutToAppear(): Promise<void> {
    ttsControl.autoFloatShow(); // 朗读中进入本页：自动弹出悬浮小窗
    this.wdUrl = await prefGetString(Consts.PREF_WD_URL, '');
    this.wdUser = await prefGetString(Consts.PREF_WD_USER, '');
    this.wdPass = await prefGetString(Consts.PREF_WD_PASS, '');
    this.wdFile = await prefGetString(Consts.PREF_WD_FILE, Consts.BACKUP_FILE_NAME);
  }

  note(msg: string): void {
    this.notice = msg;
    promptAction.showToast({ message: msg, duration: 3000 });
  }

  // ---- 本地导出：先写沙箱工作文件，再经保存对话框复制到用户位置 ----
  async exportLocal(): Promise<void> {
    this.busy = 'exp';
    try {
      const workPath = await writeWorkBackup();
      const text = fs.readTextSync(workPath);
      const docPicker = new picker.DocumentViewPicker(getAbilityContext());
      const opts = new picker.DocumentSaveOptions();
      opts.newFileNames = [Consts.BACKUP_FILE_NAME];
      const uris = await docPicker.save(opts);
      if (uris.length === 0) {
        this.note('已取消（备份文件已生成在应用目录）');
      } else {
        const file = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
        try {
          fs.writeSync(file.fd, text);
        } finally {
          fs.closeSync(file);
        }
        this.note('备份已导出：' + Consts.BACKUP_FILE_NAME);
      }
    } catch (e) {
      this.note('导出失败: ' + (e instanceof Error ? e.message : String(e)));
    }
    this.busy = '';
  }

  // ---- 本地导入：选择 JSON → 校验 → 入库 ----
  async importLocal(): Promise<void> {
    this.busy = 'imp';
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
        this.note('文件为空或不可读');
      } else if (!looksLikeBackupJson(text)) {
        this.note('不是本应用的备份文件（缺 bookSources 字段）');
      } else {
        const r: BackupResult = await applyBackupJson(text);
        AppStorage.setOrCreate('shelfRefresh', Date.now());
        this.note('还原完成：书源 ' + r.sources + ' · 书籍 ' + r.books + ' · 目录 ' + r.tocBooks + ' 本');
      }
    } catch (e) {
      this.note('导入失败: ' + (e instanceof Error ? e.message : String(e)));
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

  async saveWdConfig(): Promise<void> {
    await prefSet(Consts.PREF_WD_URL, this.wdUrl.trim());
    await prefSet(Consts.PREF_WD_USER, this.wdUser.trim());
    await prefSet(Consts.PREF_WD_PASS, this.wdPass);
    await prefSet(Consts.PREF_WD_FILE, this.wdFile.trim().length > 0 ? this.wdFile.trim() : Consts.BACKUP_FILE_NAME);
    this.note('WebDAV 配置已保存');
  }

  wdFileName(): string {
    return this.wdFile.trim().length > 0 ? this.wdFile.trim() : Consts.BACKUP_FILE_NAME;
  }

  // ---- WebDAV 上传 ----
  async uploadWebdav(): Promise<void> {
    if (this.wdUrl.trim().length === 0) {
      this.note('请先填写 WebDAV 地址');
      return;
    }
    this.busy = 'wdup';
    try {
      const target = await webdavUpload(this.wdUrl, this.wdUser.trim(), this.wdPass, this.wdFileName());
      this.note('已上传到 ' + target);
    } catch (e) {
      this.note((e instanceof Error ? e.message : String(e)));
    }
    this.busy = '';
  }

  // ---- WebDAV 下载并还原 ----
  async downloadWebdav(): Promise<void> {
    if (this.wdUrl.trim().length === 0) {
      this.note('请先填写 WebDAV 地址');
      return;
    }
    this.busy = 'wddown';
    try {
      const text = await webdavDownload(this.wdUrl, this.wdUser.trim(), this.wdPass, this.wdFileName());
      if (!looksLikeBackupJson(text)) {
        this.note('远端文件不是本应用的备份格式');
      } else {
        const r: BackupResult = await applyBackupJson(text);
        AppStorage.setOrCreate('shelfRefresh', Date.now());
        this.note('还原完成：书源 ' + r.sources + ' · 书籍 ' + r.books + ' · 目录 ' + r.tocBooks + ' 本');
      }
    } catch (e) {
      this.note((e instanceof Error ? e.message : String(e)));
    }
    this.busy = '';
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        // 顶栏
        Row({ space: 8 }) {
          Text('‹').fontSize(24).fontColor(Theme.LIGHT_TEXT)
            .onClick(() => {
              router.back();
            })
          Text('备份还原').fontSize(18).fontWeight(FontWeight.Medium).fontColor(Theme.LIGHT_TEXT)
        }
        .width('100%').height(44 + this.safeTop).padding({ left: 12, right: 12, top: this.safeTop })

        Text('备份内容：书源 + 书架（含阅读进度）+ 章节目录。不含章节正文缓存（可按书重新缓存）。')
          .fontSize(12).fontColor(Theme.LIGHT_SUB).width('100%')

        // 本地备份
        Column({ space: 10 }) {
          Text('本地备份').fontSize(15).fontWeight(FontWeight.Medium).fontColor(Theme.LIGHT_TEXT)
          Row({ space: 8 }) {
            Button(this.busy === 'exp' ? '导出中…' : '📤 导出备份文件')
              .layoutWeight(1).height(38).fontSize(13).backgroundColor(Theme.ACCENT)
              .enabled(this.busy === '')
              .onClick(() => {
                this.exportLocal();
              })
            Button(this.busy === 'imp' ? '导入中…' : '📥 选择文件还原')
              .layoutWeight(1).height(38).fontSize(13).backgroundColor(Theme.ACCENT)
              .enabled(this.busy === '')
              .onClick(() => {
                this.importLocal();
              })
          }
          .width('100%')
        }
        .width('100%').padding(14)
        .backgroundColor(Theme.LIGHT_CARD).borderRadius(10)

        // WebDAV 配置
        Column({ space: 10 }) {
          Text('WebDAV 备份').fontSize(15).fontWeight(FontWeight.Medium).fontColor(Theme.LIGHT_TEXT)
          TextInput({ placeholder: '地址：http(s)://服务器/dav/ 或完整 .json 文件 URL', text: this.wdUrl })
            .height(36).fontSize(13)
            .onChange((v: string) => {
              this.wdUrl = v;
            })
          Row({ space: 8 }) {
            TextInput({ placeholder: '用户名', text: this.wdUser })
              .height(36).fontSize(13).layoutWeight(1)
              .onChange((v: string) => {
                this.wdUser = v;
              })
            TextInput({ placeholder: '密码', text: this.wdPass })
              .height(36).fontSize(13).layoutWeight(1)
              .type(InputType.Password)
              .onChange((v: string) => {
                this.wdPass = v;
              })
          }
          .width('100%')
          TextInput({ placeholder: '文件名（默认 ' + Consts.BACKUP_FILE_NAME + '）', text: this.wdFile })
            .height(36).fontSize(13)
            .onChange((v: string) => {
              this.wdFile = v;
            })
          Row({ space: 8 }) {
            Button('保存配置')
              .height(36).fontSize(13).backgroundColor('#7A8FA6')
              .onClick(() => {
                this.saveWdConfig();
              })
            Button(this.busy === 'wdup' ? '上传中…' : '☁️ 上传备份')
              .layoutWeight(1).height(36).fontSize(13).backgroundColor(Theme.ACCENT)
              .enabled(this.busy === '')
              .onClick(() => {
                this.uploadWebdav();
              })
            Button(this.busy === 'wddown' ? '下载中…' : '☁️ 下载还原')
              .layoutWeight(1).height(36).fontSize(13).backgroundColor(Theme.ACCENT)
              .enabled(this.busy === '')
              .onClick(() => {
                this.downloadWebdav();
              })
          }
          .width('100%')
          Text('地址填目录时按「目录/文件名」拼接；填完整 .json 的 URL 则直接使用。')
            .fontSize(11).fontColor(Theme.LIGHT_SUB).width('100%')
        }
        .width('100%').padding(14)
        .backgroundColor(Theme.LIGHT_CARD).borderRadius(10)

        if (this.notice.length > 0) {
          Text(this.notice).fontSize(13).fontColor(Theme.ACCENT).width('100%')
        }
      }
      .width('100%')
      .padding(12)
      .padding({ left: 12, right: 12, top: 12, bottom: 12 + this.safeBottom })
    }
    .width('100%').height('100%')
    .backgroundColor(Theme.LIGHT_BG)
  }
}

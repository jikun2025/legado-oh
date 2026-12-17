import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { setAbilityContext, setWindowStage } from '../core/AppContext';
import { appInit } from '../core/AppInit';
import { globalTts } from '../tts/TtsEngine';
import { setupNormalWindow } from '../core/WindowUtil';

const DOMAIN = 0x6c67;

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, 'legado-oh', 'onCreate');
    setAbilityContext(this.context);
  }

  onDestroy(): void {
    globalTts.shutdown();
    hilog.info(DOMAIN, 'legado-oh', 'onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // v3：默认非沉浸式——系统让出状态栏/手势条，UI 不与信息栏重叠；
    // 仅 ReadPage 进入时切全屏（正文真全屏），离开恢复
    setWindowStage(windowStage); // 供听书悬浮小窗创建非模态子窗口
    try {
      const mainWin = windowStage.getMainWindowSync();
      setupNormalWindow(mainWin);
    } catch (e) {
      hilog.error(DOMAIN, 'legado-oh', 'setup window failed: %{public}s', JSON.stringify(e));
    }
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'legado-oh', 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      // 页面就绪后再初始化存储（异步，不阻塞窗口）
      appInit().then(() => {
        hilog.info(DOMAIN, 'legado-oh', 'appInit done');
        AppStorage.setOrCreate('dbReady', true);
      }).catch((e: Error) => {
        hilog.error(DOMAIN, 'legado-oh', 'appInit failed: %{public}s', e.message);
        AppStorage.setOrCreate('dbError', e.message);
      });
    });
  }

  onWindowStageDestroy(): void {
    setWindowStage(null); // 清除引用，避免使用失效 stage
  }

  onForeground(): void {
    // 状态栏由各页自行恢复：阅读页 onPageShow 按设置重新应用，离开时恢复常规状态栏
  }

  onBackground(): void {
  }
}

// 听书后台保活：continuous task（AUDIO_PLAYBACK），配合 module.json5 的
// ohos.permission.KEEP_BACKGROUND_RUNNING 与 abilities[].backgroundModes。
// 播放开始时申请、停止/退出时释放；申请失败（如权限缺失）不阻塞播放。

import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { wantAgent, WantAgent } from '@kit.AbilityKit';
import { bundleManager } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { getAbilityContext } from '../core/AppContext';

let active = false;

export async function startListenKeepAlive(): Promise<void> {
  if (active) {
    return;
  }
  try {
    const info = await bundleManager.getBundleInfoForSelf(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
    const want: WantAgent = await wantAgent.getWantAgent({
      wants: [{ bundleName: info.name, abilityName: 'EntryAbility' }],
      operationType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    });
    await backgroundTaskManager.startBackgroundRunning(
      getAbilityContext(), backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK, want);
    active = true;
    hilog.info(0x6c67, 'legado-oh', 'keepAlive started');
  } catch (e) {
    const be = e as BusinessError;
    hilog.warn(0x6c67, 'legado-oh', 'keepAlive start failed: %{public}s',
      be && be.message ? be.message : String(e));
  }
}

export async function stopListenKeepAlive(): Promise<void> {
  if (!active) {
    return;
  }
  active = false;
  try {
    await backgroundTaskManager.stopBackgroundRunning(getAbilityContext());
    hilog.info(0x6c67, 'legado-oh', 'keepAlive stopped');
  } catch (e) {
    // ignore
  }
}

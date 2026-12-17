// 启动初始化：DB + 文件缓存 + 首次运行导入 rawfile 内置书源（起点镜像 v6）

import { util } from '@kit.ArkTS';
import { baseContext, getAbilityContext } from './AppContext';
import { initDb, countBookSources, upsertBookSource } from './DbHelper';
import { initCache } from './CacheStore';
import { parseBookSources } from './BookSourceManager';
import { Consts } from '../common/Constants';

export async function appInit(): Promise<void> {
  const ctx = baseContext();
  await initDb(ctx);
  initCache(ctx);
  const n = await countBookSources();
  if (n === 0) {
    // 首次启动：导入内置书源
    try {
      const raw = await getAbilityContext().resourceManager.getRawFileContent(Consts.SEED_SOURCE_FILE);
      const decoder = util.TextDecoder.create('utf-8');
      const json = decoder.decodeToString(raw);
      const srcs = parseBookSources(json);
      for (const s of srcs) {
        await upsertBookSource(s);
      }
    } catch (e) {
      // 种子缺失不阻塞启动
    }
  }
}

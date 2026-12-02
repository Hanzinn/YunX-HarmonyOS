/*
 * YunX (云析) 鸿蒙版 - 后台下载长时任务保活
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 对齐 Android 端 DownloadService 前台服务保活：
 * 有下载任务进行时申请 DATA_TRANSFER 长时任务，全部暂停或完成后释放。
 */

import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { common, wantAgent } from '@kit.AbilityKit';
import { Log } from '../common/Log';

export class BackgroundKeepAlive {
  private static appContext: common.UIAbilityContext | null = null;
  private static running: boolean = false;

  static init(context: common.UIAbilityContext): void {
    BackgroundKeepAlive.appContext = context;
  }

  static async syncActiveCount(activeCount: number): Promise<void> {
    const ctx = BackgroundKeepAlive.appContext;
    if (ctx === null) {
      return;
    }
    if (activeCount > 0 && !BackgroundKeepAlive.running) {
      BackgroundKeepAlive.running = true;
      try {
        const info: wantAgent.WantAgentInfo = {
          wants: [
            {
              bundleName: ctx.abilityInfo.bundleName,
              abilityName: ctx.abilityInfo.name
            }
          ],
          actionType: wantAgent.OperationType.START_ABILITY,
          requestCode: 0,
          wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
        };
        const agent = await wantAgent.getWantAgent(info);
        await backgroundTaskManager.startBackgroundRunning(
          ctx,
          backgroundTaskManager.BackgroundMode.DATA_TRANSFER,
          agent
        );
        Log.info('[BG] 已申请 DATA_TRANSFER 后台长时任务');
      } catch (e) {
        BackgroundKeepAlive.running = false;
        const err = e as Error;
        Log.warn(`[BG] 申请后台任务失败（不影响前台下载）：${err.message}`);
      }
    } else if (activeCount <= 0 && BackgroundKeepAlive.running) {
      BackgroundKeepAlive.running = false;
      try {
        await backgroundTaskManager.stopBackgroundRunning(ctx);
        Log.info('[BG] 已释放后台长时任务');
      } catch (e) {
        const err = e as Error;
        Log.warn(`[BG] 释放后台任务失败：${err.message}`);
      }
    }
  }
}

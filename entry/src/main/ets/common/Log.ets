import { hilog } from '@kit.PerformanceAnalysisKit';
import { common } from '@kit.AbilityKit';

/**
 * 轻量日志封装。对齐原 Android 端 DiagnosticLog 的定位：
 * 只在需要排查时输出，默认 info 级，敏感字段由调用方脱敏后再传入。
 */
export class Log {
  private static readonly DOMAIN: number = 0x0000;
  private static readonly TAG: string = 'YunX';
  private static context: common.UIAbilityContext | undefined = undefined;
  private static logDir: string = '';
  private static enabled: boolean = true;

  static init(context: common.UIAbilityContext): void {
    Log.context = context;
    Log.logDir = `${context.filesDir}/logs`;
  }

  static setEnabled(enabled: boolean): void {
    Log.enabled = enabled;
  }

  static info(msg: string): void {
    if (!Log.enabled) {
      return;
    }
    hilog.info(Log.DOMAIN, Log.TAG, '%{public}s', msg);
  }

  static warn(msg: string): void {
    hilog.warn(Log.DOMAIN, Log.TAG, '%{public}s', msg);
  }

  static error(msg: string): void {
    hilog.error(Log.DOMAIN, Log.TAG, '%{public}s', msg);
  }

  static err(tag: string, e: Error): void {
    hilog.error(Log.DOMAIN, Log.TAG, '%{public}s: %{public}s', tag, e.message);
  }
}

import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Log } from '../common/Log';
import { SettingsStore } from '../common/SettingsStore';
import { HttpClient } from '../network/HttpClient';
import { DownloadEngine } from '../download/DownloadEngine';
import { BackgroundKeepAlive } from '../download/BackgroundKeepAlive';
import { applyAvoidAreas, applySystemBars, measureAvoidAreas, resolveThemeDark, setDarkMode } from '../common/SystemBar';

export default class EntryAbility extends UIAbility {
  // 主窗口句柄：退后台瞬间需要同步改系统栏，getLastWindow 是异步的，创建阶段就缓存引用
  private mainWindow: window.Window | null = null;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    Log.init(this.context);
    // 设置与下载任务表只依赖应用私有沙箱，启动时一次性装载
    SettingsStore.get().init(this.context);
    BackgroundKeepAlive.init(this.context);
    HttpClient.setProxy(SettingsStore.get().proxyHost, SettingsStore.get().proxyPort);
    DownloadEngine.get().load();
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    const sysDark = this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    AppStorage.setOrCreate('sys_color_mode_dark', sysDark);
    const isDark = resolveThemeDark(SettingsStore.get().themeMode, sysDark);
    setDarkMode(isDark);
    // 优先同步拿到主窗口：先读避让区，系统栏与底色在 loadContent 回调中窗口就绪后设置
    try {
      const win = windowStage.getMainWindowSync();
      if (win) {
        this.mainWindow = win;
        // 首帧之前就把真实状态栏/小横条高度写进 AppStorage，避免顶栏压住系统图标
        applyAvoidAreas(win);
      }
    } catch (e) {
      windowStage.getMainWindow().then((win: window.Window) => {
        this.mainWindow = win;
        applyAvoidAreas(win);
      }).catch(() => {
      });
    }
    measureAvoidAreas(this.context);

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(0x0000, 'YunX', 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      if (this.mainWindow) {
        applySystemBars(this.mainWindow, isDark);
      }
    });
  }

  onDestroy(): void {
    Log.info('EntryAbility onDestroy');
  }

  onWindowStageDestroy(): void {
    Log.info('EntryAbility onWindowStageDestroy');
  }

  onForeground(): void {
    // 回前台时重设系统栏，避免被系统沿用其它应用的配色
    const sysDark = this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    AppStorage.setOrCreate('sys_color_mode_dark', sysDark);
    const isDark = resolveThemeDark(SettingsStore.get().themeMode, sysDark);
    setDarkMode(isDark);
    const fg = (AppStorage.get<number>('foregroundTick') ?? 0) + 1;
    AppStorage.setOrCreate('foregroundTick', fg);
    try {
      window.getLastWindow(this.context).then((win: window.Window) => {
        applySystemBars(win, isDark);
      }).catch(() => {
      });
    } catch (e) {
    }
  }

  onBackground(): void {
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    const sysDark = newConfig.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    AppStorage.setOrCreate('sys_color_mode_dark', sysDark);
    const isDark = resolveThemeDark(SettingsStore.get().themeMode, sysDark);
    setDarkMode(isDark);
    if (this.mainWindow) {
      applySystemBars(this.mainWindow, isDark);
    }
  }
}

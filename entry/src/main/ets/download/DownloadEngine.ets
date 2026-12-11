/*
 * YunX (云析) 鸿蒙版 - 分片下载引擎
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 对齐 Android 端 ChunkDownloader / DownloadManager 的核心语义：
 * - 任务保存「固定分片规划」（chunk 起止 + 已完成字节），重进应用可断点续传；
 * - Range 分片并发，并发数由设置页控制（1~32）；
 * - 每个分片独立请求、独立写盘偏移，失败按退避重试有限次；
 * - 不支持 Range 的服务器退化为单流顺序下载（无续传能力）。
 *
 * 与 Android 端的差异（鸿蒙平台限制）：
 * - 写入应用沙箱 filesDir/Download，导出到公共目录走系统文件选择器（见 DownloadPathPolicy）；
 * - 没有 gopeed 内核与磁力链，BT/磁力在本版本不支持。
 */

import { http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Log } from '../common/Log';
import { DebugLog } from '../common/DebugLog';
import { HlsDownloader } from './HlsDownloader';
import { BackgroundKeepAlive } from './BackgroundKeepAlive';
import { SettingsStore } from '../common/SettingsStore';
import { DownloadEntry } from '../model/ShareModels';

export enum TaskStatus {
  QUEUED = 'queued',
  DOWNLOADING = 'downloading',
  PAUSED = 'paused',
  DONE = 'done',
  FAILED = 'failed'
}

/** 单个分片的规划与进度 */
export class ChunkState {
  index: number = 0;
  start: number = 0;
  end: number = 0;
  done: number = 0;

  length(): number {
    return this.end - this.start + 1;
  }

  finished(): boolean {
    return this.done >= this.length();
  }
}

/** 一条下载任务 */
export class DownloadTask {
  id: string = '';
  name: string = '';
  url: string = '';
  headers: Record<string, string> = {};
  savePath: string = '';
  totalSize: number = -1;
  chunkSize: number = 0;
  chunks: ChunkState[] = [];
  status: TaskStatus = TaskStatus.QUEUED;
  error: string = '';
  createdAt: number = 0;
  /** 分片是否支持 Range：false 时只有 0 号分片，续传不可用 */
  rangeSupported: boolean = true;
  /** 已写入字节（各分片 done 之和） */
  downloaded: number = 0;
  /** 探测出的可用请求头变体名（default / browser-ua / …）；空表示还没探测过 */
  variant: string = '';
  /** 探测出的协议版本：true = HTTP/2，false = HTTP/1.1 */
  useHttp2: boolean = false;

  recalc(): void {
    let sum = 0;
    for (let i = 0; i < this.chunks.length; i++) {
      sum += this.chunks[i].done;
    }
    this.downloaded = sum;
  }

  progress(): number {
    if (this.totalSize <= 0) {
      return 0;
    }
    return Math.min(100, Math.round(this.downloaded * 1000 / this.totalSize) / 10);
  }

  /** 服务端是否给出了总大小；false 时界面只能显示已下载字节 */
  sizeKnown(): boolean {
    return this.totalSize > 0;
  }

  speedText(): string {
    if (this.status !== TaskStatus.DOWNLOADING) {
      return '';
    }
    return DownloadEngine.formatSize(this.downloaded);
  }
}

/** 下载请求头变体：用于探测 CDN 到底接受哪一套头 / 哪个协议版本 */
class DownloadVariant {
  name: string = '';
  headers: Record<string, string> = {};
  /** true 用 HTTP/2，false 用 HTTP/1.1 */
  useHttp2: boolean = false;
}

/** 引擎内部的可变运行时状态（不持久化） */
class RuntimeState {
  /** 每个分片的取消标记 */
  aborted: boolean = false;
  /** 正在跑的分片数 */
  inflight: number = 0;
  /** 上次落盘时间（节流持久化） */
  lastPersist: number = 0;
  lastTouch: number = 0;
  /** 起始下载量，用于算速度 */
  baseBytes: number = 0;
  startTime: number = 0;
  lastTickBytes: number = 0;
  lastTickTime: number = 0;
  speed: number = 0;
  /** 在途的 http 句柄：pause 时直接 destroy 才能真正中断流式下载 */
  requests: http.HttpRequest[] = [];
  /**
   * 执行代次：降级/重排分片时 +1，旧批次（仍在 await 的 worker）看到代次变了就自行退出，
   * 否则旧 chunk 对象会拿着失效的 offset 继续写盘，把文件写花。
   */
  generation: number = 0;
}

const TASKS_KEY = 'download_tasks';
const MAX_RETRY = 3;
const FLUSH_INTERVAL_MS = 350;
const PERSIST_INTERVAL_MS = 2500;
/** 服务器忽略 Range 的内部错误前缀，由 start() 捕获后回退单流下载 */
const RANGE_UNSUPPORTED = 'RANGE_UNSUPPORTED:';
/** 内部哨兵：probe() 发现 Content-Type 为 mpegurl 时转交 HlsDownloader */
const HLS_DETECTED = 'HLS_DETECTED:';

export class DownloadEngine {
  private static instance: DownloadEngine | null = null;
  /** 单连接整包下载的上限：netstack 的 maxLimit 最大 100MB，超过只能走流式 */
  static readonly MAX_BUFFERED_BYTES: number = 100 * 1024 * 1024;
  tasks: DownloadTask[] = [];
  private runtime: Map<string, RuntimeState> = new Map<string, RuntimeState>();
  private loaded: boolean = false;

  static get(): DownloadEngine {
    if (DownloadEngine.instance === null) {
      DownloadEngine.instance = new DownloadEngine();
    }
    return DownloadEngine.instance;
  }

  /** 读取持久化的任务表（应用启动时调用一次） */
  load(): void {
    if (this.loaded) {
      return;
    }
    this.loaded = true;
    const raw = SettingsStore.get().getString(TASKS_KEY, '');
    if (raw.length === 0) {
      return;
    }
    try {
      const list = JSON.parse(raw) as DownloadTask[];
      for (let i = 0; i < list.length; i++) {
        const item = list[i];
        if (item === undefined || item === null) {
          continue;
        }
        // ⚠️ JSON.parse 出来的是**纯对象**，没有 DownloadTask / ChunkState 的原型，
        // 直接 push 进去再调 t.recalc() / t.progress() 会抛 `undefined is not callable`。
        // 这里必须逐字段重建实例。
        const t = new DownloadTask();
        t.id = item.id === undefined ? '' : `${item.id}`;
        t.name = item.name === undefined ? '' : `${item.name}`;
        t.url = item.url === undefined ? '' : `${item.url}`;
        t.headers = item.headers === undefined ? {} : item.headers;
        t.savePath = item.savePath === undefined ? '' : `${item.savePath}`;
        t.totalSize = item.totalSize === undefined ? -1 : item.totalSize;
        t.chunkSize = item.chunkSize === undefined ? 0 : item.chunkSize;
        t.createdAt = item.createdAt === undefined ? 0 : item.createdAt;
        t.rangeSupported = item.rangeSupported === undefined ? true : item.rangeSupported;
        t.error = item.error === undefined ? '' : `${item.error}`;
        t.variant = item.variant === undefined ? '' : `${item.variant}`;
        t.useHttp2 = item.useHttp2 === undefined ? false : item.useHttp2;
        t.status = item.status === undefined ? TaskStatus.PAUSED : item.status;
        const rawChunks = item.chunks;
        const chunks: ChunkState[] = [];
        if (rawChunks !== undefined && rawChunks !== null) {
          for (let j = 0; j < rawChunks.length; j++) {
            const rc = rawChunks[j];
            if (rc === undefined || rc === null) {
              continue;
            }
            const c = new ChunkState();
            c.index = rc.index === undefined ? j : rc.index;
            c.start = rc.start === undefined ? 0 : rc.start;
            c.end = rc.end === undefined ? 0 : rc.end;
            c.done = rc.done === undefined ? 0 : rc.done;
            chunks.push(c);
          }
        }
        t.chunks = chunks;
        // 上次没跑完的任务统一置为暂停，由用户决定是否继续
        if (t.status === TaskStatus.DOWNLOADING || t.status === TaskStatus.QUEUED) {
          t.status = TaskStatus.PAUSED;
        }
        t.recalc();
        this.tasks.push(t);
      }
    } catch (e) {
      Log.error('恢复下载任务失败');
    }
  }

  persist(): void {
    try {
      SettingsStore.get().putString(TASKS_KEY, JSON.stringify(this.tasks));
    } catch (e) {
      Log.error('持久化下载任务失败');
    }
  }

  private touch(): void {
    const tick = (AppStorage.get<number>('downloadTick') ?? 0) + 1;
    AppStorage.setOrCreate('downloadTick', tick);
  }

  find(id: string): DownloadTask | null {
    for (let i = 0; i < this.tasks.length; i++) {
      if (this.tasks[i].id === id) {
        return this.tasks[i];
      }
    }
    return null;
  }

  private rt(id: string): RuntimeState {
    let r = this.runtime.get(id);
    if (r === undefined) {
      r = new RuntimeState();
      this.runtime.set(id, r);
    }
    return r;
  }

  /** 新建任务（不自动开始） */
  create(entry: DownloadEntry, fileName: string): DownloadTask {
    const settings = SettingsStore.get();
    const task = new DownloadTask();
    task.id = `t${Date.now()}_${Math.floor(Math.random() * 100000)}`;
    const rawName = fileName.length > 0 ? fileName : entry.name;
    const uniqueName = this.uniqueFileName(rawName, settings.saveDir);
    task.name = uniqueName;
    task.url = entry.url;
    task.headers = entry.headers;
    task.totalSize = entry.size;
    task.chunkSize = settings.chunkSize;
    task.status = TaskStatus.QUEUED;
    task.createdAt = Date.now();
    task.savePath = `${settings.saveDir}/${uniqueName}`;
    // 分片规划留空，交给 start() 统一 plan()：这里先塞一个占位分片会让 start() 误判
    // 「已经规划过」，于是永远只发一条整包请求（不分片、不可续传、进度只有一个点）。
    task.chunks = [];
    task.chunkSize = 0;
    const headerNames: string = Object.keys(entry.headers).join(',');
    Log.info(`[DL] 新建任务 ${task.name} size=${entry.size} host=${DebugLog.hostOf(entry.url)} headers=[${headerNames}]`);
    this.tasks.unshift(task);
    this.persist();
    this.touch();
    return task;
  }

  /** 同名文件自动追加 `(1)`、`(2)` 序号（同时避开任务列表与磁盘已有文件） */
  private uniqueFileName(rawName: string, dir: string): string {
    const base = DownloadEngine.safeName(rawName);
    const dot = base.lastIndexOf('.');
    const stem = dot > 0 ? base.substring(0, dot) : base;
    const ext = dot > 0 ? base.substring(dot) : '';
    let candidate = base;
    let index = 1;
    while (this.nameTaken(candidate, dir)) {
      candidate = `${stem}(${index})${ext}`;
      index++;
    }
    return candidate;
  }

  private nameTaken(name: string, dir: string): boolean {
    for (let i = 0; i < this.tasks.length; i++) {
      if (this.tasks[i].name === name) {
        return true;
      }
    }
    if (dir.length > 0) {
      try {
        if (fs.accessSync(`${dir}/${name}`)) {
          return true;
        }
      } catch (e) {
        // 不存在
      }
    }
    return false;
  }

  /**
   * 开始 / 继续下载。内部先探测大小与 Range 支持，再按并发爬取分片。
   */
  async start(id: string): Promise<void> {
    const task = this.find(id);
    if (task === null) {
      Log.warn(`[DL] start(${id}) 找不到任务`);
      return;
    }
    Log.info(`[DL] start(${id}) status=${task.status} chunks=${task.chunks.length}`);
    if (task.status === TaskStatus.DOWNLOADING || task.status === TaskStatus.DONE) {
      Log.warn(`[DL] start(${id}) 跳过：当前状态 ${task.status}`);
      return;
    }
    const rt = this.rt(id);
    rt.aborted = false;
    rt.startTime = Date.now();
    rt.baseBytes = task.downloaded;
    rt.lastTickBytes = task.downloaded;
    rt.lastTickTime = Date.now();
    task.error = '';
    task.status = TaskStatus.DOWNLOADING;
    this.touch();
    BackgroundKeepAlive.syncActiveCount(this.activeCount());
    Log.info(`[DL] 开始 ${task.name} total=${task.totalSize} range=${task.rangeSupported} ` +
      `dir=${SettingsStore.get().saveDir}`);

    try {
      await this.ensureDir();
      // HLS (.m3u8) 媒体流走专用分段下载器（支持 AcFun 等）
      if (HlsDownloader.isHlsUrl(task.url)) {
        await this.runHls(task, rt);
        return;
      }
      // 设置页改了「分片大小」后，继续旧任务时按新尺寸重排：
      // 分片是按顺序完成的，已完成字节一定是一段连续前缀，直接回填即可，不会丢进度。
      const settings = SettingsStore.get();
      if (task.chunks.length > 0 && task.rangeSupported && settings.chunkSize > 0 &&
        task.chunkSize !== settings.chunkSize) {
        const donePrefix: number = task.downloaded;
        task.chunkSize = settings.chunkSize;
        this.plan(task);
        let remaining: number = donePrefix;
        for (let i = 0; i < task.chunks.length; i++) {
          const c = task.chunks[i];
          const len = c.length();
          c.done = remaining >= len ? len : Math.max(0, remaining);
          remaining -= c.done;
        }
        task.recalc();
        Log.info(`[DL] 按新分片大小重排 ${task.name} chunkSize=${task.chunkSize} ` +
          `chunks=${task.chunks.length} done=${task.downloaded}`);
        this.persist();
      }
      // 第一次跑这个任务：先用 1KB 探测哪套请求头能拿到数据（结果会写进日志并持久化）
      if (task.variant.length === 0) {
        await this.probeVariants(task);
        this.persist();
      }
      // 只在「还没做过分片规划」时规划一次：续传/重试绝不能调用 plan()，否则分片进度会被清零。
      // 大小已知（多数平台列表里就带 size）时不再探测，直接按 Range 分片；探测失败也不会把
      // 已知大小的任务降级成单流。
      if (task.chunks.length === 0) {
        if (task.totalSize <= 0) {
          try {
            await this.probe(task);
          } catch (pe) {
            const perr = pe as Error;
            if (perr.message.indexOf(HLS_DETECTED) >= 0) {
              await this.runHls(task, rt);
              return;
            }
            throw new Error(perr.message);
          }
        }
        this.plan(task);
        this.persist();
        Log.info(`[DL] 规划 ${task.name} total=${task.totalSize} chunkSize=${task.chunkSize} ` +
          `chunks=${task.chunks.length} range=${task.rangeSupported}`);
      }
      // 不支持 Range 时无法从中间续传：整段重下，避免把整份内容写到偏移位置造成文件损坏
      if (!task.rangeSupported) {
        for (let i = 0; i < task.chunks.length; i++) {
          task.chunks[i].done = 0;
        }
        task.recalc();
      }
      try {
        await this.runChunks(task, rt);
      } catch (e) {
        const err = e as Error;
        // 真机上 Baidu CDN 对「多分片并发 Range」只放行个别连接，其余 25s 超时；
        // 单连接整包反而能下。所以分片失败时把任务降级成「单 chunk 全量」再试一次。
        if (!rt.aborted && task.totalSize > 0 &&
          task.totalSize <= DownloadEngine.MAX_BUFFERED_BYTES && task.chunks.length > 1) {
          Log.warn(`[DL] 分片失败，回退单连接整包：${err.message}`);
          task.rangeSupported = false;
          task.error = '';
          // 换一代：让还在 await 的旧 worker 直接退出，并销毁它们的在途请求，
          // 否则旧 chunk 会拿着失效 offset 继续写盘（日志里那几条「策略=single 但 bytes 还是旧区间」就是它们）。
          rt.generation++;
          for (let i = 0; i < rt.requests.length; i++) {
            try {
              rt.requests[i].destroy();
            } catch (e2) {
              // 已结束
            }
          }
          rt.requests = [];
          this.plan(task);
          for (let i = 0; i < task.chunks.length; i++) {
            task.chunks[i].done = 0;
          }
          task.recalc();
          await this.runChunks(task, rt);
        } else if (rt.aborted) {
          task.status = TaskStatus.PAUSED;
        } else {
          throw new Error(err.message);
        }
      }
      if (rt.aborted) {
        task.status = TaskStatus.PAUSED;
      } else {
        task.recalc();
        if (task.totalSize > 0 && task.downloaded < task.totalSize) {
          task.status = TaskStatus.FAILED;
          task.error = task.error.length > 0 ? task.error : '下载未完成，请重试';
        } else {
          task.status = TaskStatus.DONE;
        }
      }
    } catch (e) {
      const err = e as Error;
      task.status = TaskStatus.FAILED;
      task.error = err.message;
      Log.err(`下载任务 ${task.name} 失败`, err);
    } finally {
      task.recalc();
      this.persist();
      this.touch();
      BackgroundKeepAlive.syncActiveCount(this.activeCount());
      Log.info(`[DL] 结束 ${task.name} status=${task.status} downloaded=${task.downloaded}/${task.totalSize} ` +
        `error=${task.error.length > 0 ? task.error : '-'}`);
    }
  }

  /** 正在下载的任务数量 */
  private activeCount(): number {
    let n = 0;
    for (let i = 0; i < this.tasks.length; i++) {
      if (this.tasks[i].status === TaskStatus.DOWNLOADING) {
        n++;
      }
    }
    return n;
  }

  /** HLS (.m3u8) 下载执行与进度同步 */
  private async runHls(task: DownloadTask, rt: RuntimeState): Promise<void> {
    if (task.savePath.toLowerCase().endsWith('.m3u8')) {
      task.savePath = task.savePath.substring(0, task.savePath.length - 5) + '.ts';
    }
    const hdrs: Record<string, string> = {};
    const keys = Object.keys(task.headers);
    for (let i = 0; i < keys.length; i++) {
      hdrs[keys[i]] = task.headers[keys[i]];
    }
    const bytes = await HlsDownloader.download(task.url, hdrs, task.savePath, {
      onProgress: (bytesAdded: number, segIdx: number, totalSegs: number) => {
        task.downloaded += bytesAdded;
        if (totalSegs > 0 && segIdx > 0) {
          task.totalSize = Math.max(task.downloaded, Math.round(task.downloaded / segIdx * totalSegs));
        }
        const now = Date.now();
        if (now - rt.lastTickTime >= FLUSH_INTERVAL_MS) {
          const dt = (now - rt.lastTickTime) / 1000;
          rt.speed = dt > 0 ? Math.round((task.downloaded - rt.lastTickBytes) / dt) : 0;
          rt.lastTickBytes = task.downloaded;
          rt.lastTickTime = now;
          this.touch();
        }
      },
      isAborted: () => rt.aborted
    });
    if (rt.aborted) {
      task.status = TaskStatus.PAUSED;
    } else {
      task.totalSize = bytes;
      task.downloaded = bytes;
      task.status = TaskStatus.DONE;
    }
  }

  pause(id: string): void {
    const rt = this.rt(id);
    rt.aborted = true;
    // 光把标记置 true 不够：正在跑的 requestInStream 只有 destroy 才会立刻停下
    for (let i = 0; i < rt.requests.length; i++) {
      try {
        rt.requests[i].destroy();
      } catch (e) {
        // 已结束的句柄 destroy 会抛，忽略
      }
    }
    rt.requests = [];
    Log.info(`[DL] 暂停 ${id}（在途请求已全部 destroy）`);
    const task = this.find(id);
    // 除了已完成的任务，任何状态（含 QUEUED / DOWNLOADING / 刚失败）都要能落到「已暂停」，
    // 否则界面会停在「下载中」但实际没有任何在途请求，看起来就是「暂停按不动」。
    if (task !== null && task.status !== TaskStatus.DONE) {
      task.status = TaskStatus.PAUSED;
      this.persist();
      this.touch();
    }
  }

  remove(id: string, deleteFile: boolean): void {
    const rt = this.rt(id);
    rt.aborted = true;
    const idx = this.tasks.findIndex((t) => t.id === id);
    if (idx < 0) {
      return;
    }
    const task = this.tasks[idx];
    if (deleteFile && task.savePath.length > 0) {
      try {
        if (fs.accessSync(task.savePath)) {
          fs.unlinkSync(task.savePath);
        }
      } catch (e) {
        Log.warn(`删除文件失败：${task.savePath}`);
      }
    }
    this.tasks.splice(idx, 1);
    this.runtime.delete(id);
    this.persist();
    this.touch();
  }

  pauseAll(): void {
    for (let i = 0; i < this.tasks.length; i++) {
      if (this.tasks[i].status === TaskStatus.DOWNLOADING) {
        this.pause(this.tasks[i].id);
      }
    }
  }

  /** 全部继续：把「已暂停 / 排队中」的任务重新开始（已完成与失败的不动） */
  resumeAll(): void {
    for (let i = 0; i < this.tasks.length; i++) {
      const st: TaskStatus = this.tasks[i].status;
      if (st === TaskStatus.PAUSED || st === TaskStatus.QUEUED) {
        this.start(this.tasks[i].id);
      }
    }
  }

  downloadedCount(): number {
    return this.tasks.filter((t) => t.status === TaskStatus.DONE).length;
  }

  /** 浏览器 UA：用来验证 CDN 是否只认「网页端」这一套头 */
  private static readonly BROWSER_UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'Chrome/130.0.0.0 Safari/537.36';

  private static cloneHeaders(src: Record<string, string>): Record<string, string> {
    const out: Record<string, string> = {};
    const keys = Object.keys(src);
    for (let i = 0; i < keys.length; i++) {
      out[keys[i]] = src[keys[i]];
    }
    return out;
  }

  private static withHeader(src: Record<string, string>, key: string, value: string): Record<string, string> {
    const out = DownloadEngine.cloneHeaders(src);
    out[key] = value;
    return out;
  }

  private static withoutHeader(src: Record<string, string>, key: string): Record<string, string> {
    // ArkTS 不支持 delete，这里重建一份
    const out: Record<string, string> = {};
    const keys = Object.keys(src);
    for (let i = 0; i < keys.length; i++) {
      if (keys[i] !== key) {
        out[keys[i]] = src[keys[i]];
      }
    }
    return out;
  }

  /**
   * 请求头变体探测：用 1KB 的 Range 请求依次试几套头，记录每一套的 HTTP 码/字节数/耗时。
   *
   * 为什么需要：同一个直链，手机浏览器能下、App 里单连接也卡死超过 10 分钟。
   * 差异只可能在「请求头 + netstack 实现」上，与其继续猜，不如让 App 自己把这几种组合都试一遍，
   * 结果直接写进调试日志——哪套能出数据就用哪套，全失败也留下了证据。
   */
  private async probeVariants(task: DownloadTask): Promise<void> {
    const base: Record<string, string> = task.headers;
    const variants: DownloadVariant[] = [];
    // 两个维度：协议版本（H1/H2）× 请求头。手机浏览器（ArkWeb）用的是 HTTP/2 + 浏览器头，先照抄一遍。
    variants.push(DownloadEngine.variantOf('h1-default', base, false));
    variants.push(DownloadEngine.variantOf('h2-default', base, true));
    variants.push(DownloadEngine.variantOf('h2-browser-ua',
      DownloadEngine.withHeader(base, 'User-Agent', DownloadEngine.BROWSER_UA), true));
    variants.push(DownloadEngine.variantOf('h2-browser-full',
      DownloadEngine.browserHeaders(base), true));
    variants.push(DownloadEngine.variantOf('h1-browser-full',
      DownloadEngine.browserHeaders(base), false));
    variants.push(DownloadEngine.variantOf('h2-no-cookie',
      DownloadEngine.withoutHeader(base, 'Cookie'), true));

    for (let i = 0; i < variants.length; i++) {
      const item: DownloadVariant = variants[i];
      const headers: Record<string, string> = DownloadEngine.cloneHeaders(item.headers);
      headers['Range'] = 'bytes=0-1023';
      const probe: http.HttpRequest = http.createHttp();
      const startedAt: number = Date.now();
      try {
        const res = await DownloadEngine.withDeadline(probe.request(task.url, {
          method: http.RequestMethod.GET,
          header: headers,
          connectTimeout: 6000,
          readTimeout: 8000,
          usingCache: false,
          expectDataType: http.HttpDataType.ARRAY_BUFFER,
          usingProtocol: item.useHttp2 ? http.HttpProtocol.HTTP2 : http.HttpProtocol.HTTP1_1,
          maxLimit: 4096
        }), 10000, () => {
          try {
            probe.destroy();
          } catch (e) {
            // 已销毁
          }
        });
        const code = res.responseCode as number;
        const body = res.result as ArrayBuffer;
        const got = body === undefined || body === null ? 0 : body.byteLength;
        const cost: number = Date.now() - startedAt;
        Log.info(`[DL] 头探测 ${item.name} → HTTP ${code} bytes=${got} cost=${cost}ms`);
        if (i === 0 && code >= 400 && got > 0 && got <= 1024) {
          try {
            const bytes = new Uint8Array(body);
            let txt = '';
            for (let b = 0; b < bytes.length; b++) {
              const ch = bytes[b];
              txt += (ch >= 32 && ch < 127) ? String.fromCharCode(ch) : ' ';
            }
            Log.warn(`[DL] 探测响应体(${code}): ${txt.trim()}`);
          } catch (e) {
          }
        }
        if ((code === 200 || code === 206) && got > 0) {
          task.headers = item.headers;
          task.variant = item.name;
          task.useHttp2 = item.useHttp2;
          Log.info(`[DL] 采用请求头变体：${item.name}`);
          return;
        }
      } catch (e) {
        const err = e as Error;
        Log.warn(`[DL] 头探测 ${item.name} 失败：${err.message}`);
      } finally {
        try {
          probe.destroy();
        } catch (e) {
          // 已销毁
        }
      }
    }
    Log.warn('[DL] 所有请求头变体都没拿到数据，沿用默认头继续尝试');
  }

  /** 尽量模仿 ArkWeb 的请求头：浏览器能下，说明这套头 + HTTP/2 是被 CDN 接受的 */
  private static browserHeaders(base: Record<string, string>): Record<string, string> {
    let out = DownloadEngine.withoutHeader(base, 'Cookie');
    out = DownloadEngine.withoutHeader(out, 'Referer');
    out['User-Agent'] = DownloadEngine.BROWSER_UA;
    out['Accept'] = '*/*';
    out['Accept-Language'] = 'zh-CN,zh;q=0.9,en;q=0.8';
    out['Accept-Encoding'] = 'gzip, deflate';
    out['Connection'] = 'keep-alive';
    return out;
  }

  private static variantOf(name: string, headers: Record<string, string>,
    useHttp2: boolean): DownloadVariant {
    const v = new DownloadVariant();
    v.name = name;
    v.headers = headers;
    v.useHttp2 = useHttp2;
    return v;
  }

  private async ensureDir(): Promise<void> {
    const dir = SettingsStore.get().saveDir;
    if (dir.length === 0) {
      return;
    }
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (e) {
      Log.warn(`创建下载目录失败：${dir}`);
    }
  }

  /**
   * 探测文件大小与 Range 支持。
   * 只用 HEAD：带 Range 的 GET 在服务器忽略 Range 时会把整个文件读进内存，
   * 分片阶段的 200 响应会被识别为「不支持分片」并自动回退单流，因此这里不必冒险。
   */
  private async probe(task: DownloadTask): Promise<void> {
    const headers: Record<string, string> = {};
    const keys = Object.keys(task.headers);
    for (let i = 0; i < keys.length; i++) {
      headers[keys[i]] = task.headers[keys[i]];
    }
    const request = http.createHttp();
    try {
      const res = await request.request(task.url, {
        method: http.RequestMethod.HEAD,
        header: headers,
        connectTimeout: 15000,
        readTimeout: 20000,
        usingCache: false
      });
      const hdr = HttpClientHeaders.of(res.header);
      const ctype = hdr.get('content-type');
      if (ctype.indexOf('mpegurl') >= 0 || task.url.indexOf('.m3u8') >= 0) {
        throw new Error(HLS_DETECTED);
      }
      const len = hdr.get('content-length');
      if (res.responseCode >= 200 && res.responseCode < 400 && len.length > 0) {
        const total = Number.parseInt(len, 10);
        if (!Number.isNaN(total) && total > 0) {
          task.totalSize = total;
        }
      }
      const ranges = hdr.get('accept-ranges');
      task.rangeSupported = ranges.toLowerCase().indexOf('bytes') >= 0 || hdr.get('content-range').length > 0;
      if (task.totalSize > 0 && ranges.length === 0) {
        // 不少对象存储不在 HEAD 里声明 accept-ranges，先按支持处理，分片阶段会自愈
        task.rangeSupported = true;
      }
      Log.info(`[DL] 探测 HTTP ${res.responseCode} len=${len.length > 0 ? len : '-'} ` +
        `ranges=${ranges.length > 0 ? ranges : '-'}`);
    } catch (e) {
      const err = e as Error;
      if (err.message === HLS_DETECTED) {
        throw new Error(HLS_DETECTED);
      }
      const be = e as BusinessError;
      Log.warn(`探测失败，按顺序下载处理：${be.message}`);
      task.rangeSupported = false;
    } finally {
      request.destroy();
    }
  }

  /** 固定分片规划：把 [0, totalSize) 切成 chunkSize 大小的分片 */
  private plan(task: DownloadTask): void {
    if (task.totalSize <= 0) {
      const only = new ChunkState();
      only.index = 0;
      only.start = 0;
      only.end = 0;
      task.chunks = [only];
      task.chunkSize = 0;
      return;
    }
    if (!task.rangeSupported) {
      const single = new ChunkState();
      single.index = 0;
      single.start = 0;
      single.end = task.totalSize - 1;
      single.done = 0;
      task.chunks = [single];
      task.chunkSize = 0;
      return;
    }
    const configured = SettingsStore.get().chunkSize;
    const size = task.chunkSize > 0 ? task.chunkSize : (configured > 0 ? configured : 512 * 1024);
    task.chunkSize = size;
    const chunks: ChunkState[] = [];
    let start = 0;
    let index = 0;
    while (start < task.totalSize) {
      const end = Math.min(start + size - 1, task.totalSize - 1);
      const c = new ChunkState();
      c.index = index;
      c.start = start;
      c.end = end;
      c.done = 0;
      chunks.push(c);
      index++;
      start = end + 1;
    }
    task.chunks = chunks;
  }

  /** 按并发上限把分片跑完 */
  private async runChunks(task: DownloadTask, rt: RuntimeState): Promise<void> {
    const limit = Math.max(1, Math.min(32, SettingsStore.get().concurrency));
    const gen: number = rt.generation;
    let cursor = 0;
    const workers: Promise<void>[] = [];
    for (let w = 0; w < limit; w++) {
      workers.push(this.worker(task, rt, gen, () => {
        while (cursor < task.chunks.length && task.chunks[cursor].finished()) {
          cursor++;
        }
        if (cursor >= task.chunks.length) {
          return null;
        }
        const c = task.chunks[cursor];
        cursor++;
        return c;
      }));
    }
    await Promise.all(workers);
  }

  private async worker(task: DownloadTask, rt: RuntimeState, gen: number,
    next: () => ChunkState | null): Promise<void> {
    while (!rt.aborted && rt.generation === gen) {
      const chunk = next();
      if (chunk === null) {
        return;
      }
      if (chunk.finished()) {
        continue;
      }
      await this.fetchChunk(task, rt, chunk, gen);
    }
  }

  /** 取一个分片并写入文件：能按 Range 分片就整块取回，只有「不支持 Range 且超大」才流式 */
  private async fetchChunk(task: DownloadTask, rt: RuntimeState, chunk: ChunkState,
    gen: number): Promise<void> {
    // 关键：分片大小只有几百 KB~几 MB，无论文件多大都用缓冲式（每片一次 request）。
    // 之前用「文件总大小 > 100MB 就流式」做判断，导致 761MB 的夸克文件走了 requestInStream
    // —— 那条路径在本机 netstack 上根本不回包（60s 超时），大文件全部下不了。
    if (task.rangeSupported) {
      await this.fetchChunkBuffered(task, rt, chunk, gen);
    } else if (task.totalSize > 0 && task.totalSize <= DownloadEngine.MAX_BUFFERED_BYTES) {
      await this.fetchChunkBuffered(task, rt, chunk, gen);
    } else {
      await this.fetchChunkStreaming(task, rt, chunk, gen);
    }
  }

  /** 复制一份任务请求头（不能直接改 task.headers：加上 Range 会污染其他分片） */
  private static copyHeaders(task: DownloadTask): Record<string, string> {
    const headers: Record<string, string> = {};
    const keys = Object.keys(task.headers);
    for (let i = 0; i < keys.length; i++) {
      headers[keys[i]] = task.headers[keys[i]];
    }
    return headers;
  }

  /** 节流落盘 + 刷新界面（UI 高频刷新，磁盘持久化低频节流避免阻塞主线程） */
  private persistThrottled(rt: RuntimeState): void {
    const now = Date.now();
    if (now - rt.lastTouch >= FLUSH_INTERVAL_MS) {
      rt.lastTouch = now;
      this.touch();
    }
    if (now - rt.lastPersist >= PERSIST_INTERVAL_MS) {
      rt.lastPersist = now;
      this.persist();
    }
  }

  /**
   * 大小已知：按 Range 一次拉一个分片，用 request() 取回整块 Buffer 再落盘。
   *
   * 为什么不用 requestInStream：真机上 requestInStream 配 ARRAY_BUFFER 时
   * dataReceive 可能一个回调都不触发（界面 0B、请求也不返回、pause 也感觉不到），
   * 而 request() 能拿到明确的 responseCode 和完整 body。2MB 分片的峰值内存
   * 只有「并发数 × 2MB」，对手机完全可接受。
   */
  private async fetchChunkBuffered(task: DownloadTask, rt: RuntimeState, chunk: ChunkState,
    gen: number): Promise<void> {
    let attempt = 0;
    while (attempt <= MAX_RETRY && !rt.aborted && rt.generation === gen) {
      let request: http.HttpRequest | null = null;
      try {
        const from = chunk.start + chunk.done;
        const to = chunk.end;
        if (from > to) {
          return;
        }
        const headers: Record<string, string> = DownloadEngine.copyHeaders(task);
        // 分片模式带 Range，单连接模式不带；maxLimit 必须显式给足，否则默认 5MB 会把整包响应截断，
        // 报成「Transferred a partial file」（2300018），看起来像 CDN 断流，其实是本地截的。
        const span: number = to - from + 1;
        const limit: number = task.rangeSupported
          ? span
          : Math.min(task.totalSize, DownloadEngine.MAX_BUFFERED_BYTES);
        if (task.rangeSupported) {
          headers['Range'] = `bytes=${from}-${to}`;
        }
        const options: http.HttpRequestOptions = {
          method: http.RequestMethod.GET,
          header: headers,
          connectTimeout: 15000,
          // 百度免费账号实测被限到 ~80KB/s：2MB 分片要 25s，整包 11MB 要 2 分多钟。
          // 读超时给足 120s，否则 netstack 会在数据还在流的时候判 Operation timeout。
          readTimeout: 120000,
          usingCache: false,
          expectDataType: http.HttpDataType.ARRAY_BUFFER,
          // 协议版本按探测结果来（H1/H2 都实测可用，默认沿用探测通过的那个）
          usingProtocol: task.useHttp2 ? http.HttpProtocol.HTTP2 : http.HttpProtocol.HTTP1_1,
          maxLimit: limit
        };
        const handle: http.HttpRequest = http.createHttp();
        request = handle;
        rt.requests.push(handle);
        const startedAt: number = Date.now();
        Log.info(`[DL] 分片 ${chunk.index} 请求 bytes=${from}-${to} host=${DebugLog.hostOf(task.url)} ` +
          `策略=${task.rangeSupported ? 'range' : 'single'} proto=${task.useHttp2 ? 'h2' : 'h1'}`);
        // 总时长按「保守 40KB/s」估算：分片至少 3 分钟，单连接按文件大小算，上限 30 分钟
        const budgetMs: number = task.rangeSupported
          ? 180000
          : Math.min(1800000, Math.max(180000, Math.ceil(task.totalSize / 40960) * 1000));
        const res = await DownloadEngine.withDeadline(handle.request(task.url, options), budgetMs, () => {
          try {
            handle.destroy();
          } catch (e) {
            // 已销毁
          }
        });
        const cost: number = Date.now() - startedAt;
        if (rt.aborted || rt.generation !== gen) {
          return;
        }
        const code = res.responseCode as number;
        if (task.rangeSupported && code === 200 && from > 0) {
          throw new Error(`${RANGE_UNSUPPORTED}服务器返回整包内容（HTTP 200）`);
        }
        if (code !== 200 && code !== 206) {
          throw new Error(`分片请求失败：HTTP ${code}`);
        }
        const body = res.result as ArrayBuffer;
        const got = body === undefined || body === null ? 0 : body.byteLength;
        const kbps: number = cost > 0 ? Math.round(got / 1024 * 1000 / cost) : 0;
        Log.info(`[DL] 分片 ${chunk.index} HTTP ${code} bytes=${got} cost=${cost}ms ${kbps}KB/s`);
        if (got <= 0) {
          throw new Error(`响应为空（HTTP ${code}）`);
        }
        const file = fs.openSync(task.savePath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
        try {
          // writeSync 的 offset 是「文件指针 + offset」而不是绝对偏移，跨次写入会错位；
          // 统一先 lseek 到绝对位置再顺序写，语义无歧义。
          fs.lseek(file.fd, from);
          fs.writeSync(file.fd, body, { length: got });
        } finally {
          fs.closeSync(file);
        }
        // 服务端偶尔少给几个字节（CDN 截断），按实际写入量记；不足时下一轮继续补齐
        chunk.done = Math.min(chunk.length(), chunk.done + got);
        task.recalc();
        this.persistThrottled(rt);
        this.updateSpeed(task, rt);
        return;
      } catch (e) {
        const err = e as Error;
        if (rt.aborted || rt.generation !== gen) {
          return;
        }
        if (err.message.indexOf(RANGE_UNSUPPORTED) === 0) {
          // 交给 start() 统一回退单流，不在这里重试
          throw new Error(err.message);
        }
        // 2300018 = 响应体短于 Content-Length（本地 maxLimit 截断或 CDN 断流）：
        // 在分片模式下几乎必然是「服务端忽略了 Range，回了整包」，直接降级，不再空转重试。
        const be = e as BusinessError;
        if (be.code === 2300018 && task.rangeSupported) {
          throw new Error(`${RANGE_UNSUPPORTED}响应被截断（partial file）`);
        }
        attempt++;
        Log.warn(`分片 ${chunk.index} 第 ${attempt} 次失败：${err.message}`);
        if (attempt > MAX_RETRY) {
          task.error = err.message;
          throw new Error(err.message);
        }
        await DownloadEngine.sleep(500 * attempt);
      } finally {
        if (request !== null) {
          try {
            request.destroy();
          } catch (e) {
            // 已销毁
          }
          const at = rt.requests.indexOf(request);
          if (at >= 0) {
            rt.requests.splice(at, 1);
          }
        }
      }
    }
  }

  /** 大小未知：只能边收边写（无法预估分片边界），进度按已写入字节算 */
  private async fetchChunkStreaming(task: DownloadTask, rt: RuntimeState, chunk: ChunkState,
    gen: number): Promise<void> {
    let attempt = 0;
    while (attempt <= MAX_RETRY && !rt.aborted && rt.generation === gen) {
      let file: fs.File | null = null;
      let request: http.HttpRequest | null = null;
      try {
        const from = chunk.start + chunk.done;
        if (from > chunk.end) {
          return;
        }
        const headers: Record<string, string> = DownloadEngine.copyHeaders(task);
        request = http.createHttp();
        rt.requests.push(request);
        let position = from;
        let writeError: string = '';

        request.on('dataReceive', (data: ArrayBuffer) => {
          if (rt.aborted || writeError.length > 0) {
            return;
          }
          try {
            if (file === null) {
              file = fs.openSync(task.savePath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
            }
            fs.lseek(file.fd, position);
            fs.writeSync(file.fd, data, { length: data.byteLength });
            position += data.byteLength;
            chunk.done = position - chunk.start;
            task.recalc();
            this.persistThrottled(rt);
            this.updateSpeed(task, rt);
          } catch (e) {
            const err = e as Error;
            writeError = `写盘失败：${err.message}`;
          }
        });

        const code = await request.requestInStream(task.url, {
          method: http.RequestMethod.GET,
          header: headers,
          connectTimeout: 20000,
          readTimeout: 60000,
          usingCache: false
        });

        if (rt.aborted || rt.generation !== gen) {
          return;
        }
        if (writeError.length > 0) {
          throw new Error(writeError);
        }
        if (code !== 200 && code !== 206) {
          throw new Error(`下载请求失败：HTTP ${code}`);
        }
        Log.info(`[DL] 流式结束 HTTP ${code} downloaded=${task.downloaded}`);
        return;
      } catch (e) {
        const err = e as Error;
        if (rt.aborted || rt.generation !== gen) {
          return;
        }
        attempt++;
        Log.warn(`流式下载第 ${attempt} 次失败：${err.message}`);
        if (attempt > MAX_RETRY) {
          task.error = err.message;
          throw new Error(err.message);
        }
        await DownloadEngine.sleep(500 * attempt);
      } finally {
        if (request !== null) {
          request.off('dataReceive');
          try {
            request.destroy();
          } catch (e) {
            // 已销毁
          }
          const at = rt.requests.indexOf(request);
          if (at >= 0) {
            rt.requests.splice(at, 1);
          }
        }
        if (file !== null) {
          try {
            fs.closeSync(file);
          } catch (e) {
            // 忽略关闭失败
          }
        }
      }
    }
  }

  private updateSpeed(task: DownloadTask, rt: RuntimeState): void {
    const now = Date.now();
    const deltaBytes = task.downloaded - rt.lastTickBytes;
    const deltaMs = now - rt.lastTickTime;
    if (deltaMs > 200) {
      rt.speed = Math.round(deltaBytes * 1000 / deltaMs);
      rt.lastTickBytes = task.downloaded;
      rt.lastTickTime = now;
    }
  }

  speedOf(id: string): number {
    const r = this.runtime.get(id);
    return r === undefined ? 0 : r.speed;
  }

  private static sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => resolve(), ms);
    });
  }

  /**
   * 给请求套一个「总时长」死线。
   * netstack 的 readTimeout 只约束单次读，遇到「连上了但几乎不发数据」的连接会一直挂着
   * （真机上出现过 10 分钟才报 Failed to receive data）。这里到点主动 destroy 并报错。
   */
  private static withDeadline<T>(work: Promise<T>, ms: number, onTimeout: () => void): Promise<T> {
    return new Promise<T>((resolve: (value: T) => void, reject: (reason: Error) => void) => {
      let settled: boolean = false;
      const timer = setTimeout(() => {
        if (settled) {
          return;
        }
        settled = true;
        try {
          onTimeout();
        } catch (e) {
          // 句柄可能已释放
        }
        reject(new Error(`请求超时（${Math.round(ms / 1000)}s 无完整响应）`));
      }, ms);
      work.then((value: T) => {
        if (settled) {
          return;
        }
        settled = true;
        clearTimeout(timer);
        resolve(value);
      }).catch((e: Error) => {
        if (settled) {
          return;
        }
        settled = true;
        clearTimeout(timer);
        reject(e);
      });
    });
  }

  static formatSize(bytes: number): string {
    if (bytes < 0) {
      return '未知大小';
    }
    if (bytes < 1024) {
      return `${bytes} B`;
    }
    const kb = bytes / 1024;
    if (kb < 1024) {
      return `${kb.toFixed(1)} KB`;
    }
    const mb = kb / 1024;
    if (mb < 1024) {
      return `${mb.toFixed(1)} MB`;
    }
    return `${(mb / 1024).toFixed(2)} GB`;
  }

  static formatSpeed(bytesPerSec: number): string {
    if (bytesPerSec <= 0) {
      return '';
    }
    return `${DownloadEngine.formatSize(bytesPerSec)}/s`;
  }

  /** 文件名净化：去掉路径分隔符和系统保留字符 */
  static safeName(name: string): string {
    let out = '';
    const bad = '\\/:*?"<>|\r\n\t';
    for (let i = 0; i < name.length; i++) {
      const ch = name.charAt(i);
      out += bad.indexOf(ch) >= 0 ? '_' : ch;
    }
    out = out.trim();
    if (out.length === 0) {
      out = `download_${Date.now()}`;
    }
    if (out.length > 120) {
      out = out.substring(0, 120);
    }
    return out;
  }
}

/** 响应头小工具 */
class HttpClientHeaders {
  private map: Map<string, string> = new Map<string, string>();

  static of(header: Object | undefined): HttpClientHeaders {
    const h = new HttpClientHeaders();
    if (header === undefined || header === null) {
      return h;
    }
    const src = header as Record<string, Object>;
    const keys = Object.keys(src);
    for (let i = 0; i < keys.length; i++) {
      const v = src[keys[i]];
      if (typeof v === 'string') {
        h.map.set(keys[i].toLowerCase(), v as string);
      }
    }
    return h;
  }

  get(name: string): string {
    const v = this.map.get(name.toLowerCase());
    return v === undefined ? '' : v;
  }
}

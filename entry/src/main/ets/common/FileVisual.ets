/*
 * YunX (云析) 鸿蒙版 - 文件列表的统一视觉映射
 * Copyright (C) 2026 CYQawa (AGPL-3.0)
 *
 * 仅按完整后缀选择线条图标和语义色，不参与下载或文件协议判断。
 */
export class FileVisual {
  static nameOf(name: string): string {
    const dot: number = name.lastIndexOf('.');
    const ext: string = dot >= 0 ? name.substring(dot + 1).toLowerCase() : '';
    if (ext.length === 0) { return 'question'; }
    if ('|jpg|jpeg|png|gif|webp|bmp|svg|heic|'.indexOf(`|${ext}|`) >= 0) { return 'image'; }
    if ('|mp4|mkv|avi|mov|flv|wmv|webm|m3u8|ts|m4v|'.indexOf(`|${ext}|`) >= 0) { return 'video'; }
    if ('|mp3|flac|wav|aac|ogg|m4a|opus|wma|'.indexOf(`|${ext}|`) >= 0) { return 'waveform'; }
    if ('|zip|rar|7z|tar|gz|bz2|xz|'.indexOf(`|${ext}|`) >= 0) { return 'archive'; }
    if ('|apk|hap|exe|msi|dmg|pkg|'.indexOf(`|${ext}|`) >= 0) { return 'grid'; }
    if ('|pdf|doc|docx|xls|xlsx|ppt|pptx|txt|md|rtf|csv|log|json|xml|'.indexOf(`|${ext}|`) >= 0) { return 'file'; }
    return 'question';
  }

  static toneOf(name: string): string {
    const kind: string = FileVisual.nameOf(name);
    if (kind === 'archive') { return 'amber'; }
    if (kind === 'image') { return 'green'; }
    if (kind === 'file') { return 'purple'; }
    return 'brand';
  }
}

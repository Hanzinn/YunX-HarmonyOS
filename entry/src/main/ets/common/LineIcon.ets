/*
 * YunX (云析) 鸿蒙版 - 与 HTML 原型同源的线性图标
 * Copyright (C) 2026 CYQawa (AGPL-3.0)
 *
 * 由 docs/ui-concepts/generate-icons.mjs 生成。
 * 图形：27 个原型图标 + 8 个文件/二级页辅助图标。
 * 色调：brand / muted / white / amber / green / purple / danger；自动跟随深浅色。
 * 描边颜色固化到 SVG，不使用 Image.fillColor，保证线条与原型一致。
 * 使用：LineIcon({ name: 'download', iconSize: 20, tone: 'brand' })
 */

/** 所有资源必须用字面量 $r 声明，确保 ArkTS 编译时可以完整收集。 */
class LineIconSource {
  static source(name: string, tone: string, isDark: boolean): Resource {
    switch (tone) {
      case 'brand':
        return LineIconSource.brandSource(name, isDark);
      case 'amber':
        return LineIconSource.amberSource(name, isDark);
      case 'green':
        return LineIconSource.greenSource(name, isDark);
      case 'purple':
        return LineIconSource.purpleSource(name, isDark);
      case 'danger':
        return LineIconSource.dangerSource(name, isDark);
      case 'white':
        return LineIconSource.whiteSource(name);
      default:
        return LineIconSource.mutedSource(name, isDark);
    }
  }

  private static brandSource(name: string, isDark: boolean): Resource {
    switch (name) {
      case 'cloud':
        return isDark ? $r('app.media.ui_cloud_brand_dark') : $r('app.media.ui_cloud_brand_light');
      case 'link':
        return isDark ? $r('app.media.ui_link_brand_dark') : $r('app.media.ui_link_brand_light');
      case 'download':
        return isDark ? $r('app.media.ui_download_brand_dark') : $r('app.media.ui_download_brand_light');
      case 'person':
        return isDark ? $r('app.media.ui_person_brand_dark') : $r('app.media.ui_person_brand_light');
      case 'history':
        return isDark ? $r('app.media.ui_history_brand_dark') : $r('app.media.ui_history_brand_light');
      case 'folder':
        return isDark ? $r('app.media.ui_folder_brand_dark') : $r('app.media.ui_folder_brand_light');
      case 'arrow':
        return isDark ? $r('app.media.ui_arrow_brand_dark') : $r('app.media.ui_arrow_brand_light');
      case 'paste':
        return isDark ? $r('app.media.ui_paste_brand_dark') : $r('app.media.ui_paste_brand_light');
      case 'search':
        return isDark ? $r('app.media.ui_search_brand_dark') : $r('app.media.ui_search_brand_light');
      case 'close':
        return isDark ? $r('app.media.ui_close_brand_dark') : $r('app.media.ui_close_brand_light');
      case 'shield':
        return isDark ? $r('app.media.ui_shield_brand_dark') : $r('app.media.ui_shield_brand_light');
      case 'video':
        return isDark ? $r('app.media.ui_video_brand_dark') : $r('app.media.ui_video_brand_light');
      case 'file':
        return isDark ? $r('app.media.ui_file_brand_dark') : $r('app.media.ui_file_brand_light');
      case 'archive':
        return isDark ? $r('app.media.ui_archive_brand_dark') : $r('app.media.ui_archive_brand_light');
      case 'image':
        return isDark ? $r('app.media.ui_image_brand_dark') : $r('app.media.ui_image_brand_light');
      case 'pause':
        return isDark ? $r('app.media.ui_pause_brand_dark') : $r('app.media.ui_pause_brand_light');
      case 'play':
        return isDark ? $r('app.media.ui_play_brand_dark') : $r('app.media.ui_play_brand_light');
      case 'trash':
        return isDark ? $r('app.media.ui_trash_brand_dark') : $r('app.media.ui_trash_brand_light');
      case 'check':
        return isDark ? $r('app.media.ui_check_brand_dark') : $r('app.media.ui_check_brand_light');
      case 'gear':
        return isDark ? $r('app.media.ui_gear_brand_dark') : $r('app.media.ui_gear_brand_light');
      case 'info':
        return isDark ? $r('app.media.ui_info_brand_dark') : $r('app.media.ui_info_brand_light');
      case 'spark':
        return isDark ? $r('app.media.ui_spark_brand_dark') : $r('app.media.ui_spark_brand_light');
      case 'leaf':
        return isDark ? $r('app.media.ui_leaf_brand_dark') : $r('app.media.ui_leaf_brand_light');
      case 'lock':
        return isDark ? $r('app.media.ui_lock_brand_dark') : $r('app.media.ui_lock_brand_light');
      case 'external':
        return isDark ? $r('app.media.ui_external_brand_dark') : $r('app.media.ui_external_brand_light');
      case 'spinner':
        return isDark ? $r('app.media.ui_spinner_brand_dark') : $r('app.media.ui_spinner_brand_light');
      case 'back':
        return isDark ? $r('app.media.ui_back_brand_dark') : $r('app.media.ui_back_brand_light');
      case 'copy':
        return isDark ? $r('app.media.ui_copy_brand_dark') : $r('app.media.ui_copy_brand_light');
      case 'edit':
        return isDark ? $r('app.media.ui_edit_brand_dark') : $r('app.media.ui_edit_brand_light');
      case 'folder_add':
        return isDark ? $r('app.media.ui_folder_add_brand_dark') : $r('app.media.ui_folder_add_brand_light');
      case 'waveform':
        return isDark ? $r('app.media.ui_waveform_brand_dark') : $r('app.media.ui_waveform_brand_light');
      case 'grid':
        return isDark ? $r('app.media.ui_grid_brand_dark') : $r('app.media.ui_grid_brand_light');
      case 'question':
        return isDark ? $r('app.media.ui_question_brand_dark') : $r('app.media.ui_question_brand_light');
      case 'refresh':
        return isDark ? $r('app.media.ui_refresh_brand_dark') : $r('app.media.ui_refresh_brand_light');
      case 'star':
        return isDark ? $r('app.media.ui_star_brand_dark') : $r('app.media.ui_star_brand_light');
      default:
        return isDark ? $r('app.media.ui_link_brand_dark') : $r('app.media.ui_link_brand_light');
    }
  }

  private static mutedSource(name: string, isDark: boolean): Resource {
    switch (name) {
      case 'cloud':
        return isDark ? $r('app.media.ui_cloud_muted_dark') : $r('app.media.ui_cloud_muted_light');
      case 'link':
        return isDark ? $r('app.media.ui_link_muted_dark') : $r('app.media.ui_link_muted_light');
      case 'download':
        return isDark ? $r('app.media.ui_download_muted_dark') : $r('app.media.ui_download_muted_light');
      case 'person':
        return isDark ? $r('app.media.ui_person_muted_dark') : $r('app.media.ui_person_muted_light');
      case 'history':
        return isDark ? $r('app.media.ui_history_muted_dark') : $r('app.media.ui_history_muted_light');
      case 'folder':
        return isDark ? $r('app.media.ui_folder_muted_dark') : $r('app.media.ui_folder_muted_light');
      case 'arrow':
        return isDark ? $r('app.media.ui_arrow_muted_dark') : $r('app.media.ui_arrow_muted_light');
      case 'paste':
        return isDark ? $r('app.media.ui_paste_muted_dark') : $r('app.media.ui_paste_muted_light');
      case 'search':
        return isDark ? $r('app.media.ui_search_muted_dark') : $r('app.media.ui_search_muted_light');
      case 'close':
        return isDark ? $r('app.media.ui_close_muted_dark') : $r('app.media.ui_close_muted_light');
      case 'shield':
        return isDark ? $r('app.media.ui_shield_muted_dark') : $r('app.media.ui_shield_muted_light');
      case 'video':
        return isDark ? $r('app.media.ui_video_muted_dark') : $r('app.media.ui_video_muted_light');
      case 'file':
        return isDark ? $r('app.media.ui_file_muted_dark') : $r('app.media.ui_file_muted_light');
      case 'archive':
        return isDark ? $r('app.media.ui_archive_muted_dark') : $r('app.media.ui_archive_muted_light');
      case 'image':
        return isDark ? $r('app.media.ui_image_muted_dark') : $r('app.media.ui_image_muted_light');
      case 'pause':
        return isDark ? $r('app.media.ui_pause_muted_dark') : $r('app.media.ui_pause_muted_light');
      case 'play':
        return isDark ? $r('app.media.ui_play_muted_dark') : $r('app.media.ui_play_muted_light');
      case 'trash':
        return isDark ? $r('app.media.ui_trash_muted_dark') : $r('app.media.ui_trash_muted_light');
      case 'check':
        return isDark ? $r('app.media.ui_check_muted_dark') : $r('app.media.ui_check_muted_light');
      case 'gear':
        return isDark ? $r('app.media.ui_gear_muted_dark') : $r('app.media.ui_gear_muted_light');
      case 'info':
        return isDark ? $r('app.media.ui_info_muted_dark') : $r('app.media.ui_info_muted_light');
      case 'spark':
        return isDark ? $r('app.media.ui_spark_muted_dark') : $r('app.media.ui_spark_muted_light');
      case 'leaf':
        return isDark ? $r('app.media.ui_leaf_muted_dark') : $r('app.media.ui_leaf_muted_light');
      case 'lock':
        return isDark ? $r('app.media.ui_lock_muted_dark') : $r('app.media.ui_lock_muted_light');
      case 'external':
        return isDark ? $r('app.media.ui_external_muted_dark') : $r('app.media.ui_external_muted_light');
      case 'spinner':
        return isDark ? $r('app.media.ui_spinner_muted_dark') : $r('app.media.ui_spinner_muted_light');
      case 'back':
        return isDark ? $r('app.media.ui_back_muted_dark') : $r('app.media.ui_back_muted_light');
      case 'copy':
        return isDark ? $r('app.media.ui_copy_muted_dark') : $r('app.media.ui_copy_muted_light');
      case 'edit':
        return isDark ? $r('app.media.ui_edit_muted_dark') : $r('app.media.ui_edit_muted_light');
      case 'folder_add':
        return isDark ? $r('app.media.ui_folder_add_muted_dark') : $r('app.media.ui_folder_add_muted_light');
      case 'waveform':
        return isDark ? $r('app.media.ui_waveform_muted_dark') : $r('app.media.ui_waveform_muted_light');
      case 'grid':
        return isDark ? $r('app.media.ui_grid_muted_dark') : $r('app.media.ui_grid_muted_light');
      case 'question':
        return isDark ? $r('app.media.ui_question_muted_dark') : $r('app.media.ui_question_muted_light');
      case 'refresh':
        return isDark ? $r('app.media.ui_refresh_muted_dark') : $r('app.media.ui_refresh_muted_light');
      case 'star':
        return isDark ? $r('app.media.ui_star_muted_dark') : $r('app.media.ui_star_muted_light');
      default:
        return isDark ? $r('app.media.ui_link_muted_dark') : $r('app.media.ui_link_muted_light');
    }
  }

  private static amberSource(name: string, isDark: boolean): Resource {
    switch (name) {
      case 'cloud':
        return isDark ? $r('app.media.ui_cloud_amber_dark') : $r('app.media.ui_cloud_amber_light');
      case 'link':
        return isDark ? $r('app.media.ui_link_amber_dark') : $r('app.media.ui_link_amber_light');
      case 'download':
        return isDark ? $r('app.media.ui_download_amber_dark') : $r('app.media.ui_download_amber_light');
      case 'person':
        return isDark ? $r('app.media.ui_person_amber_dark') : $r('app.media.ui_person_amber_light');
      case 'history':
        return isDark ? $r('app.media.ui_history_amber_dark') : $r('app.media.ui_history_amber_light');
      case 'folder':
        return isDark ? $r('app.media.ui_folder_amber_dark') : $r('app.media.ui_folder_amber_light');
      case 'arrow':
        return isDark ? $r('app.media.ui_arrow_amber_dark') : $r('app.media.ui_arrow_amber_light');
      case 'paste':
        return isDark ? $r('app.media.ui_paste_amber_dark') : $r('app.media.ui_paste_amber_light');
      case 'search':
        return isDark ? $r('app.media.ui_search_amber_dark') : $r('app.media.ui_search_amber_light');
      case 'close':
        return isDark ? $r('app.media.ui_close_amber_dark') : $r('app.media.ui_close_amber_light');
      case 'shield':
        return isDark ? $r('app.media.ui_shield_amber_dark') : $r('app.media.ui_shield_amber_light');
      case 'video':
        return isDark ? $r('app.media.ui_video_amber_dark') : $r('app.media.ui_video_amber_light');
      case 'file':
        return isDark ? $r('app.media.ui_file_amber_dark') : $r('app.media.ui_file_amber_light');
      case 'archive':
        return isDark ? $r('app.media.ui_archive_amber_dark') : $r('app.media.ui_archive_amber_light');
      case 'image':
        return isDark ? $r('app.media.ui_image_amber_dark') : $r('app.media.ui_image_amber_light');
      case 'pause':
        return isDark ? $r('app.media.ui_pause_amber_dark') : $r('app.media.ui_pause_amber_light');
      case 'play':
        return isDark ? $r('app.media.ui_play_amber_dark') : $r('app.media.ui_play_amber_light');
      case 'trash':
        return isDark ? $r('app.media.ui_trash_amber_dark') : $r('app.media.ui_trash_amber_light');
      case 'check':
        return isDark ? $r('app.media.ui_check_amber_dark') : $r('app.media.ui_check_amber_light');
      case 'gear':
        return isDark ? $r('app.media.ui_gear_amber_dark') : $r('app.media.ui_gear_amber_light');
      case 'info':
        return isDark ? $r('app.media.ui_info_amber_dark') : $r('app.media.ui_info_amber_light');
      case 'spark':
        return isDark ? $r('app.media.ui_spark_amber_dark') : $r('app.media.ui_spark_amber_light');
      case 'leaf':
        return isDark ? $r('app.media.ui_leaf_amber_dark') : $r('app.media.ui_leaf_amber_light');
      case 'lock':
        return isDark ? $r('app.media.ui_lock_amber_dark') : $r('app.media.ui_lock_amber_light');
      case 'external':
        return isDark ? $r('app.media.ui_external_amber_dark') : $r('app.media.ui_external_amber_light');
      case 'spinner':
        return isDark ? $r('app.media.ui_spinner_amber_dark') : $r('app.media.ui_spinner_amber_light');
      case 'back':
        return isDark ? $r('app.media.ui_back_amber_dark') : $r('app.media.ui_back_amber_light');
      case 'copy':
        return isDark ? $r('app.media.ui_copy_amber_dark') : $r('app.media.ui_copy_amber_light');
      case 'edit':
        return isDark ? $r('app.media.ui_edit_amber_dark') : $r('app.media.ui_edit_amber_light');
      case 'folder_add':
        return isDark ? $r('app.media.ui_folder_add_amber_dark') : $r('app.media.ui_folder_add_amber_light');
      case 'waveform':
        return isDark ? $r('app.media.ui_waveform_amber_dark') : $r('app.media.ui_waveform_amber_light');
      case 'grid':
        return isDark ? $r('app.media.ui_grid_amber_dark') : $r('app.media.ui_grid_amber_light');
      case 'question':
        return isDark ? $r('app.media.ui_question_amber_dark') : $r('app.media.ui_question_amber_light');
      case 'refresh':
        return isDark ? $r('app.media.ui_refresh_amber_dark') : $r('app.media.ui_refresh_amber_light');
      case 'star':
        return isDark ? $r('app.media.ui_star_amber_dark') : $r('app.media.ui_star_amber_light');
      default:
        return isDark ? $r('app.media.ui_link_amber_dark') : $r('app.media.ui_link_amber_light');
    }
  }

  private static greenSource(name: string, isDark: boolean): Resource {
    switch (name) {
      case 'cloud':
        return isDark ? $r('app.media.ui_cloud_green_dark') : $r('app.media.ui_cloud_green_light');
      case 'link':
        return isDark ? $r('app.media.ui_link_green_dark') : $r('app.media.ui_link_green_light');
      case 'download':
        return isDark ? $r('app.media.ui_download_green_dark') : $r('app.media.ui_download_green_light');
      case 'person':
        return isDark ? $r('app.media.ui_person_green_dark') : $r('app.media.ui_person_green_light');
      case 'history':
        return isDark ? $r('app.media.ui_history_green_dark') : $r('app.media.ui_history_green_light');
      case 'folder':
        return isDark ? $r('app.media.ui_folder_green_dark') : $r('app.media.ui_folder_green_light');
      case 'arrow':
        return isDark ? $r('app.media.ui_arrow_green_dark') : $r('app.media.ui_arrow_green_light');
      case 'paste':
        return isDark ? $r('app.media.ui_paste_green_dark') : $r('app.media.ui_paste_green_light');
      case 'search':
        return isDark ? $r('app.media.ui_search_green_dark') : $r('app.media.ui_search_green_light');
      case 'close':
        return isDark ? $r('app.media.ui_close_green_dark') : $r('app.media.ui_close_green_light');
      case 'shield':
        return isDark ? $r('app.media.ui_shield_green_dark') : $r('app.media.ui_shield_green_light');
      case 'video':
        return isDark ? $r('app.media.ui_video_green_dark') : $r('app.media.ui_video_green_light');
      case 'file':
        return isDark ? $r('app.media.ui_file_green_dark') : $r('app.media.ui_file_green_light');
      case 'archive':
        return isDark ? $r('app.media.ui_archive_green_dark') : $r('app.media.ui_archive_green_light');
      case 'image':
        return isDark ? $r('app.media.ui_image_green_dark') : $r('app.media.ui_image_green_light');
      case 'pause':
        return isDark ? $r('app.media.ui_pause_green_dark') : $r('app.media.ui_pause_green_light');
      case 'play':
        return isDark ? $r('app.media.ui_play_green_dark') : $r('app.media.ui_play_green_light');
      case 'trash':
        return isDark ? $r('app.media.ui_trash_green_dark') : $r('app.media.ui_trash_green_light');
      case 'check':
        return isDark ? $r('app.media.ui_check_green_dark') : $r('app.media.ui_check_green_light');
      case 'gear':
        return isDark ? $r('app.media.ui_gear_green_dark') : $r('app.media.ui_gear_green_light');
      case 'info':
        return isDark ? $r('app.media.ui_info_green_dark') : $r('app.media.ui_info_green_light');
      case 'spark':
        return isDark ? $r('app.media.ui_spark_green_dark') : $r('app.media.ui_spark_green_light');
      case 'leaf':
        return isDark ? $r('app.media.ui_leaf_green_dark') : $r('app.media.ui_leaf_green_light');
      case 'lock':
        return isDark ? $r('app.media.ui_lock_green_dark') : $r('app.media.ui_lock_green_light');
      case 'external':
        return isDark ? $r('app.media.ui_external_green_dark') : $r('app.media.ui_external_green_light');
      case 'spinner':
        return isDark ? $r('app.media.ui_spinner_green_dark') : $r('app.media.ui_spinner_green_light');
      case 'back':
        return isDark ? $r('app.media.ui_back_green_dark') : $r('app.media.ui_back_green_light');
      case 'copy':
        return isDark ? $r('app.media.ui_copy_green_dark') : $r('app.media.ui_copy_green_light');
      case 'edit':
        return isDark ? $r('app.media.ui_edit_green_dark') : $r('app.media.ui_edit_green_light');
      case 'folder_add':
        return isDark ? $r('app.media.ui_folder_add_green_dark') : $r('app.media.ui_folder_add_green_light');
      case 'waveform':
        return isDark ? $r('app.media.ui_waveform_green_dark') : $r('app.media.ui_waveform_green_light');
      case 'grid':
        return isDark ? $r('app.media.ui_grid_green_dark') : $r('app.media.ui_grid_green_light');
      case 'question':
        return isDark ? $r('app.media.ui_question_green_dark') : $r('app.media.ui_question_green_light');
      case 'refresh':
        return isDark ? $r('app.media.ui_refresh_green_dark') : $r('app.media.ui_refresh_green_light');
      case 'star':
        return isDark ? $r('app.media.ui_star_green_dark') : $r('app.media.ui_star_green_light');
      default:
        return isDark ? $r('app.media.ui_link_green_dark') : $r('app.media.ui_link_green_light');
    }
  }

  private static purpleSource(name: string, isDark: boolean): Resource {
    switch (name) {
      case 'cloud':
        return isDark ? $r('app.media.ui_cloud_purple_dark') : $r('app.media.ui_cloud_purple_light');
      case 'link':
        return isDark ? $r('app.media.ui_link_purple_dark') : $r('app.media.ui_link_purple_light');
      case 'download':
        return isDark ? $r('app.media.ui_download_purple_dark') : $r('app.media.ui_download_purple_light');
      case 'person':
        return isDark ? $r('app.media.ui_person_purple_dark') : $r('app.media.ui_person_purple_light');
      case 'history':
        return isDark ? $r('app.media.ui_history_purple_dark') : $r('app.media.ui_history_purple_light');
      case 'folder':
        return isDark ? $r('app.media.ui_folder_purple_dark') : $r('app.media.ui_folder_purple_light');
      case 'arrow':
        return isDark ? $r('app.media.ui_arrow_purple_dark') : $r('app.media.ui_arrow_purple_light');
      case 'paste':
        return isDark ? $r('app.media.ui_paste_purple_dark') : $r('app.media.ui_paste_purple_light');
      case 'search':
        return isDark ? $r('app.media.ui_search_purple_dark') : $r('app.media.ui_search_purple_light');
      case 'close':
        return isDark ? $r('app.media.ui_close_purple_dark') : $r('app.media.ui_close_purple_light');
      case 'shield':
        return isDark ? $r('app.media.ui_shield_purple_dark') : $r('app.media.ui_shield_purple_light');
      case 'video':
        return isDark ? $r('app.media.ui_video_purple_dark') : $r('app.media.ui_video_purple_light');
      case 'file':
        return isDark ? $r('app.media.ui_file_purple_dark') : $r('app.media.ui_file_purple_light');
      case 'archive':
        return isDark ? $r('app.media.ui_archive_purple_dark') : $r('app.media.ui_archive_purple_light');
      case 'image':
        return isDark ? $r('app.media.ui_image_purple_dark') : $r('app.media.ui_image_purple_light');
      case 'pause':
        return isDark ? $r('app.media.ui_pause_purple_dark') : $r('app.media.ui_pause_purple_light');
      case 'play':
        return isDark ? $r('app.media.ui_play_purple_dark') : $r('app.media.ui_play_purple_light');
      case 'trash':
        return isDark ? $r('app.media.ui_trash_purple_dark') : $r('app.media.ui_trash_purple_light');
      case 'check':
        return isDark ? $r('app.media.ui_check_purple_dark') : $r('app.media.ui_check_purple_light');
      case 'gear':
        return isDark ? $r('app.media.ui_gear_purple_dark') : $r('app.media.ui_gear_purple_light');
      case 'info':
        return isDark ? $r('app.media.ui_info_purple_dark') : $r('app.media.ui_info_purple_light');
      case 'spark':
        return isDark ? $r('app.media.ui_spark_purple_dark') : $r('app.media.ui_spark_purple_light');
      case 'leaf':
        return isDark ? $r('app.media.ui_leaf_purple_dark') : $r('app.media.ui_leaf_purple_light');
      case 'lock':
        return isDark ? $r('app.media.ui_lock_purple_dark') : $r('app.media.ui_lock_purple_light');
      case 'external':
        return isDark ? $r('app.media.ui_external_purple_dark') : $r('app.media.ui_external_purple_light');
      case 'spinner':
        return isDark ? $r('app.media.ui_spinner_purple_dark') : $r('app.media.ui_spinner_purple_light');
      case 'back':
        return isDark ? $r('app.media.ui_back_purple_dark') : $r('app.media.ui_back_purple_light');
      case 'copy':
        return isDark ? $r('app.media.ui_copy_purple_dark') : $r('app.media.ui_copy_purple_light');
      case 'edit':
        return isDark ? $r('app.media.ui_edit_purple_dark') : $r('app.media.ui_edit_purple_light');
      case 'folder_add':
        return isDark ? $r('app.media.ui_folder_add_purple_dark') : $r('app.media.ui_folder_add_purple_light');
      case 'waveform':
        return isDark ? $r('app.media.ui_waveform_purple_dark') : $r('app.media.ui_waveform_purple_light');
      case 'grid':
        return isDark ? $r('app.media.ui_grid_purple_dark') : $r('app.media.ui_grid_purple_light');
      case 'question':
        return isDark ? $r('app.media.ui_question_purple_dark') : $r('app.media.ui_question_purple_light');
      case 'refresh':
        return isDark ? $r('app.media.ui_refresh_purple_dark') : $r('app.media.ui_refresh_purple_light');
      case 'star':
        return isDark ? $r('app.media.ui_star_purple_dark') : $r('app.media.ui_star_purple_light');
      default:
        return isDark ? $r('app.media.ui_link_purple_dark') : $r('app.media.ui_link_purple_light');
    }
  }

  private static dangerSource(name: string, isDark: boolean): Resource {
    switch (name) {
      case 'cloud':
        return isDark ? $r('app.media.ui_cloud_danger_dark') : $r('app.media.ui_cloud_danger_light');
      case 'link':
        return isDark ? $r('app.media.ui_link_danger_dark') : $r('app.media.ui_link_danger_light');
      case 'download':
        return isDark ? $r('app.media.ui_download_danger_dark') : $r('app.media.ui_download_danger_light');
      case 'person':
        return isDark ? $r('app.media.ui_person_danger_dark') : $r('app.media.ui_person_danger_light');
      case 'history':
        return isDark ? $r('app.media.ui_history_danger_dark') : $r('app.media.ui_history_danger_light');
      case 'folder':
        return isDark ? $r('app.media.ui_folder_danger_dark') : $r('app.media.ui_folder_danger_light');
      case 'arrow':
        return isDark ? $r('app.media.ui_arrow_danger_dark') : $r('app.media.ui_arrow_danger_light');
      case 'paste':
        return isDark ? $r('app.media.ui_paste_danger_dark') : $r('app.media.ui_paste_danger_light');
      case 'search':
        return isDark ? $r('app.media.ui_search_danger_dark') : $r('app.media.ui_search_danger_light');
      case 'close':
        return isDark ? $r('app.media.ui_close_danger_dark') : $r('app.media.ui_close_danger_light');
      case 'shield':
        return isDark ? $r('app.media.ui_shield_danger_dark') : $r('app.media.ui_shield_danger_light');
      case 'video':
        return isDark ? $r('app.media.ui_video_danger_dark') : $r('app.media.ui_video_danger_light');
      case 'file':
        return isDark ? $r('app.media.ui_file_danger_dark') : $r('app.media.ui_file_danger_light');
      case 'archive':
        return isDark ? $r('app.media.ui_archive_danger_dark') : $r('app.media.ui_archive_danger_light');
      case 'image':
        return isDark ? $r('app.media.ui_image_danger_dark') : $r('app.media.ui_image_danger_light');
      case 'pause':
        return isDark ? $r('app.media.ui_pause_danger_dark') : $r('app.media.ui_pause_danger_light');
      case 'play':
        return isDark ? $r('app.media.ui_play_danger_dark') : $r('app.media.ui_play_danger_light');
      case 'trash':
        return isDark ? $r('app.media.ui_trash_danger_dark') : $r('app.media.ui_trash_danger_light');
      case 'check':
        return isDark ? $r('app.media.ui_check_danger_dark') : $r('app.media.ui_check_danger_light');
      case 'gear':
        return isDark ? $r('app.media.ui_gear_danger_dark') : $r('app.media.ui_gear_danger_light');
      case 'info':
        return isDark ? $r('app.media.ui_info_danger_dark') : $r('app.media.ui_info_danger_light');
      case 'spark':
        return isDark ? $r('app.media.ui_spark_danger_dark') : $r('app.media.ui_spark_danger_light');
      case 'leaf':
        return isDark ? $r('app.media.ui_leaf_danger_dark') : $r('app.media.ui_leaf_danger_light');
      case 'lock':
        return isDark ? $r('app.media.ui_lock_danger_dark') : $r('app.media.ui_lock_danger_light');
      case 'external':
        return isDark ? $r('app.media.ui_external_danger_dark') : $r('app.media.ui_external_danger_light');
      case 'spinner':
        return isDark ? $r('app.media.ui_spinner_danger_dark') : $r('app.media.ui_spinner_danger_light');
      case 'back':
        return isDark ? $r('app.media.ui_back_danger_dark') : $r('app.media.ui_back_danger_light');
      case 'copy':
        return isDark ? $r('app.media.ui_copy_danger_dark') : $r('app.media.ui_copy_danger_light');
      case 'edit':
        return isDark ? $r('app.media.ui_edit_danger_dark') : $r('app.media.ui_edit_danger_light');
      case 'folder_add':
        return isDark ? $r('app.media.ui_folder_add_danger_dark') : $r('app.media.ui_folder_add_danger_light');
      case 'waveform':
        return isDark ? $r('app.media.ui_waveform_danger_dark') : $r('app.media.ui_waveform_danger_light');
      case 'grid':
        return isDark ? $r('app.media.ui_grid_danger_dark') : $r('app.media.ui_grid_danger_light');
      case 'question':
        return isDark ? $r('app.media.ui_question_danger_dark') : $r('app.media.ui_question_danger_light');
      case 'refresh':
        return isDark ? $r('app.media.ui_refresh_danger_dark') : $r('app.media.ui_refresh_danger_light');
      case 'star':
        return isDark ? $r('app.media.ui_star_danger_dark') : $r('app.media.ui_star_danger_light');
      default:
        return isDark ? $r('app.media.ui_link_danger_dark') : $r('app.media.ui_link_danger_light');
    }
  }

  private static whiteSource(name: string): Resource {
    switch (name) {
      case 'cloud':
        return $r('app.media.ui_cloud_white');
      case 'link':
        return $r('app.media.ui_link_white');
      case 'download':
        return $r('app.media.ui_download_white');
      case 'person':
        return $r('app.media.ui_person_white');
      case 'history':
        return $r('app.media.ui_history_white');
      case 'folder':
        return $r('app.media.ui_folder_white');
      case 'arrow':
        return $r('app.media.ui_arrow_white');
      case 'paste':
        return $r('app.media.ui_paste_white');
      case 'search':
        return $r('app.media.ui_search_white');
      case 'close':
        return $r('app.media.ui_close_white');
      case 'shield':
        return $r('app.media.ui_shield_white');
      case 'video':
        return $r('app.media.ui_video_white');
      case 'file':
        return $r('app.media.ui_file_white');
      case 'archive':
        return $r('app.media.ui_archive_white');
      case 'image':
        return $r('app.media.ui_image_white');
      case 'pause':
        return $r('app.media.ui_pause_white');
      case 'play':
        return $r('app.media.ui_play_white');
      case 'trash':
        return $r('app.media.ui_trash_white');
      case 'check':
        return $r('app.media.ui_check_white');
      case 'gear':
        return $r('app.media.ui_gear_white');
      case 'info':
        return $r('app.media.ui_info_white');
      case 'spark':
        return $r('app.media.ui_spark_white');
      case 'leaf':
        return $r('app.media.ui_leaf_white');
      case 'lock':
        return $r('app.media.ui_lock_white');
      case 'external':
        return $r('app.media.ui_external_white');
      case 'spinner':
        return $r('app.media.ui_spinner_white');
      case 'back':
        return $r('app.media.ui_back_white');
      case 'copy':
        return $r('app.media.ui_copy_white');
      case 'edit':
        return $r('app.media.ui_edit_white');
      case 'folder_add':
        return $r('app.media.ui_folder_add_white');
      case 'waveform':
        return $r('app.media.ui_waveform_white');
      case 'grid':
        return $r('app.media.ui_grid_white');
      case 'question':
        return $r('app.media.ui_question_white');
      case 'refresh':
        return $r('app.media.ui_refresh_white');
      case 'star':
        return $r('app.media.ui_star_white');
      default:
        return $r('app.media.ui_link_white');
    }
  }
}

@Component
export struct LineIcon {
  @Prop name: string = 'link';
  @Prop iconSize: number = 20;
  @Prop tone: string = 'muted';
  @StorageProp('isDarkMode') isDark: boolean = false;

  private source(): Resource {
    return LineIconSource.source(this.name, this.tone, this.isDark);
  }

  build() {
    Image(this.source())
      .width(this.iconSize)
      .height(this.iconSize)
      .hitTestBehavior(HitTestMode.None)
  }
}

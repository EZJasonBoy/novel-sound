import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/home_cell.dart';
import '../models/media_item.dart';
import 'drama_feature_preferences.dart';

/// Only changes presentation on the home page. Source caches and the global
/// drama preference remain intact when returning to the full home page.
class NovelHomePreferences {
  static const _key = 'novel_only_home';
  static final enabled = ValueNotifier(false);

  static void load(SharedPreferences prefs) {
    enabled.value = prefs.get(_key) == true;
  }

  static Future<void> setEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool(_key, value)) {
      throw StateError('Could not save home preference');
    }
    enabled.value = value;
  }

  static bool allowsTab(String label) => enabled.value
      ? label == '推荐' || label == '小说'
      : DramaFeaturePreferences.allowsLabel(label);

  static bool otherMedia(String label) =>
      DramaFeaturePreferences.isDramaLabel(label) ||
      const {
        '漫画',
        '短篇',
        '短故事',
        '短篇小说',
        '听书',
        '有声书',
        '有声小说',
        '音频',
      }.contains(label.trim());

  static bool isNovel(MediaItem item) =>
      item.kind == 'book' &&
      !item.fromDramaCell &&
      !otherMedia(item.badge) &&
      !item.categories.any(otherMedia);

  /// Some sources flatten cards from media-specific blocks into the main feed
  /// without assigning a kind. Preserve the original block context when filtering.
  static List<MediaItem> novels(
    Iterable<MediaItem> items,
    Iterable<HomeCell> cells,
  ) {
    final hidden = <(String, String)>{};
    final books = <(String, String), MediaItem>{};
    void visit(HomeCell cell, bool excluded) {
      final skip = excluded || otherMedia(cell.name);
      for (final item in cell.items) {
        if (!isNovel(item)) continue;
        final key = (item.source, item.id);
        if (skip) {
          hidden.add(key);
        } else {
          books.putIfAbsent(key, () => item);
        }
      }
      for (final child in cell.children) {
        visit(child, skip);
      }
    }

    for (final cell in cells) {
      visit(cell, false);
    }
    for (final item in items) {
      final key = (item.source, item.id);
      if (!hidden.contains(key) && isNovel(item)) {
        books.putIfAbsent(key, () => item);
      }
    }
    return books.values.toList(growable: false);
  }
}

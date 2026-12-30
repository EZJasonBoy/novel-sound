import 'package:material_ui/material_ui.dart';

import '../models/legado_book_source.dart';
import '../services/legado_source_probe.dart';

enum LegadoCheckMode {
  quick('快速检测', '仅搜索已启用的书源'),
  standard('标准检测', '搜索、详情和目录'),
  deep('深度检测', '搜索、发现、详情、目录和正文'),
  custom('按设置校验', '使用已保存的校验步骤');

  const LegadoCheckMode(this.label, this.description);
  final String label;
  final String description;

  LegadoCheckOptions options(LegadoCheckOptions saved) => switch (this) {
    quick => LegadoCheckOptions.quick.copyWith(keyword: saved.keyword),
    standard => LegadoCheckOptions.standard.copyWith(
      keyword: saved.keyword,
      markGroups: saved.markGroups,
    ),
    deep => LegadoCheckOptions.deep.copyWith(
      keyword: saved.keyword,
      markGroups: saved.markGroups,
    ),
    custom => saved,
  };

  bool accepts(LegadoBookSource source) => switch (this) {
    quick => source.canSearchNovels,
    standard => source.isTextSource && source.supportsSearch,
    deep || custom => source.isTextSource,
  };
}

Future<LegadoCheckMode?> showLegadoCheckModes(
  BuildContext context,
  List<LegadoBookSource> sources,
  LegadoCheckOptions saved,
) {
  final counts = {
    for (final mode in LegadoCheckMode.values)
      mode: sources.where(mode.accepts).length,
  };
  return showModalBottomSheet<LegadoCheckMode>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      top: false,
      child: ListView(
        shrinkWrap: true,
        children: [
          ListTile(
            title: Text('书源检测', style: Theme.of(ctx).textTheme.titleLarge),
            subtitle: Text('当前范围 ${sources.length} 个书源，同一主机最多同时检测 2 个'),
          ),
          for (final mode in LegadoCheckMode.values)
            Builder(
              builder: (context) {
                final options = mode.options(saved);
                return ListTile(
                  title: Text(mode.label),
                  subtitle: Text(
                    '${mode.description} · ${counts[mode]} 个\n'
                    '并发 ${options.concurrency} · 单源超时 ${options.timeout.inSeconds} 秒',
                  ),
                  isThreeLine: true,
                  enabled: counts[mode]! > 0,
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.pop(ctx, mode),
                );
              },
            ),
        ],
      ),
    ),
  );
}

enum LegadoProcessAction {
  all('全部书源'),
  passed('检测通过'),
  failed('规则失效'),
  network('网络或站点异常'),
  verification('需要登录或验证'),
  missed('搜索未命中'),
  disabled('已禁用'),
  unchecked('暂无检测记录'),
  disable('禁用失效书源'),
  remove('复检并删除失效书源'),
  duplicates('删除重复书源');

  const LegadoProcessAction(this.label);
  final String label;
}

/// The sheet holds a fixed snapshot. The caller verifies it again before
/// selecting or writing, even if a source is re-imported under the same URL.
Future<LegadoProcessAction?> showLegadoSourceActions(
  BuildContext context, {
  required Map<LegadoProcessAction, List<LegadoBookSource>> groups,
  required bool batch,
}) => showModalBottomSheet<LegadoProcessAction>(
  context: context,
  showDragHandle: true,
  useSafeArea: true,
  isScrollControlled: true,
  builder: (ctx) {
    final theme = Theme.of(ctx);
    final count = groups[LegadoProcessAction.all]!.length;
    Widget action(LegadoProcessAction action, IconData icon, String hint) {
      final size = groups[action]!.length;
      final destructive = action != LegadoProcessAction.disable;
      return ListTile(
        enabled: size > 0,
        textColor: destructive && size > 0 ? theme.colorScheme.error : null,
        leading: Icon(icon),
        title: Text(action.label),
        subtitle: Text(hint),
        trailing: Text('$size'),
        onTap: () => Navigator.pop(ctx, action),
      );
    }

    return SafeArea(
      top: false,
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 12),
        children: [
          ListTile(
            title: Text('书源处理', style: theme.textTheme.titleLarge),
            subtitle: Text(
              '${batch ? "本次已检测" : "当前列表"} $count 个，按状态选择后可批量编辑或导出。',
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(
              spacing: 8,
              children: [
                for (final entry in groups.entries)
                  if (entry.key.index < LegadoProcessAction.disable.index)
                    ActionChip(
                      label: Text('${entry.key.label} ${entry.value.length}'),
                      onPressed: entry.value.isEmpty
                          ? null
                          : () => Navigator.pop(ctx, entry.key),
                    ),
              ],
            ),
          ),
          const Divider(),
          action(LegadoProcessAction.disable, Icons.block, '仅禁用已启用且规则失效的来源'),
          action(
            LegadoProcessAction.remove,
            Icons.playlist_remove,
            '深度复检，仅列出仍然失效的规则，勾选确认后删除',
          ),
          if (!batch)
            action(
              LegadoProcessAction.duplicates,
              Icons.file_copy_outlined,
              '保留原件，仅列出同址且规则相同的副本',
            ),
        ],
      ),
    );
  },
);

/// Let the user review every candidate without building a row per source.
Future<List<LegadoBookSource>?> reviewLegadoRemoval(
  BuildContext context, {
  required String title,
  required List<LegadoBookSource> sources,
  required String Function(LegadoBookSource) description,
  required Future<void> Function(List<LegadoBookSource>) export,
}) {
  final selected = sources.toSet();
  var exporting = false;
  return showModalBottomSheet<List<LegadoBookSource>>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) => SafeArea(
        top: false,
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: ListTile(
                title: Text(title, style: Theme.of(ctx).textTheme.titleLarge),
                subtitle: const Text('将清除所选书源和独立登录态。书架记录会保留，联网阅读需重新导入。'),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('已选 ${selected.length} / ${sources.length}'),
                    TextButton(
                      onPressed: exporting
                          ? null
                          : () => update(() {
                              if (selected.length == sources.length) {
                                selected.clear();
                              } else {
                                selected.addAll(sources);
                              }
                            }),
                      child: Text(
                        selected.length == sources.length ? '清空' : '全选',
                      ),
                    ),
                    TextButton(
                      onPressed: exporting || selected.isEmpty
                          ? null
                          : () async {
                              update(() => exporting = true);
                              try {
                                await export(selected.toList());
                              } finally {
                                if (ctx.mounted) {
                                  update(() => exporting = false);
                                }
                              }
                            },
                      child: const Text('导出所选'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: Theme.of(ctx).colorScheme.error,
                        foregroundColor: Theme.of(ctx).colorScheme.onError,
                      ),
                      onPressed: exporting || selected.isEmpty
                          ? null
                          : () => Navigator.pop(ctx, selected.toList()),
                      child: const Text('确认删除'),
                    ),
                  ],
                ),
              ),
            ),
            const SliverToBoxAdapter(child: Divider()),
            SliverList.builder(
              itemCount: sources.length,
              itemBuilder: (ctx, index) {
                final source = sources[index];
                return CheckboxListTile(
                  title: Text(source.bookSourceName),
                  subtitle: Text(description(source)),
                  value: selected.contains(source),
                  onChanged: exporting
                      ? null
                      : (v) => update(() {
                          if (v == true) {
                            selected.add(source);
                          } else {
                            selected.remove(source);
                          }
                        }),
                );
              },
            ),
          ],
        ),
      ),
    ),
  );
}

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/legado_book_source.dart';

enum LegadoCheckFilter {
  passed('通过'),
  failed('规则失效'),
  network('网络异常'),
  verification('需验证'),
  missed('未命中'),
  skipped('已跳过'),
  running('检测中'),
  pending('待检测');

  const LegadoCheckFilter(this.label);

  final String label;

  bool matches(LegadoSourceCheckResult? result, bool running) => switch (this) {
    LegadoCheckFilter.running => running,
    LegadoCheckFilter.pending => result == null && !running,
    _ => result != null && _filterForResult(result) == this,
  };
}

LegadoCheckFilter _filterForResult(LegadoSourceCheckResult result) =>
    result.searchMissed
    ? LegadoCheckFilter.missed
    : result.ok
    ? LegadoCheckFilter.passed
    : switch (result.issue) {
        LegadoCheckIssue.rule => LegadoCheckFilter.failed,
        LegadoCheckIssue.network => LegadoCheckFilter.network,
        LegadoCheckIssue.verification => LegadoCheckFilter.verification,
        _ => LegadoCheckFilter.skipped,
      };

/// A compact summary for the manager's existing sliver list and progress bar.
/// The elapsed clock rebuilds independently from source statistics.
class LegadoCheckProgress extends StatelessWidget {
  const LegadoCheckProgress({
    super.key,
    required this.total,
    required this.completed,
    required this.running,
    required this.concurrency,
    required this.paused,
    required this.startedAt,
    required this.results,
    required this.onTogglePause,
    required this.onStop,
    required this.onFilter,
    this.filter,
  });

  final int total;
  final int completed;
  final int running;
  final int concurrency;
  final bool paused;
  final DateTime startedAt;
  final Map<LegadoBookSource, LegadoSourceCheckResult> results;
  final VoidCallback onTogglePause;
  final VoidCallback onStop;
  final ValueChanged<LegadoCheckFilter?> onFilter;
  final LegadoCheckFilter? filter;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final count = math.max(0, total);
    final done = completed.clamp(0, count);
    final active = running.clamp(0, count - done);
    final counts = <LegadoCheckFilter, int>{
      for (final value in LegadoCheckFilter.values) value: 0,
      LegadoCheckFilter.running: active,
      LegadoCheckFilter.pending: count - done - active,
    };
    // One pass per parent update, independent of the number of chip types.
    for (final result in results.values) {
      final kind = _filterForResult(result);
      counts[kind] = counts[kind]! + 1;
    }
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  paused ? '已暂停派发' : '正在检测',
                  style: theme.textTheme.titleSmall,
                ),
                Text('已完成 $done/$count'),
                Text('检测中 $active · 并发上限 ${math.max(1, concurrency)}'),
                _CheckElapsed(startedAt: startedAt),
              ],
            ),
            if (paused) ...[
              const SizedBox(height: 4),
              Text('已暂停新任务，检测中的任务继续完成。', style: theme.textTheme.bodySmall),
            ],
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                TextButton.icon(
                  key: const Key('legado-check-toggle-pause'),
                  onPressed: onTogglePause,
                  icon: Icon(paused ? Icons.play_arrow : Icons.pause, size: 18),
                  label: Text(paused ? '继续检测' : '暂停检测'),
                ),
                TextButton.icon(
                  key: const Key('legado-check-stop'),
                  onPressed: onStop,
                  icon: const Icon(Icons.stop_circle_outlined, size: 18),
                  label: const Text('停止检测'),
                ),
              ],
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  FilterChip(
                    key: const Key('legado-check-filter-all'),
                    label: Text('全部 $count'),
                    selected: filter == null,
                    onSelected: (_) => onFilter(null),
                  ),
                  for (final value in LegadoCheckFilter.values) ...[
                    const SizedBox(width: 6),
                    FilterChip(
                      key: ValueKey('legado-check-filter-${value.name}'),
                      label: Text('${value.label} ${counts[value]}'),
                      selected: filter == value,
                      onSelected: (selected) =>
                          onFilter(selected ? value : null),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CheckElapsed extends StatefulWidget {
  const _CheckElapsed({required this.startedAt});

  final DateTime startedAt;

  @override
  State<_CheckElapsed> createState() => _CheckElapsedState();
}

class _CheckElapsedState extends State<_CheckElapsed> {
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seconds = math.max(
      0,
      DateTime.now().difference(widget.startedAt).inSeconds,
    );
    final part = (seconds % 60).toString().padLeft(2, '0');
    final elapsed = seconds >= 3600
        ? '${seconds ~/ 3600}小时${(seconds ~/ 60) % 60}分$part秒'
        : seconds >= 60
        ? '${seconds ~/ 60}分$part秒'
        : '$seconds秒';
    return Text('耗时 $elapsed');
  }
}

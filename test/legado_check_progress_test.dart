import 'dart:collection';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/widgets/legado_check_progress.dart';

LegadoBookSource _source(int id) => LegadoBookSource(
  bookSourceName: '书库$id',
  bookSourceUrl: 'https://source$id.example.test',
);

LegadoSourceCheckResult _result(
  int id, {
  bool ok = false,
  LegadoCheckIssue? issue,
  int? hits,
}) => LegadoSourceCheckResult(
  sourceUrl: _source(id).sourceId,
  ok: ok,
  elapsedMs: 20,
  issue: issue,
  searchHitCount: hits,
);

class _CountingResults
    extends MapBase<LegadoBookSource, LegadoSourceCheckResult> {
  final _data = <LegadoBookSource, LegadoSourceCheckResult>{};
  int reads = 0;

  @override
  LegadoSourceCheckResult? operator [](Object? key) => _data[key];
  @override
  void operator []=(LegadoBookSource key, LegadoSourceCheckResult value) =>
      _data[key] = value;
  @override
  void clear() => _data.clear();
  @override
  Iterable<LegadoBookSource> get keys => _data.keys;
  @override
  LegadoSourceCheckResult? remove(Object? key) => _data.remove(key);
  @override
  Iterable<LegadoSourceCheckResult> get values {
    ++reads;
    return _data.values;
  }
}

class _UnclassifiedResult extends LegadoSourceCheckResult {
  const _UnclassifiedResult()
    : super(sourceUrl: 'unknown', ok: false, elapsedMs: 20);

  @override
  LegadoCheckIssue? get issue => null;
}

void main() {
  test('筛选区分未命中、规则失效、网络、验证、已跳过、检测中和待检测', () {
    expect(
      LegadoCheckFilter.passed.matches(_result(1, ok: true), false),
      isTrue,
    );
    expect(
      LegadoCheckFilter.missed.matches(_result(2, hits: 0), false),
      isTrue,
    );
    expect(
      LegadoCheckFilter.failed.matches(_result(2, hits: 0), false),
      isFalse,
    );
    expect(LegadoCheckFilter.failed.matches(_result(3), false), isTrue);
    expect(
      LegadoCheckFilter.network.matches(
        _result(4, issue: LegadoCheckIssue.network),
        false,
      ),
      isTrue,
    );
    expect(
      LegadoCheckFilter.failed.matches(
        _result(4, issue: LegadoCheckIssue.network),
        false,
      ),
      isFalse,
    );
    expect(
      LegadoCheckFilter.verification.matches(
        _result(5, issue: LegadoCheckIssue.verification),
        false,
      ),
      isTrue,
    );
    expect(LegadoCheckFilter.running.matches(null, true), isTrue);
    expect(LegadoCheckFilter.pending.matches(null, true), isFalse);
    expect(LegadoCheckFilter.pending.matches(null, false), isTrue);
    for (final issue in [
      LegadoCheckIssue.cancelled,
      LegadoCheckIssue.unsupported,
    ]) {
      expect(
        LegadoCheckFilter.failed.matches(_result(6, issue: issue), false),
        isFalse,
      );
      expect(
        LegadoCheckFilter.pending.matches(_result(6, issue: issue), false),
        isFalse,
      );
      expect(
        LegadoCheckFilter.skipped.matches(_result(6, issue: issue), false),
        isTrue,
      );
    }
    expect(
      LegadoCheckFilter.skipped.matches(const _UnclassifiedResult(), false),
      isTrue,
    );
    expect(LegadoCheckFilter.skipped.matches(null, false), isFalse);
    for (final result in [
      _result(1, ok: true),
      _result(2, hits: 0),
      _result(3),
      _result(4, issue: LegadoCheckIssue.network),
      _result(5, issue: LegadoCheckIssue.verification),
      _result(6, issue: LegadoCheckIssue.cancelled),
      _result(7, issue: LegadoCheckIssue.unsupported),
      const _UnclassifiedResult(),
    ]) {
      expect(
        LegadoCheckFilter.values.where(
          (filter) => filter.matches(result, false),
        ),
        hasLength(1),
      );
    }
  });

  testWidgets('实时分类计数准确，选择与清除筛选回调独立于暂停停止', (tester) async {
    final results = {
      _source(1): _result(1, ok: true),
      _source(2): _result(2),
      _source(3): _result(3, issue: LegadoCheckIssue.network),
      _source(4): _result(4, issue: LegadoCheckIssue.verification),
      _source(5): _result(5, hits: 0),
      _source(6): _result(6, issue: LegadoCheckIssue.unsupported),
      _source(7): _result(7, issue: LegadoCheckIssue.cancelled),
      _source(8): const _UnclassifiedResult(),
    };
    final filters = <LegadoCheckFilter?>[];
    var pause = 0, stop = 0;
    final startedAt = DateTime.now().subtract(const Duration(seconds: 65));
    Widget page({bool paused = false, LegadoCheckFilter? filter}) =>
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: LegadoCheckProgress(
                    total: 12,
                    completed: 8,
                    running: 2,
                    concurrency: 3,
                    paused: paused,
                    startedAt: startedAt,
                    results: results,
                    onTogglePause: () => pause++,
                    onStop: () => stop++,
                    onFilter: filters.add,
                    filter: filter,
                  ),
                ),
              ],
            ),
          ),
        );
    await tester.pumpWidget(page());
    expect(find.text('已完成 8/12'), findsOneWidget);
    expect(find.text('检测中 2 · 并发上限 3'), findsOneWidget);
    expect(find.textContaining('耗时 1分'), findsOneWidget);
    for (final label in [
      '通过 1',
      '规则失效 1',
      '网络异常 1',
      '需验证 1',
      '未命中 1',
      '已跳过 3',
      '检测中 2',
      '待检测 2',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    final failed = find.byKey(const ValueKey('legado-check-filter-failed'));
    await tester.ensureVisible(failed);
    await tester.tap(failed);
    expect(filters, [LegadoCheckFilter.failed]);
    await tester.pumpWidget(page(filter: LegadoCheckFilter.failed));
    await tester.ensureVisible(failed);
    await tester.tap(failed);
    expect(filters, [LegadoCheckFilter.failed, null]);
    final skipped = find.byKey(const ValueKey('legado-check-filter-skipped'));
    await tester.ensureVisible(skipped);
    await tester.tap(skipped);
    expect(filters, [
      LegadoCheckFilter.failed,
      null,
      LegadoCheckFilter.skipped,
    ]);
    await tester.tap(find.text('暂停检测'));
    expect(pause, 1);
    await tester.pumpWidget(page(paused: true));
    expect(find.text('已暂停新任务，检测中的任务继续完成。'), findsOneWidget);
    expect(find.text('检测中 2 · 并发上限 3'), findsOneWidget);
    await tester.tap(find.text('继续检测'));
    await tester.tap(find.text('停止检测'));
    expect(pause, 2);
    expect(stop, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final brightness in Brightness.values) {
    testWidgets('320 窄屏双倍字号 $brightness 保持紧凑且可操作', (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(320, 740);
      addTearDown(tester.view.reset);
      var stopped = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: brightness),
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(2)),
              child: Directionality(
                textDirection: brightness == Brightness.dark
                    ? TextDirection.rtl
                    : TextDirection.ltr,
                child: Scaffold(
                  body: CustomScrollView(
                    slivers: [
                      SliverToBoxAdapter(
                        child: LegadoCheckProgress(
                          total: 4000,
                          completed: 2500,
                          running: 6,
                          concurrency: 6,
                          paused: true,
                          startedAt: DateTime.now(),
                          results: const {},
                          onTogglePause: () {},
                          onStop: () => stopped = true,
                          onFilter: (_) {},
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byType(LegadoCheckProgress)).height,
        lessThan(600),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('停止检测'));
      expect(stopped, isTrue);
      final pending = find.byKey(const ValueKey('legado-check-filter-pending'));
      await tester.ensureVisible(pending);
      expect(pending.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('四千结果每次只统计一遍，耗时刷新不重扫且同一映射更新可见', (tester) async {
    final results = _CountingResults();
    for (var index = 0; index < 4000; index++) {
      results[_source(index)] = _result(index, ok: true);
    }
    final startedAt = DateTime.now();
    Widget page() => MaterialApp(
      home: Scaffold(
        body: LegadoCheckProgress(
          total: 4001,
          completed: results.length,
          running: 0,
          concurrency: 6,
          paused: false,
          startedAt: startedAt,
          results: results,
          onTogglePause: () {},
          onStop: () {},
          onFilter: (_) {},
        ),
      ),
    );
    await tester.pumpWidget(page());
    expect(results.reads, 1);
    expect(find.text('通过 4000'), findsOneWidget);
    expect(find.byType(FilterChip), findsNWidgets(9));
    await tester.pump(const Duration(seconds: 2));
    expect(results.reads, 1);
    results[_source(4000)] = _result(4000);
    await tester.pumpWidget(page());
    expect(results.reads, 2);
    expect(find.text('规则失效 1'), findsOneWidget);
    expect(find.text('待检测 0'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

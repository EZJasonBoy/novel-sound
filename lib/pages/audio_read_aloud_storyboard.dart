import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/chapter_text_formatter.dart';
import '../services/imported_book_store.dart';

import '../services/ai_reading/ai_client.dart' show AiNetworkException;
import '../services/narration_roles.dart';
import '../services/read_aloud_storyboard.dart';
import '../services/reader_ai_features.dart';
import '../services/system_tts.dart';
import '../widgets/home/home_design.dart';
import '../widgets/wenku/wenku_overlay.dart' show confirmArchiveAction;
import 'audio_read_aloud_background.dart';

Future<void> showReadAloudStoryboard(
  BuildContext context,
  SystemTtsPlayback tts, {
  required bool liquid,
}) {
  final eink = HomePalette.of(context).eink;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (context) => ReadAloudGlassSurface(
      eink: eink,
      liquid: liquid,
      child: Theme(
        data: readAloudDrawerTheme(context, eink: eink),
        child: _Storyboard(tts),
      ),
    ),
  );
}

class _Storyboard extends StatefulWidget {
  const _Storyboard(this.tts);
  final SystemTtsPlayback tts;
  @override
  State<_Storyboard> createState() => _StoryboardState();
}

class _StoryboardState extends State<_Storyboard> {
  ReaderAiRequestCancellation? _request;
  String? _notice;
  List<StoryboardChapter> _chapters = const [];
  StoryboardChapter? _selected;
  StoryboardSource? _cachedSource;
  NarrationRoles? _cachedRoles;
  bool _readingCache = false;
  int _view = 0, _readGeneration = 0;
  SystemTtsPlayback get tts => widget.tts;
  bool _current(NarrationRoles roles) =>
      mounted && !tts.closed && identical(tts.roles, roles);

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  Future<void> _reload() async {
    try {
      final chapters = await StoryboardCache.chapters(tts.book.bookId);
      if (mounted) setState(() => _chapters = chapters);
    } catch (_) {
      if (mounted) setState(() => _notice = '无法读取本地分镜缓存');
    }
  }

  @override
  void dispose() {
    _request?.cancel();
    _readGeneration++;
    super.dispose();
  }

  Future<void> _generate(NarrationRoles roles) async {
    if (_request != null || !_current(roles)) return;
    final approved = await confirmArchiveAction(
      context,
      title: '生成本章分镜？',
      message:
          '将本章朗读文本（${roles.text.runes.length} 字）、本书角色称呼表及已缓存的身体阶段与主线时间证据发送给「人物卡提取」配置的服务商，可能产生费用。分镜用于区分场景、旁白、对白与心声，手动校正优先。',
      destructive: false,
      confirmLabel: '发送并生成',
    );
    if (!approved || !_current(roles)) return;
    final token = ReaderAiRequestCancellation();
    setState(() {
      _request = token;
      _notice = null;
    });
    bool valid() => _current(roles) && !token.isCancelled;
    try {
      final result = await ReaderAiFeaturesStore.instance
          .generateStoryboardResult(
            bookId: roles.bookId,
            chapterId: roles.chapterId,
            chapter: roles.source,
            position: roles.position,
            hints: roles.speakerHints,
            canSend: valid,
            cancellation: token,
          );
      if (!valid()) return;
      await roles.storyboardCache.save(
        roles.source,
        result.parts,
        title: tts.chapterTitle,
        scenes: result.scenes,
        stageEvidence: result.stageEvidence,
      );
      if (!valid()) return;
      final draft = roles.draft();
      await draft.reloadStoryboard();
      await tts.applyRoles(draft);
      if (mounted && identical(tts.roles, draft)) {
        setState(() => _notice = '本章分镜已保存');
      }
      await _reload();
    } on AiNetworkException catch (e) {
      if (valid()) setState(() => _notice = e.message);
    } on FormatException {
      if (valid()) setState(() => _notice = '未能解析分镜，原朗读设置已保留');
    } catch (_) {
      if (valid()) setState(() => _notice = '未能生成或应用分镜，请重试');
    } finally {
      if (mounted) setState(() => _request = null);
    }
  }

  void _showCurrent() {
    _readGeneration++;
    setState(() {
      _selected = null;
      _cachedSource = null;
      _cachedRoles = null;
      _readingCache = false;
      _view = 0;
    });
  }

  Future<void> _openCached(StoryboardChapter chapter) async {
    final active = tts.roles;
    if (chapter.chapterId == active?.chapterId &&
        chapter.signature == active?.source.signature) {
      _showCurrent();
      return;
    }
    final generation = ++_readGeneration;
    setState(() {
      _selected = chapter;
      _cachedSource = null;
      _cachedRoles = null;
      _readingCache = true;
      _view = 0;
    });
    bool valid() => mounted && generation == _readGeneration && !tts.closed;
    try {
      final source = await _readLocalSource(chapter);
      if (!valid()) return;
      NarrationRoles? script;
      if (source != null && chapter.chapterId != null) {
        script = NarrationRoles(
          tts.book.bookId,
          chapter.chapterId!,
          source.text,
          active?.engine,
          position: chapter.position,
        )..useStoryboard(chapter.parts);
        if (script.source.signature == chapter.signature) {
          await script.load();
        } else {
          // Older splitters can have different unit boundaries. Keep the
          // validated cached coordinates and avoid invalidating them on browse.
          script = null;
        }
        if (!valid()) return;
      }
      setState(() {
        _cachedSource = source;
        _cachedRoles = script;
      });
    } catch (_) {
      // Browsing annotations must never fetch missing text from the network.
    } finally {
      if (valid()) setState(() => _readingCache = false);
    }
  }

  Future<StoryboardSource?> _readLocalSource(StoryboardChapter chapter) async {
    final id = chapter.chapterId;
    if (id == null || chapter.units.isEmpty) return null;
    var physicalId = id;
    final marker = id.lastIndexOf('@');
    if (marker >= 0 && int.tryParse(id.substring(marker + 1)) != null) {
      physicalId = id.substring(0, marker);
    }
    final matches = tts.book.chapters.where(
      (item) => item.itemId == physicalId,
    );
    final title = matches.firstOrNull?.title ?? chapter.title;
    ChapterContent? content;
    if (physicalId == tts.book.initialChapterId) {
      content = tts.book.initialContent;
    } else {
      final raw = await tts.book.cache?.read(
        bookId: tts.book.bookId,
        chapterId: physicalId,
      );
      if (raw != null) content = ChapterContent.fromCacheText(raw);
      if (content == null &&
          ImportedBookStore.isLocalBookId(tts.book.bookId) &&
          matches.isNotEmpty &&
          tts.book.textLoader != null) {
        content = ChapterContent.fromCacheText(
          await tts.book.textLoader!(matches.first),
        );
      }
    }
    if (content == null) return null;
    final spoken = systemTtsSpokenText(
      title,
      content.withoutLeadingTitle(title).blocks,
    ).text;
    final candidates = <String>[spoken];
    final base = chapter.position.base;
    if (base >= 0 && base < spoken.length) {
      if (base > 0) candidates.add(spoken.substring(base));
      final end = base + chapter.units.last.end;
      if (end <= spoken.length) candidates.add(spoken.substring(base, end));
    }
    for (final text in candidates) {
      final source = chapter.sourceFor(text);
      if (source != null) return source;
    }
    return null;
  }

  Future<void> _correct(NarrationRoles roles, int unit) async {
    if (!_current(roles) || _request != null) return;
    final line = roles.lines.indexWhere(
      (line) => line.start == roles.source.units[unit].start,
    );
    var name = roles.roleFor(line < 0 ? null : line);
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, update) => AlertDialog(
          title: const Text('校正说话人'),
          scrollable: true,
          content: TextFormField(
            key: const ValueKey('read-aloud-story-correction-name'),
            initialValue: name,
            maxLength: NarrationRoles.nameLimit,
            decoration: const InputDecoration(
              labelText: '角色名',
              helperText: '填“旁白”使用旁白音色，校正只影响本段',
            ),
            onChanged: (value) => update(() => name = value.trim()),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, ''),
              child: const Text('恢复自动'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed:
                  name.isEmpty ||
                      name.characters.length > NarrationRoles.nameLimit ||
                      name.contains(RegExp(r'[\x00-\x1f]'))
                  ? null
                  : () => Navigator.pop(dialogContext, name),
              child: const Text('保存校正'),
            ),
          ],
        ),
      ),
    );
    if (!_current(roles) || result == null) return;
    try {
      final draft = roles.draft()
        ..correctStoryboardUnit(unit, result.isEmpty ? null : result);
      await tts.applyRoles(draft);
      if (mounted && identical(tts.roles, draft)) {
        setState(() => _notice = '说话人校正已保存');
      }
    } catch (_) {
      if (mounted) setState(() => _notice = '校正保存失败，原配置已保留');
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: tts,
    builder: (context, _) {
      final roles = tts.roles;
      if (roles == null || !roles.enabled || tts.closed) {
        return const SafeArea(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text('请在多人朗读模式下查看分镜'),
          ),
        );
      }
      return SafeArea(
        top: false,
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * .8,
          child: Column(
            children: [
              ListTile(
                title: Text(_selected?.displayTitle ?? '本章分镜'),
                subtitle: Text(
                  _selected == null ? tts.chapterTitle : '仅查看缓存，不改变当前朗读',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: IconButton(
                  tooltip: '关闭分镜',
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(context),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final (i, label) in ['分镜明细', '阶段时间线', '本书缓存'].indexed)
                      ChoiceChip(
                        key: ValueKey('read-aloud-story-view-$i'),
                        label: Text(label),
                        selected: _view == i,
                        onSelected: (_) => setState(() => _view = i),
                      ),
                  ],
                ),
              ),
              if (_notice != null)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(_notice!),
                ),
              if (_request != null || _readingCache)
                const LinearProgressIndicator(),
              const Divider(height: 1),
              Expanded(
                child: switch (_view) {
                  1 => _timeline(roles),
                  2 => _cacheList(roles),
                  _ => _details(roles),
                },
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _details(NarrationRoles current) {
    final cached = _selected;
    final roles = cached == null ? current : _cachedRoles;
    final source = cached == null ? current.source : _cachedSource;
    final parts = cached == null ? current.storyboard : cached.parts;
    final selected =
        cached ??
        _chapters
            .where(
              (chapter) =>
                  chapter.chapterId == current.chapterId &&
                  chapter.signature == current.source.signature,
            )
            .firstOrNull;
    final scenes = selected?.scenes ?? const <StoryScene>[];
    final units = source?.units ?? cached?.units ?? const <StoryUnit>[];
    final indices =
        units.isNotEmpty
              ? List<int>.generate(units.length, (index) => index)
              : (parts?.keys.toList() ?? <int>[])
          ..sort();
    final rows = <Object>[];
    for (final index in indices) {
      for (final scene in scenes.where((scene) => scene.start == index)) {
        rows.add(scene);
      }
      rows.add(index);
    }
    final lines = {
      if (roles != null)
        for (final (i, line) in roles.lines.indexed) line.start: i,
    };
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                cached != null
                    ? '已缓存 · ${indices.length} 段'
                    : current.storyboard == null
                    ? '本地识别 · ${indices.length} 段'
                    : '已缓存 · ${indices.length} 段',
              ),
              if (cached != null)
                TextButton(onPressed: _showCurrent, child: const Text('返回当前章')),
              if (cached == null)
                TextButton(
                  onPressed: _request == null
                      ? () => _generate(current)
                      : () => _request?.cancel(),
                  child: Text(
                    _request != null
                        ? '取消生成'
                        : current.storyboard == null
                        ? '生成分镜'
                        : '重新生成',
                  ),
                ),
            ],
          ),
        ),
        if (cached != null && source == null && !_readingCache)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('本地正文缺失或与分镜签名不符，仅显示标签和原文坐标。旧缓存可能没有坐标。'),
          ),
        Expanded(
          child: rows.isEmpty
              ? const Center(child: Text('本章暂无可显示的标注'))
              : ListView.builder(
                  itemCount: rows.length,
                  itemBuilder: (context, rowIndex) {
                    final row = rows[rowIndex];
                    if (row is StoryScene) {
                      return ListTile(
                        key: ValueKey('read-aloud-story-scene-${row.start}'),
                        title: Text(
                          row.title,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        subtitle: Text(
                          [
                            if (row.time.isNotEmpty) row.time,
                            if (row.location.isNotEmpty) row.location,
                            '第 ${row.start + 1}–${row.end} 段',
                          ].join(' · '),
                        ),
                      );
                    }
                    final i = row as int;
                    final unit = i < units.length ? units[i] : null;
                    final line = unit == null ? null : lines[unit.start];
                    final part = parts?[i];
                    final name = roles != null
                        ? roles.roleFor(line)
                        : part?.speaker ?? '旁白';
                    final kind = roles != null
                        ? roles.kindAt(line)
                        : part?.kind;
                    final stage = roles != null && line != null
                        ? roles.stageAt(line)
                        : part?.stage;
                    final corrected = roles?.manual.containsKey(line) == true;
                    final live = cached == null;
                    return ListTile(
                      key: ValueKey('read-aloud-story-$i'),
                      selected:
                          live &&
                          unit != null &&
                          tts.spokenOffset >= unit.start &&
                          tts.spokenOffset < unit.end,
                      title: Text(
                        [
                          name,
                          if (kind == SpeechKind.thought) '心声',
                          if (kind == SpeechKind.temporary) '临时人物',
                          ?stage,
                          if (corrected) '已校正',
                        ].join(' · '),
                      ),
                      subtitle: Text(
                        source != null && unit != null
                            ? source.text.substring(unit.start, unit.end).trim()
                            : unit == null
                            ? '第 ${i + 1} 段 · 旧缓存无坐标'
                            : '第 ${i + 1} 段 · UTF-16 ${unit.start}–${unit.end}',
                      ),
                      trailing: live
                          ? IconButton(
                              key: ValueKey('read-aloud-story-correct-$i'),
                              tooltip: '校正第 ${i + 1} 段说话人',
                              icon: const Icon(Icons.edit_outlined),
                              onPressed: _request == null
                                  ? () => _correct(current, i)
                                  : null,
                            )
                          : null,
                      onTap: live && unit != null && tts.canSeekSentence
                          ? () {
                              if (!_current(current)) return;
                              tts.seekToSentence(current.chapterId, unit.start);
                              Navigator.pop(context);
                            }
                          : null,
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _cacheList(NarrationRoles roles) => RefreshIndicator(
    onRefresh: _reload,
    child: ListView(
      children: [
        ListTile(
          title: const Text('本书已缓存分镜'),
          subtitle: Text('${_chapters.length} 个章节 · 按原书顺序显示，不联网补正文'),
          trailing: IconButton(
            tooltip: '刷新分镜缓存',
            icon: const Icon(Icons.refresh),
            onPressed: _reload,
          ),
        ),
        if (_chapters.isEmpty)
          const ListTile(
            title: Text('还没有缓存分镜'),
            subtitle: Text('返回本章分镜生成后即可离线查看'),
          ),
        for (final chapter in _chapters)
          ListTile(
            key: ValueKey('read-aloud-story-cache-${chapter.cacheId}'),
            title: Text(chapter.displayTitle),
            subtitle: Text(
              '${chapter.scenes.length} 个场景 · ${chapter.parts.length} 个角色标注'
              '${chapter.chapterId == null ? ' · 旧缓存' : ''}',
            ),
            trailing: chapter.chapterId == roles.chapterId
                ? const Text('当前章')
                : const Icon(Icons.chevron_right),
            onTap: () => _openCached(chapter),
          ),
      ],
    ),
  );

  Widget _timeline(NarrationRoles roles) {
    final events = StoryboardCache.timeline(
      _chapters,
      canonical: roles.canonical,
    );
    return ListView(
      children: [
        ListTile(
          title: const Text('人物阶段时间线'),
          subtitle: Text(
            '${events.length} 次阶段标注 · ${roles.stagedVoices ? '阶段音色已开启' : '阶段音色已关闭'}。手选音色优先。',
          ),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text('按原书章节和原文位置排列。仅显示已缓存的 AI 阶段标注，未识别时沿用已有阶段。'),
        ),
        if (events.isEmpty)
          const ListTile(
            title: Text('暂无阶段变化'),
            subtitle: Text('有明确成长依据的分镜会在此显示'),
          ),
        for (final (i, event) in events.indexed)
          ListTile(
            key: ValueKey('read-aloud-story-stage-$i'),
            leading: const Icon(Icons.timeline),
            title: Text('${event.speaker} · ${event.stage}'),
            subtitle: Text(
              [
                event.chapter.displayTitle,
                if (event.hasLocation) '第 ${event.unit + 1} 段',
                if (event.hasLocation && event.offset != null)
                  'UTF-16 ${event.offset}',
                if (event.reason.isNotEmpty) event.reason,
                if (event.evidence.isNotEmpty) '依据“${event.evidence}”',
              ].join(' · '),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _openCached(event.chapter),
          ),
      ],
    );
  }
}

import 'dart:async';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../services/audio_preferences.dart';
import '../services/legado_http_tts_voice.dart';
import '../services/narration_roles.dart';
import '../services/platform_capabilities.dart';
import '../services/read_aloud_storyboard.dart' show voiceStages;
import '../services/reader_ai_features.dart';
import '../services/read_aloud_character_art.dart';
import '../services/system_tts.dart';
import '../services/system_tts_voice_binding.dart';
import '../widgets/home/home_design.dart';
import 'audio_read_aloud_background.dart';
import 'audio_read_aloud_voices.dart';
import 'read_aloud_surface.dart';
import 'read_aloud_character_art.dart';
import 'read_aloud_character_detail.dart';

/// Edits the service's existing role draft. Closing discards all edits.
Future<void> showReadAloudRoles(
  BuildContext context,
  SystemTtsPlayback tts, {
  bool liquid = true,
  int? correctLine,
}) async {
  final roles = tts.roles;
  if (roles == null || tts.closed) return;
  try {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => readAloudDrawerScope(
        sheetContext,
        eink: HomePalette.of(sheetContext).eink,
        liquid: liquid,
        builder: (_) => _RolesDrawer(
          tts: tts,
          original: roles,
          draft: roles.draft(),
          liquid: liquid,
          correctLine: correctLine,
        ),
      ),
    );
  } finally {
    await tts.stopRoleSample();
  }
}

class _RolesDrawer extends StatefulWidget {
  const _RolesDrawer({
    required this.tts,
    required this.original,
    required this.draft,
    required this.liquid,
    this.correctLine,
  });

  final SystemTtsPlayback tts;
  final NarrationRoles original, draft;
  final bool liquid;
  final int? correctLine;

  @override
  State<_RolesDrawer> createState() => _RolesDrawerState();
}

class _RolesDrawerState extends State<_RolesDrawer>
    with WidgetsBindingObserver {
  NarrationRoles get script => widget.draft;
  SystemTtsPlayback get tts => widget.tts;
  final _search = TextEditingController();
  final _selected = <String>{};
  late final _artStore = ReadAloudCharacterArtStore.forBook(script.bookId);
  ReadAloudCharacterArtDraft? _art;
  ReaderAiRequestCancellation? _request;
  bool _busy = false, _invalidated = false, _selectionMode = false;
  String? _message;

  bool get _active =>
      mounted &&
      !_invalidated &&
      !tts.closed &&
      identical(tts.roles, widget.original) &&
      tts.speechId == script.chapterId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    tts.addListener(_sessionChanged);
    unawaited(_loadArt());
    final line = widget.correctLine;
    if (line != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_active && line >= 0 && line < script.lines.length) {
          unawaited(_correct(line));
        }
      });
    }
  }

  Future<void> _loadArt() async {
    try {
      await _artStore.load();
      if (mounted) setState(() => _art = _artStore.draft());
    } catch (_) {
      if (mounted) setState(() => _message = '角色图片配置未能读取，请关闭后重试。');
    }
  }

  CharacterSilhouetteStyle get _silhouetteStyle =>
      _art?.style == null || _art!.style == CharacterSilhouetteStyle.auto
      ? bookCharacterSilhouetteStyle(
          bookId: script.bookId,
          title: tts.book.title,
        )
      : _art!.style;

  void _sessionChanged() {
    if (!_active) {
      _invalidated = true;
      _request?.cancel();
      unawaited(tts.stopRoleSample());
      if (mounted) setState(() => _message = '章节或朗读引擎已改变，请关闭后重新打开。');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      unawaited(tts.stopRoleSample());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    tts.removeListener(_sessionChanged);
    _search.dispose();
    _request?.cancel();
    _art?.dispose();
    unawaited(tts.stopRoleSample());
    super.dispose();
  }

  String _label(String? voice, String name) {
    if (voice == null) return NarrationRoles.inheritLabel(name);
    try {
      return tts.roleVoiceLabel(voice);
    } catch (_) {
      return '音色配置无效，请重新选择';
    }
  }

  ReadAloudVoiceSelection? _selection(String? voice) {
    try {
      if (SystemTtsVoiceBinding.isEncoded(voice)) {
        final binding = SystemTtsVoiceBinding.decode(voice!);
        return ReadAloudVoiceSelection(
          engine: ListenEngine.system,
          systemEngine: binding.engine ?? tts.engine,
          voiceId: binding.voice ?? '',
        );
      }
      if (HttpTtsVoiceBinding.isEncoded(voice)) {
        final binding = HttpTtsVoiceBinding.decode(voice!);
        final source = tts.httpSources
            .where((s) => s.id == binding.sourceId)
            .firstOrNull;
        if (source == null) return null;
        return ReadAloudVoiceSelection(
          engine: ListenEngine.http,
          httpRule: source,
          voiceId: binding.toneId ?? '',
        );
      }
      if (voice != null) {
        return ReadAloudVoiceSelection(
          engine: ListenEngine.system,
          systemEngine: tts.engine,
          voiceId: voice,
        );
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  String _binding(ReadAloudVoiceSelection choice) =>
      choice.engine == ListenEngine.http
      ? HttpTtsVoiceBinding(
          choice.httpRule!.id,
          toneId: choice.voiceId.isEmpty ? null : choice.voiceId,
          emotionTag: choice.httpRule!.selectedEmotionTag,
        ).encode()
      : SystemTtsVoiceBinding(
          engine: choice.systemEngine,
          voice: choice.voiceId.isEmpty ? null : choice.voiceId,
        ).encode();

  Future<String?> _chooseVoice(
    BuildContext opener,
    String name,
    String? current,
  ) async {
    final choice = await showReadAloudVoicePicker(
      opener,
      tts,
      liquid: widget.liquid,
      selected: _selection(current),
      title: '$name · 发音人',
      forRole: true,
    );
    if (!_active || choice == null) return null;
    return _binding(choice);
  }

  Future<void> _pick(String name, {String? stage, BuildContext? opener}) async {
    if (!_active || _busy) return;
    final current = stage == null
        ? script.voices[name]
        : script.stageVoices[name]?[stage];
    final choice = await _chooseVoice(
      opener ?? context,
      stage == null ? name : '$name · $stage',
      current,
    );
    if (!_active || choice == null) return;
    setState(() {
      if (stage == null) {
        script.bindVoice(name, choice);
      } else {
        script.stageVoices.putIfAbsent(name, () => {})[stage] = choice;
      }
    });
  }

  Future<void> _save() async {
    if (!_active || _busy || _request != null || _art == null) return;
    setState(() => _busy = true);
    try {
      await tts.stopRoleSample();
      if (!_active) return;
      await _art!.commit(
        apply: () async {
          if (!_active) throw StateError('章节或朗读引擎已改变');
          await tts.applyRoles(script);
          if (tts.closed || !identical(tts.roles, script)) {
            throw StateError('角色配置未应用到当前章节');
          }
        },
      );
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          _message = '角色配置未能应用，请检查音源和当前章节后重试。';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _identity({String? existing}) async {
    if (!_active || _busy) return;
    var name = existing ?? '';
    var aliases = script.aliases.keys
        .where((alias) => script.aliases[alias] == existing)
        .join('，');
    var profile = script.profiles[existing] ?? '';
    String? error;
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, update) => ReadAloudDialog(
          title: Text(existing == null ? '新增角色' : '角色资料'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                key: const ValueKey('read-aloud-role-name'),
                initialValue: name,
                enabled: existing == null,
                maxLength: NarrationRoles.nameLimit,
                decoration: const InputDecoration(labelText: '角色名'),
                onChanged: (value) => name = value.trim(),
              ),
              TextFormField(
                key: const ValueKey('read-aloud-role-aliases'),
                initialValue: aliases,
                maxLength: 160,
                decoration: const InputDecoration(
                  labelText: '别名',
                  hintText: '用逗号分隔，别名全书合并到此角色',
                ),
                onChanged: (value) => aliases = value,
              ),
              TextFormField(
                key: const ValueKey('read-aloud-role-profile'),
                initialValue: profile,
                maxLength: 24,
                decoration: const InputDecoration(
                  labelText: '音色标签',
                  hintText: '如青年女声、老年男声、童声',
                ),
                onChanged: (value) => profile = value.trim(),
              ),
              if (error != null) Text(error!),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            TextButton(
              key: const ValueKey('read-aloud-role-save-identity'),
              onPressed: () {
                if (!_active) return;
                if (name.isEmpty ||
                    name.characters.length > NarrationRoles.nameLimit ||
                    name == NarrationRoles.narrator ||
                    name == NarrationRoles.fallback ||
                    existing == null && script.cast.contains(name)) {
                  update(() => error = '请使用未重复的有效角色名');
                  return;
                }
                try {
                  script.setIdentity(name, aliases, profile);
                  _art?.mergeAliases(
                    name,
                    script.aliases.keys.where(
                      (alias) => script.aliases[alias] == name,
                    ),
                  );
                  script.remembered.add(name);
                  Navigator.pop(dialogContext, true);
                } on FormatException catch (failure) {
                  update(() => error = failure.message);
                }
              },
              child: const Text('保存资料'),
            ),
          ],
        ),
      ),
    );
    if (_active && saved == true) setState(() {});
  }

  ({String text, int offset})? _portraitSource() {
    final anchor = tts.sourceAnchor;
    if (anchor == null) return null;
    return characterPortraitChapter(
      content: anchor.content,
      title: tts.chapter.title,
      sourceOffset: anchor.offset,
    );
  }

  Future<void> _details(String name) async {
    if (!_active || _busy || _art == null) return;
    final detailTheme = Theme.of(context);
    final portraitSource = _portraitSource();
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => Theme(
          data: detailTheme,
          child: AnimatedBuilder(
            animation: tts,
            builder: (context, _) => StatefulBuilder(
              builder: (detailContext, update) {
                final p = HomePalette.of(detailContext);
                final ordinary =
                    name != NarrationRoles.narrator &&
                    name != NarrationRoles.fallback;
                Future<void> pick({String? stage}) async {
                  await _pick(name, stage: stage, opener: detailContext);
                  if (detailContext.mounted) update(() {});
                }

                return ReadAloudCharacterDetailPage(
                  draft: _art!,
                  name: name,
                  displayName: name == NarrationRoles.fallback ? '默认对话' : name,
                  description: '${tts.book.title}\n${script.text}',
                  automaticStyle: _silhouetteStyle,
                  eink: p.eink,
                  isCurrent: () => _active && !_busy,
                  voiceLabel: _label(script.voices[name], name),
                  onVoice: pick,
                  bookId: ordinary ? script.bookId : null,
                  chapterId: ordinary ? script.chapterId : null,
                  chapterTitle: tts.chapter.title,
                  chapterText: ordinary ? portraitSource?.text ?? '' : '',
                  chapterOffset: portraitSource?.offset ?? 0,
                  aliases: script.aliases.keys
                      .where((alias) => script.aliases[alias] == name)
                      .toList(),
                  session: tts,
                  controls: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Divider(color: p.line),
                      ListTile(
                        key: const ValueKey('read-aloud-role-fixed-voice'),
                        contentPadding: EdgeInsets.zero,
                        title: const Text('全书固定音色'),
                        subtitle: Text(_label(script.voices[name], name)),
                        trailing: const Icon(LucideIcons.chevron_right),
                        onTap: _active ? pick : null,
                      ),
                      TextButton(
                        key: const ValueKey('read-aloud-role-inherit'),
                        onPressed: !_active
                            ? null
                            : () {
                                if (!_active || _busy) return;
                                setState(() => script.bindVoice(name, null));
                                update(() {});
                              },
                        child: Text(NarrationRoles.inheritLabel(name)),
                      ),
                      if (ordinary) ...[
                        Divider(color: p.line),
                        Text(
                          '阶段音色',
                          style: TextStyle(
                            color: p.ink,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '按分镜标注的年龄阶段使用音色。手动设置的全书固定音色会优先生效。',
                          style: TextStyle(
                            color: p.muted,
                            fontSize: 12,
                            height: 1.5,
                          ),
                        ),
                        for (final stage in voiceStages)
                          ListTile(
                            key: ValueKey('read-aloud-role-stage-$stage'),
                            contentPadding: EdgeInsets.zero,
                            title: Text(stage),
                            subtitle: Text(
                              script.stageVoices[name]?[stage] == null
                                  ? '沿用全书音色'
                                  : _label(
                                      script.stageVoices[name]?[stage],
                                      name,
                                    ),
                            ),
                            trailing: script.stageVoices[name]?[stage] == null
                                ? const Icon(LucideIcons.chevron_right)
                                : IconButton(
                                    tooltip: '清除$stage音色',
                                    onPressed: !_active
                                        ? null
                                        : () {
                                            if (!_active || _busy) return;
                                            setState(
                                              () => script.stageVoices[name]
                                                  ?.remove(stage),
                                            );
                                            update(() {});
                                          },
                                    icon: const Icon(LucideIcons.x, size: 18),
                                  ),
                            onTap: _active ? () => pick(stage: stage) : null,
                          ),
                        TextButton.icon(
                          onPressed: !_active
                              ? null
                              : () async {
                                  await _identity(existing: name);
                                  if (detailContext.mounted) update(() {});
                                },
                          icon: const Icon(LucideIcons.pencil, size: 17),
                          label: const Text('编辑别名和标签'),
                        ),
                      ],
                      TextButton(
                        onPressed: () => Navigator.pop(detailContext),
                        child: const Text('完成'),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _autoAssign() async {
    if (!_active || _busy) return;
    setState(() => _busy = true);
    try {
      final options = <String, String>{};
      if (supportsSystemTts) {
        final catalog = await SystemTts.engines();
        final defaults = await SystemTtsPreferences.load();
        final engines = <String?>{
          defaults.engine ?? catalog.defaultEngine,
          ...catalog.engines.map((engine) => engine.package),
        };
        for (final engine in engines) {
          if (!_active) return;
          for (final voice in await SystemTts.voices(engine: engine)) {
            if (voice.isChinese) {
              options[SystemTtsVoiceBinding(
                    engine: engine,
                    voice: voice.name,
                  ).encode()] =
                  voice.displayLabel;
            }
          }
        }
      }
      for (final source in tts.httpSources) {
        for (final speaker in source.speakers) {
          options[HttpTtsVoiceBinding(
            source.id,
            toneId: speaker.id,
            emotionTag: source.selectedEmotionTag,
          ).encode()] = [
            speaker.name,
            ?speaker.group,
            ...speaker.tags,
          ].join(' ');
        }
      }
      if (!_active) return;
      final assigned = script.autoAssign(options);
      _message = assigned == 0
          ? '没有匹配的音色，请先完善年龄和性别标签。已分配音色保持不变。'
          : '已为 $assigned 个角色自动配音，请检查后应用。';
    } catch (_) {
      _message = '音色目录读取失败，可继续手动配音。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _batch() async {
    if (!_active || _busy || _selected.isEmpty) return;
    final names = Set<String>.of(_selected);
    final choice = await _chooseVoice(context, '${names.length} 个角色', null);
    if (!_active || choice == null) return;
    setState(() {
      for (final name in names) {
        script.bindVoice(name, choice);
      }
      _message = '已为 ${names.length} 个角色设置固定音色，请检查后应用。';
    });
  }

  Future<void> _correct(int index) async {
    if (!_active || _busy) return;
    var name = script.speaker(index);
    var batch = false;
    final related = script.relatedLines(index);
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, update) => ReadAloudDialog(
          title: const Text('修改说话人'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                key: const ValueKey('read-aloud-role-correction-name'),
                initialValue: name,
                maxLength: NarrationRoles.nameLimit,
                decoration: const InputDecoration(
                  labelText: '角色名',
                  helperText: '填“旁白”使用旁白音色',
                ),
                onChanged: (value) => update(() => name = value.trim()),
              ),
              if (related.length > 1)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: batch,
                  onChanged: (value) => update(() => batch = value == true),
                  title: Text('一起修改本章同角色的 ${related.length} 句'),
                  subtitle: const Text('保留其他手动修改'),
                ),
            ],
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
              key: const ValueKey('read-aloud-role-correction-save'),
              onPressed:
                  name.isEmpty ||
                      name.characters.length > NarrationRoles.nameLimit
                  ? null
                  : () => Navigator.pop(dialogContext, name),
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
    if (!_active || result == null) return;
    setState(() {
      if (result.isEmpty) {
        script.manual.remove(index);
      } else {
        for (final line in batch ? related : [index]) {
          script.manual[line] = result;
        }
      }
    });
  }

  Future<void> _identify() async {
    if (!_active || _busy || _request != null) return;
    final contexts = script.contexts;
    if (contexts.isEmpty) {
      setState(() => _message = '没有待识别的对话。');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => ReadAloudDialog(
        scrollable: true,
        title: const Text('用 AI 识别说话人'),
        content: Text(
          '将本章 ${contexts.length} 句对话、附近短句及角色名和别名发送到“人物卡提取”已配置的服务商，可能产生费用。手动修改会保留。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('发送并识别'),
          ),
        ],
      ),
    );
    if (!_active || confirmed != true) return;
    final request = ReaderAiRequestCancellation();
    setState(() => _request = request);
    try {
      final inferred = await ReaderAiFeaturesStore.instance.identifySpeakers(
        bookId: script.bookId,
        chapterId: script.chapterId,
        contexts: contexts,
        knownNames: script.speakerHints,
        cancellation: request,
      );
      if (!_active || request.isCancelled) return;
      script.inferred.addAll(inferred);
      _message = '已识别 ${inferred.length} 句，请检查后应用。';
    } catch (_) {
      if (_active && !request.isCancelled) _message = '识别失败，可继续手动修改。';
    } finally {
      if (mounted) setState(() => _request = null);
    }
  }

  Widget _roleCard(String name, HomePalette p) {
    final ordinary =
        name != NarrationRoles.narrator && name != NarrationRoles.fallback;
    final title = name == NarrationRoles.fallback ? '默认对话' : name;
    final aliases = script.aliases.keys.where(
      (alias) => script.aliases[alias] == name,
    );
    final assigned = script.voices[name] != null;
    final stages = script.stageVoices[name]?.length ?? 0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: p.eink ? p.ink : p.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('read-aloud-role-$name'),
          onLongPress: ordinary && _active && !_busy
              ? () => setState(() {
                  _selectionMode = true;
                  _selected.add(name);
                })
              : null,
          onTap: !_active || _busy
              ? null
              : () {
                  if (_selectionMode && ordinary) {
                    setState(() {
                      _selected.contains(name)
                          ? _selected.remove(name)
                          : _selected.add(name);
                    });
                  } else {
                    unawaited(_details(name));
                  }
                },
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (name == NarrationRoles.narrator &&
                    _art?[name].avatarPath == null)
                  CircleAvatar(
                    radius: 23,
                    backgroundColor: p.eink
                        ? Colors.white
                        : p.accentFill.withValues(alpha: .12),
                    foregroundColor: p.ink,
                    child: name == NarrationRoles.narrator
                        ? const Icon(LucideIcons.mic, size: 22)
                        : Text(
                            title.characters.first,
                            style: TextStyle(color: p.ink),
                          ),
                  )
                else
                  ReadAloudCharacterAvatar(
                    name: title,
                    art: _art?[name] ?? const ReadAloudCharacterArt(),
                    style: _silhouetteStyle,
                    eink: p.eink,
                  ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          color: p.ink,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        _label(script.voices[name], name),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.muted, fontSize: 12),
                      ),
                      if (ordinary) ...[
                        const SizedBox(height: 4),
                        Text(
                          [
                            if (assigned)
                              script.automatic(name) ? '自动分配' : '手动固定'
                            else
                              '待分配',
                            ?script.profiles[name],
                            if (stages > 0) '$stages 个阶段音色',
                            if (aliases.isNotEmpty) '别名 ${aliases.join('、')}',
                          ].join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: p.muted, fontSize: 11),
                        ),
                      ],
                    ],
                  ),
                ),
                if (_selectionMode && ordinary)
                  Checkbox(
                    value: _selected.contains(name),
                    onChanged: !_active
                        ? null
                        : (value) => setState(() {
                            value == true
                                ? _selected.add(name)
                                : _selected.remove(name);
                          }),
                  )
                else
                  Icon(LucideIcons.chevron_right, color: p.muted, size: 20),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = HomePalette.of(context);
    final busy = _busy || _request != null || !_active || _art == null;
    final query = _search.text.trim().toLowerCase();
    final names = script.cast
        .where((name) => name != NarrationRoles.fallback)
        .where(
          (name) => [
            name,
            script.profiles[name] ?? '',
            ...script.aliases.keys.where(
              (alias) => script.aliases[alias] == name,
            ),
          ].join(' ').toLowerCase().contains(query),
        )
        .toList();
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: .92,
        child: ReadAloudGlassSurface(
          eink: p.eink,
          liquid: widget.liquid,
          child: Material(
            key: const ValueKey('read-aloud-roles-drawer'),
            color: Colors.transparent,
            child: SafeArea(
              top: false,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 8, 4, 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '角色管理',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: p.ink,
                              fontSize: 20,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        IconButton(
                          key: const ValueKey('read-aloud-roles-add'),
                          tooltip: '新增角色',
                          onPressed: busy ? null : _identity,
                          icon: Icon(LucideIcons.plus, color: p.ink),
                        ),
                        IconButton(
                          key: const ValueKey('read-aloud-roles-close'),
                          tooltip: '关闭角色管理',
                          onPressed: _busy
                              ? null
                              : () => Navigator.pop(context),
                          icon: Icon(LucideIcons.x, color: p.ink),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: TextField(
                      key: const ValueKey('read-aloud-role-search'),
                      controller: _search,
                      onChanged: (_) => setState(() {}),
                      style: TextStyle(color: p.ink),
                      decoration: InputDecoration(
                        hintText: '搜索角色、别名、标签',
                        isDense: true,
                        prefixIcon: Icon(LucideIcons.search, color: p.muted),
                        border: const OutlineInputBorder(),
                      ),
                    ),
                  ),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      children: [
                        SwitchListTile(
                          key: const ValueKey('read-aloud-roles-enabled'),
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            '本书启用多角色',
                            style: TextStyle(color: p.ink),
                          ),
                          subtitle: Text(
                            '配置全书通用，点击应用后生效。试听会暂停正文。',
                            style: TextStyle(color: p.muted, fontSize: 12),
                          ),
                          value: script.enabled,
                          onChanged: busy
                              ? null
                              : (value) =>
                                    setState(() => script.enabled = value),
                        ),
                        _roleCard(NarrationRoles.narrator, p),
                        _roleCard(NarrationRoles.fallback, p),
                        if (_art != null)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('剪影风格（本书）'),
                            subtitle: Text(
                              _art!.style == CharacterSilhouetteStyle.auto
                                  ? '自动 · ${_silhouetteStyle.label}'
                                  : _art!.style.label,
                            ),
                            trailing: DropdownButton<CharacterSilhouetteStyle>(
                              key: const ValueKey(
                                'read-aloud-silhouette-style',
                              ),
                              value: _art!.style,
                              items: [
                                for (final style
                                    in CharacterSilhouetteStyle.values)
                                  DropdownMenuItem(
                                    value: style,
                                    child: Text(style.label),
                                  ),
                              ],
                              onChanged: busy
                                  ? null
                                  : (value) {
                                      if (value != null) {
                                        setState(() => _art!.setStyle(value));
                                      }
                                    },
                            ),
                          ),
                        Wrap(
                          spacing: 4,
                          runSpacing: 4,
                          children: [
                            TextButton.icon(
                              key: const ValueKey('read-aloud-roles-auto'),
                              onPressed: busy ? null : _autoAssign,
                              icon: const Icon(LucideIcons.sparkles, size: 16),
                              label: const Text('自动分配音色'),
                            ),
                            TextButton(
                              onPressed: busy
                                  ? null
                                  : () => setState(() {
                                      _selectionMode = !_selectionMode;
                                      _selected.clear();
                                    }),
                              child: Text(_selectionMode ? '退出多选' : '批量配音'),
                            ),
                            if (_selectionMode)
                              TextButton(
                                onPressed: busy || _selected.isEmpty
                                    ? null
                                    : _batch,
                                child: Text('选择音色 (${_selected.length})'),
                              ),
                          ],
                        ),
                        for (final name in names) _roleCard(name, p),
                        if (names.isEmpty)
                          Padding(
                            padding: const EdgeInsets.all(12),
                            child: Text(
                              query.isEmpty
                                  ? '暂无人物角色，可新增或识别本章说话人。'
                                  : '没有匹配的角色。',
                              style: TextStyle(color: p.muted),
                            ),
                          ),
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                '本章对话 · ${script.lines.length}',
                                style: TextStyle(
                                  color: p.ink,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              TextButton(
                                key: const ValueKey(
                                  'read-aloud-roles-identify',
                                ),
                                onPressed: busy || script.lines.isEmpty
                                    ? null
                                    : _identify,
                                child: const Text('AI 识别说话人'),
                              ),
                              if (_request != null)
                                TextButton(
                                  onPressed: _request!.cancel,
                                  child: const Text('取消识别'),
                                ),
                            ],
                          ),
                        ),
                        for (final (index, line) in script.lines.indexed)
                          ListTile(
                            key: ValueKey('read-aloud-role-line-$index'),
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              script.text.substring(line.start, line.end),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: p.ink, fontSize: 14),
                            ),
                            subtitle: Text(
                              [
                                script.speaker(index),
                                ?script.stageAt(index),
                                if (script.manual.containsKey(index))
                                  '手动'
                                else if (script.inferred.containsKey(index))
                                  'AI',
                              ].join(' · '),
                              style: TextStyle(color: p.muted),
                            ),
                            trailing: Icon(
                              LucideIcons.pencil,
                              size: 17,
                              color: p.muted,
                            ),
                            onTap: busy ? null : () => _correct(index),
                          ),
                      ],
                    ),
                  ),
                  if (_message != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 4,
                      ),
                      child: Text(
                        _message!,
                        style: TextStyle(color: p.ink, fontSize: 12),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextButton(
                            onPressed: _busy
                                ? null
                                : () => Navigator.pop(context),
                            child: const Text('取消'),
                          ),
                        ),
                        Expanded(
                          child: FilledButton(
                            key: const ValueKey('read-aloud-roles-apply'),
                            onPressed: busy ? null : _save,
                            child: Text(_busy ? '处理中' : '应用配置'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

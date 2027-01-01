import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart' show ScrollDirection, RenderParagraph;
import 'package:flutter/services.dart'
    show
        SystemUiOverlayStyle,
        MethodChannel,
        MissingPluginException,
        PlatformException;
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import 'audio_read_aloud_art.dart';
import 'audio_read_aloud_background.dart';
import 'audio_read_aloud_cache.dart';
import 'audio_read_aloud_controls.dart';
import 'audio_read_aloud_more.dart';
import 'audio_read_aloud_storyboard.dart';
import 'read_aloud_roles.dart';
import 'read_aloud_engine_manager.dart';
import '../services/read_aloud_display.dart';
import 'audio_read_aloud_voices.dart';
import '../services/narration_roles.dart';
import '../services/audio_page_theme.dart';
import '../services/system_tts.dart';
import '../services/volume_key.dart';
import '../widgets/audio/audio_quick_rows.dart' show sleepTimerLabel;
import '../widgets/audio/tts_live_control_sheet.dart';
import 'audio_read_aloud_music.dart';
import '../widgets/home/home_design.dart';

/// Presentation switching stays independent of the active playback session.
class AudioPlaybackModeTabs extends StatelessWidget {
  const AudioPlaybackModeTabs({
    super.key,
    required this.readAloud,
    required this.onChanged,
    this.ink,
    this.muted,
  });

  final bool readAloud;
  final ValueChanged<bool> onChanged;
  final Color? ink, muted;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    Widget tab(String label, bool value) {
      final selected = readAloud == value;
      return Semantics(
        selected: selected,
        button: true,
        child: InkWell(
          key: ValueKey(value ? 'audio-mode-read-aloud' : 'audio-mode-listen'),
          borderRadius: BorderRadius.circular(8),
          onTap: () => onChanged(value),
          child: Padding(
            padding: readAloud
                ? const EdgeInsets.symmetric(horizontal: 10, vertical: 3)
                : const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: selected
                        ? ink ?? palette.ink
                        : muted ?? palette.muted,
                    fontSize: readAloud ? 15 : 18,
                    height: readAloud ? 1.15 : null,
                    fontWeight: selected
                        ? (readAloud ? FontWeight.w600 : FontWeight.w700)
                        : (readAloud ? FontWeight.w400 : FontWeight.w500),
                  ),
                ),
                if (!readAloud) ...[
                  const SizedBox(height: 4),
                  Container(
                    width: 24,
                    height: 3,
                    decoration: BoxDecoration(
                      color: selected ? ink ?? palette.ink : Colors.transparent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [tab('听书', false), tab('朗读', true)],
    );
  }
}

typedef _ReadAloudCue = ({int start, int end, int? line});

enum _Page { cover, text, dialogue }

const _night = AudioPageTheme(
  canvas: Color(0xff070605),
  card: Color(0x66372e27),
  ink: Color(0xfffaf6fa),
  muted: Color(0xffc9c2c5),
  line: Color(0xff753a07),
  accent: Color(0xffb6671a),
);

/// Body for the audio page's read-aloud mode. The parent owns the session and
/// engine changes, so switching modes never creates another audio owner here.
class AudioReadAloudView extends StatefulWidget {
  const AudioReadAloudView({
    super.key,
    required this.tts,
    required this.onSwitchEngine,
    required this.onSettings,
    required this.onListen,
    required this.onOriginal,
    required this.onVoice,
  });

  final SystemTtsPlayback tts;
  final VoidCallback onSwitchEngine;
  final VoidCallback onSettings;
  final VoidCallback onListen;
  final VoidCallback onOriginal;
  final Future<void> Function(ReadAloudVoiceSelection) onVoice;

  @override
  State<AudioReadAloudView> createState() => _AudioReadAloudViewState();
}

class _AudioReadAloudViewState extends State<AudioReadAloudView>
    with WidgetsBindingObserver {
  SystemTtsPlayback get tts => widget.tts;
  (String, String, int, Object?)? _source;
  List<_ReadAloudCue> _cues = const [];
  int? _preview;
  final _pages = PageController(keepPage: false);
  _Page _page = _Page.cover;
  final _display = ReadAloudDisplay();
  Timer? _hideTimer;
  Duration _hideDelay = const Duration(seconds: 5);

  Future<void> _recommendedTimeout() async {
    if (!tts.supportsReadAloudAndroidPolicy) return;
    try {
      final ms = await const MethodChannel(
        'fqapp/read_aloud_background',
      ).invokeMethod<int>('recommendedTimeout');
      if (!mounted) return;
      final delay = Duration(milliseconds: math.max(ms ?? 5000, 5000));
      if (delay == _hideDelay) return;
      _hideDelay = delay;
      _scheduleHide(restart: true);
    } on MissingPluginException {
      // Older hosts use the default player timeout.
    } on PlatformException {
      // Leave the last known accessibility preference in effect.
    }
  }

  int _touches = 0;
  bool _expanded = true, _appActive = true, _visible = true, _assistive = false;
  double _dialoguePreview = 0;
  String? _rightSpeaker;
  (String?, String?)? _systemIdentity;
  String? _systemLabel;

  void _updateSystemLabel() {
    final identity = (tts.engine, tts.voice);
    if (_systemIdentity == identity) return;
    _systemIdentity = identity;
    _systemLabel = null;
    if (tts.isHttpTts || identity.$2 == null || identity.$2!.isEmpty) return;
    unawaited(
      SystemTts.voices(engine: identity.$1).then((voices) {
        if (!mounted || identity != _systemIdentity) return;
        final label = voices
            .where((v) => v.name == identity.$2)
            .firstOrNull
            ?.label
            .trim();
        if (label != null && label.isNotEmpty) {
          setState(() => _systemLabel = label);
        }
      }),
    );
  }

  List<_Page> _lastPages = const [_Page.cover, _Page.text];
  bool _restoringPage = false;
  bool _volumeKeys = false;
  Object? _pageLayout;

  void _syncVolumeKeys() {
    final enabled =
        _visible &&
        _appActive &&
        tts.playbackSettings.volumeKeyPage &&
        tts.supportsReadAloudAndroidPolicy &&
        !tts.closed &&
        tts.canSeekSentence;
    if (_volumeKeys == enabled) return;
    _volumeKeys = enabled;
    final service = VolumeKeyService.instance;
    if (enabled) {
      service.setOnVolumeKey(_volume);
      unawaited(service.setEnabled(true));
    } else if (service.releaseHandler(_volume)) {
      unawaited(service.setEnabled(false));
    }
  }

  void _volume(int direction) {
    if (mounted && _volumeKeys && _visible) {
      tts.handleReadAloudVolumeKey(direction > 0);
    }
  }

  void _playbackChanged() {
    _pageLayout = null;
    _source = null;
    _changed();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = ModalRoute.isCurrentOf(context) ?? true;
    _assistive = MediaQuery.accessibleNavigationOf(context);
    _syncVolumeKeys();
    _scheduleHide();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appActive = state == AppLifecycleState.resumed;
    if (_appActive) unawaited(_recommendedTimeout());
    _syncVolumeKeys();
    _scheduleHide();
  }

  void _displayChanged() {
    if (!mounted) return;
    setState(() {
      if (!_display[ReadAloudOption.autoHide] || _assistive) _expanded = true;
    });
    _scheduleHide(restart: true);
  }

  void _scheduleHide({bool restart = false}) {
    final canHide =
        _display[ReadAloudOption.autoHide] &&
        _appActive &&
        _visible &&
        !_assistive &&
        _touches == 0 &&
        _expanded &&
        _dialoguePreview == 0 &&
        !tts.closed &&
        tts.wantPlay &&
        !tts.loading &&
        tts.error == null;
    if (!canHide || restart) {
      _hideTimer?.cancel();
      _hideTimer = null;
    }
    if (canHide) {
      _hideTimer ??= Timer(_hideDelay, () {
        _hideTimer = null;
        if (mounted) setState(() => _expanded = false);
      });
    }
  }

  void _toggleControls() {
    if (!_display[ReadAloudOption.autoHide] || _assistive) return;
    setState(() => _expanded = !_expanded);
    _scheduleHide(restart: true);
  }

  void _releasePointer(PointerEvent _) {
    _touches = math.max(0, _touches - 1);
    _scheduleHide(restart: true);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_recommendedTimeout());
    _display.addListener(_displayChanged);
    unawaited(
      _display.load().catchError((Object e) {
        if (mounted) _showError(e);
      }),
    );
    tts.addListener(_changed);
    tts.playbackSettings.addListener(_playbackChanged);
    _readChapter();
  }

  @override
  void didUpdateWidget(AudioReadAloudView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tts != tts) {
      oldWidget.tts.removeListener(_changed);
      oldWidget.tts.playbackSettings.removeListener(_playbackChanged);
      tts.addListener(_changed);
      tts.playbackSettings.addListener(_playbackChanged);
      _pageLayout = null;
      _syncVolumeKeys();
      _source = null;
      _readChapter();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _visible = false;
    _syncVolumeKeys();
    tts.playbackSettings.removeListener(_playbackChanged);
    _hideTimer?.cancel();
    _display.dispose();
    _pages.dispose();
    tts.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {
      if (!tts.wantPlay || tts.error != null) _expanded = true;
      _readChapter();
    });
    _syncVolumeKeys();
    _scheduleHide();
  }

  void _layoutPages(BuildContext context, BoxConstraints bounds) {
    final settings = tts.playbackSettings;
    if (!settings.volumeKeyPage && !settings.readByPage ||
        _dialoguePreview > 0 ||
        _cues.isEmpty) {
      return;
    }
    final scaler = MediaQuery.textScalerOf(context);
    final style = DefaultTextStyle.of(context).style;
    final signature = (_source, bounds.biggest, scaler, style, _expanded);
    if (signature == _pageLayout) return;
    _pageLayout = signature;
    final width = math.max(1.0, bounds.maxWidth - 48);
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: scaler,
      text: TextSpan(
        text: tts.chapterTitle,
        style: style.copyWith(fontSize: 18, fontWeight: FontWeight.bold),
      ),
      maxLines: 2,
    )..layout(maxWidth: width + 4);
    final height = math.max(
      1.0,
      bounds.maxHeight - 12 - painter.height - (_expanded ? 48 : 0),
    );
    painter.maxLines = null;
    final ranges = <({int start, int end})>[];
    final text = tts.spokenText;
    final contentStyle = style.copyWith(
      fontSize: 19,
      height: 1.75,
      fontWeight: FontWeight.w400,
    );
    var used = 0.0;
    var start = _cues.first.start;
    for (final cue in _cues) {
      painter.text = TextSpan(
        text: text.substring(cue.start, cue.end).trimRight(),
        style: contentStyle,
      );
      painter.layout(maxWidth: width);
      if (used > 0 &&
          used + painter.height + 22 > height &&
          cue.start > start) {
        ranges.add((start: start, end: cue.start));
        start = cue.start;
        used = 0;
      }
      used += 11;
      for (final line in painter.computeLineMetrics()) {
        if (used > 11 && used + line.height + 11 > height) {
          final pos = painter.getPositionForOffset(
            Offset(0, line.baseline - line.ascent / 2),
          );
          final split = cue.start + painter.getLineBoundary(pos).start;
          if (split > start && split < cue.end) {
            ranges.add((start: start, end: split));
            start = split;
            used = 11;
          }
        }
        used += line.height;
      }
      used += 11;
    }
    painter.dispose();
    if (start < text.length) ranges.add((start: start, end: text.length));
    tts.updateReadAloudPageRanges(ranges);
    if (settings.readByPage) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || signature != _pageLayout) return;
        _source = null;
        setState(_readChapter);
      });
    }
  }

  void _readChapter() {
    _updateSystemLabel();
    final source = (tts.speechId, tts.spokenText, tts.speechLimit, tts.roles);
    if (_source == source) return;
    _source = source;
    final roles = tts.roles;
    if (roles != null && roles.enabled && _rightSpeaker == null) {
      for (int i = 0; i < roles.lines.length; i++) {
        final name = roles.speaker(i);
        if (name != NarrationRoles.fallback &&
            name != NarrationRoles.narrator) {
          _rightSpeaker = name;
          break;
        }
      }
    }
    _preview = null;
    final cues = <_ReadAloudCue>[];
    var cursor = 0;
    while (true) {
      final cue = tts.nextCue(cursor);
      if (cue == null || cue.end <= cursor) break;
      cues.add((start: cue.start, end: cue.end, line: cue.line));
      cursor = cue.end;
    }
    _cues = cues;
  }

  int get _current {
    var lo = 0, hi = _cues.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (_cues[mid].start <= tts.spokenOffset) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return math.max(0, lo - 1);
  }

  void _seek(int target) {
    if (!tts.canSeekSentence || target < 0 || target >= _cues.length) return;
    tts.seekToSentence(tts.speechId, _cues[target].start);
  }

  Future<void> _directory() async {
    final playback = tts;
    final chosen = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (context) =>
          ReadAloudCatalog(tts: playback, liquid: _display.liquid),
    );
    if (chosen == null || !mounted || tts != playback || playback.closed) {
      return;
    }
    final target = playback.directory.indexWhere(
      (entry) => entry.itemId == chosen,
    );
    if (target >= 0 && target != playback.directoryIndex) {
      await playback.openDirectoryEntry(target, autoplay: playback.wantPlay);
    }
  }

  Future<void> _timer() =>
      showReadAloudSlider(context, tts, timer: true, liquid: _display.liquid);

  String get _voiceLabel {
    final rule = tts.effectiveHttpRule;
    if (rule != null) return rule.activeSpeaker?.name ?? rule.name;
    return tts.voice?.trim().isNotEmpty == true
        ? _systemLabel ?? tts.roleVoiceLabel(tts.voice)
        : '系统默认';
  }

  Future<void> _voice() async {
    final playback = tts;
    final roles = playback.roles;
    if (playback.closed || roles == null) return;
    try {
      if (roles.enabled) {
        await showReadAloudRoles(context, playback, liquid: _display.liquid);
        return;
      }
      final choice = await showReadAloudVoicePicker(
        context,
        playback,
        liquid: _display.liquid,
      );
      if (choice == null || !_sameChapter(playback, roles)) return;
      await widget.onVoice(choice);
    } catch (error) {
      if (_sameChapter(playback, roles)) _showError(error);
    }
  }

  bool _sameChapter(SystemTtsPlayback playback, NarrationRoles roles) =>
      mounted && playback == tts && !playback.closed && playback.roles == roles;

  void _showError(Object error) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          error is FormatException
              ? error.message
              : SystemTts.errorMessage(error),
        ),
      ),
    );
  }

  Future<void> _setMode(NarrationRoles roles, bool multi) async {
    final playback = tts;
    if (!_sameChapter(playback, roles) || roles.enabled == multi) return;
    try {
      await playback.applyRoles(roles.draft()..enabled = multi);
    } catch (error) {
      if (_sameChapter(playback, roles)) _showError(error);
    }
  }

  Future<void> _refresh() async {
    if (tts.closed || tts.loading) return;
    final at = tts.physicalSpokenOffset;
    await tts.openChapter(
      tts.index,
      offset: at,
      autoplay: tts.wantPlay,
      refresh: true,
    );
  }

  Future<void> _more() async {
    final playback = tts;
    final action = await showReadAloudMore(
      context,
      playback: playback,
      display: _display,
      dialogue: _page == _Page.dialogue,
      previewHeight: (height) {
        if (mounted && _dialoguePreview != height) {
          setState(() => _dialoguePreview = height);
          _scheduleHide();
        }
      },
    );
    if (!mounted || tts != playback || tts.closed) return;
    switch (action) {
      case ReadAloudAction.speed:
        await showTtsLiveControlSheet(context, tts);
      case ReadAloudAction.music:
        await showReadAloudMusic(context, tts, liquid: _display.liquid);
      case ReadAloudAction.engine:
        await showReadAloudEngineManager(context, liquid: _display.liquid);
      case ReadAloudAction.stop:
        tts.onStop();
        await Navigator.maybePop(context);
      case null:
        break;
    }
  }

  Future<void> _mode() async {
    final playback = tts;
    bool engineSettings = false, saving = false;
    String? message;
    Future<void> configure(
      StateSetter refresh,
      BuildContext sheet,
      Future<void> Function() change,
    ) async {
      if (saving || playback.closed) return;
      refresh(() {
        saving = true;
        message = null;
      });
      try {
        await change();
      } catch (_) {
        message = '未能应用设置，请检查当前章节与朗读引擎';
      } finally {
        if (sheet.mounted) refresh(() => saving = false);
      }
    }

    final theme = HomePalette.of(context).eink ? AudioPageTheme.eink : _night;
    Widget modeCard(bool multi) {
      final roles = playback.roles;
      final active = roles?.enabled == multi;
      final accent = theme == _night ? const Color(0xffffb46b) : theme.ink;
      return Expanded(
        child: Semantics(
          selected: active,
          button: true,
          child: Material(
            color: active ? accent.withValues(alpha: .12) : theme.card,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(
                color: active ? accent : theme.muted.withValues(alpha: .24),
                width: active ? 1.5 : 1,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: ValueKey(
                multi ? 'audio-read-aloud-multi' : 'audio-read-aloud-single',
              ),
              onTap: roles == null
                  ? null
                  : () => Navigator.pop<VoidCallback>(
                      context,
                      () => _setMode(roles, multi),
                    ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 5,
                  vertical: 16,
                ),
                child: Column(
                  children: [
                    Icon(
                      multi ? LucideIcons.users : LucideIcons.user_round,
                      size: 24,
                      color: active ? accent : theme.muted,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      multi ? '多人朗读' : '单人朗读',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: active ? accent : theme.ink,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      multi ? '多角色朗读' : '单一音色朗读',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: theme.muted, fontSize: 12),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget option(
      IconData icon,
      String label,
      VoidCallback action, {
      String? value,
      Key? key,
    }) => InkWell(
      key: key,
      onTap: () => Navigator.pop<VoidCallback>(context, action),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 17, horizontal: 10),
        child: Row(
          children: [
            Icon(icon, size: 21, color: theme.muted),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                label,
                style: TextStyle(fontSize: 16, color: theme.ink),
              ),
            ),
            if (value != null)
              Expanded(
                child: Text(
                  value,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 14, color: theme.muted),
                ),
              ),
            const SizedBox(width: 7),
            Icon(Icons.chevron_right, size: 19, color: theme.muted),
          ],
        ),
      ),
    );
    final action = await showModalBottomSheet<VoidCallback>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .8,
      ),
      backgroundColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => ReadAloudGlassSurface(
        eink: theme == AudioPageTheme.eink,
        liquid: _display.liquid,
        child: StatefulBuilder(
          builder: (sheet, refresh) => ListenableBuilder(
            listenable: playback,
            builder: (context, _) {
              final roles = playback.roles;
              return PopScope<VoidCallback>(
                canPop: !engineSettings,
                onPopInvokedWithResult: (popped, _) {
                  if (!popped && engineSettings) {
                    refresh(() => engineSettings = false);
                  }
                },
                child: SafeArea(
                  top: false,
                  child: SingleChildScrollView(
                    key: PageStorageKey('read-aloud-mode-$engineSettings'),
                    padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 34,
                          height: 4,
                          decoration: BoxDecoration(
                            color: theme.muted.withValues(alpha: .45),
                            borderRadius: BorderRadius.circular(5),
                          ),
                        ),
                        const SizedBox(height: 18),
                        Row(
                          children: [
                            IconButton(
                              tooltip: engineSettings ? '返回朗读模式' : '关闭朗读模式',
                              onPressed: () => engineSettings
                                  ? refresh(() => engineSettings = false)
                                  : Navigator.pop(sheetContext),
                              icon: Icon(
                                engineSettings ? Icons.arrow_back : Icons.close,
                                color: theme.muted,
                              ),
                            ),
                            Expanded(
                              child: Text(
                                engineSettings ? '引擎设置' : '朗读模式',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w600,
                                  color: theme.ink,
                                ),
                              ),
                            ),
                            if (engineSettings)
                              const SizedBox(width: 48)
                            else
                              IconButton(
                                tooltip: '引擎设置',
                                icon: Icon(
                                  Icons.settings_outlined,
                                  color: theme.muted,
                                ),
                                onPressed: () =>
                                    refresh(() => engineSettings = true),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        if (engineSettings) ...[
                          option(
                            Icons.tune,
                            '切换朗读引擎',
                            widget.onSwitchEngine,
                            value: playback.httpRule?.name ?? '系统朗读',
                          ),
                          option(
                            Icons.settings_voice_outlined,
                            '引擎管理',
                            () => showReadAloudEngineManager(
                              this.context,
                              liquid: _display.liquid,
                            ),
                          ),
                          option(
                            Icons.settings_outlined,
                            '朗读设置',
                            widget.onSettings,
                          ),
                          ReadAloudPrefetchConcurrencyControl(tts: playback),
                        ] else ...[
                          Row(
                            children: [
                              modeCard(false),
                              const SizedBox(width: 12),
                              modeCard(true),
                            ],
                          ),
                          const SizedBox(height: 12),
                          if (roles != null && !roles.enabled)
                            option(
                              Icons.record_voice_over_outlined,
                              '发音人',
                              _voice,
                              value: _voiceLabel,
                            ),
                          option(
                            Icons.tune,
                            '朗读引擎',
                            widget.onSwitchEngine,
                            value: tts.httpRule?.name ?? '系统朗读',
                            key: const ValueKey('audio-read-aloud-engine'),
                          ),
                          if (roles != null && roles.enabled)
                            option(
                              LucideIcons.users,
                              '角色配音',
                              _voice,
                              value: '本章 ${roles.lines.length} 句对白',
                            ),
                          if (roles != null && roles.enabled) ...[
                            SwitchListTile(
                              key: const ValueKey('read-aloud-stage-voices'),
                              title: const Text('分阶段配音'),
                              subtitle: const Text('自动配音随人物年龄变化，手选声音全书固定'),
                              value: roles.stagedVoices,
                              onChanged: saving
                                  ? null
                                  : (enabled) => configure(
                                      refresh,
                                      sheet,
                                      () => playback.applyRoles(
                                        roles.draft()..stagedVoices = enabled,
                                      ),
                                    ),
                            ),
                            if (playback.supportsThought)
                              SwitchListTile(
                                key: const ValueKey(
                                  'read-aloud-thought-effect',
                                ),
                                title: const Text('心声音效'),
                                subtitle: const Text('为角色的内心独白加上轻混响'),
                                value: playback.thoughtEnabled,
                                onChanged: saving
                                    ? null
                                    : (enabled) => configure(
                                        refresh,
                                        sheet,
                                        () =>
                                            playback.setThoughtEnabled(enabled),
                                      ),
                              ),
                            if (message != null) Text(message!),
                          ],
                          if (roles != null && roles.enabled)
                            option(
                              Icons.view_list_outlined,
                              '本章分镜',
                              () => showReadAloudStoryboard(
                                this.context,
                                playback,
                                liquid: _display.liquid,
                              ),
                              value: roles.storyboard == null ? '本地识别' : '已缓存',
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    if (action != null && mounted && tts == playback && !playback.closed) {
      action();
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final theme = palette.eink ? AudioPageTheme.eink : _night;
    final animate = !palette.eink && !MediaQuery.disableAnimationsOf(context);
    final size = MediaQuery.sizeOf(context);
    final paging = _display[ReadAloudOption.pages];
    final wide =
        paging &&
        size.width >= 840 &&
        size.height >= 480 &&
        size.width > size.height;
    final pages = [
      if (paging && tts.roles?.enabled == true) _Page.dialogue,
      _Page.cover,
      if (paging && !wide) _Page.text,
    ];
    if (_lastPages.length != pages.length ||
        !_lastPages.every(pages.contains)) {
      _lastPages = pages;
      if (!pages.contains(_page)) _page = _Page.cover;
      _restoringPage = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _lastPages != pages) return;
        if (_pages.hasClients) _pages.jumpToPage(pages.indexOf(_page));
        _restoringPage = false;
      });
    }
    final previewing = _dialoguePreview > 0;
    final controls = (_expanded || _assistive) && !previewing;
    final canHide = _display[ReadAloudOption.autoHide] && !_assistive;

    void jump(_Page page) {
      final index = pages.indexOf(page);
      if (index < 0 || !_pages.hasClients) return;
      if (animate && (index - pages.indexOf(_page)).abs() == 1) {
        _pages.animateToPage(
          index,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        );
      } else {
        _pages.jumpToPage(index);
      }
    }

    Widget toolbar(Widget child, {required bool top}) =>
        TweenAnimationBuilder<double>(
          tween: Tween(end: controls ? 1 : 0),
          duration: animate && !previewing
              ? Duration(milliseconds: controls ? 210 : 160)
              : Duration.zero,
          curve: Curves.easeOutCubic,
          builder: (context, value, child) => value == 0
              ? const SizedBox.shrink()
              : ClipRect(
                  child: Align(
                    alignment: top
                        ? Alignment.bottomCenter
                        : Alignment.topCenter,
                    heightFactor: value,
                    child: Opacity(opacity: value, child: child),
                  ),
                ),
          child: child,
        );

    Widget controlsPane(BoxConstraints bounds) {
      final height = bounds.maxHeight;
      final scale = (height / 940).clamp(.78, 1.08);
      final extra = (MediaQuery.textScalerOf(context).scale(16) - 16).clamp(
        0.0,
        28.0,
      );
      final minHeight = 605.0 + extra * 16;
      return SingleChildScrollView(
        key: const ValueKey('audio-read-aloud-body'),
        child: Center(
          child: SizedBox(
            width: math.min(520.0, bounds.maxWidth),
            height: previewing
                ? math.max(160, height - _dialoguePreview)
                : math.max(height, controls ? minHeight : 260 + extra * 4),
            child: Column(
              children: [
                toolbar(_header(theme, pages, _page, jump), top: true),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, viewport) {
                      if (!wide) _layoutPages(context, viewport);
                      return PageView(
                        controller: _pages,
                        physics: pages.length == 1 || previewing
                            ? const NeverScrollableScrollPhysics()
                            : null,
                        onPageChanged: (index) {
                          if (!_restoringPage && index < pages.length) {
                            setState(() => _page = pages[index]);
                            _scheduleHide(restart: true);
                          }
                        },
                        children: [
                          for (final page in pages)
                            KeyedSubtree(
                              key: ValueKey(page),
                              child: switch (page) {
                                _Page.cover => _coverPage(
                                  theme,
                                  scale,
                                  canHide
                                      ? _toggleControls
                                      : () => jump(_Page.text),
                                ),
                                _Page.text => _textPage(theme, dialogue: false),
                                _Page.dialogue => _textPage(
                                  theme,
                                  dialogue: true,
                                ),
                              },
                            ),
                        ],
                      );
                    },
                  ),
                ),
                toolbar(
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(height: 21 * scale),
                      _tools(theme, scale),
                      SizedBox(height: 88 * scale, child: _progress(theme)),
                      _transport(theme, scale),
                      SizedBox(height: 24 * scale),
                      _speaker(theme),
                      SizedBox(height: 24 * scale),
                    ],
                  ),
                  top: false,
                ),
              ],
            ),
          ),
        ),
      );
    }

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: palette.eink
          ? SystemUiOverlayStyle.dark
          : SystemUiOverlayStyle.light,
      child: Listener(
        onPointerDown: (_) {
          _touches++;
          _scheduleHide();
        },
        onPointerCancel: _releasePointer,
        onPointerUp: _releasePointer,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: canHide ? _toggleControls : null,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ReadAloudBackdrop(
                book: tts.book,
                eink: palette.eink,
                oled: palette.oled,
              ),
              Material(
                type: MaterialType.transparency,
                child: SafeArea(
                  child: wide
                      ? Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 28),
                          child: Row(
                            children: [
                              Expanded(
                                flex: 2,
                                child: LayoutBuilder(
                                  builder: (_, bounds) => controlsPane(bounds),
                                ),
                              ),
                              const SizedBox(width: 24),
                              Expanded(
                                flex: 3,
                                child: LayoutBuilder(
                                  builder: (context, viewport) {
                                    _layoutPages(context, viewport);
                                    return _textPage(theme, dialogue: false);
                                  },
                                ),
                              ),
                            ],
                          ),
                        )
                      : LayoutBuilder(
                          builder: (_, bounds) => controlsPane(bounds),
                        ),
                ),
              ),
              if (!controls && !previewing)
                Positioned(
                  bottom: 16,
                  right: 22,
                  child: SafeArea(
                    child: Material(
                      color: theme == _night
                          ? const Color(0xcc322920)
                          : theme.canvas,
                      shape: CircleBorder(
                        side: BorderSide(
                          color: theme.muted.withValues(
                            alpha: palette.eink ? 1 : .35,
                          ),
                        ),
                      ),
                      child: Tooltip(
                        message: '展开控制栏，长按播放或暂停',
                        child: InkWell(
                          key: const ValueKey('read-aloud-expand'),
                          customBorder: const CircleBorder(),
                          onTap: _toggleControls,
                          onLongPress: tts.toggle,
                          child: SizedBox.square(
                            dimension: 48,
                            child: Icon(Icons.expand_less, color: theme.ink),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(
    AudioPageTheme theme,
    List<_Page> pages,
    _Page selected,
    ValueChanged<_Page> jump,
  ) {
    Widget circle(
      String tooltip,
      IconData icon,
      VoidCallback action, {
      Key? key,
      bool active = false,
    }) => IconButton(
      key: key,
      tooltip: tooltip,
      onPressed: action,
      icon: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: theme.card,
          border: theme == AudioPageTheme.eink
              ? Border.all(color: theme.ink)
              : null,
        ),
        child: SizedBox.square(
          dimension: 42,
          child: Icon(icon, size: 24, color: active ? theme.accent : theme.ink),
        ),
      ),
      padding: const EdgeInsets.all(3),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Row(
        children: [
          circle(
            '收起',
            LucideIcons.chevron_down,
            () => Navigator.maybePop(context),
          ),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: AudioPlaybackModeTabs(
                    readAloud: true,
                    ink: theme.ink,
                    muted: theme.muted,
                    onChanged: (readAloud) =>
                        readAloud ? jump(_Page.cover) : widget.onListen(),
                  ),
                ),
                if (pages.length > 1)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final page in pages)
                        Semantics(
                          label: switch (page) {
                            _Page.cover => '封面',
                            _Page.text => '正文',
                            _Page.dialogue => '对白',
                          },
                          selected: page == selected,
                          button: true,
                          child: InkWell(
                            key: ValueKey('audio-read-aloud-page-${page.name}'),
                            onTap: () => jump(page),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(7, 8, 7, 9),
                              child: Container(
                                width: page == selected ? 25 : 6,
                                height: 5.5,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(6),
                                  color: page == selected
                                      ? theme.ink.withValues(alpha: .83)
                                      : theme.muted.withValues(alpha: .42),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
          if (tts.supportsMix)
            circle(
              '配乐',
              Icons.music_note_rounded,
              () => showReadAloudMusic(context, tts, liquid: _display.liquid),
              key: const ValueKey('audio-read-aloud-music'),
              active: tts.mix.enabled,
            )
          else
            const SizedBox(width: 48),
        ],
      ),
    );
  }

  Widget _coverPage(AudioPageTheme theme, double scale, VoidCallback showText) {
    final current = _cues.isEmpty ? null : _cues[_preview ?? _current];
    final text =
        tts.error ??
        (current == null
            ? (tts.loading ? '正在准备朗读…' : '暂无可朗读正文')
            : tts.spokenText.substring(current.start, current.end).trim());
    final cover = _display[ReadAloudOption.cover];
    final subtitle = _display[ReadAloudOption.subtitle] || tts.error != null;
    final simple = _display[ReadAloudOption.simple];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 30),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (cover)
            Expanded(
              flex: 108,
              child: Center(
                child: AspectRatio(
                  aspectRatio: 357 / 507,
                  child: RepaintBoundary(
                    child: ReadAloudCover(
                      key: const ValueKey('audio-read-aloud-cover'),
                      book: tts.book,
                      eink: theme == AudioPageTheme.eink,
                    ),
                  ),
                ),
              ),
            ),
          if (_display[ReadAloudOption.bookName])
            Padding(
              padding: EdgeInsets.only(top: 20 * scale, bottom: 29 * scale),
              child: Text(
                tts.book.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: theme.ink,
                  fontWeight: FontWeight.w500,
                  fontSize: 21,
                  height: 1.35,
                  letterSpacing: .8,
                ),
              ),
            ),
          if (subtitle)
            Expanded(
              flex: simple ? 56 : 100,
              child: Material(
                key: ValueKey(simple ? 'read-aloud-simple' : 'read-aloud-card'),
                color: simple
                    ? Colors.transparent
                    : theme == _night
                    ? const Color(0x66382e27)
                    : theme.canvas,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                  side: simple || theme == _night
                      ? BorderSide.none
                      : BorderSide(color: theme.ink),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: showText,
                  child: SizedBox.expand(
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: simple ? 2 : 15 * scale,
                      ),
                      child: Column(
                        children: [
                          Text(
                            tts.chapterTitle,
                            maxLines: 1,
                            textAlign: TextAlign.center,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: simple ? 13 : 19,
                              height: 1.45,
                              letterSpacing: .5,
                              color: simple && theme == _night
                                  ? const Color(0xffacddfb)
                                  : theme.ink,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          Expanded(
                            child: _FollowingCaption(
                              key: ValueKey((tts.speechId, current?.start)),
                              text: text,
                              offset: current == null || _preview != null
                                  ? 0
                                  : tts.spokenOffset - current.start,
                              theme: theme,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _characterLines(String name, AudioPageTheme theme) async {
    final playback = tts;
    final roles = playback.roles;
    if (roles == null || !roles.enabled) return;
    final cues = _cues;
    final indices = [
      for (var i = 0; i < cues.length; i++)
        if (roles.roleFor(cues[i].line) == name) i,
    ];
    final target = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: theme == _night ? const Color(0xff201b17) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheet) => SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheet).height * .7,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 12),
                child: Text(
                  '$name · 本章台词',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: theme.ink,
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: indices.length,
                  itemBuilder: (_, i) {
                    final index = indices[i];
                    final cue = cues[index];
                    return ListTile(
                      key: ValueKey('audio-read-aloud-line-$i'),
                      leading: Icon(
                        Icons.play_circle_outline,
                        color: theme.muted,
                      ),
                      title: Text(
                        roles.text.substring(cue.start, cue.end).trim(),
                        style: DefaultTextStyle.of(
                          sheet,
                        ).style.copyWith(color: theme.ink),
                      ),
                      onTap: () => Navigator.pop(sheet, index),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (target != null && _sameChapter(playback, roles) && cues == _cues) {
      _seek(target);
    }
  }

  Widget _textPage(AudioPageTheme theme, {required bool dialogue}) {
    final current = _preview ?? _current;
    final roles = tts.roles;
    final enabled = tts.canSeekSentence && _cues.isNotEmpty;
    Widget step(bool next) {
      final target = current + (next ? 1 : -1);
      return TextButton(
        key: ValueKey(
          next
              ? 'audio-read-aloud-next-sentence'
              : 'audio-read-aloud-previous-sentence',
        ),
        onPressed: enabled && target >= 0 && target < _cues.length
            ? () => _seek(target)
            : null,
        style: TextButton.styleFrom(
          foregroundColor: theme.ink,
          disabledForegroundColor: theme.muted.withValues(alpha: .45),
        ),
        child: Text(next ? '下句' : '上句'),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 12, 22, 0),
      child: Column(
        children: [
          if (!dialogue)
            Text(
              tts.chapterTitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: theme.ink,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
          Expanded(
            child: _cues.isEmpty
                ? Center(
                    child: Text(
                      tts.error ?? '正在准备朗读…',
                      style: TextStyle(color: theme.muted),
                    ),
                  )
                : _ReadAloudTranscript(
                    key: ValueKey((tts, tts.speechId, dialogue)),
                    text: tts.spokenText,
                    cues: _cues,
                    current: current,
                    theme: theme,
                    onSeek: enabled ? _seek : null,
                    speaker: dialogue && roles != null ? roles.roleFor : null,
                    display: _display,
                    rightSpeaker: _rightSpeaker,
                    spokenOffset: tts.spokenOffset,
                    precise: tts.preciseSpeechProgress,
                    onCharacter: (name) => _characterLines(name, theme),
                    onCorrect: (line) => showReadAloudRoles(
                      context,
                      tts,
                      liquid: _display.liquid,
                      correctLine: line,
                    ),
                  ),
          ),
          if (_dialoguePreview == 0 && _expanded)
            Row(
              children: [
                step(false),
                Expanded(
                  child: Center(
                    child: Text(
                      _cues.isEmpty
                          ? ''
                          : '第 ${current + 1} / ${_cues.length} 句',
                      key: const ValueKey('audio-read-aloud-position'),
                      style: TextStyle(color: theme.muted, fontSize: 13),
                    ),
                  ),
                ),
                step(true),
              ],
            ),
        ],
      ),
    );
  }

  Widget _tools(AudioPageTheme theme, double scale) {
    final diameter = 39.0 * scale;
    Widget tool(
      String label,
      IconData icon,
      VoidCallback? action, {
      Key? key,
    }) => Expanded(
      child: InkWell(
        key: key,
        onTap: action,
        borderRadius: BorderRadius.circular(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              height: diameter,
              width: diameter,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: theme.card,
                border: theme == AudioPageTheme.eink
                    ? Border.all(color: theme.ink)
                    : null,
              ),
              child: Icon(icon, color: theme.muted, size: 22 * scale),
            ),
            SizedBox(height: 10 * scale),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                style: TextStyle(
                  color: theme.muted,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  height: 1.2,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    final timer = sleepTimerLabel(
      chapters: tts.sleepChoice.chapters,
      remaining: tts.sleepRemaining,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 28),
      child: Row(
        children: [
          tool(
            tts.hasSleepTimer ? timer : '定时',
            LucideIcons.alarm_clock,
            _timer,
          ),
          tool(
            '${tts.rate.toStringAsFixed(1)}x',
            LucideIcons.gauge,
            () => showReadAloudSlider(
              context,
              tts,
              timer: false,
              liquid: _display.liquid,
            ),
          ),
          tool(
            '刷新',
            LucideIcons.rotate_cw,
            tts.loading ? null : _refresh,
            key: const ValueKey('audio-read-aloud-refresh'),
          ),
          tool('原文', LucideIcons.square_menu, widget.onOriginal),
          tool('更多', LucideIcons.ellipsis, _more),
        ],
      ),
    );
  }

  Widget _progress(AudioPageTheme theme) {
    final seekable = tts.canSeekSentence && _cues.length > 1;
    final current = _preview ?? _current;
    final end = tts.bufferedSpeechOffset;
    var buffered = current;
    while (buffered + 1 < _cues.length && _cues[buffered + 1].end <= end) {
      buffered++;
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 28),
      child: SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: 4,
          trackShape: const RoundedRectSliderTrackShape(),
          thumbShape: const _NarrationThumb(),
          overlayColor: theme.accent.withValues(alpha: .16),
          inactiveTrackColor: theme.line,
          activeTrackColor: theme.accent,
          secondaryActiveTrackColor: theme.muted.withValues(
            alpha: theme == AudioPageTheme.eink ? 1 : .24,
          ),
          thumbColor: theme.accent,
          disabledInactiveTrackColor: theme.line,
          disabledThumbColor: theme.accent,
        ),
        child: Slider(
          key: const ValueKey('audio-read-aloud-progress'),
          min: 0,
          max: math.max(1, _cues.length - 1).toDouble(),
          value: current.toDouble(),
          secondaryTrackValue: buffered.toDouble(),
          semanticFormatterCallback: (v) => '第 ${v.round() + 1} 句',
          onChanged: seekable
              ? (v) => setState(() => _preview = v.round())
              : null,
          onChangeEnd: seekable
              ? (v) {
                  setState(() => _preview = null);
                  _seek(v.round());
                }
              : null,
        ),
      ),
    );
  }

  Widget _transport(AudioPageTheme theme, double scale) {
    Widget edge(String label, IconData icon, VoidCallback action, {Key? key}) =>
        Expanded(
          child: InkWell(
            key: key,
            onTap: action,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 18, color: theme.muted),
                  const SizedBox(height: 1),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.15,
                      color: theme.muted,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
    Widget chapter(bool next) {
      final target = tts.directoryIndex + (next ? 1 : -1);
      return Expanded(
        child: IconButton(
          key: ValueKey(
            next
                ? 'audio-read-aloud-next-chapter'
                : 'audio-read-aloud-previous-chapter',
          ),
          tooltip: next ? '下一章' : '上一章',
          onPressed:
              !tts.loading && target >= 0 && target < tts.directory.length
              ? () => tts.openDirectoryEntry(target, autoplay: tts.wantPlay)
              : null,
          color: theme.ink,
          disabledColor: theme.muted.withValues(alpha: .55),
          icon: Icon(next ? Icons.skip_next : Icons.skip_previous, size: 24),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 39),
      child: Material(
        color: theme == _night ? const Color(0xb326211d) : theme.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: theme == AudioPageTheme.eink
              ? BorderSide(color: theme.ink)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          height:
              math.max(52, 54 * scale) +
              math.max(0, MediaQuery.textScalerOf(context).scale(12) - 12),
          child: Row(
            children: [
              edge(
                '模式',
                LucideIcons.sliders_horizontal,
                _mode,
                key: const ValueKey('audio-read-aloud-mode'),
              ),
              chapter(false),
              Expanded(
                child: IconButton(
                  key: const ValueKey('audio-read-aloud-toggle'),
                  tooltip: tts.wantPlay ? '暂停朗读' : '继续朗读',
                  onPressed: tts.toggle,
                  padding: EdgeInsets.zero,
                  icon: tts.loading
                      ? SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(
                            color: theme.ink,
                            strokeWidth: 2,
                          ),
                        )
                      : Icon(
                          tts.wantPlay ? Icons.pause : Icons.play_arrow,
                          size: 27,
                          color: theme.ink,
                        ),
                ),
              ),
              chapter(true),
              edge('目录', Icons.toc_rounded, _directory),
            ],
          ),
        ),
      ),
    );
  }

  Widget _speaker(AudioPageTheme theme) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 42),
    child: TextButton.icon(
      key: const ValueKey('audio-read-aloud-speaker'),
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 36),
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
        backgroundColor: theme == _night ? const Color(0x9927201b) : theme.card,
        foregroundColor: theme.ink,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(9),
          side: theme == AudioPageTheme.eink
              ? BorderSide(color: theme.ink)
              : BorderSide.none,
        ),
      ),
      onPressed: tts.roles == null ? null : _voice,
      icon: Icon(LucideIcons.user_round, size: 15, color: theme.muted),
      label: Text(
        tts.roles?.enabled == true ? '角色配音' : '发音人 · $_voiceLabel',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w500,
          letterSpacing: .3,
        ),
      ),
    ),
  );
}

class _NarrationThumb extends SliderComponentShape {
  const _NarrationThumb();
  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) =>
      const Size.square(24);
  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    context.canvas.drawCircle(center, 12, Paint()..color = Colors.white);
    context.canvas.drawCircle(
      center,
      8,
      Paint()..color = sliderTheme.thumbColor!,
    );
  }
}

class _FollowingCaption extends StatefulWidget {
  const _FollowingCaption({
    super.key,
    required this.text,
    required this.offset,
    required this.theme,
  });
  final String text;
  final int offset;
  final AudioPageTheme theme;
  @override
  State<_FollowingCaption> createState() => _FollowingCaptionState();
}

class _FollowingCaptionState extends State<_FollowingCaption> {
  final _scroll = ScrollController(keepScrollOffset: false);
  final _paragraph = GlobalKey();
  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _follow() {
    if (!mounted ||
        !_scroll.hasClients ||
        _scroll.position.maxScrollExtent <= 0 ||
        _scroll.position.isScrollingNotifier.value) {
      return;
    }
    final render = _paragraph.currentContext?.findRenderObject();
    if (render is! RenderParagraph || !render.hasSize) return;
    final offset = widget.offset.clamp(0, widget.text.length);
    final caret = render.getOffsetForCaret(
      TextPosition(offset: offset),
      Rect.zero,
    );
    final y = (caret.dy - _scroll.position.viewportDimension * .36).clamp(
      0.0,
      _scroll.position.maxScrollExtent,
    );
    if ((y - _scroll.offset).abs() < 1) return;
    if (widget.theme == AudioPageTheme.eink ||
        MediaQuery.disableAnimationsOf(context)) {
      _scroll.jumpTo(y);
    } else {
      _scroll.animateTo(
        y,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    WidgetsBinding.instance.addPostFrameCallback((_) => _follow());
  }

  @override
  void didUpdateWidget(_FollowingCaption oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.offset != oldWidget.offset || widget.text != oldWidget.text) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _follow());
    }
  }

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      key: const ValueKey('read-aloud-caption-scroll'),
      controller: _scroll,
      child: KeyedSubtree(
        key: _paragraph,
        child: Text(
          widget.text,
          key: const ValueKey('audio-read-aloud-caption'),
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 18,
            height: 1.6,
            fontWeight: FontWeight.w500,
            color: widget.theme.ink.withValues(alpha: .92),
          ),
        ),
      ),
    ),
  );
}

class _ReadAloudTranscript extends StatefulWidget {
  const _ReadAloudTranscript({
    super.key,
    required this.text,
    required this.cues,
    required this.current,
    required this.theme,
    required this.onSeek,
    required this.speaker,
    required this.display,
    required this.rightSpeaker,
    required this.spokenOffset,
    required this.precise,
    required this.onCharacter,
    required this.onCorrect,
  });

  final String text;
  final List<_ReadAloudCue> cues;
  final int current;
  final AudioPageTheme theme;
  final ValueChanged<int>? onSeek;
  final String Function(int?)? speaker;
  final ReadAloudDisplay display;
  final String? rightSpeaker;
  final int spokenOffset;
  final bool precise;
  final ValueChanged<String> onCharacter;
  final ValueChanged<int> onCorrect;

  @override
  State<_ReadAloudTranscript> createState() => _ReadAloudTranscriptState();
}

class _ReadAloudTranscriptState extends State<_ReadAloudTranscript> {
  final _scroll = ScrollController(keepScrollOffset: false);
  final _center = UniqueKey();
  final _activeText = GlobalKey();
  int? _browsing;

  void _trackActiveLine() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_scroll.hasClients ||
          _browsing != null ||
          widget.cues.isEmpty) {
        return;
      }
      final p = _activeText.currentContext?.findRenderObject();
      if (p is! RenderParagraph || !p.hasSize) return;
      final cue = widget.cues[widget.current];
      final name = widget.speaker?.call(cue.line);
      final prefix = name != null && cue.line != null ? name.length + 1 : 0;
      final pos = (widget.spokenOffset - cue.start + prefix).clamp(
        0,
        p.text.toPlainText().length,
      );
      final caret = p.getOffsetForCaret(TextPosition(offset: pos), Rect.zero);
      final viewport = _scroll.position.viewportDimension;
      final allowed =
          viewport *
          (widget.speaker == null
              ? 0.50
              : widget.display[ReadAloudOption.reveal]
              ? 0.18
              : 0.34);
      final target = (caret.dy - allowed)
          .clamp(0.0, math.max(0.0, _scroll.position.maxScrollExtent))
          .toDouble();
      if ((_scroll.offset - target).abs() < 1) return;
      if (widget.theme == AudioPageTheme.eink ||
          MediaQuery.disableAnimationsOf(context)) {
        _scroll.jumpTo(target);
      } else {
        _scroll.animateTo(
          target,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _trackActiveLine();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_ReadAloudTranscript oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text ||
        widget.cues.length != oldWidget.cues.length ||
        _browsing == null && widget.current != oldWidget.current) {
      _browsing = null;
      if (_scroll.hasClients) _scroll.jumpTo(0);
    }
    if (_browsing == null &&
        (widget.spokenOffset != oldWidget.spokenOffset ||
            widget.current != oldWidget.current)) {
      _trackActiveLine();
    }
  }

  void _follow() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() => _browsing = null);
    _trackActiveLine();
  }

  @override
  Widget build(BuildContext context) {
    final display = widget.display;
    final isDialogue = widget.speaker != null;
    final reveal = isDialogue && display[ReadAloudOption.reveal];
    final count = reveal ? widget.current + 1 : widget.cues.length;
    final center = (_browsing ?? widget.current).clamp(0, count - 1);
    final avatarSize = display.scale(DialogueScale.avatar).toDouble();
    final opacity = 1 - display.scale(DialogueScale.transparency) / 100;
    Widget row(int i) {
      final cue = widget.cues[i];
      final active = i == widget.current;
      final name = widget.speaker?.call(cue.line);
      final dialogue = name != null && cue.line != null;
      final right =
          dialogue &&
          display[ReadAloudOption.separateSides] &&
          name == widget.rightSpeaker;
      var text = widget.text.substring(cue.start, cue.end).trim();
      if (reveal && active && widget.precise) {
        final length = (widget.spokenOffset - cue.start + 1).clamp(
          0,
          text.length,
        );
        var end = 0;
        for (final ch in text.characters) {
          if (end >= length) break;
          end += ch.length;
        }
        text = text.substring(0, end);
      }
      final accent = widget.theme == _night
          ? const Color(0xffffbe81)
          : widget.theme.ink;
      final bubble = Semantics(
        selected: active,
        button: widget.onSeek != null,
        child: InkWell(
          key: ValueKey('audio-read-aloud-cue-$i'),
          onTap: widget.onSeek == null
              ? null
              : () {
                  if (_browsing != null) _follow();
                  widget.onSeek!(i);
                },
          onLongPress: dialogue ? () => widget.onCorrect(cue.line!) : null,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            padding: EdgeInsets.symmetric(
              vertical: 11,
              horizontal: dialogue ? 14 : 2,
            ),
            decoration: !dialogue
                ? null
                : BoxDecoration(
                    color: widget.theme == AudioPageTheme.eink
                        ? Colors.white
                        : (active
                                  ? const Color(0xff906038)
                                  : const Color(0xff625449))
                              .withValues(alpha: opacity),
                    borderRadius: BorderRadius.only(
                      topLeft: Radius.circular(right ? 16 : 4),
                      topRight: Radius.circular(right ? 4 : 16),
                      bottomLeft: const Radius.circular(16),
                      bottomRight: const Radius.circular(16),
                    ),
                    border: Border.all(
                      color: active
                          ? accent
                          : widget.theme.muted.withValues(alpha: .18),
                    ),
                  ),
            child: Text.rich(
              TextSpan(
                children: [
                  if (dialogue)
                    TextSpan(
                      text: '$name\n',
                      style: TextStyle(
                        color: accent,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  TextSpan(text: text),
                ],
              ),
              key: active ? _activeText : null,
              style: TextStyle(
                fontSize: isDialogue
                    ? display.scale(DialogueScale.font).toDouble()
                    : 19,
                height: 1.75,
                fontWeight: active ? FontWeight.w700 : FontWeight.w400,
                color: active ? widget.theme.ink : widget.theme.muted,
              ),
            ),
          ),
        ),
      );
      if (!dialogue) return bubble;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          textDirection: right ? TextDirection.rtl : TextDirection.ltr,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            IconButton(
              tooltip: '查看$name的台词',
              onPressed: () => widget.onCharacter(name),
              padding: EdgeInsets.zero,
              icon: CircleAvatar(
                radius: avatarSize / 2,
                backgroundColor: accent.withValues(alpha: .18),
                foregroundColor: accent,
                child: Text(
                  name.characters.first,
                  style: DefaultTextStyle.of(
                    context,
                  ).style.copyWith(color: accent, fontSize: 16),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Flexible(child: bubble),
          ],
        ),
      );
    }

    final transcript = NotificationListener<UserScrollNotification>(
      onNotification: (event) {
        if (event.direction != ScrollDirection.idle && _browsing == null) {
          setState(() => _browsing = center);
        }
        return false;
      },
      child: CustomScrollView(
        key: const ValueKey('audio-read-aloud-transcript'),
        controller: _scroll,
        center: _center,
        anchor: !isDialogue
            ? .28
            : reveal
            ? .61
            : .45,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverList.builder(
            itemCount: center,
            itemBuilder: (_, i) => row(center - 1 - i),
          ),
          SliverList.builder(
            key: _center,
            itemCount: count - center,
            itemBuilder: (_, i) => row(center + i),
          ),
        ],
      ),
    );
    return Stack(
      children: [
        if (widget.theme == AudioPageTheme.eink)
          transcript
        else
          ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (rect) => const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: [0, .07, .93, 1],
              colors: [
                Colors.transparent,
                Colors.black,
                Colors.black,
                Colors.transparent,
              ],
            ).createShader(rect),
            child: transcript,
          ),
        if (_browsing != null)
          Positioned(
            right: 0,
            bottom: 0,
            child: FilledButton.tonalIcon(
              onPressed: _follow,
              style: FilledButton.styleFrom(
                backgroundColor: widget.theme == _night
                    ? const Color(0xff39291c)
                    : Colors.white,
                foregroundColor: widget.theme.ink,
              ),
              icon: const Icon(LucideIcons.locate, size: 16),
              label: const Text('回到当前句'),
            ),
          ),
      ],
    );
  }
}

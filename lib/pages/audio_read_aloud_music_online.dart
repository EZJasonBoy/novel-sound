import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../services/music/music_models.dart';
import '../services/music/music_online_controller.dart';
import '../services/narration_mix.dart';
import '../services/read_aloud_music.dart';

Future<bool?> showReadAloudMusicLoginDialog(
  BuildContext context,
  MusicOnlineController controller,
) => showDialog<bool>(
  context: context,
  builder: (_) => ReadAloudMusicLoginDialog(controller: controller),
);

Future<bool?> showReadAloudMusicAccountDialog(
  BuildContext context,
  MusicOnlineController controller,
) => showDialog<bool>(
  context: context,
  builder: (_) => ReadAloudMusicAccountDialog(controller: controller),
);

String _musicTime(int? milliseconds) {
  final value = Duration(milliseconds: milliseconds ?? 0);
  if (value <= Duration.zero) return '--:--';
  return '${value.inMinutes}:${(value.inSeconds % 60).toString().padLeft(2, '0')}';
}

String _playlistKind(MusicPlaylist playlist) => switch (playlist.kind) {
  MusicPlaylistKind.system => '系统歌单',
  MusicPlaylistKind.owned => '我创建的',
  MusicPlaylistKind.collected => '我收藏的',
  MusicPlaylistKind.unknown => '其他歌单',
};

Widget _cover(String url, {double size = 44}) {
  final placeholder = SizedBox(
    width: size,
    height: size,
    child: const Icon(Icons.music_note),
  );
  if (url.isEmpty) return placeholder;
  return ClipRRect(
    borderRadius: BorderRadius.circular(8),
    child: Image.network(
      url,
      width: size,
      height: size,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => placeholder,
    ),
  );
}

/// Compact online search / playlist browser embedded in the background music
/// panel. All network operations live in [MusicOnlineController].
class ReadAloudOnlinePanel extends StatefulWidget {
  const ReadAloudOnlinePanel({
    super.key,
    required this.controller,
    required this.progress,
    required this.enabled,
    required this.onPreview,
    required this.onQueue,
    required this.onAddToPlaylist,
    required this.onLogin,
    required this.onAccount,
  });

  final MusicOnlineController controller;
  final ValueListenable<ReadAloudMusicProgress> progress;
  final bool enabled;
  final Future<void> Function(LocalNarrationTrack track) onPreview;
  final Future<void> Function(MusicTrack track, bool choose) onQueue;
  final Future<void> Function(MusicTrack track) onAddToPlaylist;
  final Future<void> Function() onLogin;
  final Future<void> Function() onAccount;

  @override
  State<ReadAloudOnlinePanel> createState() => _ReadAloudOnlinePanelState();
}

class _ReadAloudOnlinePanelState extends State<ReadAloudOnlinePanel> {
  final _search = TextEditingController();
  String _lastQuery = '';

  MusicOnlineController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _search.text = controller.query;
    _lastQuery = controller.query;
    controller.addListener(_controllerChanged);
  }

  @override
  void didUpdateWidget(covariant ReadAloudOnlinePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_controllerChanged);
      widget.controller.addListener(_controllerChanged);
      _search.text = widget.controller.query;
      _lastQuery = widget.controller.query;
    }
  }

  void _controllerChanged() {
    if (controller.query != _lastQuery) {
      _lastQuery = controller.query;
      if (_search.text != controller.query) _search.text = controller.query;
    }
  }

  @override
  void dispose() {
    controller.removeListener(_controllerChanged);
    _search.dispose();
    super.dispose();
  }

  Future<void> _submitSearch() async {
    final value = _search.text.trim();
    if (value.isEmpty) return;
    _showSearch();
    await controller.searchTracks(value);
  }

  void _showSearch() {
    if (controller.activePlaylist != null) controller.closePlaylist();
    controller.setShowPlaylists(false);
  }

  Future<void> _togglePlaylists() async {
    if (controller.showPlaylists) {
      _showSearch();
      return;
    }
    controller.setShowPlaylists(true);
    if (controller.loggedIn && controller.playlists.isEmpty) {
      await controller.loadPlaylists();
    }
  }

  Future<void> _createPlaylist() async {
    final title = TextEditingController();
    final created = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('新建歌单'),
        content: TextField(
          key: const ValueKey('music-playlist-title'),
          controller: title,
          maxLength: 40,
          autofocus: true,
          decoration: const InputDecoration(labelText: '歌单名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, title.text),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    title.dispose();
    if (created == null || !mounted) return;
    await controller.createPlaylist(created);
  }

  Future<void> _editPlaylist(MusicPlaylist playlist) async {
    final title = TextEditingController(text: playlist.title);
    final description = TextEditingController(text: playlist.description);
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('编辑歌单'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('music-playlist-edit-title'),
                controller: title,
                maxLength: 40,
                decoration: const InputDecoration(labelText: '歌单名称'),
              ),
              TextField(
                key: const ValueKey('music-playlist-edit-description'),
                controller: description,
                maxLength: 1000,
                maxLines: 3,
                decoration: const InputDecoration(labelText: '简介'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (saved == true && mounted) {
      await controller.editPlaylist(playlist, title.text, description.text);
    }
    title.dispose();
    description.dispose();
  }

  Future<void> _confirmRemovePlaylist(MusicPlaylist playlist) async {
    final unsubscribe =
        playlist.collected && controller.provider.supportsPlaylistUnsubscribe;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(unsubscribe ? '取消收藏歌单？' : '删除歌单？'),
        content: Text('「${playlist.title}」· ${playlist.trackCount} 首'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(unsubscribe ? '取消收藏' : '删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    if (unsubscribe) {
      await controller.unsubscribePlaylist(playlist);
    } else {
      await controller.deletePlaylist(playlist);
    }
  }

  Future<void> _confirmRemoveTrack(
    MusicPlaylist playlist,
    MusicTrack track,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('从歌单移除歌曲？'),
        content: Text('「${track.title}」将从「${playlist.title}」移除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await controller.removeFromPlaylist(playlist, [track]);
  }

  Widget _previewButton(MusicTrack track) {
    return ValueListenableBuilder<ReadAloudMusicProgress>(
      valueListenable: widget.progress,
      builder: (context, progress, _) {
        final queue = LocalNarrationTrack.fromMusicTrack(track);
        final preview = progress.preview;
        final same = preview?.trackId == queue.nativeTrackId;
        final playing = same && preview?.playing == true;
        final loading = same && preview?.loading == true;
        return IconButton(
          key: ValueKey('read-aloud-online-preview-${track.key}'),
          tooltip: playing
              ? '暂停试听'
              : loading
              ? '停止试听'
              : '试听',
          onPressed: !widget.enabled ? null : () => widget.onPreview(queue),
          icon: Icon(
            playing
                ? Icons.pause
                : loading
                ? Icons.stop
                : Icons.play_arrow,
            size: 20,
          ),
        );
      },
    );
  }

  Widget _trackTile(
    MusicTrack track, {
    MusicPlaylist? playlist,
    required bool allowRemove,
  }) {
    final actions = <PopupMenuEntry<String>>[
      const PopupMenuItem(value: 'select', child: Text('选为配乐')),
      const PopupMenuItem(value: 'queue', child: Text('加入队列')),
      if (playlist == null)
        const PopupMenuItem(value: 'playlist', child: Text('加入歌单')),
      if (allowRemove)
        const PopupMenuItem(value: 'remove', child: Text('从歌单移除')),
    ];
    Future<void> handle(String action) async {
      switch (action) {
        case 'select':
          await widget.onQueue(track, true);
        case 'queue':
          await widget.onQueue(track, false);
        case 'playlist':
          await widget.onAddToPlaylist(track);
        case 'remove':
          if (playlist != null) await _confirmRemoveTrack(playlist, track);
      }
    }

    return ListTile(
      key: ValueKey('read-aloud-online-track-${track.key}'),
      contentPadding: EdgeInsets.zero,
      onTap: widget.enabled ? () => widget.onQueue(track, false) : null,
      leading: _cover(track.coverUrl),
      title: Row(
        children: [
          Expanded(
            child: Text(
              track.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (track.isVip == true)
            Container(
              margin: const EdgeInsets.only(left: 6),
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                border: Border.all(
                  color: Theme.of(context).colorScheme.error,
                  width: 0.8,
                ),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                'VIP',
                style: TextStyle(
                  fontSize: 10,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
        ],
      ),
      subtitle: Text(
        [
          if (track.artist.isNotEmpty) track.artist,
          if (track.album.isNotEmpty) track.album,
          _musicTime(track.durationMs),
        ].join(' · '),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _previewButton(track),
          PopupMenuButton<String>(
            key: ValueKey('read-aloud-online-menu-${track.key}'),
            tooltip: '歌曲操作',
            enabled: widget.enabled,
            onSelected: (action) => unawaited(handle(action)),
            itemBuilder: (_) => actions,
          ),
        ],
      ),
    );
  }

  Widget _searchView() {
    if (controller.searching && controller.results.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Row(
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 10),
            Text('正在搜索…'),
          ],
        ),
      );
    }
    if (!controller.searched) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Text('搜索歌曲并试听、加入队列或添加到歌单。'),
      );
    }
    if (controller.results.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Text('没有找到匹配的歌曲。'),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final track in controller.results)
          _trackTile(track, allowRemove: false),
        if (controller.resultsNext != null)
          TextButton(
            key: const ValueKey('read-aloud-online-load-more'),
            onPressed: controller.searching
                ? null
                : () => controller.loadMoreSearch(),
            child: Text(controller.searching ? '加载中…' : '加载更多'),
          ),
      ],
    );
  }

  Widget _playlistsView() {
    if (!controller.loggedIn) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          children: [
            const Text('登录后可查看平台歌单。'),
            const SizedBox(height: 8),
            FilledButton(
              key: const ValueKey('read-aloud-online-login-cta'),
              onPressed: widget.enabled ? widget.onLogin : null,
              child: const Text('登录'),
            ),
          ],
        ),
      );
    }
    if (controller.loadingPlaylists && controller.playlists.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Text('正在加载歌单…'),
      );
    }
    if (controller.playlists.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Text('暂无歌单。'),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final playlist in controller.playlists)
          ListTile(
            key: ValueKey('read-aloud-playlist-${playlist.key}'),
            contentPadding: EdgeInsets.zero,
            leading: _cover(playlist.coverUrl),
            title: Text(
              playlist.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              '${playlist.trackCount} 首 · ${_playlistKind(playlist)}',
            ),
            onTap: () => controller.openPlaylist(playlist),
            trailing: PopupMenuButton<String>(
              key: ValueKey('read-aloud-playlist-menu-${playlist.key}'),
              tooltip: '歌单操作',
              enabled: !controller.busy,
              onSelected: (action) {
                if (action == 'edit') unawaited(_editPlaylist(playlist));
                if (action == 'delete') {
                  unawaited(_confirmRemovePlaylist(playlist));
                }
              },
              itemBuilder: (_) => [
                if (playlist.editable &&
                    controller.provider.supportsPlaylistEditing)
                  const PopupMenuItem(value: 'edit', child: Text('编辑歌单')),
                if (playlist.editable)
                  const PopupMenuItem(value: 'delete', child: Text('删除歌单')),
                if (playlist.collected &&
                    controller.provider.supportsPlaylistUnsubscribe)
                  const PopupMenuItem(value: 'delete', child: Text('取消收藏')),
              ],
            ),
          ),
        if (controller.playlistsNext != null)
          TextButton(
            key: const ValueKey('read-aloud-playlists-more'),
            onPressed: controller.loadingPlaylists
                ? null
                : () => controller.loadPlaylists(more: true),
            child: Text(controller.loadingPlaylists ? '加载中…' : '加载更多歌单'),
          ),
      ],
    );
  }

  Widget _playlistDetail(MusicPlaylist playlist) {
    final editable =
        playlist.editable && controller.provider.supportsPlaylistEditing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              key: const ValueKey('read-aloud-playlist-back'),
              tooltip: '返回歌单列表',
              onPressed: controller.closePlaylist,
              icon: const Icon(Icons.arrow_back),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    playlist.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    '${playlist.trackCount} 首 · ${_playlistKind(playlist)}'
                    '${playlist.description.isNotEmpty ? ' · ${playlist.description}' : ''}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
            PopupMenuButton<String>(
              key: const ValueKey('read-aloud-playlist-detail-menu'),
              tooltip: '歌单操作',
              enabled: !controller.busy,
              onSelected: (action) {
                if (action == 'edit') unawaited(_editPlaylist(playlist));
                if (action == 'delete') {
                  unawaited(_confirmRemovePlaylist(playlist));
                }
              },
              itemBuilder: (_) => [
                if (editable)
                  const PopupMenuItem(value: 'edit', child: Text('编辑歌单')),
                if (playlist.editable)
                  const PopupMenuItem(value: 'delete', child: Text('删除歌单')),
                if (playlist.collected &&
                    controller.provider.supportsPlaylistUnsubscribe)
                  const PopupMenuItem(value: 'delete', child: Text('取消收藏')),
              ],
            ),
          ],
        ),
        if (controller.loadingTracks && controller.playlistTracks.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Text('正在加载歌曲…'),
          )
        else if (controller.playlistTracks.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Text('歌单里还没有歌曲。'),
          ),
        for (final track in controller.playlistTracks)
          _trackTile(track, playlist: playlist, allowRemove: editable),
        if (controller.playlistNext != null)
          TextButton(
            key: const ValueKey('read-aloud-playlist-tracks-more'),
            onPressed: controller.loadingTracks
                ? null
                : () => controller.loadMorePlaylistTracks(),
            child: Text(controller.loadingTracks ? '加载中…' : '加载更多歌曲'),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final profile = controller.profile;
        final accountLabel = controller.loggedIn
            ? (profile == null || profile.nickname.isEmpty
                  ? '已登录'
                  : '已登录：${profile.nickname}')
            : (controller.accountLoaded ? '未登录' : '正在检查登录状态');
        final active = controller.activePlaylist;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '${controller.platform.label} · $accountLabel',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                TextButton(
                  key: ValueKey(
                    'read-aloud-online-auth-${controller.platform.name}',
                  ),
                  onPressed: !widget.enabled || controller.busy
                      ? null
                      : (controller.loggedIn
                            ? widget.onAccount
                            : widget.onLogin),
                  child: Text(controller.loggedIn ? '账号' : '登录'),
                ),
                TextButton(
                  key: const ValueKey('read-aloud-online-refresh-account'),
                  onPressed: !widget.enabled || controller.busy
                      ? null
                      : () => controller.refreshAccount(),
                  child: const Text('刷新'),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: ValueKey(
                      'read-aloud-online-search-${controller.platform.name}',
                    ),
                    controller: _search,
                    textInputAction: TextInputAction.search,
                    decoration: const InputDecoration(
                      hintText: '搜索歌曲',
                      isDense: true,
                    ),
                    onSubmitted: (_) => unawaited(_submitSearch()),
                  ),
                ),
                IconButton(
                  key: const ValueKey('read-aloud-online-search-submit'),
                  tooltip: '搜索',
                  onPressed: !widget.enabled || controller.searching
                      ? null
                      : () => unawaited(_submitSearch()),
                  icon: const Icon(Icons.search),
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ChoiceChip(
                  label: const Text('曲库'),
                  selected: !controller.showPlaylists,
                  onSelected: (_) => _showSearch(),
                ),
                ChoiceChip(
                  label: const Text('歌单'),
                  selected: controller.showPlaylists,
                  onSelected: (_) => unawaited(_togglePlaylists()),
                ),
                if (controller.showPlaylists && controller.loggedIn) ...[
                  TextButton(
                    key: const ValueKey('read-aloud-playlist-create'),
                    onPressed: !widget.enabled || controller.busy
                        ? null
                        : () => unawaited(_createPlaylist()),
                    child: const Text('新建歌单'),
                  ),
                  TextButton(
                    key: const ValueKey('read-aloud-playlists-refresh'),
                    onPressed: !widget.enabled || controller.loadingPlaylists
                        ? null
                        : () => unawaited(controller.loadPlaylists()),
                    child: const Text('刷新歌单'),
                  ),
                ],
              ],
            ),
            if (controller.errorText.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  controller.errorText,
                  key: const ValueKey('read-aloud-online-error'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (active != null)
              _playlistDetail(active)
            else if (controller.showPlaylists)
              _playlistsView()
            else
              _searchView(),
          ],
        );
      },
    );
  }
}

enum _LoginMode { qr, wechat, phone }

String _loginError(Object error) =>
    error is MusicProviderException ? error.message : '操作未完成，请稍后重试';

class ReadAloudMusicLoginDialog extends StatefulWidget {
  const ReadAloudMusicLoginDialog({super.key, required this.controller});
  final MusicOnlineController controller;

  @override
  State<ReadAloudMusicLoginDialog> createState() =>
      _ReadAloudMusicLoginDialogState();
}

class _ReadAloudMusicLoginDialogState extends State<ReadAloudMusicLoginDialog> {
  _LoginMode _mode = _LoginMode.qr;
  MusicLoginChallenge? _challenge;
  MusicLoginState? _loginState;
  String _qrMessage = '';
  bool _startingQr = false;
  Timer? _pollTimer;
  bool _polling = false;
  int _generation = 0;
  final _country = TextEditingController(text: '86');
  final _phone = TextEditingController();
  final _code = TextEditingController();
  MusicPhoneLoginSession? _session;
  bool _sendingCode = false, _submitting = false, _codeSent = false;
  String _phoneMessage = '';

  MusicOnlineController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    unawaited(_beginQr());
  }

  @override
  void dispose() {
    _generation++;
    _pollTimer?.cancel();
    final provider = controller.provider;
    final challenge = _challenge;
    if (challenge != null) provider.cancelLogin(challenge);
    final session = _session;
    if (session != null) provider.cancelPhoneLogin(session);
    _country.dispose();
    _phone.dispose();
    _code.dispose();
    super.dispose();
  }

  void _cancelCurrent() {
    _pollTimer?.cancel();
    final provider = controller.provider;
    final challenge = _challenge;
    if (challenge != null) provider.cancelLogin(challenge);
    _challenge = null;
    final session = _session;
    if (session != null) provider.cancelPhoneLogin(session);
    _session = null;
  }

  Future<void> _beginQr({bool wechat = false}) async {
    final gen = ++_generation;
    _pollTimer?.cancel();
    final provider = controller.provider;
    final oldChallenge = _challenge;
    if (oldChallenge != null) provider.cancelLogin(oldChallenge);
    final oldSession = _session;
    if (oldSession != null) provider.cancelPhoneLogin(oldSession);
    if (!mounted) return;
    setState(() {
      _challenge = null;
      _session = null;
      _loginState = null;
      _qrMessage = '';
      _startingQr = true;
      _codeSent = false;
      _phoneMessage = '';
    });
    try {
      final challenge = wechat
          ? await provider.beginWechatLogin()
          : await provider.beginLogin();
      if (!mounted || gen != _generation) {
        provider.cancelLogin(challenge);
        return;
      }
      setState(() {
        _challenge = challenge;
        _startingQr = false;
        _loginState = MusicLoginState.waitingScan;
      });
      _pollTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => unawaited(_pollQr(gen)),
      );
      unawaited(_pollQr(gen));
    } on MusicCancelled {
      if (mounted && gen == _generation) {
        setState(() => _startingQr = false);
      }
    } catch (error) {
      if (!mounted || gen != _generation) return;
      setState(() {
        _startingQr = false;
        _qrMessage = _loginError(error);
      });
    }
  }

  Future<void> _pollQr(int gen) async {
    final challenge = _challenge;
    if (_polling || challenge == null || !mounted) return;
    _polling = true;
    try {
      final result = await controller.provider.pollLogin(challenge);
      if (!mounted || gen != _generation || challenge != _challenge) return;
      setState(() {
        _loginState = result.state;
        _qrMessage = result.message;
      });
      if (result.state == MusicLoginState.authenticated) {
        _pollTimer?.cancel();
        Navigator.of(context).pop(true);
      } else if (result.state == MusicLoginState.expired ||
          result.state == MusicLoginState.failed) {
        _pollTimer?.cancel();
      }
    } on MusicCancelled {
      // A replaced/cancelled flow never publishes its late result.
    } catch (error) {
      if (!mounted || gen != _generation) return;
      setState(() => _qrMessage = _loginError(error));
    } finally {
      _polling = false;
    }
  }

  void _switchMode(_LoginMode mode) {
    if (_mode == mode) return;
    _generation++;
    _cancelCurrent();
    setState(() {
      _mode = mode;
      _loginState = null;
      _qrMessage = '';
      _phoneMessage = '';
      _startingQr = false;
      _codeSent = false;
      _code.clear();
    });
    if (mode == _LoginMode.qr) unawaited(_beginQr());
    if (mode == _LoginMode.wechat) unawaited(_beginQr(wechat: true));
  }

  Future<void> _sendCode() async {
    if (_sendingCode || _submitting) return;
    final provider = controller.provider;
    final country = _country.text.trim().replaceFirst('+', '');
    final phone = _phone.text.trim();
    setState(() {
      _phoneMessage = '';
      _sendingCode = true;
    });
    var session = _session;
    if (session == null ||
        session.phone != phone ||
        session.countryCode != country) {
      if (session != null) provider.cancelPhoneLogin(session);
      session = MusicPhoneLoginSession(phone, country);
      _session = session;
      _codeSent = false;
    }
    try {
      final result = await provider.sendPhoneCode(session);
      if (!mounted || _session != session) return;
      setState(() {
        _codeSent = result.state == MusicPhoneCodeState.sent;
        _phoneMessage = result.message;
      });
    } on MusicCancelled {
      // Cancelled while sending.
    } catch (error) {
      if (!mounted || _session != session) return;
      setState(() {
        _codeSent = false;
        _phoneMessage = _loginError(error);
      });
    } finally {
      if (mounted) setState(() => _sendingCode = false);
    }
  }

  bool _phoneSessionMatchesInputs(MusicPhoneLoginSession session) =>
      session.phone == _phone.text.trim() &&
      session.countryCode == _country.text.trim().replaceFirst('+', '');

  void _phoneInputChanged() {
    final session = _session;
    if (session == null || _phoneSessionMatchesInputs(session)) return;
    controller.provider.cancelPhoneLogin(session);
    setState(() {
      _session = null;
      _codeSent = false;
      _code.clear();
      _phoneMessage = '';
    });
  }

  Future<void> _loginPhone() async {
    if (_submitting || _sendingCode) return;
    final session = _session;
    if (session == null || !_codeSent || !_phoneSessionMatchesInputs(session)) {
      _phoneInputChanged();
      setState(() => _phoneMessage = '请先获取验证码');
      return;
    }
    setState(() {
      _submitting = true;
      _phoneMessage = '';
    });
    try {
      final result = await controller.provider.loginPhoneCode(
        session,
        _code.text,
      );
      if (!mounted || _session != session) return;
      if (result.state == MusicLoginState.authenticated) {
        Navigator.of(context).pop(true);
      } else {
        setState(() => _phoneMessage = result.message);
      }
    } on MusicCancelled {
      // Cancelled while verifying.
    } catch (error) {
      if (!mounted || _session != session) return;
      setState(() => _phoneMessage = _loginError(error));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Widget _qrBody() {
    if (_startingQr) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Column(
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text('正在获取二维码…'),
          ],
        ),
      );
    }
    final challenge = _challenge;
    if (challenge == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          children: [
            if (_qrMessage.isNotEmpty) Text(_qrMessage),
            const SizedBox(height: 8),
            FilledButton(
              key: const ValueKey('music-login-qr-retry'),
              onPressed: () => _beginQr(wechat: _mode == _LoginMode.wechat),
              child: const Text('获取二维码'),
            ),
          ],
        ),
      );
    }
    final state = _loginState;
    final status = switch (state) {
      MusicLoginState.waitingConfirmation =>
        _qrMessage.isEmpty ? '请在手机上确认登录' : _qrMessage,
      MusicLoginState.expired => _qrMessage.isEmpty ? '二维码已过期' : _qrMessage,
      MusicLoginState.failed => _qrMessage.isEmpty ? '登录失败' : _qrMessage,
      MusicLoginState.authenticated => '登录成功',
      _ =>
        _mode == _LoginMode.wechat
            ? '请使用微信扫描二维码'
            : '请使用${controller.platform.label}扫描二维码',
    };
    final expired =
        state == MusicLoginState.expired || state == MusicLoginState.failed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Container(
            color: Colors.white,
            padding: const EdgeInsets.all(8),
            child: challenge.qrContent.isNotEmpty
                ? QrImageView(
                    data: challenge.qrContent,
                    size: 180,
                    backgroundColor: Colors.white,
                  )
                : Image.memory(
                    challenge.image ?? Uint8List(0),
                    width: 180,
                    height: 180,
                    gaplessPlayback: true,
                  ),
          ),
        ),
        const SizedBox(height: 10),
        Text(status, textAlign: TextAlign.center),
        if (state == MusicLoginState.waitingConfirmation &&
            _qrMessage.isNotEmpty &&
            _qrMessage != status)
          Text(
            _qrMessage,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12),
          ),
        const SizedBox(height: 8),
        TextButton(
          key: const ValueKey('music-login-qr-refresh'),
          onPressed: () => _beginQr(wechat: _mode == _LoginMode.wechat),
          child: Text(expired ? '刷新二维码' : '重新获取二维码'),
        ),
      ],
    );
  }

  Widget _phoneBody() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            SizedBox(
              width: 78,
              child: TextField(
                key: const ValueKey('music-login-country'),
                controller: _country,
                enabled: !_sendingCode && !_submitting,
                onChanged: (_) => _phoneInputChanged(),
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: '区号'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                key: const ValueKey('music-login-phone'),
                controller: _phone,
                enabled: !_sendingCode && !_submitting,
                onChanged: (_) => _phoneInputChanged(),
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: '手机号'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('music-login-code'),
                controller: _code,
                enabled: !_sendingCode && !_submitting,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: '验证码'),
              ),
            ),
            TextButton(
              key: const ValueKey('music-login-send-code'),
              onPressed: _sendingCode || _submitting ? null : _sendCode,
              child: Text(_sendingCode ? '发送中…' : '获取验证码'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (_phoneMessage.isNotEmpty) Text(_phoneMessage),
        const SizedBox(height: 8),
        FilledButton(
          key: const ValueKey('music-login-phone-submit'),
          onPressed: _submitting || _sendingCode || !_codeSent
              ? null
              : _loginPhone,
          child: Text(_submitting ? '登录中…' : '登录'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = controller.provider;
    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 12, 8, 0),
      title: Row(
        children: [
          const Icon(Icons.library_music, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${controller.platform.label}登录',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          IconButton(
            tooltip: '关闭',
            onPressed: () => Navigator.maybePop(context, false),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
      content: SizedBox(
        width: 340,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('扫码登录'),
                    selected: _mode == _LoginMode.qr,
                    onSelected: (_) => _switchMode(_LoginMode.qr),
                  ),
                  if (provider.supportsWechatLogin)
                    ChoiceChip(
                      label: const Text('微信扫码'),
                      selected: _mode == _LoginMode.wechat,
                      onSelected: (_) => _switchMode(_LoginMode.wechat),
                    ),
                  ChoiceChip(
                    label: const Text('手机登录'),
                    selected: _mode == _LoginMode.phone,
                    onSelected: (_) => _switchMode(_LoginMode.phone),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_mode == _LoginMode.phone) _phoneBody() else _qrBody(),
            ],
          ),
        ),
      ),
    );
  }
}

class ReadAloudMusicAccountDialog extends StatefulWidget {
  const ReadAloudMusicAccountDialog({super.key, required this.controller});
  final MusicOnlineController controller;

  @override
  State<ReadAloudMusicAccountDialog> createState() =>
      _ReadAloudMusicAccountDialogState();
}

class _ReadAloudMusicAccountDialogState
    extends State<ReadAloudMusicAccountDialog> {
  MusicOnlineController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    unawaited(controller.refreshAccount());
  }

  Future<void> _logout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('退出登录？'),
        content: Text('将清除当前${controller.platform.label}账号的登录状态。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('退出登录'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await controller.logout();
    if (mounted) Navigator.of(context).pop(true);
  }

  Widget _stats(MusicAccountProfile profile) {
    final rows = <String>[
      if (profile.followingCount != null) '关注 ${profile.followingCount}',
      if (profile.followerCount != null) '粉丝 ${profile.followerCount}',
      if (profile.playlistCount != null) '歌单 ${profile.playlistCount}',
      if (profile.listenSongs != null) '听歌 ${profile.listenSongs}',
    ];
    if (rows.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 12,
        runSpacing: 4,
        alignment: WrapAlignment.center,
        children: [for (final row in rows) Text(row)],
      ),
    );
  }

  Widget _extras() {
    final extras = controller.extras;
    if (controller.extrasLoading) {
      return const Padding(
        padding: EdgeInsets.only(top: 8),
        child: Text('正在读取会员与等级…', textAlign: TextAlign.center),
      );
    }
    if (extras == null) return const SizedBox.shrink();
    final membership = extras.membership;
    final musicLevel = extras.musicLevel;
    if (membership == null && musicLevel == null) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 10,
        runSpacing: 6,
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (membership != null)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (membership.iconUrl.isNotEmpty)
                  Image.network(
                    membership.iconUrl,
                    height: 20,
                    errorBuilder: (_, _, _) => const SizedBox.shrink(),
                  ),
                const SizedBox(width: 2),
                Text(
                  membership.label.isNotEmpty
                      ? membership.label
                      : 'Lv.${membership.level}',
                ),
                if (membership.isActive == false)
                  const Text('（未生效）', style: TextStyle(fontSize: 12)),
              ],
            ),
          if (musicLevel != null)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (extras.musicLevelIconUrl.isNotEmpty)
                  Image.network(
                    extras.musicLevelIconUrl,
                    height: 20,
                    errorBuilder: (_, _, _) => const SizedBox.shrink(),
                  ),
                const SizedBox(width: 2),
                Text('音响力 S$musicLevel'),
              ],
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final profile = controller.profile;
        return AlertDialog(
          titlePadding: const EdgeInsets.fromLTRB(20, 12, 8, 0),
          title: Row(
            children: [
              const Icon(Icons.library_music, size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${controller.platform.label}账号',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              IconButton(
                tooltip: '关闭',
                onPressed: () => Navigator.maybePop(context, false),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          content: SizedBox(
            width: 340,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (controller.busy && profile == null)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 20),
                      child: Column(
                        children: [
                          CircularProgressIndicator(),
                          SizedBox(height: 10),
                          Text('正在读取账号…'),
                        ],
                      ),
                    )
                  else if (profile == null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        controller.loggedIn ? '账号资料暂不可用' : '登录已失效，请重新登录。',
                        textAlign: TextAlign.center,
                      ),
                    )
                  else ...[
                    Center(
                      child: ClipOval(
                        child: profile.avatarUrl.isEmpty
                            ? const SizedBox(
                                width: 64,
                                height: 64,
                                child: Icon(Icons.person, size: 40),
                              )
                            : Image.network(
                                profile.avatarUrl,
                                width: 64,
                                height: 64,
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) => const SizedBox(
                                  width: 64,
                                  height: 64,
                                  child: Icon(Icons.person, size: 40),
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      profile.nickname.isEmpty ? '未命名用户' : profile.nickname,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (profile.signature.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          profile.signature,
                          textAlign: TextAlign.center,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    if (profile.level != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          'Lv.${profile.level}',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    _stats(profile),
                    _extras(),
                  ],
                  if (controller.errorText.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        controller.errorText,
                        key: const ValueKey('music-account-error'),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  const SizedBox(height: 16),
                  if (controller.loggedIn)
                    OutlinedButton(
                      key: const ValueKey('music-account-logout'),
                      onPressed: controller.busy ? null : _logout,
                      child: const Text('退出登录'),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

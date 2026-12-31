import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/music/music_models.dart';
import 'package:fqapp/services/music/music_online_controller.dart';
import 'package:fqapp/services/music/music_provider.dart';

const _track1 = MusicTrack(
  id: '111',
  platform: MusicPlatform.netease,
  title: '在线歌曲一',
  artist: '歌手A',
  durationMs: 180000,
  isVip: true,
);

const _track2 = MusicTrack(
  id: '222',
  platform: MusicPlatform.netease,
  title: '在线歌曲二',
  artist: '歌手B',
  durationMs: 200000,
);

const _playlist = MusicPlaylist(
  id: '1001',
  platform: MusicPlatform.netease,
  title: '我的歌单',
  ownerId: '42',
  kind: MusicPlaylistKind.owned,
  trackCount: 1,
);

class _FakeProvider extends MusicProvider {
  @override
  MusicPlatform get platform => MusicPlatform.netease;
  @override
  bool get supportsAccountProfile => true;
  @override
  bool get supportsPlaylistEditing => true;
  @override
  bool get supportsPlaylistUnsubscribe => true;

  bool loggedIn = true;
  int searchCalls = 0;
  int logoutCalls = 0;
  final List<MusicTrack> added = [];
  final List<MusicTrack> removed = [];
  List<MusicPlaylist> playlistRows = [_playlist];
  Completer<MusicPage<MusicTrack>>? searchGate;
  Completer<MusicPage<MusicPlaylist>>? playlistGate;

  @override
  Future<bool> isLoggedIn() async => loggedIn;

  @override
  Future<MusicAccountProfile> accountProfile() async =>
      const MusicAccountProfile(userId: '42', nickname: '测试用户');

  @override
  Future<MusicAccountExtras> accountExtras(String userId) async =>
      const MusicAccountExtras(
        membership: MusicMembershipInfo(level: 6, label: 'VIP Lv.6'),
      );

  @override
  Future<MusicLoginChallenge> beginLogin() =>
      throw UnimplementedError('not used');

  @override
  Future<MusicLoginResult> pollLogin(MusicLoginChallenge challenge) =>
      throw UnimplementedError('not used');

  @override
  Future<MusicPhoneCodeResult> sendPhoneCode(MusicPhoneLoginSession session) =>
      throw UnimplementedError('not used');

  @override
  Future<MusicLoginResult> loginPhoneCode(
    MusicPhoneLoginSession session,
    String code,
  ) => throw UnimplementedError('not used');

  @override
  Future<void> logout() async {
    logoutCalls++;
    loggedIn = false;
  }

  @override
  Future<MusicPage<MusicTrack>> search(String query, {int offset = 0}) async {
    searchCalls++;
    final gate = searchGate;
    if (gate != null) return gate.future;
    if (offset == 0) {
      return const MusicPage(items: [_track1], nextOffset: 1, total: 2);
    }
    return const MusicPage(items: [_track2], total: 2);
  }

  @override
  Future<MusicPage<MusicPlaylist>> playlists({int offset = 0}) async {
    if (!loggedIn) throw MusicProviderException('请先登录网易云');
    final gate = playlistGate;
    if (gate != null) return gate.future;
    return MusicPage(items: playlistRows, nextOffset: null);
  }

  @override
  Future<MusicPage<MusicTrack>> playlistTracks(
    MusicPlaylist playlist, {
    int offset = 0,
  }) async => const MusicPage(items: [_track1], total: 1);

  @override
  Future<MusicPlaylist> createPlaylist(String title) async => MusicPlaylist(
    id: 'new',
    platform: platform,
    title: title.trim(),
    ownerId: '42',
    kind: MusicPlaylistKind.owned,
  );

  @override
  Future<void> deletePlaylist(MusicPlaylist playlist) async {
    playlistRows = [
      for (final row in playlistRows)
        if (row.key != playlist.key) row,
    ];
  }

  @override
  Future<void> addTracks(
    MusicPlaylist playlist,
    List<MusicTrack> tracks,
  ) async {
    added.addAll(tracks);
  }

  @override
  Future<void> removeTracks(
    MusicPlaylist playlist,
    List<MusicTrack> tracks,
  ) async {
    removed.addAll(tracks);
  }

  @override
  Future<MusicPlaybackSource> resolve(MusicTrack track) async =>
      const MusicPlaybackSource(url: 'https://m701.music.126.net/a.mp3');

  @override
  Future<MusicPlaybackSource> resolvePreview(MusicTrack track) async =>
      const MusicPlaybackSource(
        url: 'https://m701.music.126.net/a.mp3',
        preview: true,
      );
}

void main() {
  test(
    'controller loads account, paginates search and playlists, writes',
    () async {
      final provider = _FakeProvider();
      final controller = MusicOnlineController(
        platform: MusicPlatform.netease,
        provider: provider,
      );
      addTearDown(controller.dispose);

      await controller.refreshAccount();
      expect(controller.loggedIn, isTrue);
      expect(controller.profile?.nickname, '测试用户');
      expect(controller.extras?.membership?.level, 6);

      await controller.searchTracks(' 歌曲 ');
      expect(controller.query, '歌曲');
      expect(controller.results.map((track) => track.id), ['111']);
      expect(controller.resultsNext, 1);
      await controller.loadMoreSearch();
      expect(controller.results.map((track) => track.id), ['111', '222']);
      expect(controller.resultsNext, isNull);

      await controller.loadPlaylists();
      expect(controller.playlists, hasLength(1));
      await controller.openPlaylist(_playlist);
      expect(controller.activePlaylist?.id, '1001');
      expect(controller.playlistTracks.map((track) => track.id), ['111']);

      expect(
        await controller.addToPlaylist(_playlist, const [_track1]),
        isTrue,
      );
      expect(provider.added, [_track1]);
      expect(
        await controller.removeFromPlaylist(_playlist, const [_track1]),
        isTrue,
      );
      expect(provider.removed, [_track1]);

      final created = await controller.createPlaylist(' 新歌单 ');
      expect(created?.title, '新歌单');
      expect(controller.playlists.first.id, 'new');

      expect(await controller.deletePlaylist(created!), isTrue);
      expect(controller.playlists.any((row) => row.id == 'new'), isFalse);

      await controller.logout();
      expect(controller.loggedIn, isFalse);
      expect(controller.profile, isNull);
      expect(controller.results, isEmpty);
      expect(controller.playlists, isEmpty);
      expect(controller.activePlaylist, isNull);
      expect(provider.logoutCalls, 1);
    },
  );

  test('superseded search and logout discard late responses', () async {
    final provider = _FakeProvider();
    final controller = MusicOnlineController(
      platform: MusicPlatform.netease,
      provider: provider,
    );
    addTearDown(controller.dispose);
    await controller.refreshAccount();
    provider.searchGate = Completer<MusicPage<MusicTrack>>();
    final pending = controller.searchTracks('旧搜索');
    await controller.logout();
    provider.searchGate!.complete(const MusicPage(items: [_track1], total: 1));
    await pending;
    expect(controller.results, isEmpty);
    expect(controller.query, '');
    expect(controller.error, isNull);
  });

  test(
    'errors keep visible catalogue state and report provider text',
    () async {
      final provider = _FakeProvider();
      provider.loggedIn = false;
      final controller = MusicOnlineController(
        platform: MusicPlatform.netease,
        provider: provider,
      );
      addTearDown(controller.dispose);
      await controller.refreshAccount();
      expect(controller.loggedIn, isFalse);
      await controller.loadPlaylists();
      expect(controller.errorText, contains('请先登录'));
      expect(controller.playlists, isEmpty);
    },
  );
}

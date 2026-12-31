import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/audio_read_aloud_music.dart';
import 'package:fqapp/services/music/music_models.dart';
import 'package:fqapp/services/music/music_provider.dart';
import 'package:fqapp/services/music/music_providers.dart';
import 'package:fqapp/services/narration_mix.dart';
import 'package:fqapp/services/read_aloud_music.dart';
import 'package:fqapp/services/read_aloud_online_music.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _song = MusicTrack(
  id: '111',
  platform: MusicPlatform.netease,
  title: '在线歌曲一',
  artist: '歌手A',
  durationMs: 180000,
  isVip: true,
);

class _OnlineProvider extends MusicProvider {
  @override
  MusicPlatform get platform => MusicPlatform.netease;
  @override
  bool get supportsAccountProfile => true;

  @override
  Future<bool> isLoggedIn() async => true;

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
  Future<void> logout() async {}

  @override
  Future<MusicPage<MusicTrack>> search(String query, {int offset = 0}) async =>
      const MusicPage(items: [_song], total: 1);

  @override
  Future<MusicPage<MusicPlaylist>> playlists({int offset = 0}) async =>
      const MusicPage(items: []);

  @override
  Future<MusicPage<MusicTrack>> playlistTracks(
    MusicPlaylist playlist, {
    int offset = 0,
  }) async => const MusicPage(items: []);

  @override
  Future<MusicPlaylist> createPlaylist(String title) =>
      throw UnimplementedError('not used');

  @override
  Future<void> deletePlaylist(MusicPlaylist playlist) async {}

  @override
  Future<void> addTracks(
    MusicPlaylist playlist,
    List<MusicTrack> tracks,
  ) async {}

  @override
  Future<void> removeTracks(
    MusicPlaylist playlist,
    List<MusicTrack> tracks,
  ) async {}

  @override
  Future<MusicPlaybackSource> resolve(MusicTrack track) async =>
      const MusicPlaybackSource(
        url: 'https://m701.music.126.net/obj/song.mp3',
        headers: {
          'Referer': 'https://music.163.com/',
          'User-Agent': 'test-agent',
        },
        expiresAt: 0,
      );

  @override
  Future<MusicPlaybackSource> resolvePreview(MusicTrack track) async =>
      const MusicPlaybackSource(
        url: 'https://m701.music.126.net/obj/preview.mp3',
        headers: {
          'Referer': 'https://music.163.com/',
          'User-Agent': 'test-agent',
        },
        preview: true,
        expiresAt: 0,
      );
}

class _Playback extends ChangeNotifier implements SystemTtsPlayback {
  NarrationMix _mix = const NarrationMix();
  @override
  NarrationMix get mix => _mix;
  @override
  bool get closed => false;
  @override
  bool get supportsMix => true;
  @override
  String? get mixError => null;
  @override
  String get musicOwner => 'online-test-owner';
  @override
  bool get wantPlay => false;

  @override
  Future<void> setMix(NarrationMix value) async {
    _mix = value;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('online panel searches, previews and queues platform tracks', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    SharedPreferences.setMockInitialValues({});
    final fake = _OnlineProvider();
    final providers = MusicProviders(netease: fake, qq: fake);
    MusicProviders.instance = providers;
    ReadAloudOnlineMusic.instance = ReadAloudOnlineMusic(
      providersOverride: providers,
    );
    addTearDown(() {
      MusicProviders.instance = MusicProviders();
      ReadAloudOnlineMusic.instance = ReadAloudOnlineMusic();
    });
    final library = ReadAloudMusicLibrary();
    await library.load();
    final playback = _Playback();
    addTearDown(library.dispose);
    addTearDown(playback.dispose);

    final calls = <MethodCall>[];
    const channel = MethodChannel('fqapp/system_tts');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'narrationMusicState') {
        return {
          'owner': playback.musicOwner,
          'trackId': null,
          'preview': <Object?, Object?>{},
        };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: ReadAloudMusicPanel(tts: playback, library: library),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('网易云'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已登录：测试用户'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('read-aloud-online-search-netease')),
      '歌曲',
    );
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-online-search-submit')),
    );
    await tester.pumpAndSettle();
    expect(find.text('在线歌曲一'), findsOneWidget);
    expect(find.textContaining('歌手A'), findsOneWidget);
    expect(find.text('VIP'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('read-aloud-online-preview-netease:111')),
    );
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-online-preview-netease:111')),
    );
    await tester.pumpAndSettle();
    final preview = calls.lastWhere(
      (call) => call.method == 'previewNarrationMusic',
    );
    final previewArgs = (preview.arguments as Map).cast<Object?, Object?>();
    expect(previewArgs['trackId'], 'netease:111');
    expect(previewArgs['online'], isTrue);
    expect(previewArgs['path'], 'https://m701.music.126.net/obj/preview.mp3');
    expect(previewArgs['headers'], contains('Referer'));
    expect(playback.mix.localQueue, isEmpty);

    await tester.tap(
      find.byKey(const ValueKey('read-aloud-online-menu-netease:111')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('选为配乐').last);
    await tester.pumpAndSettle();
    expect(playback.mix.localQueue, hasLength(1));
    expect(playback.mix.localQueue.single.queueKey, 'netease:111');
    expect(playback.mix.localEnabled, isTrue);
    final prepared = calls.lastWhere(
      (call) => call.method == 'prepareNarrationMusic',
    );
    final preparedArgs = (prepared.arguments as Map).cast<Object?, Object?>();
    expect(preparedArgs['online'], isTrue);
    expect(preparedArgs['trackId'], 'netease:111');
    expect(preparedArgs['path'], 'https://m701.music.126.net/obj/song.mp3');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

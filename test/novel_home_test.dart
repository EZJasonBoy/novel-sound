import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/home_cell.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/home_page.dart';
import 'package:fqapp/pages/home_provider.dart';
import 'package:fqapp/pages/plugin_source_pages.dart';
import 'package:fqapp/services/drama_feature_preferences.dart';
import 'package:fqapp/services/novel_home_preferences.dart';
import 'package:fqapp/services/plugin_manager.dart';
import 'package:fqapp/widgets/home/home_tab_bar.dart';
import 'package:fqapp/widgets/windows_hongguo_home.dart';

MediaItem _book(String title, {String kind = 'book'}) => MediaItem(
  id: title,
  title: title,
  cover: '',
  author: '',
  badge: '',
  ep: '',
  kind: kind,
);
HomeCell _cell(
  String title,
  List<MediaItem> items, [
  List<HomeCell> children = const [],
]) => HomeCell(
  showType: 384,
  name: title,
  id: title,
  style: const {},
  items: items,
  children: children,
);

class _Feed extends HomeNotifier {
  _Feed() : super(usesLocalTabs: true);
  HomeState page(int tab) => HomeState(
    tabIndex: tab,
    pagination: const HomePaginationExhausted(),
    items: [
      _book('普通小说'),
      _book('短篇作品'),
      _book('音频作品', kind: 'audio'),
    ],
    cells: [
      _cell(
        '推荐',
        [_book('普通小说')],
        [
          _cell('短篇', [_book('短篇作品')]),
        ],
      ),
    ],
  );
  @override
  HomeState build() => page(0);
  @override
  Future<void> load({bool manualRefresh = false}) async {}
  @override
  void selectTab(int index) => state = page(index);
  int get selected => state.tabIndex;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NovelHomePreferences.enabled.value = false;
  });
  tearDown(() => NovelHomePreferences.enabled.value = false);

  test('默认关闭，重载保留设置，退出后仍遵守用户的短剧偏好', () async {
    final prefs = await SharedPreferences.getInstance();
    NovelHomePreferences.load(prefs);
    expect(NovelHomePreferences.enabled.value, isFalse);
    final drama = DramaFeaturePreferences.instance.enabled;
    final before = drama.value;
    addTearDown(() => drama.value = before);
    drama.value = false;
    await NovelHomePreferences.setEnabled(true);
    NovelHomePreferences.enabled.value = false;
    NovelHomePreferences.load(prefs);
    expect(NovelHomePreferences.enabled.value, isTrue);
    await NovelHomePreferences.setEnabled(false);
    expect(NovelHomePreferences.allowsTab('听书'), isTrue);
    expect(NovelHomePreferences.allowsTab('短剧'), isFalse);
    expect(drama.value, isFalse);
  });

  test('混排区块和拍平后的重复卡片只保留小说，不修改原始缓存', () {
    final items = [
      _book('小说甲'),
      _book('小说乙'),
      _book('短篇甲'),
      _book('剧卡').copyWith(fromDramaCell: true),
      for (final kind in ['manga', 'audio', 'video', 'manju', 'ugc'])
        _book(kind, kind: kind),
    ];
    final cells = [
      _cell(
        '推荐',
        [items.first],
        [
          _cell('短篇', [], [
            _cell('', [items[2]]),
          ]),
        ],
      ),
    ];
    expect(NovelHomePreferences.novels(items, cells).map((e) => e.title), [
      '小说甲',
      '小说乙',
    ]);
    expect(items.length, 9);
    expect(
      cells.single.children.single.children.single.items.single.title,
      '短篇甲',
    );
  });

  testWidgets('在漫画页开启立即回到推荐，隐藏混排内容，关闭后恢复原频道', (t) async {
    final feed = _Feed();
    await t.pumpWidget(
      ProviderScope(
        overrides: [homeProvider.overrideWith(() => feed)],
        child: const MaterialApp(home: HomePage()),
      ),
    );
    await t.pumpAndSettle();
    List<String> labels() => t
        .widget<HomeTabBar>(find.byType(HomeTabBar))
        .categories
        .map((e) => e.label)
        .toList();
    final all = labels();
    expect(all, contains('漫画'));
    feed.selectTab(4);
    await t.pumpAndSettle();
    await NovelHomePreferences.setEnabled(true);
    await t.pumpAndSettle();
    expect(feed.selected, 0);
    expect(labels(), ['推荐', '小说']);
    expect(find.text('普通小说'), findsWidgets);
    expect(find.text('短篇作品'), findsNothing);
    await t.tap(find.byKey(const ValueKey('home_category_1')));
    await t.pumpAndSettle();
    expect(feed.selected, 1);
    await NovelHomePreferences.setEnabled(false);
    await t.pumpAndSettle();
    expect(labels(), all);
    expect(feed.selected, 1);
  });

  testWidgets('插件首页隐藏听书，退出纯享自动恢复榜单且复用已加载的数据', (t) async {
    NovelHomePreferences.enabled.value = true;
    const plugin = InstalledPlugin(
      id: 'demo',
      name: '示例',
      version: '1',
      author: '',
      description: '',
      zipPath: '/tmp/demo.zip',
      capabilities: ['home', 'audio', 'rankings'],
      httpHosts: [],
      signedRequestHosts: [],
      trustLevel: 'official',
      enabled: true,
      publisher: 'official:org.fqapp',
    );
    final boards = <String>[];
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PluginSourceHomeBody(
            rankingsLoader: (_, board) async {
              boards.add(board);
              return [
                const PluginRankItem(
                  rank: 1,
                  bookId: 'rank',
                  title: '榜首',
                  author: '',
                ),
              ];
            },
            plugin: plugin,
            loader: (_, _) async => [
              for (final label in ['文学', '听书'])
                PluginDiscoverItem(
                  bookId: label,
                  title: '$label作品',
                  author: '',
                  category: '',
                  intro: '',
                  latestChapter: '',
                  status: '',
                  tags: [label],
                ),
            ],
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('推荐'), findsOneWidget);
    expect(find.text('小说'), findsOneWidget);
    expect(find.text('听书'), findsNothing);
    expect(find.text('文学作品'), findsOneWidget);
    expect(find.text('听书作品'), findsNothing);
    expect(boards, isEmpty);
    NovelHomePreferences.enabled.value = false;
    await t.pumpAndSettle();
    expect(boards, ['default']);
    NovelHomePreferences.enabled.value = true;
    await t.pumpAndSettle();
    NovelHomePreferences.enabled.value = false;
    await t.pumpAndSettle();
    expect(boards, ['default']);
  });

  testWidgets('Windows 纯享首页两侧只加载小说', (t) async {
    await t.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          windowsNovelWing.overrideWith(_Feed.new),
          windowsDramaWing.overrideWith(() => throw StateError('不加载剧集')),
          windowsMangaWing.overrideWith(() => throw StateError('不加载漫画')),
        ],
        child: MaterialApp(
          home: WindowsHongguoHome(
            novelsOnly: true,
            channels: const ['小说'],
            onChannel: (_) {},
            onBrowseAll: () {},
            onSearch: null,
            onRank: null,
            onCategory: null,
            onOpen: (_) {},
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('普通小说'), findsWidgets);
    expect(find.text('短篇作品'), findsNothing);
    expect(find.text('漫画'), findsNothing);
    expect(find.text('短剧'), findsNothing);
  });
}

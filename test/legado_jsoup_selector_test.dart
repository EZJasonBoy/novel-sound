import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_source_store.dart';

const _base = 'https://selectors.example.test';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LegadoBookService service;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LegadoSourceStore.instance.resetForTest();
    service = LegadoBookService(
      client: MockClient((_) async => fail('选择器不应发起请求')),
    );
  });
  tearDown(() {
    service.close();
    LegadoSourceStore.instance.resetForTest();
  });

  List<String> select(String markup, String selector) => service.ruleEngine
      .evalStringListSync('@css:$selector@id', content: markup, baseUrl: _base);

  // Jsoup 1.16.2 Element.select counts all sibling elements before filtering.
  final rows = [
    for (var i = 0; i < 8; i++)
      '<tr id="r$i"><td class="${i == 1 || i == 4 ? 'other' : 'odd'}"><a href="/book/$i">Book $i</a></td></tr>',
  ].join();
  final table = '<table>$rows</table>';

  test('含 odd 单元格的搜索结果只取前六行中的命中项', () async {
    const source = LegadoBookSource(
      bookSourceName: 'Local',
      bookSourceUrl: _base,
      searchUrl: '/search?q={{key}}',
      ruleSearch: LegadoSearchRule(
        bookList: 'tr:has(.odd):lt(6)',
        name: 'tag.td.0@text',
        bookUrl: 'tag.td.0@a@href',
      ),
    );
    final api = LegadoBookService(
      client: MockClient((request) async {
        expect(request.url.path, '/search');
        return http.Response(table, 200);
      }),
    );
    addTearDown(api.close);
    final hits = await api.search(source, 'Book');
    expect(hits.map((e) => e.name), ['Book 0', 'Book 2', 'Book 3', 'Book 5']);
    expect(hits.map((e) => e.bookUrl), [
      for (final i in [0, 2, 3, 5]) '$_base/book/$i',
    ]);
    expect(select(table, 'tr:has(.odd):gt(4)'), ['r5', 'r6', 'r7']);
    expect(select(table, 'tr:has(> td.odd):eq(2)'), ['r2']);
    expect(select(table, 'tr:lt(0)'), isEmpty);
  });

  const list =
      '<ul id="one"><i></i>gap<li id="a"><b>A</b></li>'
      '<li id="b"><span><b>B</b></span><a id="link">More</a></li>'
      '<li id="c"><a id="last">End</a></li></ul>'
      '<ul id="two"><li id="d"><i></i></li><li id="e">Text</li></ul>';

  test('相对选择器、后续子选择器和嵌套 :has 保留作用域', () {
    expect(select(list, 'li:has(b)'), ['a', 'b']);
    expect(select(list, 'li:has(> b)'), ['a']);
    expect(select(list, 'li:has(>span>b)'), ['b']);
    expect(select(list, 'li:has(li > b)'), ['a']);
    expect(select(list, 'li:has(ul b)'), isEmpty);
    expect(select(list, 'li:has(+li)'), isEmpty);
    expect(select(list, 'ul:has(>li:has(> span > b)) > li:eq(2) a'), ['link']);
    expect(select(list, 'li:has(span + a)'), ['b']);
    expect(select(list, 'li:has(>b, >i)'), ['a', 'd']);
    expect(select(list, 'ul:has(>li:has(>i))'), ['two']);
    expect(select(list, 'li:has(li)'), isEmpty);
  });

  test('链式索引、组合并集和排除条件按原 DOM 处理', () {
    expect(select(list, 'li:GT( 0 ):lt(3)'), ['a', 'b', 'e']);
    expect(select(list, 'li:not(:eq(1))'), ['b', 'c', 'd']);
    expect(select(list, 'li:not(:has(a))'), ['a', 'd', 'e']);
    expect(select(list, 'li:has(b) ~ li:lt(4) > a'), ['link', 'last']);
    expect(select(list, 'li:has(b) + li:eq(2) > a'), ['link']);
    expect(select(list, 'ul:eq(0) li:nth-child(odd):has(a)'), ['b']);
    expect(select(list, 'li:has(i), li:lt(3), li:has(b)'), [
      'a',
      'b',
      'd',
      'e',
    ]);
    expect(select(list, 'li:gt(3)'), isEmpty);
  });

  test('仅 :lt 排除实际查询根，整页的唯一子元素仍能命中', () {
    const row = '<li id="a">A</li>';
    expect(select(row, 'li:lt(2)'), ['a']);
    expect(select(row, 'li@li:lt(2)'), isEmpty);
    expect(select(row, 'li@li:not(:lt(2))'), ['a']);
    const markup =
        '<ul id="u"><li id="a"><b></b></li><li id="c"><b></b></li></ul>';
    expect(select(markup, 'li@li:eq(0)'), ['a']);
    expect(select(markup, 'li@li:gt(0)'), ['c']);
    expect(select(markup, 'li@li:nth-child(1)'), ['a']);
    expect(select(markup, 'li:has(li:lt(2) > b)'), isEmpty);
    expect(select(markup, 'li:has(li:not(:lt(2)) > b)'), ['a', 'c']);
    expect(select(markup, 'li:has(li:eq(0) > b)'), ['a']);
    expect(select(markup, 'li:has(li:gt(0) > b)'), ['c']);
    expect(select(markup, 'ul:has(li:lt(1) > b)'), ['u']);
  });

  test('嵌套 :not 不越过 :has 的根，伪类两侧标签不拼接', () {
    const markup =
        '<ul><li id="a"><b></b></li><li id="c"><b></b><a>go</a></li></ul>'
        '<lib id="q"><a>go</a></lib><link id="k">';
    expect(select(markup, 'li:has(>b:not(ul:has(a) b))'), ['a', 'c']);
    expect(select(markup, 'li:has(>b:not(li:has(a) b))'), ['a']);
    expect(select(markup, 'li:lt(2)nk'), isEmpty);
    expect(select(markup, 'li:has(a)b'), isEmpty);
    expect(select(markup, 'li:has(a)li'), ['c']);
  });

  test('嵌套属性正则、带引号的标点和冒号不能拆开', () {
    const markup =
        '<section id="first" data-label=":has(a):lt(6)">'
        '<h3><a href="/bookDir/42"><em>one</em></a></h3></section>'
        '<section id="second"><h3><a href="/other"><em>two</em></a></h3>'
        '<span data-key="a, b) > c"></span></section>';
    expect(select(markup, 'section:has(>h3>a[href~=/bookDir/]:has(>em))'), [
      'first',
    ]);
    expect(select(markup, 'section:has(span[data-key="a, b) > c"])'), [
      'second',
    ]);
    expect(select(markup, 'section[data-label=":has(a):lt(6)"]'), ['first']);
    expect(select(markup, 'section:has()'), isEmpty);
    expect(select(markup, 'section:has(h3'), isEmpty);
    expect(select(markup, 'section:lt(-1)'), isEmpty);
    expect(select(markup, 'section:has(em)'), ['first', 'second']);
  });
}

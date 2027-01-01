import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/character_portrait_look.dart';

void main() {
  test(
    'long chapters preserve paragraph order and the clicked appearance takes priority',
    () async {
      const chapter = '林默身着白衣。\n她戴上青色斗篷。';
      final requests = <Map>[];
      final look = await CharacterPortraitLook.extract(
        name: '林默',
        aliases: ['小默'],
        text: chapter,
        offset: 10,
        partSize: 9,
        request: (instruction, body) async {
          final data = jsonDecode(body) as Map;
          requests.add(data);
          final second = requests.length == 2;
          return jsonEncode({
            'title': second ? '临行\n多余标题' : '初见',
            'scene': 'clicked',
            'description': second ? '青色斗篷' : '白衣',
            'quotes': [second ? '她戴上青色斗篷' : '林默身着白衣'],
          });
        },
      );
      expect(requests.first['aliases'], '小默');
      expect(requests.last['text'], '〔点击处〕她戴上青色斗篷。');
      expect(look.title, '临行');
      expect(look.description, '青色斗篷');
      expect(look.clicked, isTrue);
      expect(look.quotes, ['她戴上青色斗篷']);
    },
  );

  test('ambiguous outfits do not silently replace one another', () async {
    await expectLater(
      CharacterPortraitLook.extract(
        name: '甲',
        text: '白衣\n红衣',
        offset: -1,
        partSize: 3,
        request: (_, source) async {
          final excerpt = (jsonDecode(source)['text'] as String).trim();
          return jsonEncode({
            'description': excerpt,
            'quotes': [excerpt],
            'scene': 'clicked',
          });
        },
      ),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('多套'),
        ),
      ),
    );
  });

  test(
    'reference mode can fold a line break, requires every quote, and retries only once',
    () async {
      var calls = 0;
      final result = await CharacterPortraitLook.extract(
        name: '甲',
        text: '他穿着\n　白衣，手持长剑。',
        offset: 0,
        hasReference: true,
        prompt: '旧发型',
        request: (instruction, source) async {
          calls++;
          expect(instruction, contains('容貌参考图'));
          expect(source, isNot(contains('旧发型')));
          return jsonEncode({
            'description': '白衣长剑',
            'quotes': ['他穿着 白衣', if (calls == 1) '持刀' else '手持长剑'],
          });
        },
      );
      expect(calls, 2);
      expect(result.quotes, ['他穿着 白衣', '手持长剑']);
    },
  );

  test(
    'unsupported or fabricated evidence is rejected, including inserted inline spaces',
    () async {
      var calls = 0;
      await expectLater(
        CharacterPortraitLook.extract(
          name: '甲',
          text: '白色 长裙',
          offset: 0,
          request: (_, _) async {
            calls++;
            return '{"description":"白裙","quotes":["白色长裙"]}';
          },
        ),
        throwsFormatException,
      );
      expect(calls, 2);
    },
  );

  test(
    'apply only supported, unique edits and preserve the stable face',
    () async {
      final result = await CharacterPortraitLook.extract(
        name: '甲',
        text: '换上蓝衣，头戴玉簪。',
        offset: 0,
        prompt: '圆脸，白衣，蓝眼，蓝鞋',
        request: (_, source) async {
          expect(jsonDecode(source)['currentDescription'], contains('圆脸'));
          return jsonEncode({
            'edits': [
              {'from': '白衣', 'to': '蓝衣', 'quote': '换上蓝衣'},
              {'from': '蓝', 'to': '绿', 'quote': '蓝衣'},
              {'from': '圆脸', 'to': '尖脸', 'quote': '尖下巴'},
              {'from': '', 'to': '玉簪', 'quote': '头戴玉簪'},
            ],
          });
        },
      );
      expect(result.description, '圆脸，蓝衣，蓝眼，蓝鞋\n玉簪');
      expect(result.quotes, ['换上蓝衣', '头戴玉簪']);
    },
  );

  test('splitting a long paragraph never splits a surrogate pair', () async {
    const text = '云🌙白衣风起';
    final pieces = <String>[];
    await expectLater(
      CharacterPortraitLook.extract(
        name: '甲',
        text: text,
        offset: 2,
        partSize: 2,
        request: (_, body) async {
          final part = jsonDecode(body)['text'] as String;
          expect(utf8.decode(utf8.encode(part)), part);
          pieces.add(part);
          return '{"quotes":[],"description":""}';
        },
      ),
      throwsFormatException,
    );
    expect(pieces.join(), '云〔点击处〕🌙白衣风起');
  });

  test(
    'requests stop immediately on cancellation or a provider failure',
    () async {
      var count = 0;
      await expectLater(
        CharacterPortraitLook.extract(
          name: '甲',
          text: '白衣长发\n青衣',
          offset: 0,
          partSize: 3,
          request: (_, _) async {
            count++;
            throw StateError('已取消');
          },
        ),
        throwsStateError,
      );
      expect(count, 1);
    },
  );
}

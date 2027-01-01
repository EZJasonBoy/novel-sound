import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/read_aloud_casting.dart';
import 'package:fqapp/services/legado_http_tts_catalog.dart';
import 'package:fqapp/services/ai_reading/ai_context_budget.dart';

void main() {
  ReadAloudCastTarget target(
    String name,
    String? gender, {
    List<String> samples = const ['你好。'],
  }) => ReadAloudCastTarget(
    key: (name: name, stage: null),
    gender: gender,
    samples: samples,
  );

  test('each target keeps its own gender and language requirements', () {
    final request = ReadAloudCastingRequest.build(
      targets: [target('甲', 'm'), target('乙', 'f')],
      voices: {
        'male': '男 young zh-CN',
        'female': '女 young zh-CN',
        'english': 'male en-US',
        'unknown': '未注明',
      },
    );
    final chosen = request.decode('{"a":[[1,2,0.9],[2,1,0.9]]}');
    expect(chosen, isEmpty);
    expect(
      request.decode('{"a":[[1,1,0.9],[2,2,0.8]]}').values.map((v) => v.voice),
      ['male', 'female'],
    );
    expect(request.decode('{"a":[[1,3,0.9]]}'), isEmpty);
    expect(request.decode('{"a":[[1,4,0.6]]}').values.single.voice, 'unknown');
    expect(jsonDecode(request.source)['v'], isNot(contains([3, 'male en-US'])));
  });

  test(
    'duplicates invalid ids and nonfinite or out of range confidence cannot bind',
    () {
      final request = ReadAloudCastingRequest.build(
        targets: [target('甲', null)],
        voices: {'voice': '中文'},
      );
      for (final reply in [
        '{"a":[[1,1,0.9],[1,1,0.8]]}',
        '{"a":[[1,999,0.9]]}',
        '{"a":[[1,1,1.1]]}',
        '{"a":[[1,1,-0.1]]}',
        '{"a":[[1,1,"0.9"]]}',
        '{"a":[[0,1,0.9]]}',
        '{"a":[[1,1,0.9],[1]]}',
      ]) {
        expect(request.decode(reply), isEmpty, reason: reply);
      }
      expect(() => request.decode('{"wrong":[]}'), throwsFormatException);
    },
  );

  test(
    'large catalogues keep stable original ids and include minority groups',
    () {
      final voices = {
        for (var i = 0; i < 80; i++) 'male-$i': '男 青年 ${'长画像' * 100}',
        'female-only': '女 青年 中文',
      };
      final request = ReadAloudCastingRequest.build(
        targets: [target('甲', 'm'), target('乙', 'f')],
        voices: voices,
        maximumBytes: 5000,
      );
      expect(request.voiceCount, lessThan(voices.length));
      final data = jsonDecode(request.source) as Map;
      expect((data['v'] as List).any((row) => row[0] == 81), isTrue);
      expect(
        request.decode('{"a":[[2,81,0.9]]}').values.single.voice,
        'female-only',
      );
      final selected = (data['v'] as List).map((r) => r[0]).toSet();
      final absent = [
        for (var i = 1; i <= 80; i++)
          if (!selected.contains(i)) i,
      ].first;
      expect(request.decode('{"a":[[1,$absent,0.9]]}'), isEmpty);
      expect(voices['female-only'], '女 青年 中文');
    },
  );

  test('request snapshots protect numbering from caller mutation', () {
    final samples = ['你好。'];
    final targets = [target('甲', 'm', samples: samples)];
    final voices = {'one': 'male 中文', 'two': 'female 中文'};
    final request = ReadAloudCastingRequest.build(
      targets: targets,
      voices: voices,
    );
    targets.clear();
    samples.clear();
    voices.clear();
    expect(request.targets.single.samples, ['你好。']);
    expect(request.decode('{"a":[[1,1,0.9]]}').values.single.voice, 'one');
  });

  for (final limit in ['bytes', 'tokens']) {
    test(
      '$limit trimming samples tags and defers occupied voices within each tag',
      () {
        final description = '长资料' * 50;
        final voices = {
          for (var i = 0; i < 80; i++) 'v$i': '男 青年 中文 $description',
          'v80': '男 青年 中文 $description',
          'v81': '男 青年 中文 $description',
          'female': '女 青年 中文 $description',
        };
        final tags = {
          for (var i = 0; i < 80; i++) 'v$i': ['温柔'],
          'v80': ['沉稳'],
          'v81': ['沉稳'],
          'female': ['温柔'],
        };
        var request = ReadAloudCastingRequest.build(
          targets: [target('甲', 'm'), target('乙', 'f')],
          voices: voices,
          speakers: {
            for (final entry in tags.entries)
              entry.key: HttpTtsOption(entry.key, entry.key, tags: entry.value),
          },
          occupied: {'v0', 'v80'},
          maximumBytes: limit == 'bytes' ? 5000 : 62 * 1024,
        );
        if (limit == 'tokens') {
          expect(request.voiceCount, voices.length);
          // Later edits to a source's metadata must leave this snapshot intact.
          for (final value in tags.values) {
            value.clear();
          }
          tags.clear();
          request = request.withTokenLimit(1700);
        }
        final data = jsonDecode(request.source) as Map;
        final ids = (data['v'] as List).map((row) => row[0] as int).toList();
        expect(request.voiceCount, lessThan(voices.length));
        expect(ids.take(3), [2, 83, 82]);
        expect(ids, isNot(contains(1)));
        if (ids.contains(81)) {
          expect(ids.indexOf(82), lessThan(ids.indexOf(81)));
        }
        expect(data['o'], ids.where((id) => id == 81).toList());
        final choices = request.decode('{"a":[[1,82,0.9],[2,83,0.8]]}');
        expect(choices[(name: '甲', stage: null)]!.voice, 'v81');
        expect(choices[(name: '乙', stage: null)]!.voice, 'female');
        expect(request.decode('{"a":[[1,83,0.9],[2,82,0.8]]}'), isEmpty);
        final absent = Iterable<int>.generate(
          83,
          (i) => i + 1,
        ).firstWhere((id) => !ids.contains(id));
        expect(request.decode('{"a":[[1,$absent,0.9]]}'), isEmpty);
        expect(voices['v81'], '男 青年 中文 $description');
        if (limit == 'bytes') {
          expect(
            utf8
                .encode(
                  jsonEncode([
                    {
                      'role': 'system',
                      'content': ReadAloudCastingRequest.systemPrompt,
                    },
                    {'role': 'user', 'content': request.source},
                  ]),
                )
                .length,
            lessThanOrEqualTo(5000),
          );
        } else {
          expect(
            estimateAiMessagesTokens([
              {
                'role': 'system',
                'content': ReadAloudCastingRequest.systemPrompt,
              },
              {'role': 'user', 'content': request.source},
            ]),
            lessThanOrEqualTo(1700),
          );
        }
      },
    );
  }

  test('untrimmed metadata keeps the original catalogue and unknown tags', () {
    final request = ReadAloudCastingRequest.build(
      targets: [target('甲', null)],
      voices: {'occupied': '中文', 'free': '中文', 'unknown': '中文'},
      speakers: const {
        'occupied': HttpTtsOption('a', '甲', tags: ['温柔']),
        'free': HttpTtsOption('b', '乙', tags: ['沉稳']),
      },
      occupied: {'occupied'},
    );
    final data = jsonDecode(request.source) as Map;
    expect(data['v'], [
      [1, '中文'],
      [2, '中文'],
      [3, '中文'],
    ]);
    expect(data['o'], [1]);
    expect(request.decode('{"a":[[1,3,0.9]]}').values.single.voice, 'unknown');
  });

  test(
    'declared stage leads a small catalogue and never forwards private options',
    () {
      const speaker = HttpTtsOption(
        'z',
        '试音',
        gender: 'female',
        language: 'zh-CN',
        extra: {
          'age_stage': 'teen',
          'age_min': 12,
          'age_max': 17,
          'token': 'private',
        },
      );
      final label = castingVoiceLabel(speaker);
      expect(label, contains('少年'));
      expect(label, contains('12–17岁'));
      expect(label, isNot(contains('private')));
      final request = ReadAloudCastingRequest.build(
        targets: const [
          ReadAloudCastTarget(
            key: (name: '乙', stage: null),
            gender: 'f',
            ageBand: '少年',
          ),
        ],
        voices: {
          for (var i = 0; i < 30; i++) 'v$i': '女 青年 中文 ${'长资料' * 50}',
          'z': label,
        },
        speakers: const {'z': speaker},
        occupied: {},
      ).withTokenLimit(1200);
      expect((jsonDecode(request.source)['v'] as List).first[0], 31);
      expect(request.decode('{"a":[[1,31,0.9]]}').values.single.voice, 'z');
      expect(request.source, isNot(contains('private')));
      expect(
        castingVoiceLabel(
          const HttpTtsOption(
            'a',
            '甲',
            extra: {'age_min': 17, 'age_max': 12, 'age_stage': 'unconfirmed'},
          ),
        ),
        '甲',
      );
    },
  );

  test('token limits retain stable IDs and reject an oversized target set', () {
    final request = ReadAloudCastingRequest.build(
      targets: [target('甲', 'm'), target('乙', 'f')],
      voices: {
        for (var i = 0; i < 40; i++) 'm$i': '男 青年 中文 ${'长资料' * 40}',
        'f': '女 青年 中文',
      },
    );
    final limited = request.withTokenLimit(1700);
    expect(limited.voiceCount, lessThan(request.voiceCount));
    expect(
      estimateAiMessagesTokens([
        {'role': 'system', 'content': ReadAloudCastingRequest.systemPrompt},
        {'role': 'user', 'content': limited.source},
      ]),
      lessThanOrEqualTo(1700),
    );
    expect(limited.decode('{"a":[[2,41,0.9]]}').values.single.voice, 'f');
    expect(
      limited.targets.map((t) => t.key),
      request.targets.map((t) => t.key),
    );
    expect(() => request.withTokenLimit(10), throwsFormatException);
  });

  test(
    'oversized source and duplicate targets fail without dropping a role',
    () {
      expect(
        () => ReadAloudCastingRequest.build(
          targets: [target('甲', null), target('甲', null)],
          voices: {'v': '中文'},
        ),
        throwsFormatException,
      );
      expect(
        () => ReadAloudCastingRequest.build(
          targets: [target('甲', null)],
          voices: {'v': '中文'},
          maximumBytes: 10,
        ),
        throwsFormatException,
      );
    },
  );
}

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/read_aloud_casting.dart';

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

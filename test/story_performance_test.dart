import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/legado_http_tts_cache.dart';
import 'package:fqapp/services/legado_http_tts_catalog.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';
import 'package:fqapp/services/narration_roles.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:fqapp/services/story_performance.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
    'a saved direction reaches the correct cue and the HTTP request only',
    () async {
      const text = '雨落下。\n“等等！”';
      final roles = NarrationRoles('book', 'c1', text, 'voice')..enabled = true;
      final source = roles.source;
      final i = source.units.indexWhere((u) => u.start == text.indexOf('“'));
      expect(i, greaterThan(0));
      final result = source.decodeResult(
        jsonEncode({
          'parts': [
            [i + 1, 'dialogue', '小雨'],
          ],
          'scenes': [
            {
              'start': 1,
              'end': source.units.length,
              'title': '门外',
              'time': '夜间',
            },
          ],
          'performances': [
            {
              'unit': i + 1,
              'emotion': '紧张',
              'styleTags': ['急切', '低声', '低声'],
              'performanceInstruction': '压低"声音"&轻读',
              'emotionIntensity': 0.8,
            },
          ],
        }),
      );
      await roles.storyboardCache.save(
        source,
        result.parts,
        scenes: result.scenes,
        performances: result.performances,
      );
      await roles.reloadStoryboard();
      final draft = roles.draft();
      final cue = draft.expressionAt(text.indexOf('等'));
      expect(cue['sceneContext'], '门外 · 夜间');
      expect(cue['sceneTitle'], '门外');
      expect(cue['roleName'], '小雨');
      expect(draft.expressionAt(0)['roleName'], '旁白');
      expect(cue['styleTags'], '急切,低声');
      expect(draft.expressionAt(0).containsKey('emotion'), isFalse);
      expect(draft.expressionAt(text.length), isEmpty);
      const rule = LegadoHttpTtsRule(
        id: 'v',
        name: 'v',
        urlRule:
            'https://example.org/tts,{"method":"POST","contentType":"application/json","body":{"text":"{{speakText}}","voice":"{{currentEmotionTag}}","instruction":"{{performanceInstruction}}","style":"{{styleTags}}","emotion":"{{emotion}}","scene":"{{sceneContext}}"}}',
        emotions: [HttpTtsOption('tense', '紧张'), HttpTtsOption('calm', '平静')],
      );
      final applied = rule.forExpression(cue);
      final request = LegadoHttpTtsSynthesizer.prepareRequest(
        rule: applied,
        text: '等等！',
        rate: 1,
      );
      final fields = jsonDecode(
        utf8.decode(base64Decode(request['body'] as String)),
      );
      expect(fields['instruction'], cue['performanceInstruction']);
      expect(fields['voice'], 'tense');
      expect(fields['scene'], cue['sceneContext']);
      expect(fields['style'], cue['styleTags']);
      expect(fields['text'], '等等！');
      expect(rule.activeEmotion, isNull);
      expect(applied.toJson().toString(), isNot(contains('压低')));
      final manual = rule
          .copyWith(selectedEmotionTag: 'calm')
          .forExpression(cue);
      expect(manual.expression['emotion'], '平静');
      expect(manual.activeEmotion!.id, 'calm');
      expect(
        LegadoHttpTtsCache.key(applied, '等等！', 1),
        isNot(
          LegadoHttpTtsCache.key(
            rule.forExpression({...cue, 'performanceInstruction': '加速'}),
            '等等！',
            1,
          ),
        ),
      );
      draft.enabled = false;
      expect(draft.expressionAt(text.indexOf('等')), isEmpty);
      await StoryboardCache.clearBook('book');
      await roles.reloadStoryboard();
      expect(roles.expressionAt(text.indexOf('等')), isEmpty);
    },
  );
  test(
    'undeclared directions are omitted and numeric strength is JSON-safe',
    () {
      const rule = LegadoHttpTtsRule(
        id: 'v',
        name: 'v',
        urlRule: 'https://example.org/?q={{speakText}}',
      );
      expect(rule.forExpression({'sceneContext': 'unknown'}), same(rule));
      final template = rule.copyWith(
        urlRule: 'https://example.org/?q={{speakText}}&e={{emotionIntensity}}',
      );
      String body(LegadoHttpTtsRule r) => r.expandBody(
        '{"e":{{emotionIntensity}}}',
        contentType: 'application/json',
        text: 'a',
        rate: 1,
      );
      expect(jsonDecode(body(template))['e'], isNull);
      expect(
        jsonDecode(
          body(template.forExpression({'emotionIntensity': '0.65'})),
        )['e'],
        .65,
      );
    },
  );
  test('reject invalid cues without replacing the saved chapter', () {
    for (final invalid in [
      [
        {'unit': 0},
      ],
      [
        {'unit': 2},
      ],
      [
        {'unit': 1, 'emotionIntensity': 2},
      ],
      [
        {
          'unit': 1,
          'styleTags': ['a\nb'],
        },
      ],
      [
        {'unit': 1},
        {'unit': 1},
      ],
    ]) {
      expect(() => StoryPerformance.decode(invalid, 1), throwsFormatException);
    }
  });
}

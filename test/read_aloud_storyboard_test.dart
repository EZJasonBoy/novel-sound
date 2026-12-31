import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/narration_roles.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:fqapp/services/system_tts_voice_binding.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const body = '🌆门开了。\n她想，今天好冷。\n林雨说：“好久不见！”\n“请进。”';
  NarrationRoles script(int chapter, {String book = 'A', String text = body}) =>
      NarrationRoles(
        book,
        'c$chapter',
        text,
        'engine',
        position: (chapter: chapter, base: 0),
      )..enabled = true;
  setUp(() => SharedPreferences.setMockInitialValues({}));
  Map<int, StoryPart> parse(NarrationRoles r, String stage) {
    final units = r.source.units;
    int id(String word) =>
        1 +
        units.indexWhere(
          (u) => r.text.substring(u.start, u.end).contains(word),
        );
    return r.source.decode(
      jsonEncode({
        'parts': [
          [id('她想'), 'thought', '林雨', stage],
          [id('好久'), 'dialogue', '林雨'],
          [id('请进'), 'temporary', '路人'],
        ],
      }),
    );
  }

  test(
    'manual corrections to unquoted thoughts survive replacement and cache deletion',
    () async {
      final r = script(2);
      final parts = parse(r, '青年');
      r.useStoryboard(parts);
      r.manual[0] = '小雨';
      r.useStoryboard({});
      expect(r.speaker(0), '小雨');
      await r.save();
      await StoryboardCache.clearBook('A');
      final next = script(2);
      await next.load();
      expect(next.lines.first.start, body.indexOf('她想'));
      expect(next.manual[0], '小雨');
      expect(next.segment(body.indexOf('今天'), body.length).line, 0);
    },
  );
  test(
    'qualified manual and stage voices survive a different main engine, auto matches stay local',
    () async {
      final r = script(2);
      final fixed = const SystemTtsVoiceBinding(
        engine: 'engine',
        voice: 'v1',
      ).encode();
      final auto = const SystemTtsVoiceBinding(
        engine: 'engine',
        voice: 'v2',
      ).encode();
      r.bindVoice('林雨', fixed);
      r.stageVoices['小雨'] = {'童年': fixed};
      r.profiles['路人'] = '男';
      r.autoAssign({auto: '男声'});
      expect(r.voices['路人'], auto);
      await r.save();
      final next = NarrationRoles('A', 'c2', body, 'other');
      await next.load();
      expect(next.voices['林雨'], fixed);
      expect(next.stageVoices['小雨']?['童年'], fixed);
      expect(next.voices['路人'], isNull);
      next.bindVoice('林雨', null);
      await next.save();
      final back = script(2);
      await back.load();
      expect(back.voices['林雨'], isNull);
      expect(back.voices['路人'], auto);
    },
  );
  test(
    'only source coordinates enter the queue and corrections survive inserted thoughts',
    () async {
      final r = script(0);
      r.manual[0] = '小雨';
      final parts = parse(r, '童年');
      await r.storyboardCache.save(r.source, parts);
      r.useStoryboard(parts);
      expect(r.kindAt(0), SpeechKind.thought);
      expect(r.speaker(1), '小雨');
      expect(r.kindAt(2), SpeechKind.temporary);
      r.stageVoices['林雨'] = {'童年': 'child'};
      expect(r.segment(body.indexOf('她想'), body.length).voice, 'child');
      expect(r.segment(0, body.length).end, body.indexOf('她想'));
      expect(r.segment(body.indexOf('好久'), body.length).voice, isNull);
      await r.save();
      final restored = script(0);
      await restored.load();
      expect(restored.manual, {1: '小雨'});
      expect(restored.voiceAt(0), 'child');
      expect(restored.stageAt(2), isNull);
      expect(await StoryboardCache.clearBook('A'), 1);
      await restored.reloadStoryboard();
      expect(restored.lines.length, 2);
      expect(restored.manual, {0: '小雨'});
      expect(restored.stageVoices['林雨']?['童年'], 'child');
    },
  );

  test(
    'canonical order survives backwards jumps, ages, fixed voices and separate books',
    () async {
      final a = script(2);
      await a.storyboardCache.save(a.source, parse(a, '童年'));
      final b = script(5);
      await b.storyboardCache.save(b.source, parse(b, '青年'));
      final other = script(2, book: 'B');
      await other.storyboardCache.save(other.source, parse(other, '中年'));
      a.profiles['林雨'] = '女';
      a.stageVoices['林雨'] = {'童年': 'child', '青年': 'young'};
      a.autoAssign({'default': '女声'});
      await a.save();
      for (final (index, voice) in [
        (6, 'young'),
        (2, 'child'),
        (4, 'child'),
        (1, 'default'),
        (5, 'young'),
      ]) {
        final r = script(index);
        await r.load();
        expect(r.voiceAt(0), voice, reason: 'chapter $index');
      }
      a.bindVoice('林雨', 'default');
      await a.save();
      final fixed = script(6);
      await fixed.load();
      expect(fixed.stageAt(0), '青年');
      expect(fixed.voiceAt(0), 'default');
      await StoryboardCache.clearBook('A');
      await other.reloadStoryboard();
      expect(other.stageAt(0), '中年');
    },
  );

  test(
    'stale or malformed response cannot substitute different text',
    () async {
      final r = script(0);
      for (final input in [
        '{}',
        '{"parts":[[-1,"thought","小雨"]]}',
        '{"parts":[[1,"unknown","路人"]]}',
        '{"parts":[[1,"thought","小雨"],[1,"dialogue","小雨"]]}',
        '{"parts":[[1,"thought","小雨","bogus"]]}',
      ]) {
        expect(() => r.source.decode(input), throwsFormatException);
      }
      await r.storyboardCache.save(r.source, parse(r, '青年'));
      final updated = script(0, text: '序章。$body');
      await updated.reloadStoryboard();
      expect(updated.storyboard, isNull);
      expect(updated.lines.length, 2);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys().where((k) => k.startsWith('tts_board_')), isEmpty);
    },
  );
}

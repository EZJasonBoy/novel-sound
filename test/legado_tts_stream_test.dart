import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';
import 'package:fqapp/services/legado_tts_stream_protocol.dart';

void main() {
  final audio = Uint8List.fromList([73, 68, 51, 4, 0, 0]);
  group('bounded stream protocol', () {
    test(
      'text rules support array paths, outbound messages, timing and completion',
      () {
        final protocol = LegadoTtsStreamProtocol(
          text: '甲乙',
          config: {
            'openMessages': [
              {'synthesize': '甲乙'},
            ],
            'textRules': [
              {
                'matchPath': 'type',
                'equals': 'audio',
                'audioPath': r'$.chunks[0].bytes',
              },
              {
                'matchPath': 'type',
                'equals': 'finish',
                'finish': true,
                'sendMessages': ['ack'],
              },
            ],
          },
        );
        expect(protocol.openMessages, ['{"synthesize":"甲乙"}']);
        for (var i = 0; i < 2; i++) {
          protocol.text(
            jsonEncode({
              'type': 'audio',
              'chunks': [
                {'bytes': base64Encode(audio.sublist(i * 3, (i + 1) * 3))},
              ],
              'words': [
                {'word': i == 0 ? '甲' : '乙', 'start_ms': i == 0 ? 100 : 900},
              ],
            }),
          );
        }
        expect(protocol.text('{"type":"finish"}'), ['ack']);
        expect(protocol.finished, isTrue);
        expect(protocol.finishAudio(), audio);
        expect(protocol.marks.complete()?.startsMs, [100, 900]);
        expect(
          LegadoTtsStreamProtocol.atPath({
            'a': [1],
          }, r'$.a[9]'),
          isNull,
        );
        expect(
          LegadoTtsStreamProtocol.atPath({
            'a': [1],
          }, r'$.a[0]junk'),
          isNull,
        );
      },
    );
    test('PCM receives an accurate WAV header and rejects partial frames', () {
      final protocol = LegadoTtsStreamProtocol(
        text: '甲',
        config: {
          'pcm': {'sampleRate': 16000},
        },
      );
      protocol.append([1, 0, 2, 0]);
      final wav = protocol.finishAudio();
      expect(ascii.decode(wav.sublist(0, 4)), 'RIFF');
      expect(ByteData.sublistView(wav).getUint32(40, Endian.little), 4);
      expect(wav.sublist(44), [1, 0, 2, 0]);
      final partial = LegadoTtsStreamProtocol(
        text: '甲',
        config: {
          'pcm': {'sampleRate': 16000},
        },
      )..append([1]);
      expect(partial.finishAudio, throwsFormatException);
    });
    test(
      'limits and server error rules fail without revealing server text',
      () {
        final protocol = LegadoTtsStreamProtocol(
          text: '甲',
          config: {'maxAudioBytes': 2},
        );
        expect(() => protocol.binary([1, 2, 3]), throwsFormatException);
        final errors = LegadoTtsStreamProtocol(
          text: '甲',
          config: {
            'textRules': [
              {'matchPath': 'code', 'notEquals': 0, 'errorPath': 'secret'},
            ],
          },
        );
        expect(
          () => errors.text('{"code":1,"secret":"token=private"}'),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              isNot(contains('private')),
            ),
          ),
        );
      },
    );
  });

  group('real SSE and WebSocket transport', () {
    late HttpServer server;
    HttpOverrides? overrides;
    final sockets = <WebSocket>[];
    setUp(() async {
      overrides = HttpOverrides.current;
      HttpOverrides.global = null;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    });
    tearDown(() async {
      for (final socket in sockets) {
        await socket.close();
      }
      sockets.clear();
      await server.close(force: true);
      HttpOverrides.global = overrides;
    });
    LegadoHttpTtsRule rule(
      String path, {
      bool ws = false,
      bool local = true,
      Map<String, dynamic> options = const {},
    }) => LegadoHttpTtsRule(
      id: path,
      name: path,
      allowLocalTarget: local,
      urlRule:
          '${ws ? 'ws' : 'http'}://127.0.0.1:${server.port}$path,${jsonEncode(options)}',
    );

    test(
      'WebSocket JSON templates escape text once in both message phases',
      () {
        const text = r'他说："看看 C:\书架"';
        final request = LegadoHttpTtsSynthesizer.prepareRequest(
          rule: rule(
            '/ws',
            ws: true,
            options: {
              'websocket': {
                'openMessages': [
                  '{"text":"{{speakText}}"}',
                  {'text': '{{speakText}}'},
                ],
                'textRules': [
                  {
                    'sendMessages': ['[{{speakText}}]'],
                  },
                ],
              },
            },
          ),
          text: text,
          rate: 1,
        );
        final config = request['websocket'] as Map;
        final messages = LegadoTtsStreamProtocol.messages(
          config['openMessages'],
        );
        expect(messages, [
          jsonEncode({'text': text}),
          jsonEncode({'text': text}),
        ]);
        expect(config['textRules'].first['sendMessages'], [
          jsonEncode([text]),
        ]);
      },
    );

    test(
      'SSE gathers split audio, multiline JSON and successive timing fragments',
      () async {
        server.listen((request) async {
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          request.response.write(': heartbeat\r\n\r\n');
          for (var i = 0; i < 2; i++) {
            request.response.write(
              'data: {"audio":"${base64Encode(audio.sublist(i * 3, (i + 1) * 3))}",\n',
            );
            request.response.write(
              'data: "words":[{"word":"${i == 0 ? '甲' : '乙'}","start_ms":${i == 0 ? 100 : 900}}]}\n\n',
            );
            await request.response.flush();
          }
          request.response.write('data: [DONE]\n\n');
          await request.response.close();
        });
        final result = await LegadoHttpTtsSynthesizer().synthesize(
          rule: rule('/sse'),
          text: '甲乙',
          rate: 1.5,
        );
        expect(result.bytes, audio);
        expect(result.speechMarks?.startsMs, [100, 900]);
      },
    );

    test(
      'SSE requires completion when configured and stops on cancellation',
      () async {
        final connected = Completer<void>();
        server.listen((request) async {
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
          );
          request.response.write(
            'data: {"audio":"${base64Encode(audio)}"}\n\n',
          );
          await request.response.flush();
          if (request.uri.path == '/incomplete') {
            await request.response.close();
          } else {
            connected.complete();
            unawaited(request.response.done.catchError((_) {}));
          }
        });
        await expectLater(
          LegadoHttpTtsSynthesizer().synthesize(
            rule: rule(
              '/incomplete',
              options: {
                'stream': {'finishOnEof': false},
              },
            ),
            text: '甲',
            rate: 1,
          ),
          throwsA(isA<LegadoHttpTtsException>()),
        );
        final cancel = BackendRequest();
        final pending = LegadoHttpTtsSynthesizer().synthesize(
          rule: rule('/cancel'),
          text: '甲',
          rate: 1,
          cancellation: cancel,
        );
        final expected = expectLater(
          pending,
          throwsA(isA<BackendRequestAborted>()),
        );
        await connected.future;
        cancel.cancel();
        await expected;
      },
    );

    test(
      'WebSocket sends open messages and combines binary audio with text timing',
      () async {
        final received = Completer<String>();
        server.listen((request) async {
          final socket = await WebSocketTransformer.upgrade(request);
          sockets.add(socket);
          socket.listen((message) {
            if (!received.isCompleted) received.complete(message as String);
            socket.add(audio.sublist(0, 3));
            socket.add(audio.sublist(3));
            socket.add(
              '{"words":[{"word":"甲乙","start_ms":100,"end_ms":1700}]}',
            );
            socket.add('{"type":"complete"}');
          });
        });
        final result = await LegadoHttpTtsSynthesizer().synthesize(
          rule: rule(
            '/ws',
            ws: true,
            options: {
              'websocket': {
                'openMessages': [
                  {'text': '甲乙'},
                ],
                'textRules': [
                  {'matchPath': 'type', 'equals': 'complete', 'finish': true},
                ],
              },
            },
          ),
          text: '甲乙',
          rate: 2,
        );
        expect(await received.future, '{"text":"甲乙"}');
        expect(result.bytes, audio);
        expect(result.speechMarks?.startsMs, [100, 900]);
      },
    );

    test(
      'WebSocket cancellation interrupts a connection with no audio',
      () async {
        final connected = Completer<void>();
        server.listen((request) async {
          sockets.add(await WebSocketTransformer.upgrade(request));
          connected.complete();
        });
        final cancel = BackendRequest();
        final pending = LegadoHttpTtsSynthesizer().synthesize(
          rule: rule('/wait', ws: true),
          text: '甲',
          rate: 1,
          cancellation: cancel,
        );
        final expected = expectLater(
          pending,
          throwsA(isA<BackendRequestAborted>()),
        );
        await connected.future;
        cancel.cancel();
        await expected;
      },
    );

    test(
      'WebSocket rejects redirects and blocks private destinations by default',
      () async {
        var requests = 0;
        server.listen((request) async {
          requests++;
          request.response.statusCode = 302;
          request.response.headers.set(
            'location',
            'ws://127.0.0.1:${server.port}/other',
          );
          await request.response.close();
        });
        await expectLater(
          LegadoHttpTtsSynthesizer().synthesize(
            rule: rule('/blocked', ws: true, local: false),
            text: '甲',
            rate: 1,
          ),
          throwsA(isA<LegadoHttpTtsException>()),
        );
        expect(requests, 0);
        await expectLater(
          LegadoHttpTtsSynthesizer().synthesize(
            rule: rule('/redirect', ws: true),
            text: '甲',
            rate: 1,
          ),
          throwsA(isA<LegadoHttpTtsException>()),
        );
        expect(requests, 1);
      },
    );
  });
}

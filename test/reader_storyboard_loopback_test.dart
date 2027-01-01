import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/ai_reading/ai_budget.dart';
import 'package:fqapp/services/ai_reading/ai_client.dart';
import 'package:fqapp/services/ai_reading/ai_context_budget.dart';
import 'package:fqapp/services/ai_reading/ai_credentials.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';
import 'package:fqapp/services/narration_roles.dart';
import 'package:fqapp/services/read_aloud_cast_session.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:fqapp/services/read_aloud_casting.dart';
import 'package:fqapp/services/reader_ai_features.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/secure_key_storage_mock.dart';
import 'support/self_signed_tls_server.dart';

class _RealLoopbackHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ReaderAiFeaturesStore features;
  late AiSettingsStore settings;
  late HttpServer server;
  late IOClient client;
  late ReaderAiRequestCancellation token;
  final received = <Map>[];
  final catalogue = <HttpRequest>[];
  var redirectCatalogue = false;
  late Future<void> Function(HttpRequest request, Map body) reply;
  const route = ReaderAiFeatureRoute(
    providerId: 'local',
    modelId: 'loopback',
    contextWindow: 8192,
    outputTokenLimit: 1024,
  );

  Future<void> respond(HttpRequest request, String content) async {
    request.response.headers.contentType = ContentType.json;
    request.response.write(
      jsonEncode({
        'choices': [
          {
            'message': {'role': 'assistant', 'content': content},
            'finish_reason': 'stop',
          },
        ],
        'usage': {
          'prompt_tokens': 40,
          'completion_tokens': 20,
          'total_tokens': 60,
        },
      }),
    );
    await request.response.close();
  }

  // Keep a partial response on the wire until the client cancels. Own the
  // socket directly so cleanup never writes a final HTTP chunk to a closed TLS
  // stream. Complete teardown before the next test reuses the server.
  Future<void> partialReply(
    HttpRequest request,
    Completer<void> started,
    Future<void> release,
  ) async {
    final body = utf8.encode('{"choices":[');
    request.response.headers.contentType = ContentType.json;
    request.response.contentLength = body.length + 100;
    final socket = await request.response.detachSocket(writeHeaders: true);
    try {
      socket.add(body);
      await socket.flush();
      started.complete();
      await release;
    } finally {
      socket.destroy();
    }
  }

  String compactReply(Map body) {
    final data =
        jsonDecode((body['messages'] as List).last['content'] as String) as Map;
    final prompt = data['紧凑分镜正文'] as String;
    return 'R [["R1","林雨"]]\nA\n${RegExp(r'⟦D([0-9]+)⟧').allMatches(prompt).map((m) => 'D${m[1]}|R1').join('\n')}';
  }

  Future<NarrationRoles> loadRoles(String bookId) async {
    final roles = NarrationRoles(
      bookId,
      'cast-session',
      '林雨说：“你好。”',
      'loopback-engine',
    );
    await roles.load();
    return roles;
  }

  Future<NarrationRoles> createRoles(String bookId) async {
    final roles = await loadRoles(bookId);
    roles.enabled = true;
    roles.manual[0] = '林雨';
    await roles.save();
    await settings.setBookOverride(bookId, 'enabled', true);
    return loadRoles(bookId);
  }

  Future<Set<String>> requestIds() async {
    await AiStore.instance.init();
    return {
      for (final record in await AiStore.instance.requests()) record.requestId,
    };
  }

  setUpAll(() async {
    final root = await Directory.systemTemp.createTemp('storyboard-loopback-');
    Hive.init(root.path);
    SharedPreferences.setMockInitialValues({});
    mockSecureKeyStorage();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => root.path,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('fqapp/ai_request'),
      (call) async => call.method == 'acquire' ? 'local-lease' : null,
    );
    server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      await createSelfSignedSecurityContext(),
    );
    server.listen((request) async {
      if (request.uri.path == '/v1/models') {
        catalogue.add(request);
        expect(request.method, 'GET');
        expect(request.uri.query, isEmpty);
        expect(
          request.headers.value('authorization'),
          'Bearer test-loopback-only',
        );
        expect(await request.isEmpty, true);
        if (redirectCatalogue) {
          request.response.statusCode = 302;
          request.response.headers.set('Location', '/v1/chat/completions');
        } else {
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'data': [
                {'id': 'other', 'context_length': 4096},
                {
                  'id': 'loopback',
                  'context_length': 128000,
                  'top_provider': {
                    'context_length': 65536,
                    'max_completion_tokens': 4096,
                  },
                },
              ],
            }),
          );
        }
        await request.response.close();
        return;
      }
      expect(request.method, 'POST');
      expect(request.uri.path, '/v1/chat/completions');
      expect(request.headers.contentType?.mimeType, 'application/json');
      final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      received.add(body);
      await reply(request, body);
    });
    final transport =
        HttpOverrides.runWithHttpOverrides(
            () => HttpClient(),
            _RealLoopbackHttp(),
          )
          ..badCertificateCallback = (certificate, host, port) =>
              host == '127.0.0.1' && port == server.port;
    client = IOClient(transport);
    features = http.runWithClient(
      () => ReaderAiFeaturesStore.instance,
      () => client,
    );
    settings = AiSettingsStore.instance;
    await features.load();
    await settings.upsertProvider(
      AiProviderProfile(
        id: 'local',
        label: 'local',
        baseUrl: 'https://127.0.0.1:${server.port}/v1',
        credentialRef: 'loopback-key',
        outputMode: AiOutputMode.jsonObject,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      ),
    );
    await AiCredentialStore.instance.write(
      'loopback-key',
      'test-loopback-only',
    );
    addTearDown(() async {
      client.close();
      await server.close(force: true);
      await Hive.close();
      await root.delete(recursive: true);
    });
  });
  setUp(() async {
    received.clear();
    catalogue.clear();
    redirectCatalogue = false;
    token = ReaderAiRequestCancellation();
    await features.saveRoute(ReaderAiFeature.characters, route);
    await settings.saveDevice(const AiDeviceSettings(cloudConsent: true));
    reply = (request, body) => respond(request, compactReply(body));
  });

  test(
    'model directory uses the confirmed origin and the selected route limits',
    () async {
      const feature = ReaderAiFeature.characters;
      final target = features.portraitDestination(feature)!;
      final limits = await features.readCharacterModelLimits(target, token);
      expect(limits, (context: 65536, output: 4096));
      expect(catalogue, hasLength(1));
      expect(received, isEmpty);
      expect(features.route(feature).contextWindow, 8192);
      await features.saveRoute(
        feature,
        route.copyWith(
          contextWindow: limits.context,
          outputTokenLimit: limits.output,
        ),
      );
      final prefs = await SharedPreferences.getInstance();
      final saved = jsonDecode(prefs.getString('reader_ai_features_v1')!);
      expect(saved['characters']['contextWindow'], 65536);
      expect(saved['characters']['outputTokenLimit'], 4096);
    },
  );

  test(
    'a model directory cannot redirect credentials or query a stale destination',
    () async {
      const feature = ReaderAiFeature.characters;
      final target = features.portraitDestination(feature)!;
      redirectCatalogue = true;
      await expectLater(
        features.readCharacterModelLimits(target, token),
        throwsA(isA<AiNetworkException>()),
      );
      await features.saveRoute(feature, route.copyWith(modelId: 'other'));
      await expectLater(
        features.readCharacterModelLimits(target, token),
        throwsA(isA<AiNetworkException>()),
      );
      expect(catalogue, hasLength(1));
      expect(received, isEmpty);
      expect(
        AiChatCompletionsClient.catalogueUri(
          'https://example.org/api/v1/chat/completions',
        ).path,
        '/api/v1/models',
      );
      expect(
        () => AiChatCompletionsClient.catalogueUri(
          'https://example.org/v1?token=x',
        ),
        throwsA(isA<AiNetworkException>()),
      );
    },
  );

  test(
    'persisted model budgets reach a real HTTPS loopback request and ledger',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final stored =
          jsonDecode(prefs.getString('reader_ai_features_v1')!) as Map;
      final reopened = ReaderAiFeatureRoute.fromJson(stored['characters']);
      expect(reopened.contextWindow, 8192);
      expect(reopened.outputTokenLimit, 1024);
      final result = await features.generateStoryboardResult(
        bookId: 'loopback',
        chapterId: 'small',
        chapter: StoryboardSource('林雨说：“你好。”', const []).forGeneration,
        hints: const {},
        canSend: () => true,
        cancellation: token,
        performanceFields: const {},
      );
      expect(result.parts.values.single.speaker, '林雨');
      final body = received.single;
      expect(body['model'], 'loopback');
      expect(body['max_tokens'], 1024);
      expect(
        estimateAiMessagesTokens([
          for (final m in body['messages'] as List)
            {'role': m['role'] as String, 'content': m['content'] as String},
        ]),
        lessThanOrEqualTo(reopened.contextBudget.input(1024)),
      );
      final records = await AiStore.instance.requests();
      expect(
        records.where((record) => record.usage.totalTokens == 60),
        hasLength(1),
      );
    },
  );

  test(
    'casting output budget and disabled reasoning are received on the socket',
    () async {
      reply = (request, body) => respond(request, '{"a":[[1,1,0.9]]}');
      final result = await features.assignCastVoices(
        bookId: 'loopback',
        chapterId: 'cast',
        request: ReadAloudCastingRequest.build(
          targets: const [
            ReadAloudCastTarget(
              key: (name: '林雨', stage: null),
              gender: 'f',
              samples: ['你好。'],
            ),
          ],
          voices: {'female': '女 青年 中文'},
        ),
        confirmedDestination: features.portraitDestination(
          ReaderAiFeature.characters,
        )!,
        canSend: () => true,
        cancellation: token,
      );
      expect(result.values.single.voice, 'female');
      expect(received.single['max_tokens'], 280);
      expect(received.single['reasoning_effort'], 'none');
    },
  );

  test(
    'a timed out casting catalogue cannot continue probing engines',
    () async {
      const bookId = 'cast-session-slow-catalogue';
      final roles = await createRoles(bookId);
      final session = ReadAloudCastSession(bookId);
      addTearDown(session.cancel);
      await session.authorize(session.destination);
      final before = await requestIds();
      final started = Completer<void>();
      final probe = Completer<void>();
      final done = Completer<void>();
      var laterProbes = 0;
      bool Function()? stillValid;

      final pending = session.prepare(
        roles: roles,
        current: () => true,
        reload: () => loadRoles(bookId),
        catalogue: (valid) async {
          stillValid = valid;
          started.complete();
          await probe.future;
          if (valid()) laterProbes++;
          done.complete();
          return {'female': '中文 女青年'};
        },
      );
      try {
        await started.future;
        expect(stillValid!(), isTrue);
        expect(await pending, isNull);
        expect(stillValid!(), isFalse);
        probe.complete();
        await done.future;
        expect(laterProbes, 0);
        expect(received, isEmpty);
        expect(await requestIds(), before);
        final reopened = await loadRoles(bookId);
        expect(reopened.castingTargets, isNotEmpty);
      } finally {
        if (!probe.isCompleted) probe.complete();
        await pending;
      }
    },
  );

  test(
    'a persisted casting grant sends through the session and saves its binding',
    () async {
      const bookId = 'cast-session-authorized';
      final roles = await createRoles(bookId);
      final before = await requestIds();
      final session = ReadAloudCastSession(bookId);
      addTearDown(session.cancel);
      var catalogues = 0;
      Future<Map<String, String>> catalogue(bool Function() valid) async {
        catalogues++;
        expect(valid(), isTrue);
        return {'female': '中文 女青年'};
      }

      expect(await session.enabled(), isFalse);
      expect(
        await session.prepare(
          roles: roles,
          current: () => true,
          reload: () => loadRoles(bookId),
          catalogue: catalogue,
        ),
        isNull,
      );
      expect(catalogues, 0);
      expect(received, isEmpty);
      expect(await requestIds(), before);

      await session.authorize(session.destination);
      final reopened = ReadAloudCastSession(bookId);
      addTearDown(reopened.cancel);
      expect(await reopened.enabled(), isTrue);
      reply = (request, body) async {
        final snapshot = await AiBudgetService.instance.snapshot(bookId);
        final estimate =
            estimateAiMessagesTokens([
              for (final message in body['messages'] as List)
                {
                  'role': message['role'] as String,
                  'content': message['content'] as String,
                },
            ]) +
            (body['max_tokens'] as int) +
            512;
        expect(snapshot.book.reservedTokenSum, estimate);
        expect(snapshot.book.reservedTokenEstimates.values, [estimate]);
        expect(snapshot.daily.reservedTokenSum, greaterThanOrEqualTo(estimate));
        await respond(request, '{"a":[[1,1,0.9]]}');
      };
      final result = await reopened.prepare(
        roles: await loadRoles(bookId),
        current: () => true,
        reload: () => loadRoles(bookId),
        catalogue: catalogue,
      );
      expect(result?.voices['林雨'], 'female');
      expect(received, hasLength(1));
      expect(received.single['model'], 'loopback');
      expect(received.single['max_tokens'], 280);
      expect(received.single['reasoning_effort'], 'none');
      expect(catalogues, 2);
      final records = (await AiStore.instance.requests())
          .where((record) => !before.contains(record.requestId))
          .toList();
      expect(records, hasLength(1));
      expect(records.single.usage.totalTokens, 60);
      expect(records.single.errorCode, isNull);
      final persisted = await loadRoles(bookId);
      expect(persisted.voices['林雨'], 'female');
      expect(persisted.castingTargets, isEmpty);
      final settled = await AiBudgetService.instance.snapshot(bookId);
      expect(settled.book.reservedTokenSum, 0);
      expect(settled.book.tokenSum, 60);
    },
  );

  for (final gate in [
    'revoked',
    'book-disabled',
    'device-disabled',
    'consent-revoked',
    'model-changed',
    'revoked-during-catalogue',
    'model-changed-during-catalogue',
  ]) {
    test('a session rejects $gate without HTTP or ledger usage', () async {
      final bookId = 'cast-session-$gate';
      final roles = await createRoles(bookId);
      final session = ReadAloudCastSession(bookId);
      addTearDown(session.cancel);
      await session.authorize(session.destination);
      expect(await session.enabled(), isTrue);
      final before = await requestIds();
      var catalogues = 0;
      if (gate == 'revoked') await session.authorize(null);
      if (gate == 'book-disabled') {
        await settings.setBookOverride(bookId, 'enabled', false);
      }
      if (gate == 'device-disabled') {
        await settings.saveDevice(
          const AiDeviceSettings(cloudConsent: true, deviceDisabled: true),
        );
      }
      if (gate == 'consent-revoked') {
        await settings.saveDevice(const AiDeviceSettings(cloudConsent: false));
      }
      if (gate == 'model-changed') {
        await features.saveRoute(
          ReaderAiFeature.characters,
          route.copyWith(modelId: 'changed-after-authorization'),
        );
      }
      final result = await session.prepare(
        roles: roles,
        current: () => true,
        reload: () => loadRoles(bookId),
        catalogue: (valid) async {
          catalogues++;
          expect(valid(), isTrue);
          if (gate == 'revoked-during-catalogue') {
            await session.authorize(null);
          }
          if (gate == 'model-changed-during-catalogue') {
            await features.saveRoute(
              ReaderAiFeature.characters,
              route.copyWith(modelId: 'changed-during-catalogue'),
            );
          }
          return {'female': '中文 女青年'};
        },
      );
      expect(result, isNull);
      expect(catalogues, gate.contains('during-catalogue') ? 1 : 0);
      expect(received, isEmpty);
      expect(await requestIds(), before);
      expect((await loadRoles(bookId)).voices, isEmpty);
      expect(
        (await AiBudgetService.instance.snapshot(bookId)).book.reservedTokenSum,
        0,
      );
      if (gate.startsWith('revoked') || gate.startsWith('model-changed')) {
        expect(await session.enabled(), isFalse);
      }
    });
  }

  for (final gate in ['revoked', 'book-disabled', 'model-changed']) {
    test('a session rechecks $gate after foreground acquisition', () async {
      final bookId = 'cast-session-acquire-$gate';
      final roles = await createRoles(bookId);
      final session = ReadAloudCastSession(bookId);
      addTearDown(session.cancel);
      await session.authorize(session.destination);
      final before = await requestIds();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('fqapp/ai_request');
      var acquisitions = 0;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'acquire') return null;
        acquisitions++;
        if (gate == 'revoked') await session.authorize(null);
        if (gate == 'book-disabled') {
          await settings.setBookOverride(bookId, 'enabled', false);
        }
        if (gate == 'model-changed') {
          await features.saveRoute(
            ReaderAiFeature.characters,
            route.copyWith(modelId: 'changed-during-acquire'),
          );
        }
        return 'local-lease';
      });
      try {
        final result = await session.prepare(
          roles: roles,
          current: () => true,
          reload: () => loadRoles(bookId),
          catalogue: (valid) async {
            expect(valid(), isTrue);
            return {'female': '中文 女青年'};
          },
        );
        expect(result, isNull);
        expect(acquisitions, 1);
        expect(received, isEmpty);
        expect(await requestIds(), before);
        expect((await loadRoles(bookId)).voices, isEmpty);
        expect(
          (await AiBudgetService.instance.snapshot(
            bookId,
          )).book.reservedTokenSum,
          0,
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
        messenger.setMockMethodCallHandler(
          channel,
          (call) async => call.method == 'acquire' ? 'local-lease' : null,
        );
      }
    });
  }

  test('automatic casting rejects its token estimate before sending', () async {
    const bookId = 'cast-session-over-budget';
    final roles = await createRoles(bookId);
    final session = ReadAloudCastSession(bookId);
    addTearDown(session.cancel);
    await session.authorize(session.destination);
    await settings.setBookOverride(bookId, 'bookTokenLimit', 1);
    final before = await requestIds();
    final result = await session.prepare(
      roles: roles,
      current: () => true,
      reload: () => loadRoles(bookId),
      catalogue: (_) async => {'female': '中文 女青年'},
    );
    expect(result, isNull);
    expect(received, isEmpty);
    expect(await requestIds(), before);
    expect(
      (await AiBudgetService.instance.snapshot(bookId)).book.reservedTokenSum,
      0,
    );
    expect((await loadRoles(bookId)).voices, isEmpty);
  });

  test(
    'a cancelled session settles its persisted estimate after socket send',
    () async {
      const bookId = 'cast-session-cancelled-sent';
      final roles = await createRoles(bookId);
      final session = ReadAloudCastSession(bookId);
      addTearDown(session.cancel);
      await session.authorize(session.destination);
      final before = await requestIds();
      final started = Completer<void>(), release = Completer<void>();
      var estimate = 0;
      Future<void>? responding;
      reply = (request, _) async {
        estimate = (await AiBudgetService.instance.snapshot(
          bookId,
        )).book.reservedTokenSum;
        await (responding = partialReply(request, started, release.future));
      };
      final result = session.prepare(
        roles: roles,
        current: () => true,
        reload: () => loadRoles(bookId),
        catalogue: (_) async => {'female': '中文 女青年'},
      );
      try {
        await started.future.timeout(const Duration(seconds: 10));
        session.cancel();
        expect(await result.timeout(const Duration(seconds: 10)), isNull);
        expect(received, hasLength(1));
        final records = (await AiStore.instance.requests())
            .where((record) => !before.contains(record.requestId))
            .toList();
        expect(records, hasLength(1));
        expect(records.single.errorCode, 'REQUEST_ABORTED');
        final settled = await AiBudgetService.instance.snapshot(bookId);
        expect(estimate, greaterThan(0));
        expect(settled.book.reservedTokenSum, 0);
        expect(settled.book.tokenSum, estimate);
        expect(settled.book.unknownUsageCount, 1);
        expect((await loadRoles(bookId)).voices, isEmpty);
      } finally {
        if (!release.isCompleted) release.complete();
        await responding;
      }
    },
  );

  test(
    'a real transport cancellation prevents the next approved window',
    () async {
      await features.saveRoute(
        ReaderAiFeature.characters,
        route.copyWith(contextWindow: 4096, outputTokenLimit: 512),
      );
      final started = Completer<void>(), release = Completer<void>();
      Future<void>? responding;
      reply = (request, _) =>
          responding = partialReply(request, started, release.future);
      final text = [
        for (var i = 0; i < 80; i++) '林雨说：“第$i次${'台词' * 30}。”',
      ].join('\n');
      final completion = expectLater(
        features.generateStoryboardResult(
          bookId: 'loopback',
          chapterId: 'cancel',
          chapter: StoryboardSource(text, const []).forGeneration,
          hints: const {},
          canSend: () => true,
          cancellation: token,
          performanceFields: const {},
          confirmWindowedRequests: (requests, maximum) async {
            expect(requests, greaterThan(1));
            return true;
          },
        ),
        throwsA(
          isA<AiNetworkException>().having(
            (e) => e.code,
            'code',
            'REQUEST_ABORTED',
          ),
        ),
      );
      try {
        await started.future.timeout(const Duration(seconds: 10));
        token.cancel();
        await completion;
        expect(received, hasLength(1));
      } finally {
        if (!release.isCompleted) release.complete();
        await responding;
      }
    },
  );
}

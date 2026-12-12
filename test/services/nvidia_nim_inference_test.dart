import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pocketllm_lite/services/inference_service.dart';
import 'package:pocketllm_lite/services/network_gateway.dart';
import 'package:pocketllm_lite/services/nvidia_nim_catalog.dart';
import 'package:pocketllm_lite/services/openai_compatible_inference_service.dart';
import 'package:pocketllm_lite/services/remote_provider_registry.dart';

const _cfg = RemoteProviderConfig(
  id: NvidiaNimCatalog.providerId,
  name: 'NVIDIA NIM',
  baseUrl: NvidiaNimCatalog.baseUrl,
  apiKey: 'unit-test-key',
  modelId: NvidiaNimCatalog.auto,
);

const _ids = [
  NvidiaNimCatalog.lightning,
  NvidiaNimCatalog.ultra,
  NvidiaNimCatalog.step,
  NvidiaNimCatalog.superVl,
  NvidiaNimCatalog.nanoOmni,
  'nvidia/nemotron-3.5-embed-1b',
  'nvidia/nemotron-3.5-content-safety',
];

http.Response _catalog() => http.Response(
      jsonEncode({
        'data': [
          for (final id in _ids) {'id': id},
          {
            'id': 'perplexity-ai/decision',
            'supported_endpoints': ['/v1/decisions'],
          },
        ],
      }),
      200,
    );

http.Response _reply() => http.Response(
      'data: {"choices":[{"delta":{"content":"ready"}}]}\n\ndata: [DONE]\n\n',
      200,
      headers: {'content-type': 'text/event-stream'},
    );

OpenAiCompatibleInferenceService _subject(
  Future<http.Response> Function(http.Request r) chat,
) {
  return OpenAiCompatibleInferenceService(
    _cfg,
    network: NetworkGateway(
      client: MockClient((r) async {
        expect(r.url.host, NvidiaNimCatalog.host);
        expect(r.headers['authorization'], 'Bearer unit-test-key');
        if (r.url.path == '/v1/models') return _catalog();
        expect(r.url.path, '/v1/chat/completions');
        return chat(r);
      }),
    ),
  );
}

ChatRequest _turn({bool image = false}) => ChatRequest(
      modelId: _cfg.selectionId,
      messages: [
        ChatRequestMessage(
          role: 'user',
          content: 'Hello',
          images: image ? ['aW1hZ2U='] : null,
        ),
      ],
    );

void main() {
  test('public catalog is not treated as all chat, exposes Auto', () async {
    final svc = _subject((_) async => _reply());
    final rows = await svc.listModels();
    expect(rows.length, 6);
    expect(rows.first.id, _cfg.selectionId);
    expect(rows.first.supportsVision, isTrue);
    expect(rows.any((m) => m.name.contains('embed')), isFalse);
    expect(rows.any((m) => m.name.contains('safety')), isFalse);
  });

  test(
    'text failover caps attempts at three and streams just one response',
    () async {
      final models = <String>[];
      final svc = _subject((r) async {
        models.add((jsonDecode(r.body) as Map)['model'] as String);
        return models.length < 3 ? http.Response('unavailable', 503) : _reply();
      });
      expect(await svc.chatStream(_turn()).map((e) => e.text).join(), 'ready');
      expect(models, [
        NvidiaNimCatalog.lightning,
        NvidiaNimCatalog.ultra,
        NvidiaNimCatalog.step,
      ]);
    },
  );

  test('image failover never sends attachment to a text-only model', () async {
    final models = <String>[];
    final svc = _subject((r) async {
      final body = jsonDecode(r.body) as Map;
      models.add(body['model'] as String);
      expect(r.body, contains('data:image/jpeg;base64,aW1hZ2U='));
      return models.length < 2 ? http.Response('retry', 503) : _reply();
    });
    await svc.chatStream(_turn(image: true)).drain<void>();
    expect(models, [NvidiaNimCatalog.superVl, NvidiaNimCatalog.nanoOmni]);
  });

  for (final status in [400, 401, 402, 403]) {
    test('does not fall back after HTTP $status', () async {
      var attempts = 0;
      final svc = _subject((_) async {
        attempts++;
        return http.Response('error', status);
      });
      await expectLater(
        svc.chatStream(_turn()),
        emitsError(isA<RemoteProviderError>()),
      );
      expect(attempts, 1);
    });
  }

  test('stops rather than ignoring long rate-limit cooldown', () async {
    var attempts = 0;
    final svc = _subject((_) async {
      attempts++;
      return http.Response('rate limit', 429, headers: {'retry-after': '60'});
    });
    await expectLater(
      svc.chatStream(_turn()),
      emitsError(isA<RemoteProviderError>()),
    );
    expect(attempts, 1);
  });

  test('does not switch model after visible output', () async {
    var attempts = 0;
    final svc = _subject((_) async {
      attempts++;
      return http.Response(
        'data: {"choices":[{"delta":{"content":"partial"}}]}\n\n'
        'data: malformed\n\n',
        200,
      );
    });
    await expectLater(
      svc.chatStream(_turn()).map((e) => e.text),
      emitsInOrder(['partial', emitsError(isA<FormatException>())]),
    );
    expect(attempts, 1);
  });
}

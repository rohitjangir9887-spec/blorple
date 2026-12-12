import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pocketllm_lite/services/inference_service.dart';
import 'package:pocketllm_lite/services/generation_pipeline.dart';
import 'package:pocketllm_lite/services/tool_calling_service.dart';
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

  test('Hi is one short reply with no provider or tool call', () async {
    var attempted = false;
    final svc = _subject((_) async {
      attempted = true;
      return _reply();
    });
    final pipeline = GenerationPipeline(resolveInference: (_) async => svc);
    const request = ChatRequest(
      modelId: 'remote::nvidia-nim::auto',
      messages: [ChatRequestMessage(role: 'user', content: 'Hii!')],
    );
    final reply = await pipeline
        .stream(
          request,
          options: const GenerationOptions(enableTools: true),
        )
        .map((e) => e.text)
        .join();
    final result = await pipeline.complete(request);
    expect(reply, 'Hi! How can I help?');
    expect(result.text, reply);
    expect(attempted, isFalse);
  });

  test('suppresses separated and split inline reasoning', () async {
    final svc = _subject((r) async {
      final body = jsonDecode(r.body) as Map;
      expect(body['chat_template_kwargs'], {'enable_thinking': false});
      return http.Response(
        'data: {"choices":[{"delta":{"reasoning_content":"not public","content":"<th"}}]}\n\n'
        'data: {"choices":[{"delta":{"content":"ink>private<"}}]}\n\n'
        'data: {"choices":[{"delta":{"content":"/think>Answer only."}}]}\n\n'
        'data: [DONE]\n\n',
        200,
      );
    });
    final answer = await svc
        .chatStream(const ChatRequest(
          modelId: 'remote::nvidia-nim::auto',
          messages: [
            ChatRequestMessage(role: 'user', content: 'A simple question')
          ],
          enableThinking: false,
        ))
        .map((e) => e.text)
        .join();
    expect(answer, 'Answer only.');
  });

  test('NIM Auto executes a permitted tool, renders only the final reply',
      () async {
    var turns = 0;
    final svc = _subject((r) async {
      final body = jsonDecode(r.body) as Map;
      expect(body.containsKey('tools'), isFalse);
      expect(body.containsKey('tool_choice'), isFalse);
      expect(r.body, isNot(contains('send_sms')));
      final msg = turns++ == 0
          ? '{"tool":"calculator","arguments":{"expression":"6 * 7"}}'
          : '42';
      if (turns == 2) expect(r.body, contains('Tool result'));
      return http.Response(
        'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {'content': msg}
                }
              ],
            })}\n\ndata: [DONE]\n\n',
        200,
      );
    });
    final events = <GenerationToolEvent>[];
    final pipeline = GenerationPipeline(
      resolveInference: (_) async => svc,
      toolService: ToolCallingService(),
    );
    final result = await pipeline
        .stream(
          const ChatRequest(
            modelId: 'remote::nvidia-nim::auto',
            messages: [
              ChatRequestMessage(role: 'user', content: 'Calculate 6 * 7')
            ],
            requireToolCall: true,
          ),
          options: GenerationOptions(
            enableMemory: false,
            enableTools: true,
            allowedTools: const {'calculator', 'send_sms'},
            onToolEvent: (event) async => events.add(event),
          ),
        )
        .map((e) => e.text)
        .join();
    expect(result, '42');
    expect(turns, 2);
    expect(events.last.result?.success, isTrue);
    expect(events.last.result?.output, contains('42'));
  });
}

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pocketllm_lite/services/inference_service.dart';
import 'package:pocketllm_lite/services/context_budget_manager.dart';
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
          images: image ? ['/9j/AA=='] : null,
        ),
      ],
    );

void main() {
  test('long text reaches NIM intact after expanding the old app cap', () async {
    final long = 'Keep every line of this prompt. ' * 1250;
    final svc = _subject((r) async {
      final wire = jsonDecode(r.body) as Map;
      expect((wire['messages'] as List).last['content'], long);
      return _reply();
    });
    expect(svc.nimContextBudget(_cfg.selectionId), greaterThan(8192));
    final request = ChatRequest(modelId: _cfg.selectionId, messages: [
      ChatRequestMessage(role: 'user', content: long),
    ]);
    expect(await svc.chatStream(request).map((e) => e.text).join(), 'ready');
  });

  test('oversized NIM prompt fails locally rather than silently truncating', () async {
    var completions = 0;
    final svc = _subject((r) async {
      completions++;
      return _reply();
    });
    final request = ChatRequest(modelId: _cfg.selectionId, messages: [
      ChatRequestMessage(role: 'user', content: 'यह हिंदी अनुभाग है। ' * 6000),
    ]);
    await expectLater(svc.chatStream(request), emitsError(isA<ContextWindowError>()));
    expect(completions, 0);
  });

  test('public catalog is not treated as all chat, exposes Auto', () async {
    final svc = _subject((_) async => _reply());
    final rows = await svc.listModels();
    expect(rows.length, 6);
    expect(rows.first.id, _cfg.selectionId);
    expect(rows.first.supportsVision, isTrue);
    expect(rows.any((m) => m.name.contains('embed')), isFalse);
    expect(rows.any((m) => m.name.contains('safety')), isFalse);
  });

  test('setup verifies actual inference with no chat history', () async {
    var calls = 0;
    final svc = _subject((r) async {
      calls++;
      final body = jsonDecode(r.body) as Map;
      expect(body['messages'], [
        {'role': 'user', 'content': 'Reply with OK only.'},
      ]);
      expect(body['max_tokens'], 32);
      expect(body['chat_template_kwargs'], {'enable_thinking': false});
      return _reply();
    });
    await svc.verifyNimKey();
    expect(calls, 1);
  });

  test('public catalog success does not validate a rejected API key', () async {
    var calls = 0;
    final svc = _subject((_) async {
      calls++;
      return http.Response('server details not for users', 401);
    });
    await expectLater(
      svc.verifyNimKey(),
      throwsA(
        isA<RemoteProviderError>().having(
          (error) => error.message,
          'message',
          contains('rejected this API key'),
        ),
      ),
    );
    expect(calls, 1);
  });

  test('empty compatible catalog never falls through to another endpoint',
      () async {
    final svc = OpenAiCompatibleInferenceService(
      _cfg,
      network: NetworkGateway(
        client: MockClient((r) async {
          expect(r.url.path, '/v1/models');
          return http.Response('{"data":[{"id":"nvidia/embed"}]}', 200);
        }),
      ),
    );
    await expectLater(svc.verifyNimKey(), throwsA(isA<RemoteProviderError>()));
    await expectLater(
      svc.chatStream(_turn()),
      emitsError(isA<RemoteProviderError>()),
    );
  });

  test('credentials are never forwarded by a NIM redirect', () async {
    var calls = 0;
    final svc = OpenAiCompatibleInferenceService(
      _cfg,
      network: NetworkGateway(
        client: MockClient((r) async {
          calls++;
          expect(r.url.host, NvidiaNimCatalog.host);
          expect(r.followRedirects, isFalse);
          return http.Response(
            '',
            307,
            headers: {'location': 'https://other.invalid/v1/models'},
          );
        }),
      ),
    );
    await expectLater(svc.verifyNimKey(), throwsA(isA<RemoteProviderError>()));
    expect(calls, 1);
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
      expect(r.body, contains('data:image/jpeg;base64,/9j/AA=='));
      return models.length < 2 ? http.Response('retry', 503) : _reply();
    });
    await svc.chatStream(_turn(image: true)).drain<void>();
    expect(models, [NvidiaNimCatalog.superVl, NvidiaNimCatalog.nanoOmni]);
  });

  test('sends ten selected photos in order with the correct MIME types',
      () async {
    const parts = ['/9j/AA==', 'iVBORw0KGgo=', 'UklGRgAAAABXRUJQ'];
    const types = ['image/jpeg', 'image/png', 'image/webp'];
    final uploads = List.generate(10, (index) => parts[index % parts.length]);
    var verified = false;
    final svc = _subject((request) async {
      final body = jsonDecode(request.body) as Map;
      final messages = body['messages'] as List;
      final parts = (messages.last as Map)['content'] as List;
      final photos = parts.skip(1).toList();
      expect(photos, hasLength(10));
      for (var i = 0; i < photos.length; i++) {
        expect(
          photos[i]['image_url']['url'],
          'data:${types[i % types.length]};base64,${uploads[i]}',
        );
      }
      verified = true;
      return _reply();
    });
    final request = ChatRequest(
      modelId: _cfg.selectionId,
      messages: [
        ChatRequestMessage(
            role: 'user', content: 'Compare these.', images: uploads),
      ],
    );
    await svc.chatStream(request).drain<void>();
    expect(verified, isTrue);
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

  test('NIM reuses tool results instead of rerunning the same request',
      () async {
    var turns = 0;
    final svc = _subject((r) async {
      turns++;
      final reply = turns == 3
          ? '42'
          : '{"tool":"calculator","arguments":{"expression":"6 * 7"}}';
      if (turns == 3) expect(r.body, contains('already returned'));
      return http.Response(
        'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {'content': reply}
                },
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
    final reply = await pipeline
        .stream(
          const ChatRequest(
            modelId: 'remote::nvidia-nim::auto',
            messages: [
              ChatRequestMessage(role: 'user', content: 'Calculate 6 * 7')
            ],
          ),
          options: GenerationOptions(
            enableMemory: false,
            enableTools: true,
            allowedTools: const {'calculator'},
            onToolEvent: (event) async => events.add(event),
          ),
        )
        .map((token) => token.text)
        .join();
    expect(reply, '42');
    expect(events, hasLength(2)); // One call and one result.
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

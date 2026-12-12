import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pocketllm_lite/services/inference_service.dart';
import 'package:pocketllm_lite/services/network_gateway.dart';
import 'package:pocketllm_lite/services/nim_response_mode.dart';
import 'package:pocketllm_lite/services/nvidia_nim_catalog.dart';
import 'package:pocketllm_lite/services/openai_compatible_inference_service.dart';
import 'package:pocketllm_lite/services/remote_provider_registry.dart';

const config = RemoteProviderConfig(
  id: NvidiaNimCatalog.providerId,
  name: 'NVIDIA NIM',
  baseUrl: NvidiaNimCatalog.baseUrl,
  apiKey: 'mock-only',
  modelId: NvidiaNimCatalog.auto,
);

void main() {
  test('response profiles bound token/response effort and research query', () {
    expect(NimResponseMode.low.reasoningTokens, 0);
    expect(NimResponseMode.high.outputTokens,
        lessThan(NimResponseMode.max.outputTokens!));
    expect(NimResponseMode.research.isResearch, isTrue);
    expect(NimResponseMode.ultra.usesReview, isTrue);
    expect(
        researchSeed('  compare\n\n these  sources '), 'compare these sources');
    expect(researchSeed('x' * 221), isNull);
  });

  test('Ultra sends one distinct reviewer call with no tools', () async {
    final models = <String>[];
    final service = OpenAiCompatibleInferenceService(
      config,
      network: NetworkGateway(
        client: MockClient((request) async {
          if (request.method == 'GET') {
            return http.Response(
                jsonEncode({
                  'data': [
                    {'id': NvidiaNimCatalog.lightning},
                    {'id': NvidiaNimCatalog.ultra},
                  ],
                }),
                200);
          }
          final info = jsonDecode(request.body) as Map;
          final model = info['model'] as String;
          models.add(model);
          expect(info.containsKey('tools'), isFalse);
          final content = models.length == 1 ? 'Original answer.' : 'KEEP';
          return http.Response(
            'data: ${jsonEncode({
                  'choices': [
                    {
                      'delta': {'content': content}
                    },
                  ],
                })}\n\ndata: [DONE]\n\n',
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }),
      ),
    );

    final messages = await service
        .chatStream(
          ChatRequest(
            modelId: config.selectionId,
            messages: const [
              ChatRequestMessage(role: 'user', content: 'A research question'),
            ],
          ),
        )
        .toList();
    final draft = messages.map((token) => token.text).join();
    expect(
        await service.reviewNimDraft(
          question: 'A research question',
          draft: draft,
          isCancelled: () => false,
        ),
        draft);
    expect(models, [NvidiaNimCatalog.lightning, NvidiaNimCatalog.ultra]);
  });
}

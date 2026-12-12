import 'package:flutter_test/flutter_test.dart';
import 'package:pocketllm_lite/services/error_log_service.dart';
import 'package:pocketllm_lite/services/inference_service_factory.dart';
import 'package:pocketllm_lite/services/nvidia_nim_catalog.dart';
import 'package:pocketllm_lite/services/openai_compatible_inference_service.dart';
import 'package:pocketllm_lite/services/remote_provider_registry.dart';

class _MemoryRegistry extends RemoteProviderRegistry {
  const _MemoryRegistry(this.config);
  final RemoteProviderConfig config;

  @override
  Future<RemoteProviderConfig?> find(String id) async =>
      id == config.id ? config : null;
}

class _UnusedErrorLog implements ErrorLogService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const config = RemoteProviderConfig(
    id: NvidiaNimCatalog.providerId,
    name: 'NVIDIA NIM',
    baseUrl: NvidiaNimCatalog.baseUrl,
    apiKey: 'test-key',
    modelId: NvidiaNimCatalog.auto,
  );

  test('NIM-only chat refuses old selections without creating a runtime',
      () async {
    final factory = InferenceServiceFactory(
      errorLogService: _UnusedErrorLog(),
      remoteProviderRegistry: const _MemoryRegistry(config),
      nimOnlyChat: true,
    );
    for (final id in [
      'agent:codex:example',
      'local-model.gguf',
      RemoteProviderConfig.encodeSelection('third-party', 'cloud-model'),
    ]) {
      await expectLater(
        factory.chooseForModel(id),
        throwsA(predicate((Object error) =>
            error.toString().contains('Choose a NIM model first.'))),
      );
    }
    expect(
      await factory.chooseForModel(config.selectionId),
      isA<OpenAiCompatibleInferenceService>()
          .having((service) => service.isNvidiaNim, 'isNvidiaNim', isTrue),
    );
  });

  test('a saved NVIDIA id cannot send a key to a different server', () {
    expect(
      () => OpenAiCompatibleInferenceService(const RemoteProviderConfig(
        id: NvidiaNimCatalog.providerId,
        name: 'Invalid NVIDIA provider',
        baseUrl: 'https://other.invalid/v1',
        modelId: NvidiaNimCatalog.auto,
      )),
      throwsA(isA<RemoteProviderError>()),
    );
  });
}

import 'dart:convert';

import '../core/constants/fork_build_flags.dart';
import 'chatgpt_auth_service.dart';
import 'chatgpt_responses_inference_service.dart';
import 'error_log_service.dart';
import 'inference_service.dart';
import 'llama_cpp_inference_service.dart';
import 'local_inference_service.dart';
import 'local_runtime_router.dart';
import 'ollama_inference_service.dart';
import 'ollama_service.dart';
import 'openai_compatible_inference_service.dart';
import 'remote_provider_registry.dart';

class InferenceServiceFactory {
  final OllamaService ollamaService;
  final ErrorLogService errorLogService;
  final RemoteProviderRegistry remoteProviderRegistry;
  final ChatGptAuthService? chatGptAuthService;

  /// Serves `agent:<engine>:<model>` ids through a coding agent on the bridge.
  final InferenceService? agentChat;
  LocalInferenceService? _localService;
  LlamaCppInferenceService? _llamaService;
  LocalRuntimeRouter? _localRouter;
  OllamaInferenceService? _ollamaInferenceService;
  ChatGptResponsesInferenceService? _chatGptService;
  final Map<String, OpenAiCompatibleInferenceService> _remoteServices = {};

  InferenceServiceFactory({
    required this.ollamaService,
    required this.errorLogService,
    RemoteProviderRegistry? remoteProviderRegistry,
    this.chatGptAuthService,
    this.agentChat,
  }) : remoteProviderRegistry =
            remoteProviderRegistry ?? const RemoteProviderRegistry();

  /// The on-device runtimes combined: llama.cpp for GGUF, Cactus for bundles.
  InferenceService local() => localRouter();

  LocalRuntimeRouter localRouter() {
    return _localRouter ??= LocalRuntimeRouter(
      llama: llamaCpp(),
      cactus: cactusRuntime(),
    );
  }

  LlamaCppInferenceService llamaCpp() {
    return _llamaService ??= LlamaCppInferenceService(
      errorLogService: errorLogService,
    );
  }

  LocalInferenceService cactusRuntime() {
    return _localService ??= LocalInferenceService(
      errorLogService: errorLogService,
    );
  }

  InferenceService ollama() {
    return _ollamaInferenceService ??= OllamaInferenceService(ollamaService);
  }

  ChatGptResponsesInferenceService? chatGptPlan() {
    final auth = chatGptAuthService;
    if (auth == null) return null;
    return _chatGptService ??= ChatGptResponsesInferenceService(
      authService: auth,
    );
  }

  /// True for model ids served by a cloud backend (a remote server, the
  /// ChatGPT plan or a coding agent), which never go through Ollama, so the
  /// Ollama connection state must not gate them.
  static bool isCloudSelection(String modelId) =>
      modelId.startsWith('agent:') ||
      ChatGptResponsesInferenceService.isChatGptPlanModel(modelId) ||
      RemoteProviderConfig.decodeSelection(modelId) != null;

  Future<InferenceService> chooseForModel(String modelId) async {
    if (modelId.startsWith('agent:')) {
      final agent = agentChat;
      if (agent == null) {
        throw const InferenceError(
          'Coding agents are not available in this session.',
        );
      }
      return agent;
    }
    if (ChatGptResponsesInferenceService.isChatGptPlanModel(modelId)) {
      final svc = chatGptPlan();
      if (svc == null) {
        throw const InferenceError(
          'Sign in with ChatGPT is not available in this session.',
        );
      }
      return svc;
    }
    final remote = RemoteProviderConfig.decodeSelection(modelId);
    if (remote != null) {
      final config = await remoteProviderRegistry.find(remote.providerId);
      if (config == null) {
        throw InferenceError(
          'Remote provider "${remote.providerId}" is not configured.',
        );
      }
      final cached = _remoteServices[config.id];
      if (cached != null &&
          jsonEncode(cached.config.toJson()) == jsonEncode(config.toJson())) {
        return cached;
      }
      return _remoteServices[config.id] = OpenAiCompatibleInferenceService(
        config,
      );
    }
    final localService = local();
    late final List<LLMModel> localModels;
    try {
      localModels = await localService.listModels();
    } catch (error) {
      throw InferenceError(
        'Local model discovery failed. Blorple did not switch runtimes '
        'silently.',
        error,
      );
    }
    final localMatch = localModels.any(
      (model) => model.id == modelId && model.isDownloaded,
    );
    if (localMatch) return localService;

    if (ollamaIntegrationEnabled) {
      final ollamaService = ollama();
      if (await ollamaService.isAvailable()) return ollamaService;
    }

    throw const InferenceError(
      'No inference backend is available. Download a local model or connect a provider.',
    );
  }
}

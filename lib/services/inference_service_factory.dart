import 'dart:convert';

import '../core/constants/fork_build_flags.dart';
import 'chatgpt_auth_service.dart';
import 'chatgpt_responses_inference_service.dart';
import 'error_log_service.dart';
import 'inference_service.dart';
import 'llama_cpp_inference_service.dart';
import 'local_inference_service.dart';
import 'local_runtime_router.dart';
import 'nvidia_nim_catalog.dart';
import 'openai_compatible_inference_service.dart';
import 'remote_provider_registry.dart';

class InferenceServiceFactory {
  final ErrorLogService errorLogService;
  final RemoteProviderRegistry remoteProviderRegistry;
  final ChatGptAuthService? chatGptAuthService;
  final bool nimOnlyChat;

  /// Serves `agent:<engine>:<model>` ids through a coding agent on the bridge.
  final InferenceService? agentChat;
  LocalInferenceService? _localService;
  LlamaCppInferenceService? _llamaService;
  LocalRuntimeRouter? _localRouter;
  ChatGptResponsesInferenceService? _chatGptService;
  final Map<String, OpenAiCompatibleInferenceService> _remoteServices = {};

  InferenceServiceFactory({
    required this.errorLogService,
    RemoteProviderRegistry? remoteProviderRegistry,
    this.chatGptAuthService,
    this.agentChat,
    this.nimOnlyChat = nvidiaNimOnly,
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

  ChatGptResponsesInferenceService? chatGptPlan() {
    final auth = chatGptAuthService;
    if (auth == null) return null;
    return _chatGptService ??= ChatGptResponsesInferenceService(
      authService: auth,
    );
  }

  /// True for model ids served by a cloud backend (a remote server, the
  /// ChatGPT plan or a coding agent).
  static bool isCloudSelection(String modelId) =>
      modelId.startsWith('agent:') ||
      ChatGptResponsesInferenceService.isChatGptPlanModel(modelId) ||
      RemoteProviderConfig.decodeSelection(modelId) != null;

  Future<InferenceService> chooseForModel(String modelId) async {
    final remote = RemoteProviderConfig.decodeSelection(modelId);
    if (nimOnlyChat && remote?.providerId != NvidiaNimCatalog.providerId) {
      throw const InferenceError(
        'This preview uses NVIDIA NIM for chat. Choose a NIM model first.',
      );
    }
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

    throw const InferenceError(
      'No inference backend is available. Download a local model or connect a provider.',
    );
  }
}

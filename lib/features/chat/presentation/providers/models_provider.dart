import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../code/domain/code_models.dart';
import '../../../code/providers/code_providers.dart';
import '../../../code/services/agent_chat_inference_service.dart';
import '../../../../core/providers.dart';
import '../../../../core/constants/fork_build_flags.dart';
import '../../../../services/nvidia_nim_catalog.dart';
import '../../../../providers/model_manager_provider.dart';
import '../../../../models/local_model.dart';
import '../../domain/models/ollama_model.dart';
import '../../../../services/chatgpt_auth_service.dart';
import '../../../../services/chatgpt_responses_inference_service.dart';
import '../../../../services/network_policy_service.dart';
import '../../../../services/openai_compatible_inference_service.dart';
import '../../../../services/ollama_service.dart';
import '../../../../services/remote_provider_registry.dart';

const _defaultModelDiscoveryTimeout = Duration(seconds: 4);

final modelDiscoveryTimeoutProvider = Provider<Duration>(
  (ref) => _defaultModelDiscoveryTimeout,
);

class UnifiedModel {
  final String id;
  final String name;
  final bool isLocal;
  final int size;
  final String backend;
  final bool supportsVision;
  final String providerId;
  final String providerLabel;

  /// `'local'` | `'remote'` | `'chatgpt_plan'` | `'agent'`
  final String engine;
  final bool leavesDevice;
  final List<String> reasoningLevels;
  final String? defaultReasoning;

  /// `'ready'` | `'sign_in'` | `'not_installed'` | `'bridge_offline'` | `'strict_offline'`
  final String availabilityState;

  UnifiedModel({
    required this.id,
    required this.name,
    required this.isLocal,
    required this.size,
    required this.backend,
    this.supportsVision = false,
    String? providerId,
    String? providerLabel,
    String? engine,
    bool? leavesDevice,
    this.reasoningLevels = const [],
    this.defaultReasoning,
    this.availabilityState = 'ready',
  })  : providerId = providerId ?? (isLocal ? 'local' : backend),
        providerLabel = providerLabel ??
            (isLocal
                ? 'On this device'
                : (backend == 'ollama' ? 'Ollama' : 'Connected server')),
        engine = engine ?? (isLocal ? 'local' : 'remote'),
        leavesDevice = leavesDevice ?? !isLocal;

  bool get isChatGptPlan =>
      engine == 'chatgpt_plan' ||
      ChatGptResponsesInferenceService.isChatGptPlanModel(id);

  UnifiedModel copyWith({String? availabilityState}) {
    return UnifiedModel(
      id: id,
      name: name,
      isLocal: isLocal,
      size: size,
      backend: backend,
      supportsVision: supportsVision,
      providerId: providerId,
      providerLabel: providerLabel,
      engine: engine,
      leavesDevice: leavesDevice,
      reasoningLevels: reasoningLevels,
      defaultReasoning: defaultReasoning,
      availabilityState: availabilityState ?? this.availabilityState,
    );
  }
}

/// Marks every model whose requests leave this device as `'strict_offline'`
/// when Strict Offline mode is active, while leaving local and loopback models
/// unchanged.
List<UnifiedModel> applyStrictOfflineAvailability(
  List<UnifiedModel> models, {
  required bool strictOffline,
}) {
  if (!strictOffline) return models;
  return [
    for (final model in models)
      if (model.leavesDevice)
        model.copyWith(availabilityState: 'strict_offline')
      else
        model,
  ];
}

final chatGptAccountProvider = FutureProvider<ChatGptAccountState>((ref) async {
  try {
    return await ref.watch(chatGptAuthServiceProvider).getAccountState();
  } catch (_) {
    return const ChatGptAccountState();
  }
});

enum OllamaConnectionPhase { connected, disconnected }

class OllamaConnectionSnapshot {
  final OllamaConnectionPhase phase;
  final String endpoint;
  final List<OllamaModel> models;
  final String? message;

  const OllamaConnectionSnapshot({
    required this.phase,
    required this.endpoint,
    this.models = const [],
    this.message,
  });

  bool get isConnected => phase == OllamaConnectionPhase.connected;
}

final ollamaConnectionProvider = FutureProvider<OllamaConnectionSnapshot>((
  ref,
) async {
  final ollama = ref.watch(ollamaServiceProvider);
  final timeout = ref.watch(modelDiscoveryTimeoutProvider);
  if (!ollamaIntegrationEnabled) {
    return OllamaConnectionSnapshot(
      phase: OllamaConnectionPhase.disconnected,
      endpoint: ollama.baseUrl,
      message: 'Ollama is not available in this build.',
    );
  }
  final connected = await ollama.checkConnection().timeout(
        timeout,
        onTimeout: () => false,
      );
  if (!connected) {
    return OllamaConnectionSnapshot(
      phase: OllamaConnectionPhase.disconnected,
      endpoint: ollama.baseUrl,
      message: 'Ollama is not reachable. Start the host or check the endpoint.',
    );
  }
  try {
    final models = await ollama.listModels().timeout(timeout);
    return OllamaConnectionSnapshot(
      phase: OllamaConnectionPhase.connected,
      endpoint: ollama.baseUrl,
      models: models,
    );
  } catch (error) {
    return OllamaConnectionSnapshot(
      phase: OllamaConnectionPhase.disconnected,
      endpoint: ollama.baseUrl,
      message: 'Connected, but the Ollama model list failed: $error',
    );
  }
});

final modelsProvider = FutureProvider<List<OllamaModel>>((ref) async {
  final connection = await ref.watch(ollamaConnectionProvider.future);
  if (!connection.isConnected) {
    throw StateError(connection.message ?? 'Ollama is disconnected.');
  }
  return connection.models;
});

final unifiedModelsProvider = FutureProvider<List<UnifiedModel>>((ref) async {
  final localState = ref.watch(modelManagerProvider);
  final List<UnifiedModel> list = [];

  // 1. Add all downloaded local models
  for (final m in localState.models.values) {
    if (m.status == DownloadStatus.downloaded) {
      list.add(
        UnifiedModel(
          id: m.id,
          name: m.name,
          isLocal: true,
          size: m.fileSizeInBytes,
          backend: 'local',
          providerId: 'local',
          providerLabel: 'On this device',
          engine: 'local',
          leavesDevice: false,
          supportsVision: m.manifest?.supportsVision == true,
        ),
      );
    }
  }

  final discoveryTimeout = ref.watch(modelDiscoveryTimeoutProvider);
  final registry = ref.watch(remoteProviderRegistryProvider);
  final strictOffline = NetworkPolicyService().isStrictOfflineMode;
  ref.watch(chatGptAccountProvider);
  List<RemoteProviderConfig> remoteConfigs;
  try {
    remoteConfigs = await registry.load().timeout(discoveryTimeout);
  } catch (_) {
    remoteConfigs = const [];
  }

  // Network discovery is best-effort and concurrent so one unreachable
  // endpoint cannot hold the model selector open indefinitely.
  final discoveries = <Future<List<UnifiedModel>>>[
    if (ollamaIntegrationEnabled)
      _discoverOllamaModels(
        ref.watch(ollamaServiceProvider),
        discoveryTimeout,
        strictOffline: strictOffline,
      ),
    for (final config in remoteConfigs)
      _discoverRemoteModels(
        config,
        discoveryTimeout,
        strictOffline: strictOffline,
      ),
    if (!strictOffline)
      _discoverChatGptPlanModels(
        ref.watch(inferenceServiceFactoryProvider).chatGptPlan(),
        discoveryTimeout,
      ),
  ];
  // Signed-in coding agents on the paired bridge, with the models they
  // last reported (Settings › Providers refreshes them).
  // Watch only what changes the list: the bridge poll rewrites the devices
  // state every few seconds, and a full watch would reload this provider
  // (and flash the picker) each time.
  ref.watch(codeDevicesProvider.select(agentChatModelsKey));
  list.addAll(
    agentChatModels(
      ref.read(codeDevicesProvider),
      ref.watch(cachedAgentModelsProvider),
    ),
  );

  for (final discovered in await Future.wait(discoveries)) {
    for (final model in discovered) {
      if (!list.any((item) => item.id == model.id)) {
        list.add(model);
      }
    }
  }

  return applyStrictOfflineAvailability(list, strictOffline: strictOffline);
});

Future<List<UnifiedModel>> _discoverOllamaModels(
  OllamaService ollama,
  Duration timeout, {
  required bool strictOffline,
}) async {
  try {
    final connected = await ollama.checkConnection().timeout(
          timeout,
          onTimeout: () => false,
        );
    if (!connected) return const [];
    final List<OllamaModel> ollamaModels = await ollama.listModels().timeout(
          timeout,
        );
    final uri = Uri.tryParse(ollama.baseUrl);
    final isLoopback = uri != null && NetworkPolicyService().isLoopback(uri);
    final leavesDevice = !isLoopback;
    return [
      for (final model in ollamaModels)
        UnifiedModel(
          id: model.name,
          name: model.name,
          isLocal: false,
          size: model.size,
          backend: 'ollama',
          providerId: 'ollama',
          providerLabel: isLoopback ? 'Ollama (this device)' : 'Ollama server',
          engine: 'remote',
          leavesDevice: leavesDevice,
          // The Ollama tags response does not declare input capabilities.
          // Keep image input unavailable until the runtime confirms it.
          supportsVision: false,
          availabilityState:
              strictOffline && leavesDevice ? 'strict_offline' : 'ready',
        ),
    ];
  } catch (_) {
    return const [];
  }
}

Future<List<UnifiedModel>> _discoverRemoteModels(
  RemoteProviderConfig config,
  Duration timeout, {
  required bool strictOffline,
}) async {
  final uri = Uri.tryParse(config.baseUrl);
  final isLoopback = uri != null && NetworkPolicyService().isLoopback(uri);
  final leavesDevice = !isLoopback;
  if (strictOffline && leavesDevice) {
    return [
      UnifiedModel(
        id: config.selectionId,
        name: '${config.name} · ${config.modelId}',
        isLocal: false,
        size: 0,
        backend: 'remote',
        providerId: 'remote:${config.id}',
        providerLabel: config.name,
        engine: 'remote',
        leavesDevice: true,
        supportsVision: config.supportsVision,
        availabilityState: 'strict_offline',
      ),
    ];
  }
  try {
    final isNim = NvidiaNimCatalog.isHosted(uri);
    if (isNim && config.apiKey.trim().isEmpty) return const [];
    final remoteModels = await OpenAiCompatibleInferenceService(
      config,
    ).listModels().timeout(timeout);
    return [
      for (final model in remoteModels)
        if (isNim || model.id == config.selectionId)
          UnifiedModel(
            id: model.id,
            name: model.name,
            isLocal: false,
            size: 0,
            backend: 'remote',
            providerId: 'remote:${config.id}',
            providerLabel: config.name,
            engine: 'remote',
            leavesDevice: leavesDevice,
            supportsVision: model.supportsVision,
          ),
    ];
  } catch (_) {
    // Unreachable or policy-blocked providers are not selectable.
    return const [];
  }
}

Future<List<UnifiedModel>> _discoverChatGptPlanModels(
  ChatGptResponsesInferenceService? service,
  Duration timeout,
) async {
  if (service == null) return const [];
  try {
    if (!await service.isAvailable()) return const [];
    final models = await service.listModels().timeout(timeout);
    return [
      for (final m in models)
        UnifiedModel(
          id: m.id,
          name: m.name,
          isLocal: false,
          size: 0,
          backend: 'chatgpt_plan',
          providerId: 'chatgpt_plan',
          providerLabel: 'ChatGPT Plan',
          engine: 'chatgpt_plan',
          leavesDevice: true,
          supportsVision: m.supportsVision,
        ),
    ];
  } catch (_) {
    return const [];
  }
}

/// What [agentChatModels] depends on in [CodeDevicesState].
String agentChatModelsKey(CodeDevicesState devices) {
  final device = devices.activeDevice;
  if (device == null) return '';
  final ready = [
    for (final a in devices.agentsFor(device.id))
      if (a.engine.isCloud && a.availability == BridgeAgentAvailability.ready)
        a.engine.wireId,
  ];
  return '${device.id}|${device.isConnected}|${ready.join(',')}';
}

/// Chat entries for every coding agent that is ready on the active bridge.
List<UnifiedModel> agentChatModels(
  CodeDevicesState devices,
  Map<String, List<AgentModelOption>> cachedModels,
) {
  final device = devices.activeDevice;
  if (device == null) return const [];
  final out = <UnifiedModel>[];
  for (final agent in devices.agentsFor(device.id)) {
    final kind = agent.engine;
    if (!kind.isCloud || agent.availability != BridgeAgentAvailability.ready) {
      continue;
    }
    for (final m in cachedModels[kind.wireId] ?? const <AgentModelOption>[]) {
      out.add(
        UnifiedModel(
          id: AgentChatInferenceService.modelIdFor(kind, m.id),
          name: m.name,
          isLocal: false,
          size: 0,
          backend: kind.wireId,
          providerId: 'agent:${kind.wireId}',
          providerLabel: kind.displayName,
          engine: 'agent',
          leavesDevice: true,
          supportsVision: m.supportsVision,
          reasoningLevels: m.reasoningLevels,
          defaultReasoning: m.defaultReasoning,
          availabilityState: device.isConnected ? 'ready' : 'bridge_offline',
        ),
      );
    }
  }
  return out;
}

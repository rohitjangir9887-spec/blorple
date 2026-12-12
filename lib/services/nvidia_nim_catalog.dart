import 'local_utility_tools.dart';

/// NVIDIA hosted chat catalog. Entries without a documented chat endpoint
/// must never be sent to /chat/completions merely because /models lists them.
class NvidiaNimCatalog {
  static const host = 'integrate.api.nvidia.com';
  static const baseUrl = 'https://integrate.api.nvidia.com/v1';
  static const providerId = 'nvidia-nim';
  static const auto = 'auto';
  static const lightning = 'nvidia/nemotron-3.5-lightning-30b-a3b';
  static const ultra = 'nvidia/nemotron-3-ultra-550b-a55b';
  static const superVl = 'nvidia/nemotron-3.5-super-vl-120b-a12b';
  static const nanoOmni = 'nvidia/nemotron-3-nano-omni-30b-a3b-reasoning';
  static const step = 'stepfun-ai/step-5-preview';

  // Limit new cloud-powered tool execution to existing read-only endpoints.
  static const readOnlyTools = {
    'calculator',
    ...LocalUtilityTools.ids,
    'web_search',
    'image_search',
    'fetch_url',
    'wikipedia_search',
    'arxiv_search',
  };

  static const thinkingSwitchModels = {lightning, ultra};

  static String? quickGreeting(String? message) {
    final normalized = message
        ?.trim()
        .toLowerCase()
        .replaceFirst(RegExp(r'[?.!,]+$'), '')
        .trim();
    if (normalized == null) return null;
    if (RegExp(r'^(hi+|hello+|hey+)$').hasMatch(normalized)) {
      return 'Hi! How can I help?';
    }
    if (normalized == 'how are you') return 'I’m here and ready to help!';
    if (const {'नमस्ते', 'नमस्कार', 'namaste'}.contains(normalized)) {
      return 'नमस्ते! कैसे मदद करूँ?';
    }
    return null;
  }

  static const visionModels = {
    superVl,
    nanoOmni,
    step,
    'google/gemma-3-4b-it',
    'google/gemma-3-12b-it',
    'mistralai/mistral-large-4-1t-a52b',
    'moonshotai/kimi-k3.1-pro',
  };

  static const supportedChat = {
    ...visionModels,
    lightning,
    ultra,
    'minimaxai/minimax-m3.1-flash',
    'poolside/laguna-xs-2.1',
    'thinkingmachines/inkling-2-mini',
    'thinkingmachines/inkling-2-small',
    'z-ai/glm-5.3-flash',
  };

  /// An app-side conservative request budget, not hosted quota or model limit.
  /// NVIDIA documents larger windows for the known Auto candidates.
  /// https://build.nvidia.com/nvidia/nemotron-3.5-lightning-30b-a3b
  /// https://build.nvidia.com/nvidia/nemotron-3.5-super-vl-120b-a12b
  static const defaultContextBudget = 8192;
  static const longContextBudget = 32768;

  static int contextBudgetFor(String model) {
    return const {auto, lightning, ultra, superVl, nanoOmni, step}
            .contains(model)
        ? longContextBudget
        : defaultContextBudget;
  }

  static bool isHosted(Uri? url) =>
      url != null &&
      url.scheme == 'https' &&
      url.host == host &&
      url.port == 443 &&
      url.userInfo.isEmpty &&
      !url.hasQuery &&
      !url.hasFragment &&
      {'', '/', '/v1', '/v1/'}.contains(url.path);

  static bool isDedicatedProvider(String id, String baseUrl) =>
      id == providerId && isHosted(Uri.tryParse(baseUrl));

  static bool isChat(Map<dynamic, dynamic> model) {
    final id = model['id'];
    if (id is! String || id.trim().isEmpty) return false;
    final endpoints = model['supported_endpoints'];
    if (endpoints is List && endpoints.isNotEmpty) {
      return endpoints.any(
        (endpoint) =>
            endpoint is String &&
            {'/v1/chat/completions', '/chat/completions'}.contains(endpoint),
      );
    }
    return supportedChat.contains(id);
  }

  static List<String> candidates(
    String chosen, {
    required bool hasImages,
    required Set<String> discovered,
  }) {
    final preferred = hasImages
        ? const [superVl, nanoOmni, step]
        : const [lightning, ultra, step];
    final available = discovered.isEmpty ? supportedChat : discovered;
    final sequence = <String>{
      if (chosen != auto) chosen,
      ...preferred.where(available.contains),
      ...available.where(supportedChat.contains),
    };
    return sequence
        .where((id) => !hasImages || visionModels.contains(id))
        .take(3)
        .toList(growable: false);
  }
}

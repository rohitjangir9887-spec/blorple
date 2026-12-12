import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'inference_service.dart';
import 'network_gateway.dart';
import 'network_policy_service.dart';
import 'nvidia_nim_catalog.dart';
import 'remote_provider_registry.dart';
import 'search/providers/tier3_serp_grounding/native_grounding.dart';

class RemoteProviderError extends InferenceException {
  const RemoteProviderError(super.message, [super.cause]);
}

class _RemoteHttpError extends RemoteProviderError {
  final int status;
  final String? retryAfter;
  _RemoteHttpError(this.status, this.retryAfter)
      : super('Remote completion returned HTTP $status.');
}

/// Some servers return a leading <think> block in their text channel rather
/// than a separate reasoning delta. Drop it even when tags span SSE chunks.
class _NimAnswerStart {
  static const tags = {'<think>': '</think>', '<analysis>': '</analysis>'};
  var _pending = '';
  String? _close;
  var _started = false;

  String push(String part) {
    if (_started) return part;
    _pending += part;
    final close = _close;
    if (close != null) {
      final end = _pending.toLowerCase().indexOf(close);
      if (end < 0) {
        if (_pending.length > close.length) {
          _pending = _pending.substring(_pending.length - close.length);
        }
        return '';
      }
      final rest = _pending.substring(end + close.length).trimLeft();
      _pending = '';
      _close = null;
      return push(rest);
    }
    final trimmed = _pending.trimLeft();
    final lower = trimmed.toLowerCase();
    for (final open in tags.keys) {
      if (lower.startsWith(open)) {
        final rest = trimmed.substring(open.length);
        _pending = '';
        _close = tags[open];
        return push(rest);
      }
    }
    if (tags.keys.any((open) => open.startsWith(lower))) {
      if (lower.isEmpty) _pending = '';
      return '';
    }
    _started = true;
    final result = _pending;
    _pending = '';
    return result;
  }

  String finish() =>
      _close == null && !_pending.trimLeft().startsWith('<') ? _pending : '';
}

class OpenAiCompatibleInferenceService implements InferenceService {
  final RemoteProviderConfig config;
  final NetworkGateway _network;
  Set<String> _nimModels = const {};
  bool get isNvidiaNim =>
      NvidiaNimCatalog.isHosted(Uri.tryParse(config.baseUrl));
  InferenceMetrics _lastMetrics = const InferenceMetrics();

  OpenAiCompatibleInferenceService(this.config, {NetworkGateway? network})
      : _network = network ?? NetworkGateway() {
    final uri = Uri.tryParse(config.baseUrl);
    if (uri == null ||
        !{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty) {
      throw const RemoteProviderError(
        'Remote provider Base URL must be an HTTP or HTTPS URL.',
      );
    }
    for (final name in config.customHeaders.keys) {
      final normalized = name.toLowerCase();
      if ({'host', 'content-length', 'authorization'}.contains(normalized)) {
        throw RemoteProviderError('Custom header "$name" is not allowed.');
      }
    }
  }

  Uri _endpoint(String path) {
    final base = config.baseUrl.endsWith('/')
        ? config.baseUrl.substring(0, config.baseUrl.length - 1)
        : config.baseUrl;
    final versioned = base.endsWith('/v1') ? base : '$base/v1';
    return Uri.parse('$versioned/$path');
  }

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (config.apiKey.isNotEmpty)
          'Authorization': 'Bearer ${config.apiKey}',
        ...config.customHeaders,
      };

  String _modelFromSelection(String selection) {
    return RemoteProviderConfig.decodeSelection(selection)?.modelId ??
        config.modelId;
  }

  @override
  Future<bool> isAvailable() async {
    try {
      final response = await _network
          .get(
            _endpoint('models'),
            purpose: ConnectionPurpose.remoteInference,
            trigger: 'remote_provider_connection_check',
            infoSent: 'Authorization metadata; no prompt content',
            headers: _headers,
          )
          .timeout(const Duration(seconds: 20));
      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<List<LLMModel>> listModels() async {
    final response = await _network
        .get(
          _endpoint('models'),
          purpose: ConnectionPurpose.remoteInference,
          trigger: 'remote_provider_model_list',
          infoSent: 'Authorization metadata; no prompt content',
          headers: _headers,
        )
        .timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) {
      throw RemoteProviderError(
        'Remote provider returned HTTP ${response.statusCode} for /v1/models.',
      );
    }
    final decoded = jsonDecode(response.body);
    final data = decoded is Map ? decoded['data'] : null;
    if (data is! List) {
      throw const RemoteProviderError('Remote model list is malformed.');
    }
    if (isNvidiaNim) {
      final chatModels = data.whereType<Map>().where(NvidiaNimCatalog.isChat);
      _nimModels = chatModels.map((item) => item['id'] as String).toSet();
      return [
        if (_nimModels.isNotEmpty)
          LLMModel(
            id: RemoteProviderConfig.encodeSelection(
              config.id,
              NvidiaNimCatalog.auto,
            ),
            name: '${config.name} · Auto',
            backend: InferenceBackend.remote,
            isDownloaded: false,
            supportsVision: _nimModels.any(
              NvidiaNimCatalog.visionModels.contains,
            ),
          ),
        for (final id in _nimModels)
          LLMModel(
            id: RemoteProviderConfig.encodeSelection(config.id, id),
            name: '${config.name} · $id',
            backend: InferenceBackend.remote,
            isDownloaded: false,
            supportsVision: NvidiaNimCatalog.visionModels.contains(id),
          ),
      ];
    }
    return data.whereType<Map>().map((item) {
      final id = item['id'];
      if (id is! String || id.isEmpty) {
        throw const RemoteProviderError('Remote model entry has no ID.');
      }
      return LLMModel(
        id: RemoteProviderConfig.encodeSelection(config.id, id),
        name: '${config.name} · $id',
        backend: InferenceBackend.remote,
        isDownloaded: false,
        supportsVision: config.supportsVision,
        supportsToolCalling: config.supportsTools,
      );
    }).toList(growable: false);
  }

  @override
  Future<void> loadModel(String modelId, {ProgressCallback? onProgress}) async {
    onProgress?.call(
      const InferenceProgress(progress: 1, status: 'Remote model selected'),
    );
  }

  @override
  Future<void> unloadModel(String modelId) async {}

  @override
  Stream<ChatToken> chatStream(ChatRequest request) async* {
    final selected = _modelFromSelection(request.modelId);
    if (!isNvidiaNim) {
      yield* _streamModel(request, selected);
      return;
    }
    if (config.apiKey.trim().isEmpty) {
      throw const RemoteProviderError('Add your NVIDIA NIM API key first.');
    }
    if (request.messages.any((m) => m.audioPaths?.isNotEmpty ?? false)) {
      throw const RemoteProviderError(
        'Audio is not supported by this NIM chat integration.',
      );
    }
    final images = request.messages.any((m) => m.images?.isNotEmpty ?? false);
    if (images &&
        selected != NvidiaNimCatalog.auto &&
        !NvidiaNimCatalog.visionModels.contains(selected)) {
      throw const RemoteProviderError('Select NIM Auto or a vision model.');
    }

    if (_nimModels.isEmpty) {
      try {
        await listModels().timeout(const Duration(seconds: 4));
      } on TimeoutException {
        // Use documented fallback IDs if discovery is temporarily unavailable.
      } on http.ClientException {
        // Chat returns its own connection status.
      }
    }
    final candidates = NvidiaNimCatalog.candidates(
      selected,
      hasImages: images,
      discovered: _nimModels,
    );
    if (candidates.isEmpty) {
      throw const RemoteProviderError('No compatible NIM model was found.');
    }
    for (var index = 0; index < candidates.length; index++) {
      var emitted = false;
      try {
        await for (final token in _streamModel(request, candidates[index])) {
          emitted = true;
          yield token;
        }
        if (!emitted) {
          throw const RemoteProviderError('NVIDIA returned no answer.');
        }
        return;
      } catch (error) {
        if (emitted || index + 1 == candidates.length) rethrow;
        final delay = _nimRetryDelay(error);
        if (delay == null) rethrow;
        if (delay > Duration.zero) await Future<void>.delayed(delay);
      }
    }
  }

  Duration? _nimRetryDelay(Object error) {
    if (error is TimeoutException || error is http.ClientException) {
      return Duration.zero;
    }
    if (error is! _RemoteHttpError) return null;
    final status = error.status;
    if (status == 404 ||
        status == 408 ||
        (status >= 500 && status <= 599) ||
        status == 429) {
      final header = error.retryAfter;
      if (header == null && status != 429) return Duration.zero;
      if (header == null) return const Duration(seconds: 1);
      final seconds = int.tryParse(header.trim());
      // Do not ignore long or date-based Retry-After values.
      if (seconds == null || seconds < 0 || seconds > 5) return null;
      return Duration(seconds: seconds);
    }
    return null;
  }

  Stream<ChatToken> _streamModel(ChatRequest request, String model) async* {
    final stopwatch = Stopwatch()..start();
    var promptTokens = 0;
    var completionTokens = 0;
    var completionCharacters = 0;
    final body = <String, dynamic>{
      'model': model,
      'messages': [
        if (request.systemPrompt?.isNotEmpty ?? false)
          {'role': 'system', 'content': request.systemPrompt},
        ...request.messages.map((message) => _messageJson(message, model)),
      ],
      'temperature': request.temperature,
      'top_p': request.topP,
      'max_tokens': request.maxTokens,
      'stream': config.streaming,
      if (config.streaming && !isNvidiaNim)
        'stream_options': {'include_usage': true},
      if (isNvidiaNim && NvidiaNimCatalog.thinkingSwitchModels.contains(model))
        'chat_template_kwargs': {'enable_thinking': request.enableThinking},
      if (isNvidiaNim &&
          NvidiaNimCatalog.thinkingSwitchModels.contains(model) &&
          request.enableThinking &&
          request.thinkingBudgetTokens != null)
        'reasoning_budget': request.thinkingBudgetTokens,
    };
    if (request.webGrounding) {
      final plan = const NativeGroundingPlanner().planForChatCompletions(
        baseUrl: config.baseUrl,
        modelId: body['model'] as String,
        region: request.groundingRegion,
      );
      if (plan.supported) body.addAll(plan.bodyPatch);
    }
    if (!config.streaming) {
      final response = await _network
          .post(
            _endpoint('chat/completions'),
            purpose: ConnectionPurpose.remoteInference,
            trigger: 'remote_chat_completion',
            infoSent:
                'Model ID, conversation messages, images, and sampling options',
            headers: _headers,
            body: jsonEncode(body),
          )
          .timeout(const Duration(minutes: 3));
      if (response.statusCode != 200) {
        throw _RemoteHttpError(
          response.statusCode,
          response.headers['retry-after'],
        );
      }
      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      final choices = decoded['choices'] as List?;
      String? content;
      if (choices?.firstOrNull is Map) {
        final message = (choices!.first as Map)['message'];
        if (message is Map) content = message['content'] as String?;
      }
      if (content == null) {
        throw const RemoteProviderError('Remote completion had no text.');
      }
      final usage = decoded['usage'] as Map?;
      promptTokens = (usage?['prompt_tokens'] as num?)?.toInt() ?? 0;
      completionTokens = (usage?['completion_tokens'] as num?)?.toInt() ?? 0;
      final filter = isNvidiaNim ? _NimAnswerStart() : null;
      final visible =
          filter == null ? content : filter.push(content) + filter.finish();
      completionCharacters = visible.length;
      if (visible.isNotEmpty) yield ChatToken(text: visible);
    } else {
      final requestMessage = http.Request('POST', _endpoint('chat/completions'))
        ..headers.addAll(_headers)
        ..followRedirects = !isNvidiaNim
        ..body = jsonEncode(body);
      final response = await _network
          .send(
            requestMessage,
            purpose: ConnectionPurpose.remoteInference,
            trigger: 'remote_chat_completion_stream',
            infoSent:
                'Model ID, conversation messages, images, and sampling options',
          )
          .timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) {
        // Close unused body so the connection is not left open on failover.
        await response.stream.listen((_) {}).cancel();
        throw _RemoteHttpError(
          response.statusCode,
          response.headers['retry-after'],
        );
      }
      final filter = isNvidiaNim ? _NimAnswerStart() : null;
      await for (final line in response.stream
          .timeout(const Duration(minutes: 3))
          .transform(utf8.decoder)
          .transform(const LineSplitter())) {
        if (!line.startsWith('data:')) continue;
        final payload = line.substring(5).trim();
        if (payload.isEmpty || payload == '[DONE]') continue;
        final decoded = jsonDecode(payload);
        if (decoded is! Map) continue;
        final usage = decoded['usage'];
        if (usage is Map) {
          promptTokens =
              (usage['prompt_tokens'] as num?)?.toInt() ?? promptTokens;
          completionTokens =
              (usage['completion_tokens'] as num?)?.toInt() ?? completionTokens;
        }
        final choices = decoded['choices'];
        if (choices is! List || choices.isEmpty || choices.first is! Map) {
          continue;
        }
        final delta = (choices.first as Map)['delta'];
        // NVIDIA sends a separate reasoning channel. It is not answer text
        // and must never enter the text-tool parser or a visible chat bubble.
        final content = delta is Map ? delta['content'] as String? : null;
        if (content != null && content.isNotEmpty) {
          final visible = filter?.push(content) ?? content;
          completionCharacters += visible.length;
          if (visible.isNotEmpty) yield ChatToken(text: visible);
        }
      }
      final tail = filter?.finish() ?? '';
      completionCharacters += tail.length;
      if (tail.isNotEmpty) yield ChatToken(text: tail);
    }
    stopwatch.stop();
    final estimated = completionTokens == 0;
    if (estimated) completionTokens = (completionCharacters / 4).ceil();
    final seconds = stopwatch.elapsedMilliseconds / 1000;
    _lastMetrics = InferenceMetrics(
      tokensPerSecond: seconds > 0 ? completionTokens / seconds : 0,
      millisecondsPerToken: completionTokens > 0
          ? stopwatch.elapsedMilliseconds / completionTokens
          : 0,
      totalTime: stopwatch.elapsed,
      promptTokens: promptTokens,
      completionTokens: completionTokens,
      tokenCountsEstimated: estimated,
    );
  }

  Map<String, dynamic> _messageJson(ChatRequestMessage message, String model) {
    if (message.images == null || message.images!.isEmpty) {
      return {'role': message.role, 'content': message.content};
    }
    final vision = isNvidiaNim
        ? NvidiaNimCatalog.visionModels.contains(model)
        : config.supportsVision;
    if (!vision) {
      throw const RemoteProviderError(
        'This remote provider is not configured for vision input.',
      );
    }
    return {
      'role': message.role,
      'content': [
        {'type': 'text', 'text': message.content},
        for (final image in message.images!)
          {
            'type': 'image_url',
            'image_url': {'url': 'data:image/jpeg;base64,$image'},
          },
      ],
    };
  }

  @override
  Future<List<double>> generateEmbeddings(String text, String modelId) async {
    final response = await _network
        .post(
          _endpoint('embeddings'),
          purpose: ConnectionPurpose.remoteInference,
          trigger: 'remote_embedding',
          infoSent: 'Model ID and text to embed',
          headers: _headers,
          body: jsonEncode({
            'model': _modelFromSelection(modelId),
            'input': text,
          }),
        )
        .timeout(const Duration(minutes: 2));
    if (response.statusCode != 200) {
      throw RemoteProviderError(
        'Remote embeddings returned HTTP ${response.statusCode}.',
      );
    }
    final decoded = jsonDecode(response.body);
    final data = decoded is Map ? decoded['data'] : null;
    final first = data is List ? data.firstOrNull : null;
    final embedding = first is Map ? first['embedding'] : null;
    if (embedding is! List) {
      throw const RemoteProviderError(
        'Remote embedding response is malformed.',
      );
    }
    return embedding.map((value) => (value as num).toDouble()).toList();
  }

  @override
  Future<InferenceMetrics> getMetrics() async => _lastMetrics;
}

extension<T> on List<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

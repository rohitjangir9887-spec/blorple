import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/constants/app_constants.dart';
import '../../../../core/constants/fork_build_flags.dart';
import '../../../../core/design_system/pocket_controls.dart';
import '../../../../core/design_system/pocket_design_tokens.dart';
import '../../../../core/providers.dart';
import '../../../../core/utils/url_validator.dart';
import '../../../../design_system/design_system.dart';
import '../../../../services/chatgpt_auth_service.dart';
import '../../../../services/network_policy_service.dart';
import '../../../../services/openai_compatible_inference_service.dart';
import '../../../../services/openai_server_service.dart';
import '../../../../services/remote_provider_registry.dart';
import '../../../chat/presentation/providers/models_provider.dart';
import '../../../chat/presentation/widgets/model_setup_sheet.dart';
import '../../../../services/nvidia_nim_catalog.dart';
import '../../../code/domain/code_models.dart';
import '../../../model_browser/presentation/widgets/company_logo_badge.dart';
import '../../../code/presentation/widgets/device_setup_sheet.dart';
import '../../../code/providers/code_providers.dart';
import '../widgets/model_settings_dialog.dart';

enum _ProviderFilterTab { connected, notConnected }

/// Unified Providers hub: ChatGPT, Coding Agents (with folder, dynamic
/// backend models & reasoning effort), Ollama, custom OpenAI-compatible
/// endpoints, and the local OpenAI-compatible API server.
class ProvidersSettingsScreen extends ConsumerStatefulWidget {
  const ProvidersSettingsScreen({super.key});

  @override
  ConsumerState<ProvidersSettingsScreen> createState() =>
      _ProvidersSettingsScreenState();
}

class _ProvidersSettingsScreenState
    extends ConsumerState<ProvidersSettingsScreen> {
  _ProviderFilterTab _tab = _ProviderFilterTab.connected;
  bool _isRefreshing = false;
  final Set<CodeEngineKind> _probingAgents = <CodeEngineKind>{};

  final TextEditingController _ollamaUrlController = TextEditingController();
  final TextEditingController _serverPortController = TextEditingController(
    text: '8080',
  );
  final TextEditingController _serverOriginsController =
      TextEditingController();
  List<RemoteProviderConfig> _remoteProviders = const [];
  bool _serverLocalhostOnly = true;

  /// True until the first bridge refresh lists the paired device's agents.
  bool _loadingAgents = true;

  @override
  void initState() {
    super.initState();
    final storage = ref.read(storageServiceProvider);
    final urlVal = storage.getSetting(
      AppConstants.ollamaBaseUrlKey,
      defaultValue: AppConstants.defaultOllamaBaseUrl,
    );
    _ollamaUrlController.text =
        urlVal is String ? urlVal : AppConstants.defaultOllamaBaseUrl;
    final savedOrigins = storage.getSetting(
      AppConstants.openAiServerAllowedOriginsKey,
      defaultValue: '',
    );
    if (savedOrigins is String) {
      _serverOriginsController.text = savedOrigins;
    }
    _loadRemoteProviders();
    Future.microtask(() async {
      await _refreshBridgeDevices();
      if (mounted) setState(() => _loadingAgents = false);
    });
  }

  @override
  void dispose() {
    _ollamaUrlController.dispose();
    _serverPortController.dispose();
    _serverOriginsController.dispose();
    super.dispose();
  }

  Future<void> _loadRemoteProviders() async {
    final providers = await ref.read(remoteProviderRegistryProvider).load();
    if (mounted) setState(() => _remoteProviders = providers);
  }

  Future<void> _refreshBridgeDevices() async {
    try {
      await ref.read(codeDevicesProvider.notifier).refreshAll();
    } catch (_) {}
  }

  Future<void> _refreshAll() async {
    if (_isRefreshing) return;
    setState(() => _isRefreshing = true);
    ref.invalidate(ollamaConnectionProvider);
    ref.invalidate(modelsProvider);
    ref.invalidate(chatGptAccountProvider);
    ref.invalidate(unifiedModelsProvider);
    await Future.wait([_refreshBridgeDevices(), _loadRemoteProviders()]);
    if (mounted) setState(() => _isRefreshing = false);
  }

  /// Asks the agent for its models; returns why it failed, or null.
  Future<String?> _probeAgent(CodeEngineKind kind) async {
    if (_probingAgents.contains(kind)) return null;
    setState(() => _probingAgents.add(kind));
    try {
      final result = await ref
          .read(codeSessionsProvider.notifier)
          .probeCloudAgentBackend(kind);
      return result.error;
    } finally {
      if (mounted) {
        setState(() => _probingAgents.remove(kind));
      }
    }
  }

  Future<void> _updateOllamaEndpoint(String newUrl) async {
    final storage = ref.read(storageServiceProvider);
    final normalizedUrl = newUrl.trim();
    if (!UrlValidator.isHttpUrlString(normalizedUrl)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a valid HTTP or HTTPS URL.')),
      );
      return;
    }
    final uri = Uri.parse(normalizedUrl);
    final isLoopback = NetworkPolicyService().isLoopback(uri);

    if (!isLoopback) {
      final confirmed = await showGlassDialog<bool>(
        context: context,
        builder: (dialogCtx) => GlassDialog.alert(
          icon: AppIcon(
            AppIcons.warningAmberRounded,
            color: Theme.of(dialogCtx).colorScheme.error,
          ),
          title: const Text('Remote Endpoint Warning'),
          content: Text(
            'Chat messages and prompts will be sent to $normalizedUrl. '
            'Continue only if you trust this server.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, false),
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(dialogCtx).colorScheme.onSurface,
              ),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogCtx, true),
              style: _neutralFilledStyle(dialogCtx),
              child: const Text('Trust & Save'),
            ),
          ],
        ),
      );
      if (confirmed != true) {
        final saved = storage.getSetting(
          AppConstants.ollamaBaseUrlKey,
          defaultValue: AppConstants.defaultOllamaBaseUrl,
        );
        _ollamaUrlController.text =
            saved is String ? saved : AppConstants.defaultOllamaBaseUrl;
        return;
      }
    }

    ref.read(ollamaServiceProvider).updateBaseUrl(normalizedUrl);
    await storage.saveSetting(AppConstants.ollamaBaseUrlKey, normalizedUrl);
    ref.invalidate(ollamaConnectionProvider);
    ref.invalidate(modelsProvider);
    if (mounted) {
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Ollama endpoint updated to $normalizedUrl'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _showRemoteProviderDialog({
    RemoteProviderConfig? existing,
  }) async {
    final name = TextEditingController(text: existing?.name ?? '');
    final baseUrl = TextEditingController(text: existing?.baseUrl ?? '');
    final apiKey = TextEditingController(text: existing?.apiKey ?? '');
    final modelId = TextEditingController(text: existing?.modelId ?? '');
    final headers = TextEditingController(
      text: existing == null || existing.customHeaders.isEmpty
          ? ''
          : const JsonEncoder.withIndent('  ').convert(existing.customHeaders),
    );
    final contextLength = TextEditingController(
      text: (existing?.contextLength ?? 8192).toString(),
    );
    var supportsVision = existing?.supportsVision ?? false;
    var supportsTools = existing?.supportsTools ?? false;
    var streaming = existing?.streaming ?? true;

    try {
      await showGlassDialog<void>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final border = OutlineInputBorder(
              borderRadius: BorderRadius.circular(28),
            );
            return GlassDialog.alert(
              title: Text(
                existing == null
                    ? 'Add OpenAI-compatible provider'
                    : 'Edit provider',
              ),
              content: SizedBox(
                width: 520,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextField(
                        controller: name,
                        decoration: InputDecoration(
                          labelText: 'Provider name',
                          border: border,
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: baseUrl,
                        decoration: InputDecoration(
                          labelText: 'Base URL',
                          hintText: 'http://127.0.0.1:1234',
                          border: border,
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: apiKey,
                        obscureText: true,
                        decoration: InputDecoration(
                          labelText: 'API key (optional)',
                          border: border,
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: modelId,
                        decoration: InputDecoration(
                          labelText: 'Model ID',
                          border: border,
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: contextLength,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: 'Context length',
                          border: border,
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: headers,
                        maxLines: 3,
                        decoration: InputDecoration(
                          labelText: 'Custom headers (JSON, optional)',
                          hintText: '{"X-Project": "local"}',
                          border: border,
                        ),
                      ),
                      LiquidGlassToggleListTile(
                        style: _monochromeToggleStyle(
                          Theme.of(dialogContext).colorScheme,
                        ),
                        title: const Text('Streaming'),
                        value: streaming,
                        onChanged: (value) =>
                            setDialogState(() => streaming = value),
                      ),
                      LiquidGlassToggleListTile(
                        style: _monochromeToggleStyle(
                          Theme.of(dialogContext).colorScheme,
                        ),
                        title: const Text('Vision support'),
                        value: supportsVision,
                        onChanged: (value) =>
                            setDialogState(() => supportsVision = value),
                      ),
                      LiquidGlassToggleListTile(
                        style: _monochromeToggleStyle(
                          Theme.of(dialogContext).colorScheme,
                        ),
                        title: const Text('Tool support'),
                        value: supportsTools,
                        onChanged: (value) =>
                            setDialogState(() => supportsTools = value),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  style: TextButton.styleFrom(
                    foregroundColor: Theme.of(
                      dialogContext,
                    ).colorScheme.onSurface,
                  ),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  style: _neutralFilledStyle(dialogContext),
                  onPressed: () async {
                    try {
                      final uri = Uri.tryParse(baseUrl.text.trim());
                      if (name.text.trim().isEmpty ||
                          modelId.text.trim().isEmpty ||
                          uri == null ||
                          !UrlValidator.isHttpUrlString(baseUrl.text.trim())) {
                        throw const FormatException(
                          'Name, HTTP(S) Base URL, and Model ID are required.',
                        );
                      }
                      final parsedHeaders = headers.text.trim().isEmpty
                          ? const <String, String>{}
                          : Map<String, String>.from(
                              jsonDecode(headers.text) as Map,
                            );
                      final parsedContext = int.tryParse(contextLength.text);
                      if (parsedContext == null || parsedContext < 512) {
                        throw const FormatException(
                          'Context length must be at least 512.',
                        );
                      }
                      if (!NetworkPolicyService().isLoopback(uri)) {
                        final trusted = await showGlassDialog<bool>(
                          context: dialogContext,
                          builder: (ctx) => GlassDialog.alert(
                            title: const Text('Confirm remote data transfer'),
                            content: Text(
                              'Prompts, attachments, and model parameters may '
                              'be sent to ${uri.host}. Continue only if you '
                              'trust this operator.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx, false),
                                style: TextButton.styleFrom(
                                  foregroundColor: Theme.of(
                                    ctx,
                                  ).colorScheme.onSurface,
                                ),
                                child: const Text('Cancel'),
                              ),
                              FilledButton(
                                style: _neutralFilledStyle(ctx),
                                onPressed: () => Navigator.pop(ctx, true),
                                child: const Text('Trust and test'),
                              ),
                            ],
                          ),
                        );
                        if (trusted != true) return;
                      }
                      final id = existing?.id ??
                          name.text.trim().toLowerCase().replaceAll(
                                RegExp(r'[^a-z0-9]+'),
                                '-',
                              );
                      final config = RemoteProviderConfig(
                        id: id,
                        name: name.text.trim(),
                        baseUrl: baseUrl.text.trim(),
                        apiKey: apiKey.text.trim(),
                        modelId: modelId.text.trim(),
                        customHeaders: parsedHeaders,
                        contextLength: parsedContext,
                        supportsVision: supportsVision,
                        supportsTools: supportsTools,
                        streaming: streaming,
                      );
                      final models = await OpenAiCompatibleInferenceService(
                        config,
                      ).listModels();
                      if (!models.any(
                        (model) => model.id == config.selectionId,
                      )) {
                        throw FormatException(
                          'The endpoint did not report model ${config.modelId}.',
                        );
                      }
                      await ref
                          .read(remoteProviderRegistryProvider)
                          .save(config);
                      ref.invalidate(unifiedModelsProvider);
                      await _loadRemoteProviders();
                      if (dialogContext.mounted) Navigator.pop(dialogContext);
                    } catch (error) {
                      if (!dialogContext.mounted) return;
                      ScaffoldMessenger.of(dialogContext).showSnackBar(
                        SnackBar(
                          content: Text('Provider validation failed: $error'),
                          backgroundColor: Theme.of(
                            dialogContext,
                          ).colorScheme.error,
                        ),
                      );
                    }
                  },
                  child: const Text('Test and save'),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      name.dispose();
      baseUrl.dispose();
      apiKey.dispose();
      modelId.dispose();
      headers.dispose();
      contextLength.dispose();
    }
  }

  Future<void> _toggleLocalApiServer(bool enabled) async {
    final server = ref.read(openAiServerServiceProvider);
    if (!enabled) {
      await server.stopServer();
      if (mounted) setState(() {});
      return;
    }
    final port = int.tryParse(_serverPortController.text);
    if (port == null || port < 0 || port > 65535) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a valid TCP port (0–65535).')),
      );
      return;
    }
    final Set<String> allowedOrigins;
    try {
      allowedOrigins = parseAllowedOrigins(_serverOriginsController.text);
    } on FormatException catch (error) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message)));
      return;
    }
    if (!_serverLocalhostOnly) {
      final confirmed = await showGlassDialog<bool>(
        context: context,
        builder: (ctx) => GlassDialog.alert(
          title: const Text('Expose API on the local network?'),
          content: const Text(
            'Other devices on this network may reach Blorple on this port '
            'over plain HTTP. Use only on a trusted network and keep your '
            'API key private.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(ctx).colorScheme.onSurface,
              ),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: _neutralFilledStyle(ctx),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Expose with API key'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    try {
      await server.startServer(
        OpenAiServerConfig(
          enabled: true,
          port: port,
          localhostOnly: _serverLocalhostOnly,
          allowedOrigins: allowedOrigins,
        ),
      );
      await ref.read(storageServiceProvider).saveSetting(
            AppConstants.openAiServerAllowedOriginsKey,
            allowedOrigins.join(','),
          );
      if (mounted) setState(() {});
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Local API server could not start: $error'),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
    }
  }

  Future<void> _editAgentFolder(
    CodeEngineKind kind,
    String currentFolder,
  ) async {
    final ctrl = TextEditingController(text: currentFolder);
    try {
      final result = await showGlassDialog<String>(
        context: context,
        builder: (dialogCtx) => GlassDialog.alert(
          title: Text('${kind.displayName} folder'),
          content: TextField(
            controller: ctrl,
            autocorrect: false,
            enableSuggestions: false,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            decoration: InputDecoration(
              labelText: 'Working folder',
              hintText: '~/workspace',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(28),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(dialogCtx).colorScheme.onSurface,
              ),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: _neutralFilledStyle(dialogCtx),
              onPressed: () => Navigator.pop(dialogCtx, ctrl.text.trim()),
              child: const Text('Save'),
            ),
          ],
        ),
      );
      if (result == null || !mounted) return;
      await ref.read(agentDefaultsProvider.notifier).updateDefaults(
            kind,
            (cur) => result.isEmpty
                ? cur.copyWith(clearWorkingFolder: true)
                : cur.copyWith(workingFolder: result),
          );
    } finally {
      ctrl.dispose();
    }
  }

  Future<void> _pickAgentModel(
    CodeEngineKind kind,
    List<AgentModelOption> models,
    String? currentModelId,
  ) async {
    String? probeError;
    if (models.isEmpty) {
      probeError = await _probeAgent(kind);
      if (!mounted) return;
      models = ref.read(cachedAgentModelsProvider)[kind.wireId] ?? const [];
    }
    if (!mounted) return;
    if (models.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            probeError ?? 'No models reported by ${kind.displayName} yet.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    final picked = await showGlassSheet<AgentModelOption>(
      context: context,
      isScrollControlled: true,
      builder: (sheetCtx) => _AgentModelSheet(
        kind: kind,
        models: models,
        currentModelId: currentModelId,
      ),
    );

    if (picked == null || !mounted) return;
    await ref.read(agentDefaultsProvider.notifier).updateDefaults(kind, (cur) {
      final levels = picked.reasoningLevels.isNotEmpty
          ? picked.reasoningLevels
          : cur.reasoningLevels;
      final nextReasoning = (picked.defaultReasoning != null &&
              levels.contains(picked.defaultReasoning))
          ? picked.defaultReasoning
          : (cur.reasoningLevel != null && levels.contains(cur.reasoningLevel)
              ? cur.reasoningLevel
              : (levels.isNotEmpty ? levels.first : null));
      return cur.copyWith(
        modelId: picked.id,
        reasoningLevel: nextReasoning,
        clearReasoningLevel: nextReasoning == null,
        reasoningLevels: levels,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final storage = ref.watch(storageServiceProvider);
    final strictOfflineVal = storage.getSetting(
      AppConstants.strictOfflineModeKey,
      defaultValue: false,
    );
    final strictOffline = strictOfflineVal is bool ? strictOfflineVal : false;
    final defaultModel =
        (storage.getSetting(AppConstants.defaultModelKey) as String?) ?? '';

    final chatGptAsync = ref.watch(chatGptAccountProvider);
    final chatGptSignedIn = chatGptAsync.value?.signedIn == true;

    final ollamaAsync = ref.watch(ollamaConnectionProvider);
    final ollamaConnected = ollamaAsync.asData?.value.isConnected == true;

    final devicesState = ref.watch(codeDevicesProvider);
    final activeDevice = devicesState.activeDevice;
    final bridgeConnected = activeDevice != null && activeDevice.isConnected;
    final liveAgents = devicesState.agentsFor(activeDevice?.id);
    final cachedModelsByAgent = ref.watch(cachedAgentModelsProvider);
    final agentDefaultsByEngine = ref.watch(agentDefaultsProvider);

    BridgeAgentDescriptor? descriptorFor(CodeEngineKind kind) {
      for (final a in liveAgents) {
        if (a.engine == kind) return a;
      }
      return null;
    }

    final cloudEngines =
        CodeEngineKind.values.where((k) => k.isCloud).toList(growable: false);
    final connectedAgents = <CodeEngineKind>[];
    final disconnectedAgents = <CodeEngineKind>[];
    for (final kind in cloudEngines) {
      final desc = descriptorFor(kind);
      if (bridgeConnected &&
          desc != null &&
          desc.availability == BridgeAgentAvailability.ready) {
        connectedAgents.add(kind);
      } else {
        disconnectedAgents.add(kind);
      }
    }

    final localApiServer = ref.watch(openAiServerServiceProvider);

    final connectedCount = (chatGptSignedIn ? 1 : 0) +
        (ollamaIntegrationEnabled && ollamaConnected ? 1 : 0) +
        _remoteProviders.length +
        connectedAgents.length;
    final disconnectedCount = (chatGptSignedIn ? 0 : 1) +
        (ollamaIntegrationEnabled && !ollamaConnected ? 1 : 0) +
        disconnectedAgents.length;

    final toggleStyle = _monochromeToggleStyle(colors);

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: LiquidGlassDetachedAppBar(
        title: 'Providers',
        onBack: () => Navigator.pop(context),
        groupActions: false,
        actions: [
          IconButton(
            tooltip: 'Add provider',
            onPressed: strictOffline ? null : () => _showRemoteProviderDialog(),
            icon: AppIcon(
              AppIcons.add,
              size: 19,
              color: strictOffline
                  ? colors.onSurface.withValues(alpha: 0.35)
                  : colors.onSurface,
            ),
          ),
          IconButton(
            tooltip: 'Refresh providers',
            onPressed: _isRefreshing ? null : _refreshAll,
            icon: _isRefreshing
                ? SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colors.onSurface,
                    ),
                  )
                : AppIcon(AppIcons.refresh, size: 19, color: colors.onSurface),
          ),
        ],
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          LiquidGlassDetachedAppBar.bodyInset(context) + 12,
          16,
          36,
        ),
        children: [
          // Pill segmented slider: Connected | Not connected
          PocketGlassSegmentedControl<_ProviderFilterTab>(
            selected: _tab,
            onChanged: (next) => setState(() => _tab = next),
            options: [
              PocketSegmentOption(
                value: _ProviderFilterTab.connected,
                label: 'Connected ($connectedCount)',
              ),
              PocketSegmentOption(
                value: _ProviderFilterTab.notConnected,
                label: 'Not connected ($disconnectedCount)',
              ),
            ],
          ),
          const SizedBox(height: 18),

          if (_tab == _ProviderFilterTab.connected) ...[
            // 1. Connected ChatGPT
            if (chatGptSignedIn) ...[
              _ChatGptProviderCard(strictOffline: strictOffline),
              const SizedBox(height: 16),
            ],

            // 2. Connected Coding Agents (with folder, model, reasoning)
            if (connectedAgents.isEmpty &&
                _loadingAgents &&
                activeDevice != null) ...[
              _SectionHeading(title: 'Coding Agents'),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 28),
                child: Center(
                  child: SizedBox(
                    width: 26,
                    height: 26,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.4,
                      color: colors.onSurface,
                      semanticsLabel: 'Loading coding agents',
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
            ],
            if (connectedAgents.isNotEmpty) ...[
              _SectionHeading(title: 'Coding Agents'),
              for (final kind in connectedAgents) ...[
                _ConnectedAgentCard(
                  kind: kind,
                  descriptor: descriptorFor(kind),
                  device: activeDevice,
                  models: cachedModelsByAgent[kind.wireId] ?? const [],
                  defaults: agentDefaultsByEngine[kind.wireId] ??
                      const AgentProviderDefaults(),
                  probing: _probingAgents.contains(kind),
                  strictOffline: strictOffline,
                  onRefreshModels: () async {
                    final error = await _probeAgent(kind);
                    if (error == null || !mounted) return;
                    ScaffoldMessenger.of(
                      this.context,
                    ).showSnackBar(SnackBar(content: Text(error)));
                  },
                  onEditFolder: (cur) => _editAgentFolder(kind, cur),
                  onPickModel: (models, currentId) =>
                      _pickAgentModel(kind, models, currentId),
                  onPickReasoning: (level) async {
                    await ref
                        .read(agentDefaultsProvider.notifier)
                        .updateDefaults(
                          kind,
                          (cur) => cur.copyWith(reasoningLevel: level),
                        );
                  },
                ),
                const SizedBox(height: 12),
              ],
              const SizedBox(height: 6),
            ],

            // 3. Connected Ollama (URL + detected models)
            if (ollamaIntegrationEnabled && ollamaConnected) ...[
              _buildOllamaCard(
                context: context,
                ollamaAsync: ollamaAsync,
                defaultModel: defaultModel,
                showModelStoreAction: true,
              ),
              const SizedBox(height: 16),
            ],

            // 4. Connected custom OpenAI-compatible providers
            if (_remoteProviders.isNotEmpty) ...[
              _SectionHeading(
                title: 'OpenAI-compatible',
                trailing: _GlassPillButton(
                  label: 'Add',
                  icon: LucideIcons.plus,
                  compact: true,
                  onTap:
                      strictOffline ? null : () => _showRemoteProviderDialog(),
                ),
              ),
              GlassPanel(
                radius: 26,
                density: GlassDensity.regular,
                shadow: true,
                child: Material(
                  type: MaterialType.transparency,
                  child: Column(
                    children: [
                      for (final provider in _remoteProviders)
                        ListTile(
                          leading: Icon(
                            LucideIcons.globe,
                            size: 20,
                            color: colors.onSurface,
                          ),
                          title: Text(
                            provider.name,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            '${provider.modelId} · ${provider.baseUrl}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                          onTap: strictOffline
                              ? null
                              : () async {
                                  if (provider.id ==
                                      NvidiaNimCatalog.providerId) {
                                    await showNvidiaNimSetupSheet(context);
                                    if (mounted) await _loadRemoteProviders();
                                  } else {
                                    await _showRemoteProviderDialog(
                                      existing: provider,
                                    );
                                  }
                                },
                          trailing: IconButton(
                            tooltip: 'Delete provider',
                            icon: AppIcon(
                              AppIcons.deleteOutlineRounded,
                              color: colors.error,
                            ),
                            onPressed: () async {
                              await ref
                                  .read(remoteProviderRegistryProvider)
                                  .delete(provider.id);
                              ref.invalidate(unifiedModelsProvider);
                              await _loadRemoteProviders();
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 18),
            ],
          ] else ...[
            // ── NOT CONNECTED TAB ──
            if (!chatGptSignedIn) ...[
              _ChatGptProviderCard(strictOffline: strictOffline),
              const SizedBox(height: 14),
            ],

            if (ollamaIntegrationEnabled && !ollamaConnected) ...[
              _buildOllamaCard(
                context: context,
                ollamaAsync: ollamaAsync,
                defaultModel: defaultModel,
              ),
              const SizedBox(height: 18),
            ],

            if (!ollamaIntegrationEnabled &&
                !_remoteProviders.any(
                  (p) => p.id == NvidiaNimCatalog.providerId,
                )) ...[
              _SectionHeading(
                title: 'NVIDIA NIM',
                trailing: _GlassPillButton(
                  label: 'Connect',
                  icon: LucideIcons.plus,
                  compact: true,
                  onTap: strictOffline
                      ? null
                      : () async {
                          await showNvidiaNimSetupSheet(context);
                          if (mounted) await _loadRemoteProviders();
                        },
                ),
              ),
              const SizedBox(height: 18),
            ],
            if (disconnectedAgents.isNotEmpty) ...[
              _SectionHeading(
                title: 'Coding Agents',
                trailing: !bridgeConnected
                    ? _GlassPillButton(
                        label: 'Connect Bridge',
                        icon: LucideIcons.terminal,
                        compact: true,
                        onTap: () => showConnectDeviceSheet(context, ref),
                      )
                    : null,
              ),
              GlassPanel(
                radius: 26,
                density: GlassDensity.regular,
                shadow: true,
                child: Material(
                  type: MaterialType.transparency,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(
                      children: [
                        for (final kind in disconnectedAgents)
                          _DisconnectedAgentRow(
                            kind: kind,
                            descriptor: descriptorFor(kind),
                            bridgeConnected: bridgeConnected,
                            onSetup: () {
                              HapticFeedback.selectionClick();
                              if (!bridgeConnected) {
                                showConnectDeviceSheet(context, ref);
                              } else {
                                context.push('/code');
                              }
                            },
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 18),
            ],

            _SectionHeading(title: 'OpenAI-compatible'),
            GlassPanel(
              radius: 26,
              density: GlassDensity.regular,
              shadow: true,
              child: Material(
                type: MaterialType.transparency,
                child: ListTile(
                  leading: Icon(
                    LucideIcons.plus,
                    size: 20,
                    color: colors.onSurface,
                  ),
                  title: const Text(
                    'Add OpenAI-compatible provider',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  trailing: AppIcon(
                    AppIcons.chevronRight,
                    color: colors.onSurfaceVariant,
                  ),
                  onTap:
                      strictOffline ? null : () => _showRemoteProviderDialog(),
                ),
              ),
            ),
            const SizedBox(height: 18),
          ],

          // ── Local OpenAI-compatible API Server (moved from Privacy & Network) ──
          _SectionHeading(title: 'OpenAI-compatible Local API'),
          _buildLocalApiCard(context, localApiServer, toggleStyle),
        ],
      ),
    );
  }

  Widget _buildOllamaCard({
    required BuildContext context,
    required AsyncValue<OllamaConnectionSnapshot> ollamaAsync,
    required String defaultModel,
    bool showModelStoreAction = false,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final storage = ref.read(storageServiceProvider);
    final currentUrl = _ollamaUrlController.text.trim().isEmpty
        ? AppConstants.defaultOllamaBaseUrl
        : _ollamaUrlController.text.trim();
    final parsedUri = Uri.tryParse(currentUrl) ??
        Uri.parse(AppConstants.defaultOllamaBaseUrl);
    final isLocal = NetworkPolicyService().isLoopback(parsedUri);

    return GlassPanel(
      radius: 26,
      density: GlassDensity.regular,
      shadow: true,
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  _ProviderLogoBox(
                    child: Icon(
                      LucideIcons.server,
                      size: 18,
                      color: colors.onSurface,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Ollama',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          isLocal ? 'On device' : 'Network host',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (showModelStoreAction) ...[
                    _GlassPillButton(
                      label: 'Model Store',
                      icon: LucideIcons.store,
                      compact: true,
                      onTap: () => context.push('/settings/model-catalog'),
                    ),
                    const SizedBox(width: 6),
                  ],
                  ollamaAsync.when(
                    data: (conn) => _StatusPill(
                      label: conn.isConnected ? 'Connected' : 'Disconnected',
                      active: conn.isConnected,
                    ),
                    loading: () => const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    error: (_, __) =>
                        const _StatusPill(label: 'Error', active: false),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _ollamaUrlController,
                      autocorrect: false,
                      keyboardType: TextInputType.url,
                      decoration: InputDecoration(
                        labelText: 'Base URL',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(28),
                        ),
                      ),
                      onSubmitted: _updateOllamaEndpoint,
                    ),
                  ),
                  const SizedBox(width: 8),
                  _GlassPillButton(
                    label: 'Save',
                    compact: true,
                    primary: true,
                    onTap: () =>
                        _updateOllamaEndpoint(_ollamaUrlController.text),
                  ),
                ],
              ),
              ollamaAsync.when(
                data: (connection) {
                  if (!connection.isConnected) {
                    return Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: _GlassPillButton(
                        label: 'Retry connection',
                        icon: LucideIcons.refreshCw,
                        fullWidth: true,
                        primary: true,
                        onTap: _refreshAll,
                      ),
                    );
                  }
                  if (connection.models.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        'No Ollama models found.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    );
                  }
                  return Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: RadioGroup<String>(
                      groupValue: defaultModel,
                      onChanged: (val) {
                        if (val == null) return;
                        HapticFeedback.selectionClick();
                        storage.saveSetting(AppConstants.defaultModelKey, val);
                        setState(() {});
                      },
                      child: Column(
                        children: [
                          for (final model in connection.models)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                model.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Text(
                                '${(model.size / 1024 / 1024 / 1024).toStringAsFixed(1)} GB',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Radio<String>(
                                    value: model.name,
                                    activeColor: colors.onSurface,
                                  ),
                                  IconButton(
                                    icon: AppIcon(
                                      AppIcons.edit,
                                      size: 18,
                                      color: colors.onSurface,
                                    ),
                                    onPressed: () {
                                      HapticFeedback.lightImpact();
                                      showGlassDialog(
                                        context: context,
                                        builder: (ctx) => ModelSettingsDialog(
                                          modelName: model.name,
                                        ),
                                      );
                                    },
                                  ),
                                  IconButton(
                                    icon: AppIcon(
                                      AppIcons.deleteOutline,
                                      size: 18,
                                      color: colors.error,
                                    ),
                                    onPressed: () async {
                                      HapticFeedback.mediumImpact();
                                      await ref
                                          .read(ollamaServiceProvider)
                                          .deleteModel(model.name);
                                      _refreshAll();
                                    },
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
                },
                loading: () => const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Center(child: CircularProgressIndicator()),
                ),
                error: (e, _) => Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    '$e',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.error,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLocalApiCard(
    BuildContext context,
    OpenAiServerService localApiServer,
    LiquidGlassToggleStyle toggleStyle,
  ) {
    final colors = Theme.of(context).colorScheme;
    return GlassPanel(
      radius: 26,
      density: GlassDensity.regular,
      shadow: true,
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LiquidGlassToggleListTile(
                contentPadding: EdgeInsets.zero,
                style: toggleStyle,
                secondary: AppIcon(
                  AppIcons.apiRounded,
                  color: colors.onSurface,
                ),
                title: const Text('Local API server'),
                subtitle: localApiServer.isRunning
                    ? Text(
                        '${_serverLocalhostOnly ? "127.0.0.1" : "0.0.0.0"}:${localApiServer.boundPort}',
                      )
                    : null,
                value: localApiServer.isRunning,
                onChanged: _toggleLocalApiServer,
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _serverPortController,
                      enabled: !localApiServer.isRunning,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: 'Port',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(28),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: LiquidGlassToggleListTile(
                      contentPadding: EdgeInsets.zero,
                      style: toggleStyle,
                      title: const Text('Localhost only'),
                      value: _serverLocalhostOnly,
                      onChanged: localApiServer.isRunning
                          ? null
                          : (value) =>
                              setState(() => _serverLocalhostOnly = value),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _serverOriginsController,
                enabled: !localApiServer.isRunning,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  labelText: 'Allowed browser origins',
                  hintText: 'http://localhost:5173',
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(28),
                  ),
                ),
              ),
              if (localApiServer.isRunning &&
                  localApiServer.activeApiKey != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: AppIcon(
                      AppIcons.keyRounded,
                      color: colors.onSurface,
                    ),
                    title: const Text('Server API key'),
                    trailing: _GlassPillButton(
                      label: 'Copy',
                      icon: LucideIcons.copy,
                      compact: true,
                      onTap: () async {
                        await Clipboard.setData(
                          ClipboardData(text: localApiServer.activeApiKey!),
                        );
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('API key copied'),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                      },
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

LiquidGlassToggleStyle _monochromeToggleStyle(ColorScheme colors) =>
    LiquidGlassToggleStyle.compact.copyWith(
      activeColor: colors.onSurface,
      thumbColor: colors.surface,
      glyphOnColor: colors.surface,
    );

ButtonStyle _neutralFilledStyle(BuildContext context) {
  final colors = Theme.of(context).colorScheme;
  return FilledButton.styleFrom(
    backgroundColor: colors.onSurface,
    foregroundColor: colors.surface,
    shape: const StadiumBorder(),
  );
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading({required this.title, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 0, 2, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: theme.colorScheme.onSurface,
              ),
            ),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

class _ProviderLogoBox extends StatelessWidget {
  const _ProviderLogoBox({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: isDark
            ? colors.onSurface.withValues(alpha: 0.09)
            : colors.surfaceBright.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.4)),
      ),
      alignment: Alignment.center,
      child: child,
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label, required this.active});

  final String label;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final tokens = PocketDesignTokens.of(context);
    final fg = active ? tokens.success : colors.onSurfaceVariant;
    final bg = active
        ? tokens.success.withValues(alpha: 0.14)
        : colors.onSurface.withValues(alpha: 0.08);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: fg,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// Theme-matched pill button: crisp high-contrast pill in both light and
/// dark/black themes (primary uses `onSurface`/`surface`; secondary uses
/// frosted surface with crisp border and `onSurface` label).
class _GlassPillButton extends StatelessWidget {
  const _GlassPillButton({
    required this.label,
    required this.onTap,
    this.icon,
    this.compact = false,
    this.fullWidth = false,
    this.primary = false,
    this.destructive = false,
    this.loading = false,
  });

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final bool compact;
  final bool fullWidth;
  final bool primary;
  final bool destructive;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final fg = destructive
        ? colors.error
        : (primary ? colors.surface : colors.onSurface);
    final bg = destructive
        ? colors.error.withValues(alpha: isDark ? 0.14 : 0.08)
        : primary
            ? colors.onSurface
            : (isDark
                ? colors.onSurface.withValues(alpha: 0.14)
                : colors.surfaceBright.withValues(alpha: 0.94));
    final borderColor = destructive
        ? colors.error.withValues(alpha: 0.42)
        : primary
            ? colors.onSurface.withValues(alpha: 0.0)
            : colors.outlineVariant.withValues(alpha: isDark ? 0.48 : 0.55);

    final inner = Material(
      color: bg,
      shape: StadiumBorder(side: BorderSide(color: borderColor)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap == null
            ? null
            : () {
                HapticFeedback.selectionClick();
                onTap!();
              },
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 13 : 16,
            vertical: compact ? 8 : 11,
          ),
          child: Row(
            mainAxisSize: fullWidth ? MainAxisSize.max : MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (loading) ...[
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2, color: fg),
                ),
                const SizedBox(width: 8),
              ] else if (icon != null) ...[
                Icon(icon, size: compact ? 14 : 16, color: fg),
                const SizedBox(width: 6),
              ],
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: (compact
                          ? theme.textTheme.labelMedium
                          : theme.textTheme.labelLarge)
                      ?.copyWith(
                    color: onTap == null ? fg.withValues(alpha: 0.45) : fg,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    return fullWidth ? SizedBox(width: double.infinity, child: inner) : inner;
  }
}

class _ConnectedAgentCard extends StatelessWidget {
  const _ConnectedAgentCard({
    required this.kind,
    required this.descriptor,
    required this.device,
    required this.models,
    required this.defaults,
    required this.probing,
    required this.strictOffline,
    required this.onRefreshModels,
    required this.onEditFolder,
    required this.onPickModel,
    required this.onPickReasoning,
  });

  final CodeEngineKind kind;
  final BridgeAgentDescriptor? descriptor;
  final BridgeDevice? device;
  final List<AgentModelOption> models;
  final AgentProviderDefaults defaults;
  final bool probing;
  final bool strictOffline;
  final VoidCallback onRefreshModels;
  final ValueChanged<String> onEditFolder;
  final void Function(List<AgentModelOption> models, String? currentModelId)
      onPickModel;
  final ValueChanged<String> onPickReasoning;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    final folder = (defaults.workingFolder?.isNotEmpty == true)
        ? defaults.workingFolder!
        : ((device?.workspaceRoot?.isNotEmpty == true)
            ? device!.workspaceRoot!
            : '~');

    final selectedModel =
        models.where((m) => m.id == defaults.modelId).firstOrNull ??
            (models.isNotEmpty ? models.first : null);
    final modelLabel = selectedModel?.name ??
        (defaults.modelId?.isNotEmpty == true ? defaults.modelId! : 'Auto');

    final reasoningLevels =
        selectedModel != null && selectedModel.reasoningLevels.isNotEmpty
            ? selectedModel.reasoningLevels
            : defaults.reasoningLevels;
    final activeReasoning = (defaults.reasoningLevel != null &&
            reasoningLevels.contains(defaults.reasoningLevel))
        ? defaults.reasoningLevel!
        : (selectedModel?.defaultReasoning != null &&
                reasoningLevels.contains(selectedModel!.defaultReasoning)
            ? selectedModel.defaultReasoning!
            : (reasoningLevels.isNotEmpty ? reasoningLevels.first : null));

    return GlassPanel(
      radius: 26,
      density: GlassDensity.regular,
      shadow: true,
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  _AgentLogoAvatar(kind: kind),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          kind.displayName,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (descriptor?.version != null)
                          Text(
                            descriptor!.version!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const _StatusPill(label: 'Connected', active: true),
                  const SizedBox(width: 6),
                  IconButton(
                    tooltip: 'Sync models from backend',
                    onPressed:
                        (probing || strictOffline) ? null : onRefreshModels,
                    icon: probing
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: colors.onSurface,
                            ),
                          )
                        : Icon(
                            LucideIcons.refreshCw,
                            size: 16,
                            color: colors.onSurfaceVariant,
                          ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              // Working folder selector
              _AgentFieldRow(
                icon: LucideIcons.folder,
                label: 'Folder',
                value: folder,
                monospace: true,
                onTap: () => onEditFolder(folder),
              ),
              const SizedBox(height: 8),
              // Backend model selector
              _AgentFieldRow(
                icon: LucideIcons.cpu,
                label: 'Model',
                value: modelLabel,
                onTap: strictOffline
                    ? null
                    : () => onPickModel(
                          models,
                          selectedModel?.id ?? defaults.modelId,
                        ),
              ),
              if (reasoningLevels.length >= 2 && activeReasoning != null) ...[
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.only(left: 2, bottom: 6),
                  child: Text(
                    'Reasoning effort',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                // One segmented control for every agent, whatever its count.
                PocketGlassSegmentedControl<String>(
                  height: 40,
                  selected: activeReasoning,
                  onChanged: onPickReasoning,
                  options: [
                    for (final level in reasoningLevels)
                      PocketSegmentOption(
                        value: level,
                        label: _formatReasoningLabel(level),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  static String _formatReasoningLabel(String raw) => formatReasoningLevel(raw);
}

class _AgentFieldRow extends StatelessWidget {
  const _AgentFieldRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.onTap,
    this.monospace = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final VoidCallback? onTap;
  final bool monospace;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    return Material(
      color: isDark
          ? colors.onSurface.withValues(alpha: 0.06)
          : colors.surfaceBright.withValues(alpha: 0.85),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.35)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap == null
            ? null
            : () {
                HapticFeedback.selectionClick();
                onTap!();
              },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(icon, size: 16, color: colors.onSurfaceVariant),
              const SizedBox(width: 8),
              Text(
                label,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontFamily: monospace ? 'monospace' : null,
                    fontSize: monospace ? 12.5 : null,
                    color: colors.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              AppIcon(
                AppIcons.chevronRight,
                size: 16,
                color: colors.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DisconnectedAgentRow extends StatelessWidget {
  const _DisconnectedAgentRow({
    required this.kind,
    required this.descriptor,
    required this.bridgeConnected,
    required this.onSetup,
  });

  final CodeEngineKind kind;
  final BridgeAgentDescriptor? descriptor;
  final bool bridgeConnected;
  final VoidCallback onSetup;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final statusLabel = !bridgeConnected
        ? 'Bridge offline'
        : (descriptor?.availability.badgeLabel ?? 'Not installed');
    return ListTile(
      leading: _AgentLogoAvatar(kind: kind),
      title: Text(
        kind.displayName,
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: Text(
        statusLabel,
        style: theme.textTheme.labelSmall?.copyWith(
          color: colors.onSurfaceVariant,
        ),
      ),
      trailing: _GlassPillButton(
        label: bridgeConnected ? 'Setup' : 'Connect',
        compact: true,
        onTap: onSetup,
      ),
    );
  }
}

class _AgentLogoAvatar extends StatelessWidget {
  const _AgentLogoAvatar({required this.kind});

  final CodeEngineKind kind;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final asset = kind.logoAsset;
    if (asset == null) {
      return _ProviderLogoBox(
        child: Icon(LucideIcons.cpu, size: 18, color: colors.onSurface),
      );
    }
    final padded = kind == CodeEngineKind.agy ||
        kind == CodeEngineKind.gemini ||
        kind == CodeEngineKind.qwen;
    return _BrandLogoAvatar(assetPath: asset, padded: padded);
  }
}

/// Renders an official PNG brand/agent logo untinted (never `color:`/`srcIn`,
/// because bundled PNGs such as `openai.png`, `anthropic.png`, and
/// `opencode.png` have opaque backgrounds) inside a crisp rounded frame.
class _BrandLogoAvatar extends StatelessWidget {
  const _BrandLogoAvatar({
    required this.assetPath,
    this.padded = false,
    this.fallbackIcon = LucideIcons.cpu,
  });

  final String assetPath;
  final bool padded;
  final IconData fallbackIcon;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final img = Image.asset(
      assetPath,
      width: padded ? 26 : 38,
      height: padded ? 26 : 38,
      fit: padded ? BoxFit.contain : BoxFit.cover,
      filterQuality: FilterQuality.medium,
      errorBuilder: (_, __, ___) =>
          Icon(fallbackIcon, size: 18, color: colors.onSurface),
    );
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: isDark
            ? colors.onSurface.withValues(alpha: 0.09)
            : colors.surfaceBright.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: colors.outlineVariant.withValues(alpha: isDark ? 0.38 : 0.45),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      alignment: Alignment.center,
      child:
          padded ? Padding(padding: const EdgeInsets.all(5), child: img) : img,
    );
  }
}

class _ChatGptProviderCard extends ConsumerStatefulWidget {
  const _ChatGptProviderCard({required this.strictOffline});

  final bool strictOffline;

  @override
  ConsumerState<_ChatGptProviderCard> createState() =>
      _ChatGptProviderCardState();
}

class _ChatGptProviderCardState extends ConsumerState<_ChatGptProviderCard>
    with WidgetsBindingObserver {
  bool _busy = false;
  Future<void> Function()? _cancelPending;
  AppLifecycleState _lifecycleState = AppLifecycleState.resumed;
  Completer<void>? _resumedCompleter;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lifecycleState =
        WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleState = state;
    if (state == AppLifecycleState.resumed) {
      final pending = _resumedCompleter;
      if (pending != null && !pending.isCompleted) {
        pending.complete();
      }
    }
  }

  Future<void> _waitForForeground() async {
    final current = WidgetsBinding.instance.lifecycleState ?? _lifecycleState;
    if (current != AppLifecycleState.resumed) {
      final completer = Completer<void>();
      _resumedCompleter = completer;
      try {
        await completer.future.timeout(const Duration(seconds: 90));
      } catch (_) {}
      if (identical(_resumedCompleter, completer)) {
        _resumedCompleter = null;
      }
      await Future<void>.delayed(const Duration(milliseconds: 350));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    final pending = _resumedCompleter;
    if (pending != null && !pending.isCompleted) {
      pending.complete();
    }
    final cancel = _cancelPending;
    if (cancel != null) {
      cancel();
    }
    super.dispose();
  }

  Future<void> _signIn() async {
    if (_busy || widget.strictOffline) return;
    setState(() => _busy = true);
    try {
      final auth = ref.read(chatGptAuthServiceProvider);
      final flow = await auth.beginLoopbackSignIn(
        waitForForeground: _waitForForeground,
      );
      _cancelPending = flow.cancel;
      try {
        await ref.read(externalNavigationServiceProvider).openHttpUrl(
              flow.authorizeUri,
              trigger: 'chatgpt_oauth_sign_in',
              preferInAppBrowser: true,
            );
      } catch (e) {
        await flow.cancel();
        rethrow;
      }
      await flow.completion;
      _cancelPending = null;
      ref.invalidate(chatGptAccountProvider);
      ref.invalidate(unifiedModelsProvider);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Signed in — Using ChatGPT plan'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (err) {
      _cancelPending = null;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            err is ChatGptSignInException
                ? err.message
                : 'ChatGPT sign-in failed: $err',
          ),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signOut() async {
    setState(() => _busy = true);
    try {
      await ref.read(chatGptAuthServiceProvider).signOut();
      ref.invalidate(chatGptAccountProvider);
      ref.invalidate(unifiedModelsProvider);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Signed out of ChatGPT'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final account = ref.watch(chatGptAccountProvider).value;
    final signedIn = account?.signedIn == true;

    return GlassPanel(
      radius: 26,
      density: GlassDensity.regular,
      shadow: true,
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const _BrandLogoAvatar(
                    assetPath: 'assets/agent_logos/openai.png',
                    fallbackIcon: LucideIcons.sparkles,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'ChatGPT',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (signedIn && account?.accountLabel != null)
                          Text(
                            account!.accountLabel!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (signedIn)
                    const _StatusPill(label: 'Signed in', active: true)
                  else
                    _GlassPillButton(
                      label: widget.strictOffline ? 'Offline' : 'Continue',
                      icon: LucideIcons.logIn,
                      compact: true,
                      primary: !widget.strictOffline,
                      loading: _busy,
                      onTap: (widget.strictOffline || _busy) ? null : _signIn,
                    ),
                ],
              ),
              if (signedIn) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _GlassPillButton(
                        label: 'Manage usage',
                        icon: LucideIcons.externalLink,
                        compact: true,
                        fullWidth: true,
                        onTap: () {
                          ref
                              .read(externalNavigationServiceProvider)
                              .openHttpUrl(
                                Uri.parse(ChatGptAuthService.manageUsageUrl),
                                trigger: 'chatgpt_manage_usage',
                              );
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _GlassPillButton(
                        label: 'Sign out',
                        icon: LucideIcons.logOut,
                        compact: true,
                        fullWidth: true,
                        destructive: true,
                        loading: _busy,
                        onTap: _busy ? null : _signOut,
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Model list for one coding agent: the agent's logo in the header, each
/// model with its maker's logo, and the effort levels the model supports.
class _AgentModelSheet extends StatelessWidget {
  const _AgentModelSheet({
    required this.kind,
    required this.models,
    required this.currentModelId,
  });

  final CodeEngineKind kind;
  final List<AgentModelOption> models;
  final String? currentModelId;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.78,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 6, 14, 12),
            child: Row(
              children: [
                _AgentLogoAvatar(kind: kind),
                const SizedBox(width: 12),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      kind.displayName,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.3,
                      ),
                    ),
                  ),
                ),
                GlassCloseCircleButton(
                  tooltip: 'Close',
                  size: 40,
                  onTap: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 18),
              itemCount: models.length,
              separatorBuilder: (_, __) => const SizedBox(height: 6),
              itemBuilder: (ctx, i) {
                final m = models[i];
                final selected = m.id == currentModelId;
                final detail = [
                  if (m.description != null && m.description!.isNotEmpty)
                    m.description!
                  else if (m.name != m.id)
                    m.id,
                  if (m.reasoningLevels.isNotEmpty)
                    'Reasoning: ${m.reasoningLevels.join(', ')}',
                ].join(' · ');
                return Material(
                  color: selected
                      ? (isDark
                          ? colors.onSurface.withValues(alpha: 0.12)
                          : colors.surfaceBright.withValues(alpha: 0.92))
                      : colors.surfaceBright.withValues(
                          alpha: isDark ? 0.06 : 0.34,
                        ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(22),
                    side: BorderSide(
                      color: selected
                          ? colors.onSurface.withValues(
                              alpha: isDark ? 0.32 : 0.16,
                            )
                          : colors.outlineVariant.withValues(alpha: 0.28),
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () {
                      HapticFeedback.selectionClick();
                      Navigator.pop(ctx, m);
                    },
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(10, 10, 14, 10),
                      child: Row(
                        children: [
                          CompanyLogoBadge(
                            modelName: m.name,
                            modelId: m.id,
                            source: kind.wireId,
                            size: 42,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  m.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (detail.isNotEmpty) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    detail,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Icon(
                            selected
                                ? Icons.check_circle_rounded
                                : Icons.circle_outlined,
                            size: 22,
                            color: selected
                                ? colors.onSurface
                                : colors.outlineVariant,
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

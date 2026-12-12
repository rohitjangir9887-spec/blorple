import '../../../../design_system/design_system.dart';
import '../../../../l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:go_router/go_router.dart';
import 'package:waveform_flutter/waveform_flutter.dart';
import '../../../../core/constants/app_constants.dart';
import '../../../../core/constants/fork_build_flags.dart';
import '../../../../core/providers.dart';
import '../../../../core/widgets/attachment_tiles.dart';
import '../../../../core/widgets/liquid_glass_chat/liquid_glass_composer.dart';
import '../providers/chat_provider.dart';
import '../providers/prompt_enhancer_provider.dart';
import '../providers/connection_status_provider.dart';
import '../providers/draft_message_provider.dart';
import '../providers/editing_message_provider.dart';
import '../providers/models_provider.dart';
import '../../domain/models/text_file_attachment.dart';
import '../../domain/models/chat_message.dart';
import '../../../../services/inference_service_factory.dart';
import 'chat_reasoning_chip.dart';
import 'composer_plus_sheet.dart';
import 'chat_additions.dart';
import '../../../media/presentation/screens/image_studio_screen.dart';
import 'connect_mcp_sheet.dart';
import 'quick_decision_sheet.dart';
import 'dictation_dune.dart';
import '../../domain/models/skill.dart';
import 'templates_sheet.dart';
import '../providers/audio_provider.dart';
import '../../../../providers/model_manager_provider.dart';
import '../../../../models/local_model.dart';
import '../../../../services/remote_provider_registry.dart';
import '../../../../services/chat_attachment_limits.dart';
import '../../../../services/document_ingestion_service.dart';
import '../../../../services/rag_service.dart' show documentIngestionServiceProvider;
import '../../../../services/nvidia_nim_catalog.dart';
import '../../../settings/presentation/widgets/web_search_connectors.dart'
    show providerDisplayName, showWebSearchPickerSheet, webSearchViewProvider;

class ChatInput extends ConsumerStatefulWidget {
  const ChatInput({super.key, this.composerKey, this.enhanceButtonKey});

  final GlobalKey? composerKey;
  final GlobalKey? enhanceButtonKey;

  @override
  ConsumerState<ChatInput> createState() => _ChatInputState();
}

class _ChatInputState extends ConsumerState<ChatInput> {
  late final SkillHighlightController _controller;
  final _focusNode = FocusNode();
  final _picker = ImagePicker();
  final List<Uint8List> _selectedImages = [];
  final List<TextFileAttachment> _selectedFiles = [];
  Timer? _debounceTimer;
  List<Skill> _suggestions = [];

  // Dictation: the words heard so far and the live mic level for the dune.
  String _dictated = '';
  final ValueNotifier<double> _dictationLevel = ValueNotifier(0);
  StreamSubscription<Amplitude>? _levelSub;
  // Keeps the dune up briefly after listening ends so words finish landing.
  bool _duneVisible = false;
  Timer? _duneTimer;

  @override
  void initState() {
    super.initState();
    _controller = SkillHighlightController(
      getSkillIds: () {
        if (!mounted) return [];
        return ref
            .read(storageServiceProvider)
            .getSkills()
            .map((s) => s.id)
            .toList();
      },
    );
    _loadDraft();
    _controller.addListener(_onTextChanged);
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _levelSub?.cancel();
    _duneTimer?.cancel();
    _dictationLevel.dispose();
    _controller.removeListener(_onTextChanged);
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _loadDraft() {
    final sessionId = ref.read(chatProvider).currentSessionId;
    final draftKey = sessionId ?? 'new_chat';
    final storage = ref.read(storageServiceProvider);
    final draft = storage.getDraft(draftKey);
    if (draft != null && draft.isNotEmpty) {
      _controller.text = draft;
    }
  }

  void _onTextChanged() {
    if (_debounceTimer?.isActive ?? false) _debounceTimer!.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 500), () {
      final sessionId = ref.read(chatProvider).currentSessionId;
      final draftKey = sessionId ?? 'new_chat';
      final storage = ref.read(storageServiceProvider);
      storage.saveDraft(draftKey, _controller.text);
    });

    // Check for autocomplete suggestions
    final text = _controller.text;
    final selection = _controller.selection;
    if (selection.baseOffset >= 0) {
      final cursorOffset = selection.baseOffset;
      int wordStart = cursorOffset;
      while (wordStart > 0 &&
          text[wordStart - 1] != ' ' &&
          text[wordStart - 1] != '\n') {
        wordStart--;
      }
      final currentWord = text.substring(wordStart, cursorOffset);
      if (currentWord.startsWith('/')) {
        final query = currentWord.substring(1).toLowerCase();
        final allSkills = ref
            .read(storageServiceProvider)
            .getSkills()
            .where((s) => s.isEnabled)
            .toList();
        final matches = allSkills
            .where(
              (s) =>
                  s.id.startsWith(query) ||
                  s.title.toLowerCase().contains(query),
            )
            .toList();
        setState(() {
          _suggestions = matches;
        });
      } else {
        if (_suggestions.isNotEmpty) {
          setState(() {
            _suggestions = [];
          });
        }
      }
    } else {
      if (_suggestions.isNotEmpty) {
        setState(() {
          _suggestions = [];
        });
      }
    }
  }

  void _applySuggestion(Skill skill) {
    final text = _controller.text;
    final selection = _controller.selection;
    if (selection.baseOffset >= 0) {
      final cursorOffset = selection.baseOffset;
      int wordStart = cursorOffset;
      while (wordStart > 0 &&
          text[wordStart - 1] != ' ' &&
          text[wordStart - 1] != '\n') {
        wordStart--;
      }
      final newText = text.replaceRange(
        wordStart,
        cursorOffset,
        '/${skill.id} ',
      );
      setState(() {
        _controller.text = newText;
        _controller.selection = TextSelection.fromPosition(
          TextPosition(offset: wordStart + skill.id.length + 2),
        );
        _suggestions = [];
      });
      _focusNode.requestFocus();
    }
  }

  bool _pickingAttachment = false;

  void _attachmentStatus(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _pickImage() async {
    if (_pickingAttachment) return;
    if (ref.read(editingMessageProvider) != null) {
      _attachmentStatus('Use a new message to attach photos.');
      return;
    }
    final remaining = ChatAttachmentLimits.maxPhotos - _selectedImages.length;
    if (remaining <= 0) {
      _attachmentStatus('You can attach up to 10 photos per message.');
      return;
    }
    _pickingAttachment = true;
    try {
      final l10n = AppLocalizations.of(context);
      final source = await showImageSourceSheet(
        context: context,
        title: l10n.chatInputAttachImageTitle,
        cameraLabel: l10n.chatInputCamera,
        galleryLabel: '${l10n.chatInputGallery} · up to $remaining',
      );
      if (!mounted || source == null) return;
      final owner = ref.read(chatProvider).currentSessionId;
      final List<XFile> files;
      if (source == ImageSource.gallery && remaining > 1) {
        files = await _picker.pickMultiImage(
          limit: remaining,
          maxWidth: 1024,
          maxHeight: 1024,
          imageQuality: 85,
          requestFullMetadata: false,
        );
      } else {
        final file = await _picker.pickImage(
          source: source,
          maxWidth: 1024,
          maxHeight: 1024,
          imageQuality: 85,
          requestFullMetadata: false,
        );
        files = file == null ? const [] : [file];
      }
      if (!mounted || files.isEmpty) return;
      if (files.length > remaining) {
        _attachmentStatus('Select at most $remaining more photos.');
        return;
      }
      final sizes = [
        ..._selectedImages.map((image) => image.length),
        for (final file in files) await file.length(),
      ];
      final error = ChatAttachmentLimits.photoSizesError(sizes);
      if (error != null) {
        _attachmentStatus(error);
        return;
      }
      final selected = <Uint8List>[];
      for (final file in files) {
        final bytes = await file.readAsBytes();
        if (ChatAttachmentLimits.imageMime(bytes) == null) {
          _attachmentStatus('Only JPEG, PNG and WebP are accepted. None of this selection was added.');
          return;
        }
        selected.add(bytes);
      }
      if (!mounted || ref.read(chatProvider).currentSessionId != owner) return;
      setState(() => _selectedImages.addAll(selected));
    } catch (_) {
      _attachmentStatus('Could not open the selected photos.');
    } finally {
      _pickingAttachment = false;
    }
  }

  Future<void> _pickFile() async {
    if (_pickingAttachment) return;
    _pickingAttachment = true;
    final owner = ref.read(chatProvider).currentSessionId;
    ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? progress;
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['txt', 'md', 'json', 'csv', 'log', if (!kIsWeb) 'pdf'],
        allowMultiple: false,
        withData: kIsWeb,
      );
      if (!mounted || result == null || result.files.isEmpty) return;
      final file = result.files.first;
      final format = file.extension?.toLowerCase();
      final String content;
      if (format == 'pdf') {
        if (_selectedFiles.any((item) => item.mimeType == 'application/pdf')) {
          _attachmentStatus('Attach one PDF per message. Send the first before adding another.');
          return;
        }
        final path = file.path;
        if (path == null) {
          _attachmentStatus('Cannot open this PDF from the file picker.');
          return;
        }
        progress = ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            duration: Duration(minutes: 3),
            content: Text('Reading PDF on this device…'),
          ),
        );
        content = await ref.read(documentIngestionServiceProvider)
            .readChatPdf(File(path));
      } else {
        if (file.size > AppConstants.maxTextFileAttachmentBytes) {
          _attachmentStatus(AppLocalizations.of(context).chatInputFileTooLarge);
          return;
        }
        final bytes = kIsWeb ? file.bytes : (file.path == null
            ? null : await File(file.path!).readAsBytes());
        if (!mounted) return;
        if (bytes == null || bytes.length > AppConstants.maxTextFileAttachmentBytes) {
          _attachmentStatus(AppLocalizations.of(context).chatInputFileTooLarge);
          return;
        }
        content = utf8.decode(bytes, allowMalformed: true);
      }
      if (!mounted || ref.read(chatProvider).currentSessionId != owner) return;
      if (content.trim().isEmpty) {
        _attachmentStatus('The selected file contained no readable text.');
        return;
      }
      setState(() {
        _selectedFiles.add(TextFileAttachment(
          name: file.name,
          content: content,
          sizeBytes: file.size,
          mimeType: format == 'pdf' ? 'application/pdf' : 'text/plain',
        ));
      });
      if (format == 'pdf') {
        // Tell the person what the model receives before they choose to send.
        progress?.close();
        progress = null;
        _attachmentStatus(
          'PDF text attached. Sending shares the extracted text, not the PDF file.',
        );
      }
    } on DocumentParseError catch (error) {
      progress?.close();
      progress = null;
      _attachmentStatus(error.message);
    } catch (_) {
      progress?.close();
      progress = null;
      _attachmentStatus('Could not open the selected file.');
    } finally {
      progress?.close();
      _pickingAttachment = false;
    }
  }

  ChatWritingStyle _writingStyle = ChatWritingStyle.normal;

  void _send() async {
    if (_pickingAttachment) {
      _attachmentStatus('Wait until the selected attachment finishes loading.');
      return;
    }
    final photoError = ChatAttachmentLimits.photoSizesError(
      _selectedImages.map((image) => image.length),
    );
    if (photoError != null) {
      _attachmentStatus(photoError);
      return;
    }
    if (_selectedImages.isNotEmpty && ref.read(editingMessageProvider) != null) {
      _attachmentStatus('Exit message editing to send the selected photos.');
      return;
    }
    final input = _controller.text;
    final text = input.trim().isNotEmpty ? _writingStyle.apply(input) : input;
    if (text.trim().isEmpty &&
        _selectedImages.isEmpty &&
        _selectedFiles.isEmpty) {
      return;
    }

    final selectedModel = ref.read(chatProvider).selectedModel;
    if (_selectedImages.isNotEmpty &&
        !await _selectedModelSupportsVision(selectedModel)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AppLocalizations.of(context).chatInputNoImageCapability,
          ),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
      return;
    }
    final localState = ref.read(modelManagerProvider);
    final isLocalModel = localState.models.containsKey(selectedModel) &&
        localState.models[selectedModel]?.status == DownloadStatus.downloaded;
    final isRemoteModel = InferenceServiceFactory.isCloudSelection(
      selectedModel,
    );

    if (!isLocalModel && !isRemoteModel) {
      final connectionChecker = ref.read(autoConnectionStatusProvider.notifier);
      await connectionChecker.refresh();
      final connectionState = await ref.read(
        autoConnectionStatusProvider.future,
      );
      if (!connectionState) {
        if (mounted) {
          await showGlassDialog(
            context: context,
            builder: (dialogContext) => GlassDialog.alert(
              icon: AppIcon(
                AppIcons.cloudOffRounded,
                color: Theme.of(dialogContext).colorScheme.error,
              ),
              title: Text(
                ollamaIntegrationEnabled
                    ? AppLocalizations.of(
                        context,
                      ).chatInputOllamaNotConnectedTitle
                    : 'No model connected',
              ),
              content: Text(
                ollamaIntegrationEnabled
                    ? AppLocalizations.of(
                        context,
                      ).chatInputOllamaNotConnectedBody
                    : 'Set up an on-device model or connect NVIDIA NIM in Providers.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: Text(AppLocalizations.of(context).cancel),
                ),
                FilledButton.tonal(
                  onPressed: () {
                    Navigator.pop(dialogContext);
                    if (mounted) context.push('/settings');
                  },
                  child: Text(AppLocalizations.of(context).settings),
                ),
                FilledButton(
                  onPressed: () {
                    Navigator.pop(dialogContext);
                    if (mounted) context.push('/settings/docs');
                  },
                  child: Text(AppLocalizations.of(context).chatInputSetupGuide),
                ),
              ],
            ),
          );
        }
        return;
      }
    }

    final storage = ref.read(storageServiceProvider);
    if (storage.getSetting(
      AppConstants.hapticFeedbackKey,
      defaultValue: false,
    )) {
      HapticFeedback.lightImpact();
    }

    final imagesToSend =
        _selectedImages.map((bytes) => base64Encode(bytes)).toList();

    final sessionId = ref.read(chatProvider).currentSessionId;
    final draftKey = sessionId ?? 'new_chat';
    await storage.deleteDraft(draftKey);

    // Clear the composer before sending: sending into a new chat creates a
    // session, and the session listener below saves whatever the composer
    // still holds as the "new_chat" draft, so the sent text came back in
    // every new chat.
    _debounceTimer?.cancel();
    _controller.clear();

    final editingMessage = ref.read(editingMessageProvider);

    if (editingMessage != null) {
      await ref.read(chatProvider.notifier).editMessage(
            editingMessage,
            text,
            attachments: _selectedFiles.isNotEmpty ? _selectedFiles : null,
          );
      ref.read(editingMessageProvider.notifier).clearEditingMessage();
    } else {
      ref.read(chatProvider.notifier).sendMessage(
            text,
            images: imagesToSend.isNotEmpty ? imagesToSend : null,
            attachments: _selectedFiles.isNotEmpty ? _selectedFiles : null,
          );
    }

    setState(() {
      _selectedImages.clear();
      _selectedFiles.clear();
      _preEnhanceText = null;
      _enhanceState = PromptEnhanceState.idle;
      _writingStyle = ChatWritingStyle.normal;
    });
  }

  Future<bool> _selectedModelSupportsVision(String selectedModel) async {
    final local = ref.read(modelManagerProvider).models[selectedModel];
    if (local != null) return local.manifest?.supportsVision == true;

    final remote = RemoteProviderConfig.decodeSelection(selectedModel);
    if (remote == null) return false;
    final config =
        await ref.read(remoteProviderRegistryProvider).find(remote.providerId);
    if (config != null &&
        NvidiaNimCatalog.isHosted(Uri.tryParse(config.baseUrl))) {
      return remote.modelId == NvidiaNimCatalog.auto ||
          NvidiaNimCatalog.visionModels.contains(remote.modelId);
    }
    return config?.supportsVision == true && config?.modelId == remote.modelId;
  }

  PromptEnhanceState _enhanceState = PromptEnhanceState.idle;
  String? _preEnhanceText;
  bool get _isEnhancing => _enhanceState == PromptEnhanceState.enhancing;

  void _showTemplates() {
    final storage = ref.read(storageServiceProvider);
    if (storage.getSetting(
      AppConstants.hapticFeedbackKey,
      defaultValue: false,
    )) {
      HapticFeedback.selectionClick();
    }

    showGlassSheet(
      context: context,
      isScrollControlled: true,
      builder: (context) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom,
        ),
        child: TemplatesSheet(
          onSelect: (content) {
            Navigator.pop(context);
            if (content.isNotEmpty) {
              setState(() {
                if (_controller.text.isEmpty) {
                  _controller.text = content;
                } else {
                  _controller.text = '${_controller.text}\n$content';
                }
                _controller.selection = TextSelection.fromPosition(
                  TextPosition(offset: _controller.text.length),
                );
              });
              _focusNode.requestFocus();
            }
          },
        ),
      ),
    );
  }

  Future<void> _enhancePrompt() async {
    if (_isEnhancing || _controller.text.trim().isEmpty) return;

    final storage = ref.read(storageServiceProvider);
    if (storage.getSetting(
      AppConstants.hapticFeedbackKey,
      defaultValue: true,
    )) {
      HapticFeedback.lightImpact();
    }

    _preEnhanceText ??= _controller.text;
    setState(() => _enhanceState = PromptEnhanceState.enhancing);

    try {
      final activeChatModel = ref.read(chatProvider).selectedModel;
      final enhanced = await ref
          .read(promptEnhancerProvider.notifier)
          .enhancePrompt(_controller.text, fallbackModelId: activeChatModel);

      if (mounted) {
        setState(() {
          _controller.text = enhanced;
          _controller.selection = TextSelection.fromPosition(
            TextPosition(offset: enhanced.length),
          );
          _enhanceState = PromptEnhanceState.reviewing;
        });

        if (storage.getSetting(
          AppConstants.hapticFeedbackKey,
          defaultValue: true,
        )) {
          HapticFeedback.mediumImpact();
        }
      }
    } catch (_) {
      if (mounted) {
        setState(() => _enhanceState = PromptEnhanceState.idle);

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(context).chatInputEnhancementFailed,
            ),
            duration: const Duration(seconds: 3),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    }
  }

  void _acceptEnhance() {
    if (!mounted) return;
    setState(() {
      _preEnhanceText = null;
      _enhanceState = PromptEnhanceState.idle;
    });
  }

  void _rejectEnhance() {
    if (!mounted) return;
    final original = _preEnhanceText;
    setState(() {
      if (original != null) {
        _controller.text = original;
        _controller.selection = TextSelection.fromPosition(
          TextPosition(offset: original.length),
        );
      }
      _preEnhanceText = null;
      _enhanceState = PromptEnhanceState.idle;
    });
  }

  Future<void> _toggleWebSearch() async {
    final notifier = ref.read(chatProvider.notifier);
    if (ref.read(chatProvider).useWebSearch) {
      notifier.toggleWebSearch();
      return;
    }
    // Turn on straight away when an active search is chosen and usable;
    // otherwise show the glass picker so the person can choose or set one up.
    var ready = false;
    try {
      final view = await ref.read(webSearchViewProvider.future);
      ready = view.plan.blockedReason == null && view.activeId != null;
    } catch (_) {
      ready = false;
    }
    if (!mounted) return;
    if (!ready) {
      final confirmed = await showWebSearchPickerSheet(context);
      if (!mounted || !confirmed) return;
    }
    if (!ref.read(chatProvider).useWebSearch) notifier.toggleWebSearch();
  }

  String? _activeSearchName() {
    final view = ref.read(webSearchViewProvider).asData?.value;
    final id = view?.activeId;
    return id == null ? null : providerDisplayName(id, view);
  }

  Future<void> _chooseWebSearch() async {
    final confirmed = await showWebSearchPickerSheet(context);
    if (!mounted || !confirmed) return;
    if (!ref.read(chatProvider).useWebSearch) {
      ref.read(chatProvider.notifier).toggleWebSearch();
    }
  }

  /// Connects an MCP server from chat. On success the field is cleared when
  /// it held the server URL, and Tools is turned on so the model can use the
  /// new tools in this chat (each call still asks for approval).
  Future<void> _connectMcpServer({String? initialUrl}) async {
    final connected = await showConnectMcpServerSheet(
      context,
      initialUrl: initialUrl,
    );
    if (!mounted || !connected) return;
    if (initialUrl != null && _controller.text.trim() == initialUrl) {
      _controller.clear();
    }
    if (!ref.read(chatProvider).useTools) {
      ref.read(chatProvider.notifier).toggleTools();
    }
  }

  Future<void> _pickWritingStyle() async {
    final style = await showGlassSheet<ChatWritingStyle>(
      context: context,
      builder: (sheetContext) => SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final choice in ChatWritingStyle.values)
              ListTile(
                title: Text(choice.label),
                trailing:
                    _writingStyle == choice ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(sheetContext, choice),
              ),
          ],
        ),
      ),
    );
    if (!mounted || style == null) return;
    setState(() => _writingStyle = style);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Next message style: ${style.label}')),
    );
  }

  void _preparePhotoSearch() {
    final current = _controller.text.trim();
    final text = 'Show me photos of $current';
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    if (!ref.read(chatProvider).useWebSearch) {
      ref.read(chatProvider.notifier).toggleWebSearch();
    }
    _focusNode.requestFocus();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Send a photo query. Searches Wikimedia Commons.'),
      ),
    );
  }

  Future<void> _openImageStudioForChat() async {
    final chat = ref.read(chatProvider);
    final result = await context.push<ChatImageStudioResult>(
      '/image-studio',
      extra: ChatImageStudioRequest(_controller.text.trim()),
    );
    if (!mounted || result == null) return;
    try {
      final file = File(result.filePath);
      if (await file.length() > 4 * 1024 * 1024) {
        throw StateError('Image is too large to save into chat (4 MB max).');
      }
      final encoded = base64Encode(await file.readAsBytes());
      if (!mounted) return;
      final saved = await ref.read(chatProvider.notifier).saveLocalImageToChat(
            prompt: result.prompt,
            imageBase64: encoded,
            expectedSessionId: chat.currentSessionId,
            expectedMessages: chat.messages,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            saved
                ? 'Image added to chat.'
                : 'Chat changed. Your image is still saved in Image Studio.',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not add the image: $error')),
      );
    }
  }

  Future<void> _showGoogleSearch() async {
    final query = await showGlassDialog<String>(
      context: context,
      builder: (dialogContext) {
        var typed = _controller.text.trim();
        return GlassDialog(
          title: 'Google Search in browser',
          content: TextFormField(
            initialValue: typed,
            maxLength: 160,
            decoration: const InputDecoration(labelText: 'Search query'),
            textInputAction: TextInputAction.search,
            onChanged: (value) => typed = value,
            onFieldSubmitted: (value) => Navigator.pop(dialogContext, value),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, typed),
              child: const Text('Open Google'),
            ),
          ],
        );
      },
    );
    if (!mounted || query == null || query.trim().isEmpty) return;
    if (query.length > 160) {
      _attachmentStatus('Enter a Google search query of at most 160 characters.');
      return;
    }
    try {
      await ref.read(externalNavigationServiceProvider).openHttpUrl(
        ChatAttachmentLimits.googleSearch(query),
        trigger: 'manual_google_search',
      );
    } catch (error) {
      _attachmentStatus(error.toString());
    }
  }

  Future<void> _showPlusSheet({
    required bool supportsImageInput,
    required bool isGenerating,
    required bool hasEnhancer,
  }) async {
    final chat = ref.read(chatProvider);
    final result = await showComposerPlusSheet(
      context: context,
      supportsImageInput: supportsImageInput,
      isGenerating: isGenerating,
      hasEnhancer: hasEnhancer,
      isEnhancing: _isEnhancing,
      useWebSearch: chat.useWebSearch,
      useTools: chat.useTools,
      webSearchProvider: _activeSearchName(),
      personas: ref.read(storageServiceProvider).getPersonas(),
      activePersonaId: chat.activePersonaId,
    );
    if (!mounted || result == null) return;
    switch (result) {
      case PlusSheetPersona(:final persona):
        ref.read(chatProvider.notifier).setPersona(persona);
      case PlusSheetAction(:final action):
        switch (action) {
          case PlusAction.image:
            await _pickImage();
          case PlusAction.file:
            await _pickFile();
          case PlusAction.findPhotos:
            _preparePhotoSearch();
          case PlusAction.generateImage:
            await _openImageStudioForChat();
          case PlusAction.writingStyle:
            await _pickWritingStyle();
          case PlusAction.template:
            _showTemplates();
          case PlusAction.enhance:
            await _enhancePrompt();
          case PlusAction.webSearch:
            await _toggleWebSearch();
          case PlusAction.chooseWebSearch:
            await _chooseWebSearch();
          case PlusAction.googleSearch:
            await _showGoogleSearch();
          case PlusAction.tools:
            ref.read(chatProvider.notifier).toggleTools();
          case PlusAction.connectMcp:
            await _connectMcpServer();
          case PlusAction.quickDecision:
            await showQuickDecisionSheet(context);
          case PlusAction.managePersonas:
            context.push('/settings/personas');
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Keeps the web search state loaded so the plus sheet can name the
    // active search provider without waiting.
    ref.listen(webSearchViewProvider, (_, __) {});
    // Listen for draft messages (e.g. from suggestion chips)
    ref.listen<String?>(draftMessageProvider, (previous, next) {
      if (next != null && next.isNotEmpty) {
        _controller.text = next;
        _controller.selection = TextSelection.fromPosition(
          TextPosition(offset: next.length),
        );
        _focusNode.requestFocus();
        ref.read(draftMessageProvider.notifier).update((state) => null);
      }
    });

    ref.listen<ChatMessage?>(editingMessageProvider, (previous, next) {
      if (next != null) {
        _controller.text = next.content;
        _controller.selection = TextSelection.fromPosition(
          TextPosition(offset: next.content.length),
        );
        setState(() {
          _selectedFiles
            ..clear()
            ..addAll(next.attachments ?? []);
        });
        _focusNode.requestFocus();
      }
    });

    // Listen for session changes to save/load drafts
    ref.listen<ChatState>(chatProvider, (prev, next) {
      if (prev?.currentSessionId != next.currentSessionId) {
        final storage = ref.read(storageServiceProvider);
        final prevKey = prev?.currentSessionId ?? 'new_chat';
        storage.saveDraft(prevKey, _controller.text);
        final nextKey = next.currentSessionId ?? 'new_chat';
        final newDraft = storage.getDraft(nextKey);
        _controller.text = newDraft ?? '';
      }
    });

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isGenerating = ref.watch(chatProvider.select((s) => s.isGenerating));
    final selectedModelId = ref.watch(
      chatProvider.select((state) => state.selectedModel),
    );
    final supportsImageInput =
        ref.watch(unifiedModelsProvider).asData?.value.any(
                  (model) =>
                      model.id == selectedModelId && model.supportsVision,
                ) ==
            true;
    final editingMessage = ref.watch(editingMessageProvider);
    ref.listen<bool>(sttProvider.select((s) => s.isListening), (prev, next) {
      _duneTimer?.cancel();
      if (next) {
        if (!_duneVisible) setState(() => _duneVisible = true);
      } else {
        _duneTimer = Timer(const Duration(milliseconds: 1300), () {
          if (mounted) setState(() => _duneVisible = false);
        });
      }
    });

    final sttState = ref.watch(sttProvider);
    final isListening = sttState.isListening;
    final mediaQuery = MediaQuery.of(context);
    final compactComposer = mediaQuery.size.width < 420 ||
        mediaQuery.size.height < 700 ||
        mediaQuery.textScaler.scale(16) > 19.2;
    final enhancerConfigured =
        ref.watch(promptEnhancerProvider).selectedModelId != null;

    return Container(
      color: Colors.transparent,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // Skills suggestions panel
              if (_suggestions.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8.0),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: SizedBox(
                      height: 52,
                      child: ListView.builder(
                        scrollDirection: Axis.horizontal,
                        itemCount: _suggestions.length,
                        itemBuilder: (context, idx) {
                          final skill = _suggestions[idx];
                          return Card(
                            margin: const EdgeInsets.only(right: 8.0),
                            elevation: 0,
                            color: colorScheme.surfaceContainerHigh,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16),
                              side: BorderSide(
                                color: colorScheme.outlineVariant.withValues(
                                  alpha: 0.2,
                                ),
                              ),
                            ),
                            child: InkWell(
                              onTap: () {
                                HapticFeedback.selectionClick();
                                _applySuggestion(skill);
                              },
                              borderRadius: BorderRadius.circular(16),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16.0,
                                  vertical: 8.0,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    AppIcon(
                                      AppIcons.extensionRounded,
                                      size: 18,
                                      color: colorScheme.primary,
                                    ),
                                    const SizedBox(width: 8),
                                    Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Text(
                                          skill.title,
                                          style: theme.textTheme.labelMedium
                                              ?.copyWith(
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        Text(
                                          '/${skill.id}',
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                            color: colorScheme.primary,
                                            fontFamily: 'monospace',
                                            fontSize: 9,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              CallbackShortcuts(
                bindings: {
                  const SingleActivator(
                    LogicalKeyboardKey.enter,
                    control: true,
                  ): _send,
                  const SingleActivator(LogicalKeyboardKey.enter, meta: true):
                      _send,
                },
                child: LiquidGlassComposerShell(
                  composerKey: widget.composerKey,
                  enhanceButtonKey: widget.enhanceButtonKey,
                  focusNode: _focusNode,
                  showEnhanceButton: false,
                  enhanceState: _enhanceState,
                  canEnhance: !isGenerating,
                  onEnhanceTap: isListening ? null : _enhancePrompt,
                  onAcceptEnhance: _acceptEnhance,
                  onRejectEnhance: _rejectEnhance,
                  topBanner: (editingMessage != null ||
                          _selectedImages.isNotEmpty ||
                          _selectedFiles.isNotEmpty)
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // Editing banner — neutral Liquid Glass bar above input
                            if (editingMessage != null)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 7,
                                  ),
                                  decoration: BoxDecoration(
                                    color: colorScheme.onSurface.withValues(
                                      alpha: 0.08,
                                    ),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                      color: colorScheme.outlineVariant
                                          .withValues(alpha: 0.35),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      AppIcon(
                                        AppIcons.editRounded,
                                        size: 14,
                                        color: colorScheme.onSurface,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          AppLocalizations.of(
                                            context,
                                          ).chatInputEditingMessage,
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                            color: colorScheme.onSurface,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      SizedBox(
                                        width: 28,
                                        height: 28,
                                        child: IconButton(
                                          onPressed: () {
                                            ref
                                                .read(
                                                  editingMessageProvider
                                                      .notifier,
                                                )
                                                .clearEditingMessage();
                                            _controller.clear();
                                            setState(() {
                                              _selectedFiles.clear();
                                            });
                                          },
                                          icon: AppIcon(
                                            AppIcons.closeRounded,
                                            size: 16,
                                            color: colorScheme.onSurface,
                                          ),
                                          padding: EdgeInsets.zero,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            // Attachment tray: image thumbnails and file
                            // cards above the text field.
                            if (_selectedImages.isNotEmpty ||
                                _selectedFiles.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: SizedBox(
                                  height: 64,
                                  child: ListView(
                                    scrollDirection: Axis.horizontal,
                                    children: [
                                      for (final (i, bytes)
                                          in _selectedImages.indexed)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            right: 8,
                                          ),
                                          child: AttachmentImageTile(
                                            bytes: bytes,
                                            onTap: () =>
                                                showAttachmentImageViewer(
                                              context,
                                              bytes,
                                            ),
                                            onRemove: () => setState(
                                              () => _selectedImages.removeAt(i),
                                            ),
                                          ),
                                        ),
                                      for (final (i, attachment)
                                          in _selectedFiles.indexed)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            right: 8,
                                          ),
                                          child: Semantics(
                                            label: AppLocalizations.of(context)
                                                .chatInputAttachedFile(
                                              attachment.name,
                                            ),
                                            child: AttachmentFileTile(
                                              name: attachment.name,
                                              sizeBytes: attachment.sizeBytes,
                                              onTap: () =>
                                                  showAttachmentTextViewer(
                                                context,
                                                title: attachment.name,
                                                content: attachment.content,
                                              ),
                                              onRemove: () => setState(
                                                () =>
                                                    _selectedFiles.removeAt(i),
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        )
                      : null,
                  // Direct input area with textfield and toolbar
                  inputChild: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // A pasted MCP server URL offers a one-tap connect
                      // instead of being sent as a message.
                      ValueListenableBuilder<TextEditingValue>(
                        valueListenable: _controller,
                        builder: (context, value, _) {
                          if (!looksLikeMcpServerUrl(value.text)) {
                            return const SizedBox.shrink();
                          }
                          return Align(
                            alignment: Alignment.centerLeft,
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                              child: ActionChip(
                                avatar: const AppIcon(
                                  AppIcons.hubOutlined,
                                  size: 16,
                                ),
                                label: const Text('Connect as MCP server'),
                                onPressed: () => _connectMcpServer(
                                  initialUrl: value.text.trim(),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 280),
                        switchInCurve: Curves.easeOutCubic,
                        switchOutCurve: Curves.easeInCubic,
                        layoutBuilder: (current, previous) => Stack(
                          alignment: Alignment.topLeft,
                          children: [...previous, if (current != null) current],
                        ),
                        child: isListening || _duneVisible
                            ? DictationDune(
                                key: const ValueKey('dune'),
                                text: _dictated,
                                level: _dictationLevel,
                                listening: isListening,
                              )
                            : KeyedSubtree(
                                key: const ValueKey('field'),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                  ),
                                  child: TextField(
                                    key: const ValueKey('textfield'),
                                    controller: _controller,
                                    focusNode: _focusNode,
                                    enabled: !isGenerating && !_isEnhancing,
                                    onTap: () {
                                      final text = _controller.text;
                                      final offset =
                                          _controller.selection.baseOffset;
                                      if (offset >= 0) {
                                        final skills = ref
                                            .read(storageServiceProvider)
                                            .getSkills();
                                        for (final skill in skills) {
                                          final token = '/${skill.id}';
                                          int start = 0;
                                          while ((start = text.indexOf(
                                                token,
                                                start,
                                              )) !=
                                              -1) {
                                            final end = start + token.length;
                                            if (offset >= start &&
                                                offset <= end) {
                                              HapticFeedback.lightImpact();
                                              context.push(
                                                '/settings/skills/details/${skill.id}',
                                              );
                                              return;
                                            }
                                            start = end;
                                          }
                                        }
                                      }
                                    },
                                    textCapitalization:
                                        TextCapitalization.sentences,
                                    keyboardType: TextInputType.multiline,
                                    maxLines: compactComposer ? 3 : 6,
                                    minLines: 1,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      height: 1.5,
                                      fontSize: 16,
                                    ),
                                    decoration: InputDecoration(
                                      hintText: _isEnhancing
                                          ? AppLocalizations.of(
                                              context,
                                            ).chatInputHintEnhancing
                                          : AppLocalizations.of(
                                              context,
                                            ).chatInputHintMessage,
                                      hintStyle: TextStyle(
                                        color: _isEnhancing
                                            ? colorScheme.primary
                                            : colorScheme.onSurfaceVariant
                                                .withValues(alpha: 0.5),
                                        fontStyle: _isEnhancing
                                            ? FontStyle.italic
                                            : null,
                                      ),
                                      border: InputBorder.none,
                                      enabledBorder: InputBorder.none,
                                      focusedBorder: InputBorder.none,
                                      disabledBorder: InputBorder.none,
                                      errorBorder: InputBorder.none,
                                      focusedErrorBorder: InputBorder.none,
                                      filled: false,
                                      isDense: true,
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                        vertical: 8,
                                        horizontal: 6,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                      ),
                    ],
                  ),
                  leadingActions: [
                    // Left action buttons - Hidden during voice dictation to save space and focus user
                    if (!isListening) ...[
                      // Plus: attachments, prompt tools, web
                      // search and the persona picker.
                      _InputActionButton(
                        icon: AppIcons.add,
                        tooltip: AppLocalizations.of(
                          context,
                        ).chatInputMoreActions,
                        onTap: () => _showPlusSheet(
                          supportsImageInput: supportsImageInput,
                          isGenerating: isGenerating,
                          hasEnhancer: enhancerConfigured,
                        ),
                        isDisabled: isGenerating,
                        colorScheme: colorScheme,
                      ),
                      const SizedBox(width: 1),
                    ],
                    // 5. Voice Input Button (Always visible)
                    _InputActionButton(
                      icon: isListening ? AppIcons.micOff : AppIcons.mic,
                      tooltip: isListening
                          ? AppLocalizations.of(context).chatInputListening
                          : AppLocalizations.of(context).chatInputVoiceInput,
                      onTap: () {
                        final notifier = ref.read(sttProvider.notifier);
                        if (isListening) {
                          notifier.stopListening();
                        } else {
                          final originalText = _controller.text;
                          final selection = _controller.selection;

                          // Split original text into prefix and suffix at the cursor position
                          final prefix = selection.baseOffset >= 0
                              ? originalText.substring(0, selection.baseOffset)
                              : originalText;
                          final suffix = selection.baseOffset >= 0
                              ? originalText.substring(selection.baseOffset)
                              : '';

                          // Automatically add a space if the prefix does not already end with one
                          final spacing =
                              (prefix.isNotEmpty && !prefix.endsWith(' '))
                                  ? ' '
                                  : '';

                          setState(() => _dictated = '');
                          _dictationLevel.value = 0;
                          notifier.startListening((words) {
                            if (mounted) {
                              setState(() => _dictated = words);
                            }
                            if (words.isNotEmpty) {
                              _controller.text = '$prefix$spacing$words$suffix';

                              // Set the selection cursor directly at the end of the newly spoken segment
                              final newCursorPosition =
                                  prefix.length + spacing.length + words.length;
                              _controller.selection =
                                  TextSelection.fromPosition(
                                TextPosition(offset: newCursorPosition),
                              );
                            }
                          }).then((_) {
                            _levelSub?.cancel();
                            _levelSub = ref
                                .read(sttProvider)
                                .amplitudeStream
                                ?.listen((amp) {
                              _dictationLevel.value =
                                  (amp.current / 100).clamp(0.0, 1.0);
                            });
                          });
                        }
                      },
                      isDisabled: isGenerating,
                      colorScheme: colorScheme,
                      iconColor: isListening ? colorScheme.error : null,
                    ),
                    if (!isListening) const ChatReasoningChip(),
                    if (!isListening)
                      Consumer(
                        builder: (context, ref, child) {
                          final useWebSearch = ref.watch(
                            chatProvider.select((s) => s.useWebSearch),
                          );
                          if (!useWebSearch && compactComposer) {
                            return const SizedBox.shrink();
                          }
                          final activeBlue = theme.brightness == Brightness.dark
                              ? const Color(0xFF60A5FA)
                              : const Color(0xFF2563EB);
                          return Padding(
                            padding: const EdgeInsets.only(left: 1),
                            child: DecoratedBox(
                              decoration: useWebSearch
                                  ? BoxDecoration(
                                      color: activeBlue.withValues(alpha: 0.14),
                                      shape: BoxShape.circle,
                                    )
                                  : const BoxDecoration(),
                              child: _InputActionButton(
                                icon: AppIcons.globe,
                                tooltip: useWebSearch
                                    ? AppLocalizations.of(
                                        context,
                                      ).chatInputWebSearchEnabled
                                    : AppLocalizations.of(
                                        context,
                                      ).chatInputWebSearchDisabled,
                                onTap: _toggleWebSearch,
                                isDisabled: isGenerating,
                                colorScheme: colorScheme,
                                iconColor: useWebSearch ? activeBlue : null,
                              ),
                            ),
                          );
                        },
                      ),
                  ],
                  trailingAction: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Character counter
                      ValueListenableBuilder<TextEditingValue>(
                        valueListenable: _controller,
                        builder: (context, value, child) {
                          final charCount = value.text.length;
                          if (charCount == 0) {
                            return const SizedBox.shrink();
                          }
                          return Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ExcludeSemantics(
                              child: Text(
                                '$charCount',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant
                                      .withValues(alpha: 0.5),
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                  fontSize: 10,
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                      // 7. Beautiful Send Button (Circular button matching mockup)
                      ValueListenableBuilder<TextEditingValue>(
                        valueListenable: _controller,
                        builder: (context, value, child) {
                          final canSend = (value.text.trim().isNotEmpty ||
                                  _selectedImages.isNotEmpty ||
                                  _selectedFiles.isNotEmpty) &&
                              !isGenerating;

                          return AnimatedContainer(
                            duration: const Duration(milliseconds: 200),
                            curve: Curves.easeOutCubic,
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              color: isGenerating
                                  ? colorScheme.errorContainer
                                  : colorScheme.onSurface,
                              shape: BoxShape.circle,
                            ),
                            child: IconButton(
                              onPressed: isGenerating
                                  ? () => ref
                                      .read(chatProvider.notifier)
                                      .cancelGeneration()
                                  : canSend
                                      ? _send
                                      : () {
                                          HapticFeedback.selectionClick();
                                          context.push('/voice');
                                        },
                              icon: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 200),
                                transitionBuilder: (child, animation) =>
                                    ScaleTransition(
                                  scale: animation,
                                  child: child,
                                ),
                                child: isGenerating
                                    ? AppIcon(
                                        AppIcons.stop,
                                        key: const ValueKey('stop_icon'),
                                        color: colorScheme.onErrorContainer,
                                        size: 20,
                                        playOnAppear: true,
                                      )
                                    : canSend
                                        ? AppIcon(
                                            AppIcons.send,
                                            key: const ValueKey('send_icon'),
                                            color: colorScheme.surface,
                                            size: 20,
                                            playOnAppear: true,
                                          )
                                        : Icon(
                                            Icons.graphic_eq_rounded,
                                            key: const ValueKey('voice_icon'),
                                            color: colorScheme.surface,
                                            size: 20,
                                          ),
                              ),
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                minWidth: 48,
                                minHeight: 48,
                              ),
                              tooltip: isGenerating
                                  ? AppLocalizations.of(
                                      context,
                                    ).chatInputStopGenerating
                                  : AppLocalizations.of(
                                      context,
                                    ).chatInputSendShortcut,
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                  footerNote: Semantics(
                    button: true,
                    label: AppLocalizations.of(
                      context,
                    ).chatInputAiLimitationsLabel,
                    excludeSemantics: true,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () {
                        showGlassDialog(
                          context: context,
                          builder: (context) => GlassDialog.alert(
                            title: Text(
                              AppLocalizations.of(
                                context,
                              ).chatInputAiLimitationsTitle,
                            ),
                            content: Text(
                              AppLocalizations.of(
                                context,
                              ).chatInputAiLimitationsBody,
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(context),
                                child: Text(
                                  AppLocalizations.of(context).chatInputGotIt,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 40),
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: Text(
                              AppLocalizations.of(
                                context,
                              ).chatInputAiDisclaimer,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                      ),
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
}

class _InputActionButton extends StatefulWidget {
  /// The icon (see `AppIcons`). Plays its motion when tapped.
  final AppIconSpec icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool isDisabled;
  final ColorScheme colorScheme;
  final Color? iconColor;

  const _InputActionButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    required this.isDisabled,
    required this.colorScheme,
    this.iconColor,
  });

  @override
  State<_InputActionButton> createState() => _InputActionButtonState();
}

class _InputActionButtonState extends State<_InputActionButton> {
  final _pulsoController = PulsoIconController();

  @override
  Widget build(BuildContext context) {
    final colorScheme = widget.colorScheme;
    final color = widget.iconColor ??
        colorScheme.onSurfaceVariant.withValues(
          alpha: widget.isDisabled ? 0.35 : 0.8,
        );
    return Semantics(
      label: widget.tooltip,
      button: true,
      enabled: !widget.isDisabled,
      child: Tooltip(
        message: widget.tooltip,
        child: Material(
          color: Colors.transparent,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.isDisabled
                ? null
                : () {
                    _pulsoController.play();
                    widget.onTap();
                  },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              child: AppIcon(
                widget.icon,
                size: 20,
                color: color,
                pulsoController: _pulsoController,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SkillHighlightController extends TextEditingController {
  final List<String> Function() getSkillIds;

  SkillHighlightController({required this.getSkillIds, super.text});

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final textVal = text;
    final skillIds = getSkillIds();
    if (skillIds.isEmpty || textVal.isEmpty) {
      return TextSpan(text: textVal, style: style);
    }

    final children = <TextSpan>[];
    final colorScheme = Theme.of(context).colorScheme;
    final highlightStyle = (style ?? const TextStyle()).copyWith(
      color: colorScheme.primary,
      fontWeight: FontWeight.bold,
    );

    final escapedIds = skillIds.map(RegExp.escape).join('|');
    final pattern = RegExp(r'\/(' + escapedIds + r')\b');

    textVal.splitMapJoin(
      pattern,
      onMatch: (Match match) {
        final matchedText = match[0]!;
        children.add(TextSpan(text: matchedText, style: highlightStyle));
        return '';
      },
      onNonMatch: (String nonMatch) {
        children.add(TextSpan(text: nonMatch, style: style));
        return '';
      },
    );

    return TextSpan(children: children, style: style);
  }
}

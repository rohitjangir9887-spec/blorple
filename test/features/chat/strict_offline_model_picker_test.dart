import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:pocketllm_lite/core/constants/app_constants.dart';
import 'package:pocketllm_lite/core/providers.dart';
import 'package:pocketllm_lite/features/chat/presentation/providers/models_provider.dart';
import 'package:pocketllm_lite/features/chat/presentation/widgets/model_picker_chip.dart';
import 'package:pocketllm_lite/l10n/app_localizations.dart';
import 'package:pocketllm_lite/providers/model_manager_provider.dart';
import 'package:pocketllm_lite/services/chatgpt_auth_service.dart';
import 'package:pocketllm_lite/services/network_policy_service.dart';
import 'package:pocketllm_lite/services/remote_provider_registry.dart';
import 'package:pocketllm_lite/services/storage_service.dart';

class _StubModelManagerNotifier extends ModelManagerNotifier {
  @override
  ModelManagerState build() => const ModelManagerState(models: {});
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('applyStrictOfflineAvailability', () {
    test('marks only leavesDevice models as strict_offline when enabled', () {
      final local = UnifiedModel(
        id: 'local-1',
        name: 'Qwen3 0.6B',
        isLocal: true,
        size: 400 * 1024 * 1024,
        backend: 'local',
        leavesDevice: false,
      );
      final loopbackOllama = UnifiedModel(
        id: 'llama3.2',
        name: 'llama3.2',
        isLocal: false,
        size: 1024,
        backend: 'ollama',
        providerLabel: 'Ollama (this device)',
        leavesDevice: false,
      );
      final remoteServer = UnifiedModel(
        id: 'remote::srv::gpt-4o',
        name: 'Cloud · gpt-4o',
        isLocal: false,
        size: 0,
        backend: 'remote',
        leavesDevice: true,
      );

      final offline = applyStrictOfflineAvailability(
        [local, loopbackOllama, remoteServer],
        strictOffline: true,
      );
      expect(offline[0].availabilityState, 'ready');
      expect(offline[1].availabilityState, 'ready');
      expect(offline[2].availabilityState, 'strict_offline');

      final online = applyStrictOfflineAvailability(
        [local, loopbackOllama, remoteServer],
        strictOffline: false,
      );
      expect(online.every((m) => m.availabilityState == 'ready'), isTrue);
    });
  });

  group('unifiedModelsProvider strict offline discovery', () {
    late Directory tempDir;
    late StorageService storage;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('pllm_strict_offline_');
      storage = StorageService();
      await storage.init(testPath: tempDir.path);
      NetworkPolicyService().init(storage);
      await storage.saveSetting(AppConstants.strictOfflineModeKey, true);
    });

    tearDown(() async {
      await storage.saveSetting(AppConstants.strictOfflineModeKey, false);
      await Hive.close();
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    });

    test('marks a configured cloud provider strict_offline', () async {
      const remoteConfig = RemoteProviderConfig(
        id: 'openai-1',
        name: 'OpenAI',
        baseUrl: 'https://api.openai.com/v1',
        modelId: 'gpt-4o-mini',
      );
      FlutterSecureStorage.setMockInitialValues({
        'remote_provider_configs_v1': jsonEncode([remoteConfig.toJson()]),
      });

      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          modelManagerProvider.overrideWith(_StubModelManagerNotifier.new),
          chatGptAccountProvider.overrideWith(
            (ref) async => const ChatGptAccountState(),
          ),
          modelDiscoveryTimeoutProvider.overrideWithValue(
            const Duration(seconds: 2),
          ),
          remoteProviderRegistryProvider.overrideWithValue(
            const RemoteProviderRegistry(),
          ),
        ],
      );
      addTearDown(container.dispose);

      await container.read(chatGptAccountProvider.future);
      final models = await container.read(unifiedModelsProvider.future);
      final remoteModel =
          models.firstWhere((m) => m.id == remoteConfig.selectionId);
      expect(remoteModel.leavesDevice, isTrue);
      expect(remoteModel.availabilityState, 'strict_offline');
    });
  });

  group('ModelPickerChip strict offline UI', () {
    testWidgets(
        'strict-offline remote model is dimmed, shows Offline mode, and is not selected on tap while local model stays selectable',
        (tester) async {
      String? picked;
      final models = [
        UnifiedModel(
          id: 'local-qwen',
          name: 'Qwen3 0.6B',
          isLocal: true,
          size: 400 * 1024 * 1024,
          backend: 'local',
          leavesDevice: false,
        ),
        UnifiedModel(
          id: 'loopback-ollama',
          name: 'Ollama Local',
          isLocal: false,
          size: 800 * 1024 * 1024,
          backend: 'ollama',
          providerLabel: 'Ollama (this device)',
          leavesDevice: false,
        ),
        UnifiedModel(
          id: 'remote-cloud',
          name: 'Remote Cloud Model',
          isLocal: false,
          size: 0,
          backend: 'remote',
          providerLabel: 'Cloud Server',
          leavesDevice: true,
          availabilityState: 'strict_offline',
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Center(
              child: ModelPickerChip(
                models: models,
                selectedId: 'local-qwen',
                activeLoadedId: 'local-qwen',
                onSelected: (id) => picked = id,
                onGetModels: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('Qwen3 0.6B').first);
      await tester.pumpAndSettle();

      expect(find.text('Offline mode'), findsOneWidget);
      final dimmedOpacity = tester.widget<Opacity>(
        find
            .ancestor(
              of: find.text('Remote Cloud Model'),
              matching: find.byType(Opacity),
            )
            .first,
      );
      expect(dimmedOpacity.opacity, lessThan(1.0));

      // Tapping the strict-offline remote model must not select it and must
      // show the SnackBar explanation.
      await tester.ensureVisible(find.text('Remote Cloud Model'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remote Cloud Model'));
      await tester.pump();
      expect(picked, isNull);
      expect(
        find.text('Turn off Strict Offline to use this model.'),
        findsOneWidget,
      );

      // Local / loopback models in the same sheet remain selectable.
      await tester.tap(find.text('Ollama Local'));
      await tester.pumpAndSettle();
      expect(picked, 'loopback-ollama');
    });
  });
}

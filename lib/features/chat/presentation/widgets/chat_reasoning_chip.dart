import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../code/domain/code_models.dart';
import '../../../code/presentation/widgets/reasoning_level_sheet.dart';
import '../../../code/providers/code_providers.dart';
import '../../../code/services/agent_chat_inference_service.dart';
import '../../../../design_system/design_system.dart';
import '../../../../services/nim_response_mode.dart';
import '../../../../services/nvidia_nim_catalog.dart';
import '../../../../services/remote_provider_registry.dart';
import '../providers/chat_provider.dart';
import '../providers/nim_response_mode_provider.dart';

/// Reasoning pill in the chat composer. Shown when the selected chat model
/// is a coding agent model that reports reasoning levels; the choice is the
/// agent's default, shared with Settings › Providers.
class ChatReasoningChip extends ConsumerWidget {
  const ChatReasoningChip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(chatProvider.select((s) => s.selectedModel));
    if (RemoteProviderConfig.decodeSelection(selected)?.providerId ==
        NvidiaNimCatalog.providerId) {
      final mode = ref.watch(nimResponseModeProvider);
      return IconButton(
        tooltip: 'NVIDIA response mode: ${mode.label}',
        icon: const Icon(LucideIcons.brain, size: 17),
        constraints: const BoxConstraints.tightFor(width: 36, height: 36),
        padding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        onPressed: () async {
          final picked = await showGlassSheet<NimResponseMode>(
            context: context,
            builder: (sheetContext) => SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const ListTile(title: Text('NVIDIA response mode')),
                  for (final candidate in NimResponseMode.values)
                    ListTile(
                      title: Text(candidate.label),
                      subtitle: Text(candidate.detail),
                      trailing: candidate == mode
                          ? const Icon(Icons.check_rounded)
                          : null,
                      onTap: () => Navigator.pop(sheetContext, candidate),
                    ),
                ],
              ),
            ),
          );
          if (picked != null && context.mounted) {
            ref.read(nimResponseModeProvider.notifier).select(picked);
          }
        },
      );
    }
    final parsed = AgentChatInferenceService.parse(selected);
    if (parsed == null) return const SizedBox.shrink();
    final models =
        ref.watch(cachedAgentModelsProvider)[parsed.kind.wireId] ?? const [];
    final model = models.where((m) => m.id == parsed.modelId).firstOrNull;
    final defaults = ref.watch(agentDefaultsProvider)[parsed.kind.wireId];
    // Per-model levels (Claude) or the agent's session levels (OpenCode).
    final levels = (model?.reasoningLevels.isNotEmpty ?? false)
        ? model!.reasoningLevels
        : (defaults?.reasoningLevels ?? const <String>[]);
    if (levels.length < 2) return const SizedBox.shrink();
    final saved = defaults?.reasoningLevel;
    final current = (saved != null && levels.contains(saved))
        ? saved
        : (model?.defaultReasoning != null &&
                levels.contains(model!.defaultReasoning))
            ? model.defaultReasoning!
            : levels.first;

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Tooltip(
        message: 'Reasoning',
        child: Material(
          color: colors.onSurface.withValues(alpha: 0.08),
          shape: StadiumBorder(
            side: BorderSide(
              color: colors.outlineVariant.withValues(alpha: 0.3),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () async {
              final picked = await showReasoningLevelSheet(
                context,
                levels: levels,
                current: current,
              );
              if (picked == null) return;
              await ref.read(agentDefaultsProvider.notifier).updateDefaults(
                    parsed.kind,
                    (cur) => cur.copyWith(reasoningLevel: picked),
                  );
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(LucideIcons.brain, size: 14, color: colors.onSurface),
                  const SizedBox(width: 6),
                  Text(
                    formatReasoningLevel(current),
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colors.onSurface,
                    ),
                  ),
                  const SizedBox(width: 3),
                  Icon(
                    Icons.expand_more_rounded,
                    size: 15,
                    color: colors.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

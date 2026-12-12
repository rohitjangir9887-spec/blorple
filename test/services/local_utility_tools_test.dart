import 'package:flutter_test/flutter_test.dart';
import 'package:pocketllm_lite/services/local_utility_tools.dart';
import 'package:pocketllm_lite/services/nvidia_nim_catalog.dart';
import 'package:pocketllm_lite/services/tool_calling_service.dart';
import 'package:pocketllm_lite/services/tool_permission_store.dart';
import 'package:pocketllm_lite/services/turn_intent.dart';

void main() {
  test('date difference is signed and handles the leap day', () {
    expect(LocalUtilityTools.dateDifference('2024-02-28', '2024-03-01'), 2);
    expect(LocalUtilityTools.dateDifference('2024-03-01', '2024-02-28'), -2);
    expect(
      () => LocalUtilityTools.dateDifference('2025-02-29', '2025-03-01'),
      throwsFormatException,
    );
  });

  test('converts area and temperature; rejects unrelated units', () {
    expect(
        LocalUtilityTools.unitConvert(1, 'ha', 'acre'), closeTo(2.47105, 1e-5));
    expect(LocalUtilityTools.unitConvert(32, 'f', 'c'), 0);
    expect(() => LocalUtilityTools.unitConvert(1, 'kg', 'm'),
        throwsFormatException);
    expect(() => LocalUtilityTools.unitConvert(-1, 'k', 'c'),
        throwsFormatException);
  });

  test('supports Hindi words, formats JSON, and bounds inputs', () {
    expect(LocalUtilityTools.wordCount('नमस्ते, खेती अच्छी है! 2026'), 5);
    expect(LocalUtilityTools.formatJson('{"n":42}'), '{\n  "n": 42\n}');
    expect(
        () => LocalUtilityTools.formatJson('{broken}'), throwsFormatException);
    expect(
        () => LocalUtilityTools.formatJson(' ' * 4001), throwsFormatException);
    expect(LocalUtilityTools.percentageChange(40, 50), 25);
    expect(
        () => LocalUtilityTools.percentageChange(0, 5), throwsFormatException);
    expect(() => LocalUtilityTools.percentageChange(double.nan, 5),
        throwsFormatException);
  });

  test('new tools are registered as opt-out offline NIM utilities', () {
    final service = ToolCallingService();
    for (final id in LocalUtilityTools.ids) {
      final catalog =
          ToolCatalog.entries.singleWhere((entry) => entry.id == id);
      expect(catalog.networkBadge, ToolNetworkBadge.offline);
      expect(catalog.defaultPolicy, ToolExecutionPolicy.autoRun);
      expect(NvidiaNimCatalog.readOnlyTools, contains(id));
      final tool = service.getTool(id)!;
      expect(tool.requiresNetwork, isFalse);
      expect(tool.isExternalHandoff, isFalse);
    }
  });

  test('tool execution honors schema, policy and per-turn permissions',
      () async {
    final service = ToolCallingService();
    const call = ParsedToolCall(
      id: '1',
      name: 'word_count',
      arguments: {'text': 'खेत का पानी बचाओ'},
    );
    expect((await service.execute(call)).output, 'Word count: 4');
    expect(
      (await service.execute(call, allowedTools: const {'calculator'}))
          .blockedByPolicy,
      isTrue,
    );
    expect(
      (await service.execute(
        call,
        policyResolver: (_) => ToolExecutionPolicy.disabled,
      ))
          .blockedByPolicy,
      isTrue,
    );
    final bad = await service.execute(const ParsedToolCall(
      id: '2',
      name: 'word_count',
      arguments: {'text': 'words', 'unexpected': true},
    ));
    expect(bad.success, isFalse);
    expect(bad.error, contains('Unsupported argument'));
  });

  test('asks only for related tools in English and Hindi', () {
    const classifier = TurnIntentClassifier();
    expect(classifier.classify('Days between 2024-02-28 and 2024-03-01').tools,
        {'date_difference'});
    expect(
        classifier.classify('शब्द गिन दो: खेत में पानी').tools, {'word_count'});
    expect(classifier.classify('percentage increase from 110 to 120').tools,
        {'percentage_change'});
    expect(classifier.classify('convert 12 km to m').tools, {'unit_convert'});
    expect(classifier.classify('format this JSON: {"a": 42}').tools,
        {'json_format'});
    expect(classifier.classify('Hi').tools, isEmpty);
  });
}

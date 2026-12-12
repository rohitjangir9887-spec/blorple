import 'package:flutter_test/flutter_test.dart';
import 'package:pocketllm_lite/features/voice/offline_voice.dart';

Map<String, Object> voice(String name, String locale, Object network) => {
  'name': name,
  'locale': locale,
  'network_required': network,
};

void main() {
  test('prefers installed Hindi Kokoro and does not use a network voice', () {
    final voices = [
      voice('hi-in-cloud', 'hi-IN', '1'),
      voice('service-voice', 'hi-IN', '0'),
      voice('hf_beta', 'hi_IN', false),
      voice('VoxSherpa:hf_alpha', 'hi-IN', '0'),
    ];
    expect(
      selectOfflineVoice(voices, hindi: true)?['name'],
      'VoxSherpa:hf_alpha',
    );
    expect(
      selectOfflineVoice(voices.take(2).toList(), hindi: true)?['name'],
      'service-voice',
    );
    expect(selectOfflineVoice([voices.first], hindi: true), isNull);
    expect(
      selectOfflineVoice([
        {'name': 'guess', 'locale': 'hi-IN'},
      ], hindi: true),
      isNull,
    );
  });

  test('handles Hindi, Hinglish and offline English', () {
    expect(wantsHindiVoice('नमस्ते, आप कैसे हो?', '', 'en'), isTrue);
    expect(wantsHindiVoice('Namaste, aap kaise ho?', '', 'en'), isTrue);
    expect(wantsHindiVoice('Good morning!', 'नमस्ते', 'hi'), isFalse);
    expect(
      selectOfflineVoice([
        voice('en-us', 'en-US', '0'),
        voice('en-in', 'en-IN', '0'),
      ], hindi: false)?['name'],
      'en-in',
    );
  });

  test(
    'reads final text, not reasoning, tool payloads, links or fenced code',
    () {
      const content =
          '<think>private</think>\n'
          '<tool_result>{"data":3}</tool_result>\n'
          '## नमस्ते! [स्रोत](https://example.com) https://example.com/test\n'
          '```json\n{"hidden": true}\n```';
      expect(spokenAnswer(content), 'नमस्ते! स्रोत');
      expect(spokenAnswer('<analysis>unfinished'), isEmpty);
      expect(spokenAnswer('{"tool":"calculator"}'), isEmpty);
    },
  );
}

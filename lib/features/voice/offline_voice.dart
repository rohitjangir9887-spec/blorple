/// Android's TTS plugin exposes voice metadata as a platform map.
Map<String, String>? selectOfflineVoice(
  Object? entries, {
  required bool hindi,
}) {
  if (entries is! List) return null;
  final choices = <Map<String, String>>[];
  for (final entry in entries.whereType<Map>()) {
    final name = entry['name']?.toString().trim() ?? '';
    final locale = entry['locale']?.toString().trim() ?? '';
    final network = entry['network_required']?.toString().toLowerCase();
    final features = entry['features']?.toString().toLowerCase() ?? '';
    if (features.contains('notinstalled')) continue;
    if (name.isEmpty || (network != '0' && network != 'false')) continue;
    final normalized = locale.replaceAll('_', '-').toLowerCase();
    final language = normalized.split('-').first;
    if (language != (hindi ? 'hi' : 'en')) continue;
    choices.add({'name': name, 'locale': locale});
  }
  int rank(Map<String, String> voice) {
    final name = voice['name']!.toLowerCase();
    final locale = voice['locale']!.replaceAll('_', '-').toLowerCase();
    if (hindi) {
      for (final (index, alias) in [
        'hf_alpha',
        'hf_beta',
        'hm_omega',
      ].indexed) {
        if (name == alias ||
            name.endsWith(':$alias') ||
            name.endsWith('/$alias') ||
            name.endsWith('-$alias')) {
          return index;
        }
      }
      return locale == 'hi-in' ? 3 : 4;
    }
    return locale == 'en-in' ? 0 : (locale == 'en-us' ? 1 : 2);
  }

  choices.sort((left, right) => rank(left).compareTo(rank(right)));
  return choices.firstOrNull;
}

bool wantsHindiVoice(String answer, String transcript, String deviceLanguage) {
  final devanagari = RegExp(r'[\u0900-\u097f]');
  if (devanagari.hasMatch(answer)) return true;
  if (!RegExp(r'[A-Za-z]').hasMatch(answer)) {
    return devanagari.hasMatch(transcript) || deviceLanguage == 'hi';
  }
  // An English answer remains English. Common Hindi words written with Latin
  // letters often occur when users dictate Hinglish.
  return RegExp(
    r'\b(namaste|kaise|aapko|aapka|dhanyavaad|shukriya|chahiye|bataiye|kijiye|bahut)\b',
    caseSensitive: false,
  ).hasMatch(answer);
}

String spokenAnswer(String raw) {
  var result = raw;
  for (final tag in [
    'think',
    'thinking',
    'analysis',
    'tool_call',
    'tool_result',
  ]) {
    result = result.replaceAll(
      RegExp(
        '<$tag(?:\\s[^>]*)?>[\\s\\S]*?(?:</$tag>|\$)',
        caseSensitive: false,
      ),
      ' ',
    );
  }
  result = result
      .replaceAll(RegExp(r'```[\s\S]*?(?:```|$)'), ' ')
      .replaceAllMapped(RegExp(r'!?\[([^\]]*)\]\([^)]*\)'), (match) {
        return match.group(0)!.startsWith('!') ? ' ' : match.group(1)!;
      })
      .replaceAll(
        RegExp(r'(?:https?://|www\.)[^\s]+', caseSensitive: false),
        ' ',
      )
      .replaceAll(RegExp(r'^[ \t]*[>#*-]+[ \t]*', multiLine: true), '')
      .replaceAll(RegExp(r'[`*_]'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (result.startsWith('{') && result.endsWith('}')) return '';
  return result;
}

class VoiceSetupException implements Exception {
  const VoiceSetupException(this.message);
  final String message;
}

/// Keep Android utterances comfortably below its 4,000 UTF-16 unit limit.
Iterable<String> offlineSpeechChunks(String text) sync* {
  var start = 0;
  while (start < text.length) {
    var end = start + 900;
    if (end >= text.length) {
      yield text.substring(start);
      break;
    }
    final split = text.lastIndexOf(' ', end);
    if (split > start) {
      end = split;
    } else if (text.codeUnitAt(end) >= 0xDC00 &&
        text.codeUnitAt(end) <= 0xDFFF) {
      end--;
    }
    yield text.substring(start, end);
    start = end;
    while (start < text.length && text.codeUnitAt(start) == 0x20) {
      start++;
    }
  }
}

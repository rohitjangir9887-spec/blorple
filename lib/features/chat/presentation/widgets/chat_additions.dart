import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

enum ChatWritingStyle {
  normal('Default', ''),
  simpleHindi('Simple Hindi', 'Answer in easy, natural Hindi.'),
  studyNotes(
    'Study notes',
    'Use heading, short points and examples as needed.',
  ),
  professional('Professional', 'Use a clear and professional tone.'),
  story('Story', 'Use a vivid story style when it fits the question.'),
  concise('Short', 'Use the fewest words that answer the question.'),
  detailed('Detailed', 'Explain key points clearly with relevant examples.');

  const ChatWritingStyle(this.label, this.instruction);
  final String label;
  final String instruction;

  String apply(String text) {
    if (this == normal) return text;
    return '$text\n\nWriting style: $instruction';
  }
}

class ChatAnswerPdf {
  static const _channel = MethodChannel('pocketllm_lite/pdf');

  static Future<void> share(String text) async {
    final filePath = await _channel.invokeMethod<String>('exportChatAnswer', {
      'text': text,
    });
    if (filePath == null || filePath.isEmpty) {
      throw StateError('No PDF file was created.');
    }
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(filePath, mimeType: 'application/pdf')],
        fileNameOverrides: ['Blorple-answer.pdf'],
        subject: 'Blorple answer',
      ),
    );
  }
}

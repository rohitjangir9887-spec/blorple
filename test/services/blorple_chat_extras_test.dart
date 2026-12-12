import 'package:flutter_test/flutter_test.dart';
import 'package:pocketllm_lite/services/chat_attachment_limits.dart';
import 'package:pocketllm_lite/features/chat/presentation/widgets/chat_additions.dart';
import 'package:pocketllm_lite/services/commons_image_search.dart';
import 'package:pocketllm_lite/services/nvidia_nim_catalog.dart';
import 'package:pocketllm_lite/services/turn_intent.dart';

void main() {
  test('routes explicit image search in English, Hinglish and Hindi', () {
    const classifier = TurnIntentClassifier();
    for (final query in [
      'Show me photos of mustard',
      'Google photo dikhao',
      'सरसों की तस्वीर दिखाओ',
    ]) {
      expect(classifier.classify(query).forcedTool, 'image_search');
    }
    expect(classifier.classify('Generate a new photo').tools,
        isNot(contains('image_search')));
    expect(classifier.classify('Explain photosynthesis').tools,
        isNot(contains('image_search')));
    expect(NvidiaNimCatalog.readOnlyTools, contains('image_search'));
  });

  test('Commons result requires trusted hosts and an explicit license', () {
    Map<String, Object?> result(String thumbnail, {String? license}) => {
          'title': 'File:Mustard.jpg',
          'imageinfo': [
            {
              'thumburl': thumbnail,
              'descriptionurl':
                  'https://commons.wikimedia.org/wiki/File:Mustard.jpg',
              'extmetadata': {
                'Artist': {'value': '<b>Author</b>'},
                if (license != null) 'LicenseShortName': {'value': license},
              },
            }
          ],
        };
    final images = CommonsImageSearch.parseResponse({
      'query': {
        'pages': [
          result('https://attacker.invalid/wikipedia/commons/a.jpg',
              license: 'CC BY'),
          result('https://upload.wikimedia.org/wikipedia/commons/c.jpg'),
          result('https://upload.wikimedia.org/wikipedia/commons/d.jpg',
              license: 'CC BY-SA'),
        ],
      },
    });
    expect(images, hasLength(1));
    expect(images.single.author, 'Author');
    expect(images.single.license, 'CC BY-SA');
    expect(images.single.page.host, 'commons.wikimedia.org');
    expect(CommonsImageSearch.googleImages('सरसों & गेहूँ').queryParameters, {
      'q': 'सरसों & गेहूँ',
      'tbm': 'isch',
    });
  });

  test(
      'photo limits accept ten healthy photos and reject varying oversize cases',
      () {
    expect(
        ChatAttachmentLimits.photoSizesError(List.filled(10, 625000)), isNull);
    expect(ChatAttachmentLimits.photoSizesError(List.filled(11, 1)),
        contains('10 photos'));
    expect(ChatAttachmentLimits.photoSizesError(List.filled(8, 1000000)),
        contains('7 MB'));
    expect(ChatAttachmentLimits.photoSizesError([3000000]), contains('2 MB'));
    expect(
        ChatAttachmentLimits.googleSearch('सरसों & गेहूँ').queryParameters['q'],
        'सरसों & गेहूँ');
  });

  test('writing style leaves default unchanged and keeps the user question',
      () {
    const question = 'What is mustard?';
    expect(ChatWritingStyle.normal.apply(question), question);
    final styled = ChatWritingStyle.simpleHindi.apply(question);
    expect(styled, startsWith(question));
    expect(styled, contains('natural Hindi'));
  });
}

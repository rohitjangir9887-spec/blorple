import 'dart:convert';

/// Transport and memory bounds for attachments added to the composer.
class ChatAttachmentLimits {
  static const maxPhotos = 10;
  static const maxPhotoBytes = 2 * 1024 * 1024;
  static const maxPhotoTotalBytes = 7 * 1024 * 1024;
  static const maxPdfBytes = 10 * 1024 * 1024;
  static const maxPdfPages = 20;
  static const maxDocumentCharacters = 24000;

  static String? imageMime(List<int> bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'image/jpeg';
    }
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return 'image/png';
    }
    if (bytes.length >= 12 &&
        ascii.decode(bytes.sublist(0, 4), allowInvalid: true) == 'RIFF' &&
        ascii.decode(bytes.sublist(8, 12), allowInvalid: true) == 'WEBP') {
      return 'image/webp';
    }
    return null;
  }

  static String? base64ImageMime(String encoded) {
    try {
      return imageMime(base64
          .decode(encoded.length > 16 ? encoded.substring(0, 16) : encoded));
    } on FormatException {
      return null;
    }
  }

  /// Validate all pictures together before sending anything to a backend.
  /// Returns a user-visible reason; callers must not discard individual photos.
  static String? photoSizesError(Iterable<int> sizes) {
    var count = 0;
    var total = 0;
    for (final size in sizes) {
      if (++count > maxPhotos) {
        return 'You can attach up to 10 photos per message.';
      }
      if (size <= 0 || size > maxPhotoBytes) {
        return 'Each photo must be nonempty and no larger than 2 MB.';
      }
      total += size;
      if (total > maxPhotoTotalBytes) {
        return 'The photos are over 7 MB together. Choose smaller photos.';
      }
    }
    return null;
  }

  static Uri googleSearch(String query) =>
      Uri.https('www.google.com', '/search', {'q': query.trim()});
}

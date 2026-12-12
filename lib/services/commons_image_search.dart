import 'dart:convert';
import 'dart:typed_data';

import 'network_gateway.dart';
import 'network_policy_service.dart';

class CommonsImage {
  const CommonsImage(
    this.title,
    this.thumbnail,
    this.page,
    this.author,
    this.license,
  );

  final String title;
  final Uri thumbnail;
  final Uri page;
  final String author;
  final String license;

  static Uri? _trusted(
    Object? value,
    String host, {
    required String pathPrefix,
  }) {
    if (value is! String) return null;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != host ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        !uri.path.startsWith(pathPrefix)) {
      return null;
    }
    return uri;
  }

  static String _plain(Object? value) {
    if (value is! String) return '';
    final result = value
        .replaceAll(RegExp('<[^>]*>'), '')
        .replaceAll('&amp;', '&')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return result.length <= 160 ? result : result.substring(0, 160);
  }

  static CommonsImage? parse(Object? raw) {
    if (raw is! Map) return null;
    final thumbnail = _trusted(
      raw['thumbnail'],
      'upload.wikimedia.org',
      pathPrefix: '/wikipedia/commons/',
    );
    final page = _trusted(
      raw['page'],
      'commons.wikimedia.org',
      pathPrefix: '/wiki/',
    );
    final title = _plain(raw['title']);
    final license = _plain(raw['license']);
    if (thumbnail == null || page == null || title.isEmpty || license.isEmpty) {
      return null;
    }
    return CommonsImage(title, thumbnail, page, _plain(raw['author']), license);
  }

  Map<String, String> toJson() => {
        'title': title,
        'thumbnail': thumbnail.toString(),
        'page': page.toString(),
        'author': author,
        'license': license,
      };
}

class CommonsImageSearch {
  CommonsImageSearch(this._network);

  static const host = 'commons.wikimedia.org';
  static const _headers = {
    'User-Agent': 'Blorple/1.0 (https://github.com/blorpleapp/blorple)',
  };
  static const _maxResponseSize = 512 * 1024;
  final NetworkGateway _network;

  static Uri googleImages(String query) => Uri.https(
        'www.google.com',
        '/search',
        {'tbm': 'isch', 'q': query.trim()},
      );

  Future<List<CommonsImage>> search(String query) async {
    final cleaned = query.trim();
    if (cleaned.isEmpty || cleaned.length > 160) {
      throw const FormatException('Use a photo query of 1–160 characters.');
    }
    final uri = Uri.https(host, '/w/api.php', {
      'action': 'query',
      'format': 'json',
      'formatversion': '2',
      'generator': 'search',
      'gsrnamespace': '6',
      'gsrlimit': '5',
      'gsrsearch': '$cleaned filetype:bitmap',
      'prop': 'imageinfo',
      'iiprop': 'url|extmetadata',
      'iiurlwidth': '360',
      'iiextmetadatafilter': 'Artist|LicenseShortName',
    });
    final bytes = await _get(
      uri,
      trigger: 'commons_image_search',
      info: 'Photo search query',
    );
    return parseResponse(jsonDecode(utf8.decode(bytes)));
  }

  static List<CommonsImage> parseResponse(Object? response) {
    if (response is! Map || response['error'] != null) {
      throw const FormatException(
        'Wikimedia Commons could not complete the search.',
      );
    }
    final query = response['query'];
    final pages = query is Map ? query['pages'] : null;
    if (pages is! List) return const [];
    final images = <CommonsImage>[];
    final seen = <Uri>{};
    for (final item in pages.take(5)) {
      if (item is! Map) continue;
      final info = item['imageinfo'];
      final file = info is List && info.isNotEmpty ? info.first : null;
      if (file is! Map) continue;
      final metadata = file['extmetadata'];
      Object? meta(String key) {
        final entry = metadata is Map ? metadata[key] : null;
        return entry is Map ? entry['value'] : null;
      }

      final image = CommonsImage.parse({
        'title': item['title'],
        'thumbnail': file['thumburl'],
        'page': file['descriptionurl'],
        'author': meta('Artist'),
        'license': meta('LicenseShortName'),
      });
      if (image != null && seen.add(image.page)) images.add(image);
    }
    return images;
  }

  static List<CommonsImage> decodeToolOutput(String? output) {
    if (output == null || output.length > 16000) return const [];
    try {
      final body = jsonDecode(output);
      final list = body is Map ? body['images'] : null;
      if (list is! List) return const [];
      return [
        for (final result in list.take(5))
          if (CommonsImage.parse(result) case final CommonsImage image) image,
      ];
    } on FormatException {
      return const [];
    }
  }

  Future<Uint8List> thumbnail(CommonsImage image) => _get(
        image.thumbnail,
        trigger: 'commons_image_thumbnail',
        info: 'Public image thumbnail address',
        imageOnly: true,
      );

  Future<Uint8List> _get(
    Uri uri, {
    required String trigger,
    required String info,
    bool imageOnly = false,
  }) async {
    final response = await _network.getStream(
      uri,
      purpose: ConnectionPurpose.webSearch,
      trigger: trigger,
      infoSent: info,
      headers: _headers,
      allowedRedirectHosts: {uri.host},
    ).timeout(const Duration(seconds: 15));
    final contentType =
        response.headers['content-type']?.split(';').first.toLowerCase();
    if (response.statusCode != 200 ||
        (imageOnly &&
            !const {
              'image/jpeg',
              'image/png',
              'image/webp',
              'image/gif',
            }.contains(contentType)) ||
        (response.contentLength ?? 0) > _maxResponseSize) {
      await response.stream.listen(null).cancel();
      throw StateError('Wikimedia Commons returned an unavailable response.');
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 12),
    )) {
      if (builder.length + chunk.length > _maxResponseSize) {
        throw StateError('Image or search response exceeded the size limit.');
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }
}

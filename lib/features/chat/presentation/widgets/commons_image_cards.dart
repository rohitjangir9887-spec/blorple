import 'package:flutter/material.dart';
import 'dart:typed_data';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/providers.dart';
import '../../../../services/commons_image_search.dart';
import '../../../../services/network_gateway.dart';

class CommonsImageCards extends ConsumerWidget {
  const CommonsImageCards({
    super.key,
    required this.images,
    required this.query,
  });

  final List<CommonsImage> images;
  final String query;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Future<void> open(Uri uri) async {
      try {
        await ref
            .read(externalNavigationServiceProvider)
            .openHttpUrl(uri, trigger: 'image_search_source');
      } catch (error) {
        if (!context.mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.toString())));
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          images.isEmpty
              ? 'No licensed thumbnails were found on Wikimedia Commons.'
              : 'Photos from Wikimedia Commons',
        ),
        const SizedBox(height: 4),
        if (images.isNotEmpty)
          SizedBox(
            height: 153,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: images.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final image = images[index];
                return SizedBox(
                  width: 154,
                  child: Material(
                    color: Theme.of(context).colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(12),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => open(image.page),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: SizedBox.expand(
                              child: _CommonsThumbnail(
                                key: ValueKey(image.thumbnail),
                                image: image,
                              ),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.all(5),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  [image.title, image.author]
                                      .where((value) => value.isNotEmpty)
                                      .join(' · '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.labelSmall,
                                ),
                                Text(
                                  image.license,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.labelSmall,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        if (query.isNotEmpty)
          TextButton(
            onPressed: () => open(CommonsImageSearch.googleImages(query)),
            child: const Text('Open Google Images in browser'),
          ),
      ],
    );
  }
}

class _CommonsThumbnail extends StatefulWidget {
  const _CommonsThumbnail({super.key, required this.image});
  final CommonsImage image;

  @override
  State<_CommonsThumbnail> createState() => _CommonsThumbnailState();
}

class _CommonsThumbnailState extends State<_CommonsThumbnail> {
  late final Future<Uint8List> _bytes;

  @override
  void initState() {
    super.initState();
    _bytes = CommonsImageSearch(NetworkGateway()).thumbnail(widget.image);
  }

  @override
  Widget build(BuildContext context) {
    const unavailable = Center(child: Icon(Icons.broken_image_outlined));
    return FutureBuilder<Uint8List>(
      future: _bytes,
      builder: (context, snapshot) {
        if (snapshot.hasError) return unavailable;
        if (!snapshot.hasData) {
          return const Center(
            child: SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          );
        }
        return Image.memory(
          snapshot.data!,
          fit: BoxFit.cover,
          cacheWidth: 360,
          semanticLabel: widget.image.title,
          errorBuilder: (_, __, ___) => unavailable,
        );
      },
    );
  }
}

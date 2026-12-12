import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketllm_lite/features/chat/presentation/providers/connection_status_provider.dart';

void main() {
  test('Removed dedicated provider has no dependency or connection', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(await container.read(autoConnectionStatusProvider.future), isFalse);
    await container.read(autoConnectionStatusProvider.notifier).refresh();
    expect(await container.read(autoConnectionStatusProvider.future), isFalse);
  });
}

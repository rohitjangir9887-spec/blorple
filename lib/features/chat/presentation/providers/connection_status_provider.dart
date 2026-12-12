import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Retains the old composer status contract without probing any backend.
class ConnectionCheckerNotifier extends AsyncNotifier<bool> {
  @override
  Future<bool> build() async => false;

  Future<void> refresh() async => state = const AsyncData(false);
}

final autoConnectionStatusProvider =
    AsyncNotifierProvider<ConnectionCheckerNotifier, bool>(
  ConnectionCheckerNotifier.new,
);

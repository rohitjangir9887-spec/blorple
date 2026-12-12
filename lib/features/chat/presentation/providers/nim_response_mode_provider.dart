import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../services/nim_response_mode.dart';

/// Scope mode choice to this app process. Default to Balanced on restart.
final nimResponseModeProvider =
    NotifierProvider<NimResponseModeNotifier, NimResponseMode>(
  NimResponseModeNotifier.new,
);

class NimResponseModeNotifier extends Notifier<NimResponseMode> {
  @override
  NimResponseMode build() => NimResponseMode.balanced;

  void select(NimResponseMode mode) => state = mode;
}

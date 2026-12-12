import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketllm_lite/features/voice/voice_session.dart';
import 'package:pocketllm_lite/features/voice/offline_voice.dart';

class _FakeIo implements VoiceIo {
  _FakeIo(
    this.heard, {
    this.answers = const [],
    this.holdWhenExhausted = false,
  });

  /// When true, listening never ends once the scripted speech is used up.
  final bool holdWhenExhausted;

  final List<String> heard;
  final List<String?> answers;
  final List<String> events = [];
  int _listens = 0;
  int _asks = 0;
  Completer<void>? _speaking;
  Completer<String>? _holdListen;

  @override
  Future<String> listen(void Function(String partial) onPartial) async {
    events.add('listen');
    if (_listens >= heard.length) {
      if (!holdWhenExhausted) return '';
      // Out of scripted speech: wait until the session is stopped.
      _holdListen = Completer<String>();
      return _holdListen!.future;
    }
    final words = heard[_listens++];
    if (words.isNotEmpty) onPartial(words.substring(0, 1));
    return words;
  }

  @override
  Future<String?> ask(String text) async {
    events.add('ask:$text');
    return _asks < answers.length ? answers[_asks++] : 'ok';
  }

  @override
  Future<void> speak(String text) {
    events.add('speak:$text');
    _speaking = Completer<void>();
    // Speech ends on its own after a moment unless interrupted first.
    Future<void>.delayed(const Duration(milliseconds: 40), () {
      if (!(_speaking?.isCompleted ?? true)) _speaking!.complete();
    });
    return _speaking!.future;
  }

  @override
  Future<void> stopAll() async {
    events.add('stopAll');
    if (!(_speaking?.isCompleted ?? true)) _speaking!.complete();
    if (!(_holdListen?.isCompleted ?? true)) _holdListen!.complete('');
  }
}

class _MissingPackIo extends _FakeIo {
  _MissingPackIo() : super(['नमस्ते'], answers: ['नमस्ते!']);

  @override
  Future<void> speak(String text) async {
    throw const VoiceSetupException('Offline Hindi voice missing');
  }
}

class _DeniedMicIo extends _FakeIo {
  _DeniedMicIo() : super([]);

  @override
  Future<String> listen(void Function(String partial) onPartial) async {
    throw const VoiceSetupException('Microphone permission denied');
  }
}

void main() {
  test('missing voice preserves final text and stops the session', () async {
    final session = VoiceSession(_MissingPackIo());
    await session.start();
    expect(session.reply, 'नमस्ते!');
    expect(session.problem, 'Offline Hindi voice missing');
    expect(session.phase, VoicePhase.idle);
  });

  test('mic denial never sends a request to chat', () async {
    final io = _DeniedMicIo();
    final session = VoiceSession(io);
    await session.start();
    expect(io.events, isEmpty);
    expect(session.problem, 'Microphone permission denied');
    expect(session.phase, VoicePhase.idle);
  });

  test('listens, asks, speaks, then listens again', () async {
    final io = _FakeIo(['hello there'], answers: ['Hi!']);
    final session = VoiceSession(io, maxSilentTurns: 1);
    final phases = <VoicePhase>[];
    session.addListener(() => phases.add(session.phase));

    await session.start();

    expect(io.events, ['listen', 'ask:hello there', 'speak:Hi!', 'listen']);
    expect(phases.first, VoicePhase.listening);
    expect(phases, contains(VoicePhase.thinking));
    expect(phases, contains(VoicePhase.speaking));
    expect(session.reply, 'Hi!');
    expect(
      session.phase,
      VoicePhase.idle,
      reason: 'one silent turn ends the conversation here',
    );
  });

  test(
    'ends after repeated silence so the microphone is not left open',
    () async {
      final io = _FakeIo(['', '', '']);
      final session = VoiceSession(io, maxSilentTurns: 3);
      await session.start();
      expect(io.events.where((e) => e == 'listen'), hasLength(3));
      expect(io.events.any((e) => e.startsWith('ask:')), isFalse);
      expect(session.phase, VoicePhase.idle);
    },
  );

  test(
    'interrupting while the assistant speaks goes back to listening',
    () async {
      final io = _FakeIo(['question one'], answers: ['A very long answer']);
      final session = VoiceSession(io, maxSilentTurns: 1);
      final run = session.start();
      // Wait until speaking begins, then interrupt.
      while (session.phase != VoicePhase.speaking) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      await session.interrupt();
      await run;
      expect(io.events, contains('stopAll'));
      expect(
        io.events.last,
        'listen',
        reason: 'after barge-in the next turn starts listening',
      );
    },
  );

  test('stop ends everything and silences the output', () async {
    final io = _FakeIo([], holdWhenExhausted: true);
    final session = VoiceSession(io);
    final run = session.start();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(session.phase, VoicePhase.listening);
    await session.stop();
    await run;
    expect(session.phase, VoicePhase.idle);
    expect(io.events, contains('stopAll'));
  });

  test('a failed answer is reported and the loop keeps going', () async {
    final io = _FakeIo(['first', ''], answers: [null]);
    final session = VoiceSession(io, maxSilentTurns: 1);
    await session.start();
    expect(session.problem, isNotNull);
    expect(io.events.where((e) => e.startsWith('speak:')), isEmpty);
  });
}

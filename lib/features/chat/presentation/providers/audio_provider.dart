import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:waveform_flutter/waveform_flutter.dart';

import '../../../../services/neural_tts_service.dart';
import '../../../voice/offline_voice.dart';

class TtsNotifier extends Notifier<String?> {
  final FlutterTts _flutterTts = FlutterTts();
  AudioPlayer? _neuralPlayer;
  StreamSubscription<PlayerState>? _playerSub;
  Future<void>? _initFuture;
  bool _usingNeuralVoice = false;
  int _playbackGeneration = 0;

  /// Whether the most recent utterance played through a local neural TTS model
  /// (`llamadart` TextToSpeechEngine) rather than system `flutter_tts`.
  bool get isUsingNeuralVoice => _usingNeuralVoice;

  @override
  String? build() {
    // TTS is configured on the first utterance instead of when the chat
    // screen builds. The four setup calls below each cross the platform
    // channel, and running them while the first chat frame paints caused
    // visible skipped frames at startup.
    ref.onDispose(() {
      _flutterTts.stop();
      _playerSub?.cancel();
      _neuralPlayer?.dispose();
    });
    return null;
  }

  Future<void> _ensureInitialized() => _initFuture ??= _initTts();

  Future<void> _initTts() async {
    try {
      await _flutterTts.setLanguage("en-US");
      await _flutterTts.setSpeechRate(0.5);
      await _flutterTts.setVolume(1.0);
      await _flutterTts.setPitch(1.0);

      _flutterTts.setCompletionHandler(() {
        if (state?.startsWith('offline-voice-') != true) state = null;
      });

      _flutterTts.setCancelHandler(() {
        if (state?.startsWith('offline-voice-') != true) state = null;
      });

      _flutterTts.setErrorHandler((msg) {
        if (state?.startsWith('offline-voice-') != true) state = null;
      });
    } catch (e) {
      debugPrint('Error initializing TTS: $e');
    }
  }

  Future<bool> _trySpeakNeural(String cleanText, String messageId) async {
    try {
      final neural = ref.read(neuralTtsServiceProvider);
      final output = await neural.synthesize(cleanText);
      if (output == null || output.wavBytes.isEmpty) return false;
      if (state != messageId) return true; // Stopped while synthesizing.

      final tmpDir = await getTemporaryDirectory();
      final wavFile = File(
        p.join(
          tmpDir.path,
          'neural_tts_${DateTime.now().millisecondsSinceEpoch}.wav',
        ),
      );
      await wavFile.writeAsBytes(output.wavBytes, flush: true);

      final player = _neuralPlayer ??= AudioPlayer();
      await _playerSub?.cancel();
      _playerSub = player.playerStateStream.listen((playerState) {
        if (playerState.processingState == ProcessingState.completed) {
          if (state == messageId) state = null;
          unawaited(wavFile.delete().catchError((_) => wavFile));
        }
      });
      await player.setFilePath(wavFile.path);
      _usingNeuralVoice = true;
      await player.play();
      return true;
    } catch (e) {
      debugPrint('Neural TTS unavailable, falling back to system voice: $e');
      return false;
    }
  }

  Future<void> speak(String text, String messageId) async {
    if (state == messageId) {
      await stop();
      return;
    }

    await stop();
    state = messageId;
    // Strip markdown formatting if any to read it cleanly
    final cleanText = text.replaceAll(RegExp(r'[\*\#\`\-\_\>\+]'), '').trim();
    if (cleanText.isEmpty) {
      state = null;
      return;
    }

    if (await _trySpeakNeural(cleanText, messageId)) {
      return;
    }

    _usingNeuralVoice = false;
    await _ensureInitialized();
    if (state != messageId) return;
    await _flutterTts.awaitSpeakCompletion(false);
    await _flutterTts.setLanguage('en-US');
    if (state == messageId) await _flutterTts.speak(cleanText);
  }

  /// Voice calls require an installed offline voice; they never use cloud TTS.
  Future<void> speakOffline(String text, {required bool hindi}) async {
    final clean = spokenAnswer(text);
    if (clean.isEmpty) return;
    final generation = _playbackGeneration + 1;
    await stop();
    await _ensureInitialized();
    if (_playbackGeneration != generation) return;
    final id = 'offline-voice-${DateTime.now().microsecondsSinceEpoch}';
    state = id;
    _usingNeuralVoice = false;
    try {
      final voice = selectOfflineVoice(
        await _flutterTts.getVoices,
        hindi: hindi,
      );
      if (state != id) return;
      if (voice == null) {
        throw VoiceSetupException(
          hindi
              ? 'ऑफ़लाइन हिंदी आवाज़ नहीं मिली। Android Text-to-speech settings में हिंदी वॉइस डाउनलोड करो।'
              : 'No offline English voice installed. Download one in Android Text-to-speech settings.',
        );
      }
      if (await _flutterTts.setVoice(voice) != 1) {
        throw const VoiceSetupException(
          'Could not select the offline voice. Check Android Text-to-speech settings.',
        );
      }
      if (state != id) return;
      await _flutterTts.awaitSpeakCompletion(true);
      if (state != id) return;
      for (final part in offlineSpeechChunks(clean)) {
        if (state != id) return;
        final result = await _flutterTts
            .speak(part)
            .timeout(
              const Duration(minutes: 3),
              onTimeout: () async {
                await _flutterTts.stop();
                return 0;
              },
            );
        if (result != 1 && state == id) {
          throw const VoiceSetupException(
            'Offline playback did not start. Check the installed voice pack.',
          );
        }
      }
    } finally {
      if (state == id) {
        state = null;
        await _flutterTts.awaitSpeakCompletion(false);
      }
    }
  }

  Future<void> stop() async {
    _playbackGeneration++;
    state = null;
    try {
      await _flutterTts.stop();
    } catch (_) {}
    try {
      await _neuralPlayer?.stop();
    } catch (_) {}
  }
}

final ttsProvider = NotifierProvider<TtsNotifier, String?>(TtsNotifier.new);

class SttState {
  final bool isListening;
  final String lastWords;
  final bool isAvailable;
  final Stream<Amplitude>? amplitudeStream;
  final String? error;

  SttState({
    this.isListening = false,
    this.lastWords = '',
    this.isAvailable = false,
    this.amplitudeStream,
    this.error,
  });

  SttState copyWith({
    bool? isListening,
    String? lastWords,
    bool? isAvailable,
    Stream<Amplitude>? amplitudeStream,
    String? error,
    bool clearError = false,
  }) {
    return SttState(
      isListening: isListening ?? this.isListening,
      lastWords: lastWords ?? this.lastWords,
      isAvailable: isAvailable ?? this.isAvailable,
      amplitudeStream: amplitudeStream ?? this.amplitudeStream,
      error: clearError ? null : error ?? this.error,
    );
  }
}

class SttNotifier extends Notifier<SttState> {
  final SpeechToText _speechToText = SpeechToText();
  StreamController<Amplitude>? _amplitudeController;

  @override
  SttState build() {
    ref.onDispose(() {
      _amplitudeController?.close();
    });
    return SttState();
  }

  Future<void> _initSpeech() async {
    try {
      bool available = await _speechToText.initialize(
        onError: (val) {
          state = state.copyWith(isListening: false, error: val.errorMsg);
          _amplitudeController?.close();
          _amplitudeController = null;
        },
        onStatus: (val) {
          if (val == 'done' || val == 'notListening') {
            state = state.copyWith(isListening: false);
            _amplitudeController?.close();
            _amplitudeController = null;
          }
        },
      );
      state = state.copyWith(isAvailable: available);
    } catch (_) {
      state = state.copyWith(isAvailable: false);
    }
  }

  Future<void> startListening(
    void Function(String) onResult, {
    bool offlineVoice = false,
    String? localeId,
    VoidCallback? onFinal,
    bool Function()? allowStart,
  }) async {
    if (state.isListening) return;

    if (offlineVoice) {
      const channel = MethodChannel('pocketllm_lite/offline_voice');
      final available = await channel.invokeMethod<bool>('recognizerAvailable');
      if (available != true) {
        throw const VoiceSetupException(
          'ऑफ़लाइन स्पीच पहचान नहीं मिली। Android में offline speech recognition और भाषा पैक सेट करो, या टेक्स्ट चैट इस्तेमाल करो।',
        );
      }
    }

    if (allowStart?.call() == false) return;
    if (!state.isAvailable) {
      await _initSpeech();
      if (!state.isAvailable) {
        if (offlineVoice) {
          throw const VoiceSetupException(
            'माइक की अनुमति नहीं मिली या स्पीच पहचान उपलब्ध नहीं है। Android settings में जाँचो।',
          );
        }
        return;
      }
    }

    await _amplitudeController?.close();
    if (allowStart?.call() == false) return;
    _amplitudeController = StreamController<Amplitude>.broadcast();

    state = state.copyWith(
      isListening: true,
      lastWords: '',
      clearError: true,
      amplitudeStream: _amplitudeController!.stream,
    );

    try {
      await _speechToText.listen(
        localeId: localeId,
        listenOptions: offlineVoice
            ? SpeechListenOptions(
                onDevice: true,
                partialResults: true,
                cancelOnError: true,
              )
            : null,
        onResult: (result) {
          state = state.copyWith(lastWords: result.recognizedWords);
          onResult(result.recognizedWords);
          if (result.finalResult) onFinal?.call();
        },
        onSoundLevelChange: (level) {
          // level is typically in dB, normalize it for waveform_flutter
          // SpeechToText sound levels are often 0-10 or -10 to 10 depending on platform
          // We'll normalize to 0-100 range
          final normalized = ((level + 2) * 20).clamp(0.0, 100.0);
          _amplitudeController?.add(Amplitude(current: normalized, max: 100));
        },
      );
    } catch (_) {
      await stopListening();
      rethrow;
    }
  }

  Future<void> stopListening() async {
    if (!state.isListening) return;
    await _speechToText.stop();
    await _amplitudeController?.close();
    _amplitudeController = null;
    state = state.copyWith(isListening: false, amplitudeStream: null);
  }
}

final sttProvider = NotifierProvider<SttNotifier, SttState>(SttNotifier.new);

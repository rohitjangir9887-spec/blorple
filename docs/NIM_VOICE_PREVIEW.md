# Blorple NIM Android voice preview

This separately installable ARM64 test app uses NVIDIA NIM for chat. It keeps
the original voice orb, captions, and controls. It is not a Play Store release.
Previous APKs and their local chat histories are not overwritten or deleted.

## Start here

1. Open the model picker, choose **NVIDIA NIM**, and enter your own key on the
   device. The app tests a small real inference before saving the key in secure
   storage. Choose **Auto** (recommended) or a model your account can use.
2. On Android 12 or newer, install the offline recognition pack supported by
   your device and allow microphone access when starting a voice session. On
   an Indian/Hindi Android locale the recognizer asks for `hi_IN`; other
   devices use English. Hinglish accuracy depends on that recognizer.
3. In Android **Text-to-speech output**, select your preferred offline engine
   (for example, VoxSherpa) and install the Hindi voice. If the selected engine
   exposes offline `hf_alpha`, Blorple prefers it, then `hf_beta` or `hm_omega`,
   then another installed offline Hindi voice. A missing pack is reported.
4. Tap the voice orb to talk; tap while it is speaking to cut playback and
   listen again. Voice is turn-based. Only the transcript is sent to the chat
   provider, not microphone audio. Playback uses the device; new NIM replies
   still require network access and available NVIDIA quota.

## Chat tools

- From the composer plus menu: choose a writing style, search Wikimedia Commons
  photos, or open the local Image Studio. Commons results show attribution and
  a Google Images link opens a browser. Google results are not scraped or
  embedded. The local generator requires a compatible downloaded model and enough
  RAM; no image weights are bundled.
- From answer sharing actions: create a local PDF or continue a long answer in
  another turn. Continuing does not bypass NVIDIA's request or token limits.
- The brain icon offers Low, Balanced, High, Max, Deep Research, and Ultra.
  Research uses up to three allowed search calls and cites sources actually
  returned. Ultra uses one optional separate NVIDIA model to review a text
  draft. If that model is unavailable the app keeps the first answer and
  discloses the skipped review. These modes never expand NVIDIA's quotas.
- The composer does not truncate typed text. Known NIM models use a
  conservative 32,768-token app context budget; hosted/model quotas are
  independent. Use **Continue answer** or separate a large input into parts.
- Attach up to ten supported photos subject to per-file/combined size and
  remote endpoint limits. PDFs use local text extraction/Android OCR where
  available. This build does not claim every photo/model or Hindi OCR case
  works on every device.
- Network tools obey the existing permissions and offline mode. No paid API is
  selected automatically.

## What to verify on a real device

- Hindi, Hinglish, and English speech; permission denied; interrupted playback;
  speaker muted; no offline voice pack; app paused during voice.
- Start a Hindi response and verify that its local playback does not need a
  network. Generating a new response in airplane mode is not an offline NIM test.
- Check a Hindi PDF contains joined Devanagari letters and opens from the share
  sheet; check inline Commons thumbnails and attribution.
- With your own NIM key already stored in Android, test a live reply and a
  permitted calculator/search call. Never share keys or include them in logs.

/// Legacy UI compatibility: the dedicated Ollama runtime was removed.
const ollamaIntegrationEnabled = false;

/// Compact engineering preview uses NVIDIA NIM for chat only. Media runtimes
/// and saved local model metadata are independent of this selection policy.
const nvidiaNimOnly = bool.fromEnvironment('BLORPLE_NIM_ONLY');

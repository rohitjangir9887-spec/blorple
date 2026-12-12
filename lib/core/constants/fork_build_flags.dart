/// Dedicated Ollama is disabled in this fork's Android builds by default.
const ollamaIntegrationEnabled = bool.fromEnvironment(
  'BLORPLE_ENABLE_OLLAMA',
  defaultValue: false,
);

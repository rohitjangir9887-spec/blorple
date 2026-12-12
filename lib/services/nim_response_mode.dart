/// NIM response modes are execution budgets, not provider entitlements.
enum NimResponseMode {
  low('Low', 'Shorter output, no optional reasoning.', 1024, 0, 2),
  balanced('Balanced', 'Normal speed and reasoning.', null, null, 5),
  high('High', 'More room for detailed answers.', 3072, 1024, 5),
  max('Max', 'The largest single-model budget in this app.', 4096, 1536, 5),
  research(
    'Deep Research',
    'Search and compare sources. Web tools honor your permissions.',
    4096,
    1024,
    4,
  ),
  ultra(
    'Ultra',
    'Try a second NVIDIA model for text review. Uses more quota.',
    4096,
    1536,
    5,
  );

  const NimResponseMode(
    this.label,
    this.detail,
    this.outputTokens,
    this.reasoningTokens,
    this.toolRounds,
  );

  final String label;
  final String detail;
  final int? outputTokens;
  final int? reasoningTokens;
  final int toolRounds;

  bool get isResearch => this == research;
  bool get usesReview => this == ultra;
}

/// The first research query is derived only from the user's typed prompt,
/// never from attachments or chat history. A long draft goes through the
/// permission-checked model tool path instead of sending a clipped query.
String? researchSeed(String? text) {
  final query = text?.trim().replaceAll(RegExp(r'\s+'), ' ') ?? '';
  if (query.length < 3 || query.length > 220) return null;
  return query;
}

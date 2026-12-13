/// Token usage of Claude API requests in one auto-detect run, with an
/// estimated cost. Prices are USD per million tokens (input, output) from
/// platform.claude.com/docs/en/about-claude/pricing (Dec 2026); update
/// [_prices] if they change. Unknown models are counted but not priced.
class ApiUsage {
  final List<({String model, String step, int input, int output})> requests =
      [];

  static const Map<String, (double, double)> _prices = {
    'claude-fable-5-2': (8, 40),
    'claude-opus-5-5': (4, 20),
    'claude-sonnet-5-5': (2, 10),
    // Haiku is $0.10 / $0.50 for prompts up to 100k tokens (ours are).
    'claude-haiku-5-5': (0.10, 0.50),
  };

  void add(String model, String step, Map<String, dynamic>? usage) {
    if (usage == null) return;
    final input = ((usage['input_tokens'] as num?) ?? 0).toInt() +
        ((usage['cache_creation_input_tokens'] as num?) ?? 0).toInt() +
        ((usage['cache_read_input_tokens'] as num?) ?? 0).toInt();
    final output = ((usage['output_tokens'] as num?) ?? 0).toInt();
    requests.add((model: model, step: step, input: input, output: output));
  }

  void clear() => requests.clear();

  int get inputTokens => requests.fold(0, (s, r) => s + r.input);
  int get outputTokens => requests.fold(0, (s, r) => s + r.output);

  /// Estimated USD cost, or null if a model isn't in the price list.
  double? get usd {
    var total = 0.0;
    for (final r in requests) {
      final p = _prices[_baseModel(r.model)];
      if (p == null) return null;
      total += r.input / 1e6 * p.$1 + r.output / 1e6 * p.$2;
    }
    return total;
  }

  /// "claude-sonnet-5-5-20261001" -> "claude-sonnet-5-5".
  static String _baseModel(String m) =>
      m.replaceFirst(RegExp(r'-\d{8}$'), '').toLowerCase();

  String summary({double usdToPhp = 58}) {
    final cost = usd;
    final tokens = '${requests.length} requests, '
        '${(inputTokens / 1000).toStringAsFixed(1)}k in / '
        '${(outputTokens / 1000).toStringAsFixed(1)}k out';
    if (cost == null) return 'API: $tokens';
    return 'API cost ≈ \$${cost.toStringAsFixed(3)} '
        '(₱${(cost * usdToPhp).toStringAsFixed(2)}) · $tokens';
  }

  String details() => requests
      .map((r) => '${r.step}\t${r.model}\tin=${r.input}\tout=${r.output}')
      .join('\n');
}

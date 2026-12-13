import 'package:flutter_test/flutter_test.dart';
import 'package:tcg_price_tagger/services/api_cost.dart';

Map<String, dynamic> _u(int input, int output) =>
    {'input_tokens': input, 'output_tokens': output};

void main() {
  // Token counts from a real 20-pile run (Dec 1).
  void addRun(ApiUsage u, String read, String match) {
    u.add(read, 'piles', _u(3759, 1355));
    u.add(match, 'matches', _u(15521, 1203));
    u.add(match, 'choices', _u(23463, 737));
    u.add(match, 'choices', _u(9283, 460));
  }

  test('all Opus: about \$0.28', () {
    final u = ApiUsage();
    addRun(u, 'claude-opus-5-5', 'claude-opus-5-5');
    expect(u.inputTokens, 52026);
    expect(u.outputTokens, 3755);
    expect(u.usd, closeTo(0.283, 0.001));
  });

  test('Sonnet to read + Haiku for the rest is >10x cheaper', () {
    final u = ApiUsage();
    addRun(u, 'claude-sonnet-5-5', 'claude-haiku-5-5');
    expect(u.usd!, lessThan(0.03));
  });

  test('dated model ids are priced; unknown models are not', () {
    final u = ApiUsage()..add('claude-haiku-5-5-20261001', 'x', _u(1000000, 0));
    expect(u.usd, closeTo(0.10, 1e-9));
    u.add('some-other-model', 'x', _u(10, 10));
    expect(u.usd, isNull);
    expect(u.summary(), startsWith('API: 2 requests'));
  });
}

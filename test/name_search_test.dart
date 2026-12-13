import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tcg_price_tagger/models.dart';
import 'package:tcg_price_tagger/services/yuyutei_service.dart';

String _box(String code, String name, String yen) => '''
<div class="col-md"><div class="card-product position-relative mt-4">
  <img class="card img-fluid" alt="$code $name" src="https://card.yuyu-tei.jp/opc/100_140/x/$code.jpg">
  <span class="d-block border p-1 text-center my-2">$code</span>
  <h4 class="text-primary fw-bold">$name</h4>
  <strong class="d-block text-end">$yen 円</strong>
  <a href="javascript:;" class="btn btnm">-</a>
</div></div>''';

void main() {
  final page = '''<html><body>
<div class="cards-list"><h3><span>P</span> Card List</h3><div class="row">
${_box('P-055', 'モンキー・D・ルフィ', '120')}
${_box('P-001', 'モンキー・D・ルフィ(パラレル)(チャンピオンシップ)', '9,980')}
${_box('P-099', 'モンキー・D・ルフィ(交流会 2025年7月開催記念品)', '2,480')}
${_box('OP05-006', 'コアラ(パラレル)(8パックバトル)', '3,980')}
</div></div></body></html>''';

  late List<Uri> requested;
  YuyuteiService service() {
    requested = [];
    return YuyuteiService(
      client: MockClient((req) async {
        requested.add(req.url);
        return http.Response.bytes(utf8.encode(page), 200,
            headers: {'content-type': 'text/html; charset=utf-8'});
      }),
    );
  }

  test('name lookup searches Yuyu-tei and filters by every word', () async {
    final yt = service();
    final all = await yt.lookup(Game.onePiece, 'ルフィ');
    expect(all.length, 3); // not the Koala card
    expect(all.first.name, 'モンキー・D・ルフィ'); // plain card first
    expect(requested.single.queryParameters['search_word'], 'ルフィ');

    final champ = await yt.lookup(Game.onePiece, 'ルフィ チャンピオンシップ');
    expect(champ.single.code, 'P-001');
    expect(champ.single.sourcePrice, 9980);
  });

  test('promo number still goes through the code search', () async {
    final yt = service();
    final r = await yt.lookup(Game.onePiece, 'P-055');
    expect(r.single.name, 'モンキー・D・ルフィ');
  });
}

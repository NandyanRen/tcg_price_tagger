import 'dart:ui' show Offset;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tcg_price_tagger/models.dart';
import 'package:tcg_price_tagger/pricing.dart';
import 'package:tcg_price_tagger/services/yuyutei_service.dart';
import 'package:tcg_price_tagger/settings.dart';

void main() {
  group('pricing', () {
    test('Yuyu-tei yen × 0.35', () {
      const r = PriceResult(
        game: Game.onePiece,
        code: 'EB05-061',
        name: 'Nami',
        rarity: 'SEC',
        sourcePrice: 1480,
        currency: 'JPY',
        sourceUrl: '',
      );
      expect(computePhp(r, AppSettings()), 518);
    });

    test('TCGplayer USD × rate', () {
      const r = PriceResult(
        game: Game.riftbound,
        code: 'OGN 175/298',
        name: 'Noxus Hopeful',
        rarity: 'Common',
        sourcePrice: 0.66,
        currency: 'USD',
        sourceUrl: '',
      );
      expect(computePhp(r, AppSettings(usdToPhp: 58)), 38);
      expect(computePhp(r, AppSettings(usdToPhp: 58, roundTo: 5)), 40);
    });

    test('sold tags show the sold label and are left out of totals', () {
      final s = AppSettings();
      final forSale =
          PriceTag(id: '1', pos: Offset.zero, pricePhp: 518, qty: 2);
      final sold =
          PriceTag(id: '2', pos: Offset.zero, pricePhp: 294, qty: 3, sold: true);
      expect(tagText(sold, s), 'SOLD ×3');
      expect(tagText(sold, AppSettings(showQtyOnTag: false)), 'SOLD');
      expect(tagText(sold, AppSettings(soldLabel: 'RESERVED')), 'RESERVED ×3');
      expect(totalPhp([forSale, sold]), 1036);
      expect(totalQty([forSale, sold]), 2);
      expect(soldQty([forSale, sold]), 3);
      expect(tagColorFor(sold, s), s.soldColor);
      expect(tagColorFor(forSale, s), s.tagColor);
    });

    test('per pc and per set tags', () {
      final s = AppSettings();
      final pc = PriceTag(id: '1', pos: Offset.zero, pricePhp: 518, qty: 4);
      final set = PriceTag(
          id: '2', pos: Offset.zero, pricePhp: 1800, qty: 4, unit: PriceUnit.set);
      expect(tagText(pc, s), '₱518/pc ×4');
      expect(tagText(set, s), '₱1,800/set (4pcs)');
      expect(tagText(set, AppSettings(showQtyOnTag: false)), '₱1,800/set');
      expect(tagText(pc, AppSettings(showUnitOnTag: false)), '₱518 ×4');
      expect(tagText(pc, AppSettings(showUnitOnTag: false), showUnit: true),
          '₱518/pc ×4');
      expect(tagText(set, AppSettings(perSetLabel: ' per lot')),
          '₱1,800 per lot (4pcs)');
      // Per set counts once, per pc counts each card.
      expect(lineTotal(pc), 2072);
      expect(lineTotal(set), 1800);
      expect(totalPhp([pc, set]), 3872);
      expect(totalQty([pc, set]), 8);
    });

    test('switching unit converts the price', () {
      expect(convertUnitPrice(518, PriceUnit.pc, PriceUnit.set, 4), 2072);
      expect(convertUnitPrice(2072, PriceUnit.set, PriceUnit.pc, 4), 518);
      expect(convertUnitPrice(1000, PriceUnit.set, PriceUnit.pc, 3), 333);
      const nami = PriceResult(
        game: Game.onePiece,
        code: 'EB05-061',
        name: 'ナミ',
        rarity: 'SEC',
        sourcePrice: 1480,
        currency: 'JPY',
        sourceUrl: '',
      );
      final s = AppSettings();
      expect(priceForUnit(nami, PriceUnit.pc, 4, s), 518);
      expect(priceForUnit(nami, PriceUnit.set, 4, s), 2072);
    });

    test('a non-Riftbound category setting is reset', () {
      expect(AppSettings.fromJson({'riftboundCategory': 'One Piece'})
          .riftboundCategory, 'Riftbound');
      expect(AppSettings.fromJson({}).riftboundCategory, 'Riftbound');
      expect(AppSettings.fromJson({'riftboundCategory': 'Riftbound League'})
          .riftboundCategory, 'Riftbound League');
    });

    test('formatThousands', () {
      expect(formatThousands(518), '518');
      expect(formatThousands(1480), '1,480');
      expect(formatThousands(1234567), '1,234,567');
    });
  });

  group('Yuyu-tei parser', () {
    final html = File('test/fixtures/yuyutei_sample.html').readAsStringSync();
    final cards = parseYuyuteiHtml(html, 'https://yuyu-tei.jp/sell/opc/s/eb05');

    test('finds every card box, including parallels', () {
      expect(cards.where((c) => c.code.isNotEmpty).length, 4);
      final nami = cards.where((c) => c.code == 'EB05-061').toList();
      expect(nami.map((c) => c.rarity), ['SEC', 'P-SEC']);
      expect(nami.map((c) => c.sourcePrice), [1480, 1980]);
    });

    test('reads name, rarity and price', () {
      final alvida = cards.firstWhere((c) => c.code == 'EB05-021');
      expect(alvida.name, 'アルビダ');
      expect(alvida.rarity, 'SR');
      expect(alvida.sourcePrice, 780);
      expect(alvida.currency, 'JPY');
    });

    test('reads DON!! cards (code "-") and ignores "-" buttons', () {
      final don = cards.where((c) => c.code.isEmpty).toList();
      expect(don.length, 1);
      expect(don.single.name, 'ドン!!カード(ドンドットットドンドットット)');
      expect(don.single.sourcePrice, 2480);
      expect(don.single.imageUrl, 'https://yuyu-tei.jp/sell/opc/s/don.jpg');
      // Sugar's box has quantity buttons and must still parse.
      expect(cards.any((c) => c.code == 'EB05-034'), isTrue);
    });

    test('keeps each print\'s picture URL', () {
      final nami = cards.where((c) => c.code == 'EB05-061').toList();
      expect(nami[0].imageUrl, 'https://yuyu-tei.jp/sell/opc/s/x.jpg');
      expect(nami[1].imageUrl, 'https://yuyu-tei.jp/sell/opc/s/y.jpg');
    });
  });
}

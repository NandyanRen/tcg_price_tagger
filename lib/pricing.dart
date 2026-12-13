import 'models.dart';
import 'settings.dart';

/// Converts a source price to your selling price in pesos.
int computePhp(PriceResult r, AppSettings s) {
  final double raw = switch (r.currency) {
    'JPY' => r.sourcePrice * s.yuyuteiMultiplier,
    'USD' => r.sourcePrice * s.usdToPhp * s.tcgplayerMultiplier,
    _ => r.sourcePrice,
  };
  return roundToStep(raw, s.roundTo);
}

int roundToStep(double value, int step) {
  if (step <= 1) return value.round();
  return (value / step).round() * step;
}

/// 1480 -> "1,480"
String formatThousands(num value) {
  final neg = value < 0;
  final s = value.abs().round().toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
    buf.write(s[i]);
  }
  return neg ? '-$buf' : buf.toString();
}

String formatSource(PriceResult r) => switch (r.currency) {
      'JPY' => '¥${formatThousands(r.sourcePrice)}',
      'USD' => '\$${r.sourcePrice.toStringAsFixed(2)}',
      _ => r.sourcePrice.toString(),
    };

/// Text on a tag: "₱518/pc ×4", "₱1,800/set (4pcs)", "SOLD ×2", ...
/// [showQty] overrides the "show quantity" setting (e.g. for the list).
String tagText(PriceTag t, AppSettings s, {bool? showQty, bool? showUnit}) {
  final withQty = (showQty ?? s.showQtyOnTag) && t.qty > 1;
  if (t.sold) {
    final label = s.soldLabel.trim().isEmpty ? 'SOLD' : s.soldLabel.trim();
    return withQty ? '$label ×${t.qty}' : label;
  }
  final p = t.pricePhp;
  final price = '${s.currencySymbol}${p == null ? '?' : formatThousands(p)}'
      '${(showUnit ?? s.showUnitOnTag) ? unitLabel(t.unit, s) : ''}';
  if (!withQty) return price;
  return t.unit == PriceUnit.set ? '$price (${t.qty}pcs)' : '$price ×${t.qty}';
}

String unitLabel(PriceUnit u, AppSettings s) =>
    u == PriceUnit.set ? s.perSetLabel : s.perPcLabel;

/// What a tag adds to the total: price × qty per piece, or the price once
/// per set. Sold and unpriced tags add nothing.
int lineTotal(PriceTag t) {
  if (t.sold || t.pricePhp == null) return 0;
  return t.unit == PriceUnit.set ? t.pricePhp! : t.pricePhp! * t.qty;
}

/// Auto price for a listing in a unit: one card, or the whole set of [qty].
int priceForUnit(PriceResult r, PriceUnit unit, int qty, AppSettings s) {
  final each = computePhp(r, s);
  return unit == PriceUnit.set ? each * (qty < 1 ? 1 : qty) : each;
}

/// Converts a price when switching unit: ₱518/pc × 4 <-> ₱2,072/set.
int convertUnitPrice(int price, PriceUnit from, PriceUnit to, int qty) {
  final n = qty < 1 ? 1 : qty;
  if (from == to) return price;
  return to == PriceUnit.set ? price * n : (price / n).round();
}

/// Total of the cards still for sale (sold tags are left out).
int totalPhp(Iterable<PriceTag> tags) =>
    tags.fold(0, (sum, t) => sum + lineTotal(t));

/// Number of cards still for sale.
int totalQty(Iterable<PriceTag> tags) =>
    tags.where((t) => !t.sold).fold(0, (sum, t) => sum + t.qty);

/// Number of cards marked as sold.
int soldQty(Iterable<PriceTag> tags) =>
    tags.where((t) => t.sold).fold(0, (sum, t) => sum + t.qty);

/// Tag background: the sold color for sold tags.
int tagColorFor(PriceTag t, AppSettings s) => t.sold ? s.soldColor : s.tagColor;

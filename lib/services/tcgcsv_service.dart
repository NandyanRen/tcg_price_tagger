import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../debug_log.dart';
import '../models.dart';

/// TCGplayer market prices via tcgcsv.com, a free daily mirror of
/// TCGplayer's catalog and prices (the same numbers Collectr uses).
///
/// The whole Riftbound catalog is downloaded once and saved on disk; it is
/// re-downloaded only when tcgcsv has newer data (it updates once a day).
class TcgCsvService {
  TcgCsvService({http.Client? client}) : _client = client ?? http.Client();

  static const _base = 'https://tcgcsv.com/tcgplayer';
  static const _cacheTtl = Duration(hours: 24);
  static const _cacheVersion = 2;

  final http.Client _client;
  List<PriceResult>? _catalog;
  DateTime? _catalogAt;
  String? _catalogCategory;

  Future<List<PriceResult>> search(String query, String categoryName) async {
    final catalog = await _loadCatalog(categoryName);
    // Curly and straight apostrophes/quotes are treated the same (Kai'Sa).
    String norm(String s) =>
        s.toLowerCase().replaceAll(RegExp(r"[\u2018\u2019\u02bc`´]"), "'");
    final tokens = norm(query)
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return [];
    final hits = catalog.where((r) {
      final hay = norm('${r.name} ${r.code} ${r.rarity} ${r.variant}');
      return tokens.every(hay.contains);
    }).toList()
      ..sort((a, b) {
        final byName = a.name.compareTo(b.name);
        return byName != 0 ? byName : a.variant.compareTo(b.variant);
      });
    DebugLog.text(
        'tcgplayer_search.txt',
        '"$query" in "$categoryName" (${catalog.length} listings): '
            '${hits.length} hits\n'
            '${hits.take(5).map((h) => '${h.code} | ${h.name} | ${h.variant} | \$${h.sourcePrice}').join('\n')}');
    return hits.take(60).toList();
  }

  /// Forces a fresh download on the next search.
  Future<void> clearCache() async {
    _catalog = null;
    final f = await _cacheFile();
    if (await f.exists()) await f.delete();
  }

  Future<List<PriceResult>> _loadCatalog(String categoryName) async {
    final fresh = _catalogAt != null &&
        DateTime.now().difference(_catalogAt!) < _cacheTtl &&
        _catalogCategory == categoryName;
    if (_catalog != null && fresh) return _catalog!;

    final file = await _cacheFile();
    List<PriceResult>? cached;
    DateTime? cachedAt;
    if (await file.exists()) {
      try {
        final j = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        // Older saved copies have no card pictures: download again.
        if (j['category'] == categoryName && j['v'] == _cacheVersion) {
          cachedAt = DateTime.parse(j['at'] as String);
          cached = (j['cards'] as List)
              .map((e) => PriceResult.fromJson(e as Map<String, dynamic>))
              .toList();
        }
      } catch (_) {
        // Corrupt cache: re-download.
      }
    }

    // tcgcsv updates once a day. Use the saved copy for 24 hours; after
    // that, re-download only if last-updated.txt says there is newer data.
    if (cached != null && cachedAt != null) {
      var usable = DateTime.now().difference(cachedAt) < _cacheTtl;
      if (!usable) {
        final updated = await _lastUpdated();
        usable = updated != null && !updated.isAfter(cachedAt);
        if (usable) {
          cachedAt = DateTime.now(); // checked: still current
          await _writeCache(file, categoryName, cached, cachedAt);
        }
      }
      if (usable) {
        _catalog = cached;
        _catalogAt = cachedAt;
        _catalogCategory = categoryName;
        return cached;
      }
    }

    final cards = await _download(categoryName);
    _catalog = cards;
    _catalogAt = DateTime.now();
    _catalogCategory = categoryName;
    await _writeCache(file, categoryName, cards, _catalogAt!);
    return cards;
  }

  Future<void> _writeCache(File file, String category, List<PriceResult> cards,
      DateTime at) async {
    await file.writeAsString(jsonEncode({
      'at': at.toUtc().toIso8601String(),
      'category': category,
      'v': _cacheVersion,
      'cards': cards.map((c) => c.toJson()).toList(),
    }));
  }

  /// When tcgcsv last refreshed its data (null if it can't be read).
  Future<DateTime?> _lastUpdated() async {
    try {
      final res = await _get('https://tcgcsv.com/last-updated.txt');
      if (res.statusCode != 200) return null;
      return DateTime.tryParse(res.body.trim());
    } catch (_) {
      return null;
    }
  }

  Future<List<PriceResult>> _download(String categoryName) async {
    final categories = await _getResults('$_base/categories');
    final want = categoryName.toLowerCase();
    DebugLog.text('tcgplayer_categories.txt',
        categories.map((c) => '${c['categoryId']}\t${c['name']}').join('\n'));
    final cat = categories.cast<Map<String, dynamic>>().firstWhere(
          (c) =>
              '${c['name']} ${c['displayName']}'.toLowerCase().contains(want),
          orElse: () => throw Exception(
              'No TCGplayer category matching "$categoryName" on tcgcsv.com.'),
        );
    final catId = cat['categoryId'];

    final groups = await _getResults('$_base/$catId/groups');
    // One set at a time (tcgcsv asks for a pause between requests).
    final out = <PriceResult>[];
    for (final g in groups.cast<Map<String, dynamic>>()) {
      out.addAll(await _groupCards(catId, g));
    }
    return out;
  }

  Future<List<PriceResult>> _groupCards(
      Object catId, Map<String, dynamic> group) async {
    final gid = group['groupId'];
    final abbr = (group['abbreviation'] as String?)?.trim() ?? '';
    final results = [
      await _getResults('$_base/$catId/$gid/products'),
      await _getResults('$_base/$catId/$gid/prices'),
    ];
    final products = {
      for (final p in results[0].cast<Map<String, dynamic>>())
        p['productId']: p,
    };
    final out = <PriceResult>[];
    for (final price in results[1].cast<Map<String, dynamic>>()) {
      final p = products[price['productId']];
      if (p == null) continue;
      final value = (price['marketPrice'] ?? price['midPrice']) as num?;
      if (value == null) continue;
      final ext = {
        for (final e in (p['extendedData'] as List? ?? const []))
          (e as Map<String, dynamic>)['name']: e['value'],
      };
      final number = (ext['Number'] as String?)?.trim() ?? '';
      out.add(PriceResult(
        game: Game.riftbound,
        code: [abbr, number].where((s) => s.isNotEmpty).join(' '),
        name: (p['name'] as String?)?.trim() ?? '',
        rarity: (ext['Rarity'] as String?)?.trim() ?? '',
        variant: (price['subTypeName'] as String?)?.trim() ?? '',
        sourcePrice: value.toDouble(),
        currency: 'USD',
        sourceUrl: (p['url'] as String?) ?? '',
        imageUrl: (p['imageUrl'] as String?) ?? '',
      ));
    }
    return out;
  }

  /// tcgcsv blocks requests without an app-specific User-Agent (HTTP 401)
  /// and asks for ~100 ms between requests.
  static const _userAgent = 'TCGPriceTagger/0.2 (personal desktop app)';
  DateTime _lastRequest = DateTime.fromMillisecondsSinceEpoch(0);

  Future<http.Response> _get(String url) async {
    final wait = const Duration(milliseconds: 120) -
        DateTime.now().difference(_lastRequest);
    if (wait > Duration.zero) await Future<void>.delayed(wait);
    _lastRequest = DateTime.now();
    return _client.get(Uri.parse(url), headers: {'User-Agent': _userAgent});
  }

  Future<List<dynamic>> _getResults(String url) async {
    final res = await _get(url);
    if (res.statusCode != 200) {
      throw Exception('tcgcsv.com returned HTTP ${res.statusCode} for $url');
    }
    final j = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    return j['results'] as List? ?? const [];
  }

  Future<File> _cacheFile() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}${Platform.pathSeparator}tcgcsv_cache.json');
  }
}

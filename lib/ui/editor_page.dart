import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../debug_log.dart';
import '../exporter.dart';
import '../models.dart';
import '../pricing.dart';
import '../services/auto_pricer.dart';
import '../services/card_recognizer.dart';
import '../services/learned_store.dart';
import '../services/tcgcsv_service.dart';
import '../services/yuyutei_service.dart';
import '../settings.dart';
import 'price_dialog.dart';
import 'settings_panel.dart';
import 'tag_painter.dart';

extension on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}

class EditorPage extends StatefulWidget {
  const EditorPage({super.key, required this.settings});

  final AppSettings settings;

  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> {
  final _yuyutei = YuyuteiService();
  final _tcgcsv = TcgCsvService();
  final _recognizer = CardRecognizer();
  final _learned = LearnedStore();
  int _learnedCount = 0;

  @override
  void initState() {
    super.initState();
    _learned.load().then((_) {
      if (mounted) setState(() => _learnedCount = _learned.count);
    });
  }
  late final _autoPricer = AutoPricer(_yuyutei, _tcgcsv);

  bool _detecting = false;
  String _lastCost = '';
  String _detectStatus = '';
  late final _setHint = TextEditingController(text: widget.settings.setHint);

  Uint8List? _imageBytes;
  ui.Image? _image;
  String? _imageName;
  final List<PriceTag> _tags = [];
  String? _selectedId;
  int _nextId = 0;

  AppSettings get _s => widget.settings;

  @override
  void dispose() {
    _setHint.dispose();
    super.dispose();
  }

  static const _imageTypes = XTypeGroup(
    label: 'Images',
    extensions: ['jpg', 'jpeg', 'png', 'webp', 'bmp'],
  );

  // ---------- file actions ----------

  Future<void> _openPhoto() async {
    final file = await openFile(acceptedTypeGroups: [_imageTypes]);
    if (file == null) return;
    final bytes = await file.readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    setState(() {
      _image?.dispose();
      _imageBytes = bytes;
      _image = frame.image;
      _imageName = file.name;
      _tags.clear();
      _selectedId = null;
    });
  }

  Future<void> _export() async {
    final image = _image;
    if (image == null) return;
    final base = (_imageName ?? 'cards').replaceFirst(RegExp(r'\.[^.]+$'), '');
    final loc = await getSaveLocation(
      suggestedName: '${base}_priced.png',
      acceptedTypeGroups: const [
        XTypeGroup(label: 'PNG', extensions: ['png'])
      ],
    );
    if (loc == null) return;
    var path = loc.path;
    if (!path.toLowerCase().endsWith('.png')) path = '$path.png';
    final bytes = await renderExport(image, _tags, _s);
    await File(path).writeAsBytes(bytes);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Saved $path')),
    );
  }

  Future<void> _copySummary() async {
    final lines = [
      for (final t in _tags)
        // "Nami (SR) — ₱518/pc ×4", "Nami (SR) — ₱1,800/set (4pcs)":
        // the unit is always spelled out in the caption.
        '${t.cardName.isEmpty ? t.code : t.cardName}'
            '${t.rarity.isEmpty ? '' : ' (${t.rarity})'}'
            ' — ${tagText(t, _s, showQty: true, showUnit: true)}',
      'Total: ${_s.currencySymbol}${formatThousands(totalPhp(_tags))}',
    ];
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Price list copied to clipboard')),
    );
  }

  // ---------- tag actions ----------

  Future<void> _addTagAt(Offset normalized) async {
    final r = await PriceDialog.show(context,
        settings: _s, yuyutei: _yuyutei, tcgcsv: _tcgcsv);
    if (r == null) return;
    setState(() {
      final tag = PriceTag(
        id: '${_nextId++}',
        pos: normalized,
        pricePhp: r.pricePhp,
        qty: r.qty,
        cardName: r.cardName,
        code: r.code,
        rarity: r.rarity,
        source: r.source,
        sold: r.sold,
        unit: r.unit,
      );
      _tags.add(tag);
      _selectedId = tag.id;
    });
  }

  Future<void> _editTag(PriceTag t) async {
    setState(() => _selectedId = t.id);
    final r = await PriceDialog.show(context,
        settings: _s, yuyutei: _yuyutei, tcgcsv: _tcgcsv, initial: t);
    if (r == null) return;
    setState(() {
      t
        ..pricePhp = r.pricePhp
        ..qty = r.qty
        ..cardName = r.cardName
        ..code = r.code
        ..rarity = r.rarity
        ..source = r.source
        ..sold = r.sold
        ..unit = r.unit
        ..needsReview = false;
    });
    await _learnFrom(t);
  }

  /// Per pc <-> per set, converting the price (₱518/pc × 4 = ₱2,072/set).
  void _toggleUnit(PriceTag t) => setState(() {
        final to = t.unit == PriceUnit.pc ? PriceUnit.set : PriceUnit.pc;
        final p = t.pricePhp;
        final src = t.source;
        if (src != null && p == priceForUnit(src, t.unit, t.qty, _s)) {
          t.pricePhp = priceForUnit(src, to, t.qty, _s);
        } else if (p != null) {
          t.pricePhp = convertUnitPrice(p, t.unit, to, t.qty);
        }
        t.unit = to;
        _selectedId = t.id;
      });

  void _toggleSold(PriceTag t) => setState(() {
        t.sold = !t.sold;
        _selectedId = t.id;
      });

  /// True while a text box has the keyboard, so single-key shortcuts
  /// (S, Delete) don't fire while you type.
  bool get _typing {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  /// Remembers a corrected or confirmed auto-detected tag for next time:
  /// what was read, which listing it really is, and a crop of the card.
  Future<void> _learnFrom(PriceTag t) async {
    final src = t.source;
    final bytes = _imageBytes;
    if (src == null || !t.wasAutoDetected || bytes == null) return;
    try {
      final crop = await CardRecognizer.cropFromPhoto(bytes,
          x: t.pos.dx, y: t.pos.dy, w: t.readW, h: t.readH);
      await _learned.remember(src,
          readName: t.readName, readCode: t.readCode, crop: crop);
      if (!mounted) return;
      setState(() => _learnedCount = _learned.count);
      _snack('Learned: ${src.name} (${src.code} ${src.rarity}). '
          'Auto-detect will know this card next time.');
    } catch (_) {
      // Learning is a bonus; never block editing.
    }
  }

  void _clearTags() => setState(() {
        _tags.clear();
        _selectedId = null;
      });

  void _snack(String msg, {Duration duration = const Duration(seconds: 4)}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg), duration: duration));
  }

  /// Reads the photo with Claude, then looks up a price for every pile.
  Future<void> _autoDetect() async {
    final bytes = _imageBytes;
    if (bytes == null || _detecting) return;
    if (_s.anthropicApiKey.isEmpty) {
      _snack('Add your Claude API key under "Pricing & tag settings" first.');
      return;
    }
    setState(() {
      _detecting = true;
      _detectStatus = 'Reading the cards in the photo…';
    });
    try {
      await DebugLog.start();
      _recognizer.usage.clear();
      final photo = await _recognizer.prepare(bytes);
      final result = await _recognizer.recognize(
        photo,
        apiKey: _s.anthropicApiKey,
        model: _s.visionModel,
      );
      final game = result.game ?? _s.lastGame;
      _s.lastGame = game;
      await _s.save();
      final piles = result.piles;
      if (!mounted) return;
      setState(() => _detectStatus =
          'Found ${piles.length} piles. Looking up prices on ${game.sourceName}…');

      final prices = <int, PriceResult>{};
      final lookupErrors = <String>[];
      final hintSets = game.yuyuteiSlug == null
          ? const <String>[]
          : AutoPricer.parseSetHint(_setHint.text);
      final hintKeywords = AutoPricer.parseHintKeywords(_setHint.text);

      if (game.yuyuteiSlug == null) {
        // Riftbound / TCGplayer: rank the listings for each pile; a clear
        // winner is priced directly, close calls get the picture check
        // (TCGplayer has a picture for every listing, so alt art vs
        // regular is decided by the artwork).
        final photoSets = riftboundSetsInPhoto(piles);
        final hintTokens = _setHint.text
            .split(RegExp(r'[\s,;、]+'))
            .where((t) => t.isNotEmpty)
            .toList();
        final toCheck =
            <int, ({DetectedPile pile, List<PriceResult> prints})>{};
        final ranked = <int, List<(PriceResult, double)>>{};
        for (var i = 0; i < piles.length; i++) {
          final known =
              await _learned.matches(game, piles[i].name, piles[i].code);
          if (known.isNotEmpty) {
            prices[i] = known.first;
            continue;
          }
          final q = piles[i].name.isNotEmpty ? piles[i].name : piles[i].code;
          if (q.trim().isEmpty) continue;
          List<PriceResult> hits;
          try {
            hits = await _tcgcsv.search(q, _s.riftboundCategory);
          } catch (e) {
            // Don't hide it: a failing lookup otherwise looks like "no price".
            lookupErrors.add(e.toString().replaceFirst('Exception: ', ''));
            DebugLog.text('lookup_error_pile$i.txt', '$e');
            continue;
          }
          final r = rankRiftbound(piles[i], hits,
              photoSets: photoSets, hintTokens: hintTokens);
          if (r.isEmpty) continue;
          ranked[i] = r;
          DebugLog.text(
              'tcgplayer_rank_pile$i.txt',
              r.take(8).map((e) => '${e.$2.toStringAsFixed(2)}  '
                  '${e.$1.code} | ${e.$1.name} | ${e.$1.rarity} | '
                  '${e.$1.variant} | \$${e.$1.sourcePrice}').join('\n'));
          prices[i] = r.first.$1; // best guess until checked
          // One option per picture (foil and normal share a picture).
          final seenPics = <String>{};
          final options = [
            for (final e in r)
              if (e.$1.imageUrl.isNotEmpty && seenPics.add(e.$1.imageUrl)) e.$1,
          ].take(6).toList();
          final clear = r.length == 1 || r.first.$2 - r[1].$2 >= 1.0;
          if (!clear && options.length > 1) {
            toCheck[i] = (pile: piles[i], prints: options);
          }
        }
        if (toCheck.isNotEmpty) {
          if (!mounted) return;
          setState(() => _detectStatus =
              'Comparing ${toCheck.length} cards with TCGplayer pictures…');
          try {
            final res = await _recognizer.choosePrints(
              photo,
              toCheck,
              apiKey: _s.anthropicApiKey,
              model: _s.matchModel,
              sellerHint: _setHint.text,
              learnedPicture: _learned.pictureFor,
            );
            for (final i in res.compared) {
              final pick = res.chosen[i];
              if (pick == null) {
                prices.remove(i); // nothing matched: ₱? instead of a guess
                continue;
              }
              // Same picture, best-ranked variant (foil vs normal).
              prices[i] = ranked[i]!
                  .firstWhere((e) => e.$1.imageUrl == pick.imageUrl,
                      orElse: () => (pick, 0))
                  .$1;
            }
          } catch (e) {
            lookupErrors.add('Picture check failed: $e');
          }
        }
      } else {
        // 1. Load the card lists: your set hint first (SP reprints are
        //    listed there under their old numbers), then the sets from the
        //    codes Claude read.
        final pageSets = <String>{
          ...hintSets,
          ...AutoPricer.setsInPhoto(piles),
          // DON!! cards have their own page (promo DON) besides set pages.
          if (game == Game.onePiece && piles.any((p) => p.don)) 'DON',
        }.toList();
        if (!mounted) return;
        setState(() => _detectStatus =
            'Found ${piles.length} piles. Loading ${pageSets.join(', ')} from ${game.sourceName}…');
        final allCards = await _autoPricer.catalogFor(game, pageSets);

        // Also search Yuyu-tei by each card number read: finds promo-pack
        // and SP prints of that number from any set.
        final searched = <int, List<PriceResult>>{};
        await Future.wait([
          for (var i = 0; i < piles.length; i++)
            _yuyutei.searchCode(game, piles[i].code).then((r) {
              if (r.isNotEmpty) searched[i] = r;
            }),
        ]);

        // 2. Candidates per pile, found mainly by name.
        final cands = <int, List<PriceResult>>{};
        for (var i = 0; i < piles.length; i++) {
          final pool = [...allCards, ...?searched[i]];
          final c = piles[i].don
              ? donCandidatesFor(piles[i], pool,
                  hintSets: hintSets, hintKeywords: hintKeywords)
              : candidatesFor(piles[i], pool,
                  hintSets: hintSets, hintKeywords: hintKeywords);

          // Cards you corrected or confirmed before go first, with a
          // fresh price when the listing can be found again.
          final learned = <PriceResult>[];
          for (final l in await _learned.matches(
              game, piles[i].name, piles[i].code)) {
            final key = LearnedCard.keyOf(l);
            var fresh = pool.where((x) => LearnedCard.keyOf(x) == key).firstOrNull;
            fresh ??= (await _yuyutei.searchCode(game, l.code))
                .where((x) => LearnedCard.keyOf(x) == key)
                .firstOrNull;
            learned.add(fresh ?? l);
          }
          final keys = learned.map(LearnedCard.keyOf).toSet();
          final merged = [
            ...learned,
            ...c.where((x) => !keys.contains(LearnedCard.keyOf(x))),
          ].take(piles[i].don ? 8 : 7).toList();
          if (merged.isNotEmpty) cands[i] = merged;
        }

        // 2b. Still nothing (e.g. a promo whose P- number wasn't readable):
        //     search Yuyu-tei by the card's name. Promo listings usually have
        //     pictures, so the picture check can choose among them.
        final nameSearch = [
          for (var i = 0; i < piles.length; i++)
            if (!cands.containsKey(i) &&
                !piles[i].don &&
                piles[i].name.trim().isNotEmpty)
              i,
        ];
        if (nameSearch.isNotEmpty) {
          if (!mounted) return;
          setState(() => _detectStatus =
              'Searching Yuyu-tei by name for ${nameSearch.length} cards…');
          final byName = <String, List<PriceResult>>{};
          for (final i in nameSearch) {
            final n = piles[i].name.trim();
            byName[n] ??= await _yuyutei.searchWord(game, n);
            final c = candidatesFor(piles[i], byName[n]!,
                hintSets: hintSets, hintKeywords: hintKeywords, limit: 12);
            if (c.isNotEmpty) cands[i] = c;
          }
        }

        // 3. Piles with no name match: let Claude pick from the card list.
        final noMatch = {
          for (var i = 0; i < piles.length; i++)
            if (!cands.containsKey(i) && !piles[i].don) i: piles[i],
        };
        if (noMatch.isNotEmpty && allCards.isNotEmpty) {
          if (!mounted) return;
          setState(() => _detectStatus =
              'Looking up ${noMatch.length} unclear cards in the card list…');
          // Only the pages that can hold these cards (your hint, and the set
          // from each unclear pile's code), not every page loaded: a long
          // card list is the most expensive text we send.
          final listSets = <String>{
            ...hintSets.map((h) => h.toLowerCase()),
            for (final p in noMatch.values)
              if (AutoPricer.setPrefix(p.code) != null)
                AutoPricer.setPrefix(p.code)!.toLowerCase(),
          };
          final seenList = <String>{};
          final listCards = [
            for (final c in allCards)
              if (listSets.any((x) => c.sourceUrl.toLowerCase().endsWith('/s/$x')) &&
                  seenList.add('${c.code}|${c.rarity}|${c.name}'))
                c,
          ].take(400).toList();
          try {
            final matched = listCards.isEmpty
                ? <int, PriceResult>{}
                : await _recognizer.matchToCatalog(
                    photo,
                    noMatch,
                    listCards,
                    apiKey: _s.anthropicApiKey,
                    model: _s.matchModel,
                  );
            for (final e in matched.entries) {
              cands[e.key] =
                  allCards.where((c) => c.code == e.value.code).take(6).toList();
            }
          } catch (_) {}
        }

        // 4a. Certain matches skip the picture check: the code read matches
        //     exactly one listing, its name agrees, and that card has no
        //     other print (no parallel / SP / promo) among the candidates.
        for (final e in cands.entries.toList()) {
          final pile = piles[e.key];
          final code = YuyuteiService.normalizeCode(pile.code);
          if (code.isEmpty || pile.parallel || pile.sp || pile.don) continue;
          final sameCode = e.value.where((c) => c.code == code).toList();
          final allPrints = [
            ...e.value,
            ...?searched[e.key],
          ].where((c) => c.code == code).map((c) => '${c.rarity}|${c.name}').toSet();
          if (sameCode.length == 1 &&
              allPrints.length == 1 &&
              nameScore(sameCode.single.name, pile.name) >= 0.85) {
            prices[e.key] = sameCode.single;
            cands.remove(e.key);
          }
        }

        // 4. Picture check: every other candidate is compared with the
        //    photo. Only a confirmed match gets a price; "none match"
        //    stays ₱?.
        if (cands.isNotEmpty) {
          if (!mounted) return;
          setState(() => _detectStatus =
              'Comparing ${cands.length} cards with the store pictures…');
          var compared = <int>{};
          try {
            final res = await _recognizer.choosePrints(
              photo,
              {
                for (final e in cands.entries)
                  e.key: (pile: piles[e.key], prints: e.value),
              },
              apiKey: _s.anthropicApiKey,
              model: _s.matchModel,
              sellerHint: _setHint.text,
              learnedPicture: _learned.pictureFor,
            );
            prices.addAll(res.chosen);
            compared = res.compared;
          } catch (_) {}
          // No store pictures (or the check failed): best guess instead.
          for (final e in cands.entries) {
            if (!compared.contains(e.key) && !prices.containsKey(e.key)) {
              prices[e.key] = e.value.first;
            }
          }
        }
      }

      DebugLog.text(
          'summary.tsv',
          [
            for (var i = 0; i < piles.length; i++)
              [
                i,
                piles[i].code,
                piles[i].name,
                'parallel=${piles[i].parallel}',
                'sp=${piles[i].sp}',
                'qty=${piles[i].qty}',
                '-> ${prices[i]?.code ?? '-'} ${prices[i]?.rarity ?? ''} ${prices[i]?.sourcePrice ?? ''}',
              ].join('\t'),
          ].join('\n'));

      final newTags = <PriceTag>[];
      for (var i = 0; i < piles.length; i++) {
        final pile = piles[i];
        final r = prices[i];
        newTags.add(PriceTag(
          id: '${_nextId++}',
          pos: Offset(pile.x, pile.y),
          pricePhp:
              r == null ? null : priceForUnit(r, _s.defaultUnit, pile.qty, _s),
          unit: _s.defaultUnit,
          qty: pile.qty,
          cardName: r?.name ?? pile.name,
          code: r?.code ?? pile.code,
          rarity: r == null
              ? ''
              : [r.rarity, r.variant].where((x) => x.isNotEmpty).join(' '),
          source: r,
          needsReview: true,
          readName: pile.name,
          readCode: pile.code,
          readW: pile.w,
          readH: pile.h,
        ));
      }
      if (!mounted) return;
      setState(() {
        // Replace unchecked tags from an earlier auto-detect run; keep tags
        // you added or already checked/edited.
        _tags.removeWhere((t) => t.needsReview);
        _tags.addAll(newTags);
      });
      final missing = piles.length - prices.length;
      final spNoHint = hintSets.isEmpty &&
          game.yuyuteiSlug != null &&
          piles.any((p) => p.sp);
      final cost = _recognizer.usage.summary(usdToPhp: _s.usdToPhp);
      setState(() => _lastCost = 'Last auto-detect: $cost');
      DebugLog.text('api_usage.txt', '$cost\n${_recognizer.usage.details()}');
      _snack('$cost\n'
          '${lookupErrors.isEmpty ? '' : 'Price lookup failed for ${lookupErrors.length} cards: ${lookupErrors.first}\n'}'
          'Detected ${piles.length} piles, priced ${prices.length}'
          '${missing > 0 ? ', $missing need a price (₱?)' : ''}. '
          '${spNoHint ? 'SP cards found: type the set they came from in "Set hint" (e.g. EB05) and run again. ' : ''}'
          'Orange tags are auto-detected: double-click to check or fix.',
          duration: const Duration(seconds: 10));
    } catch (e) {
      if (_recognizer.usage.requests.isNotEmpty && mounted) {
        setState(() => _lastCost = 'Last auto-detect (failed): '
            '${_recognizer.usage.summary(usdToPhp: _s.usdToPhp)}');
      }
      _snack(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _detecting = false);
    }
  }

  void _deleteTag(PriceTag t) => setState(() {
        _tags.remove(t);
        if (_selectedId == t.id) _selectedId = null;
      });

  void _recalculate() {
    var n = 0;
    setState(() {
      for (final t in _tags) {
        final src = t.source;
        if (src == null) continue;
        t.pricePhp = priceForUnit(src, t.unit, t.qty, _s);
        n++;
      }
    });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(n == 0
          ? 'No auto-priced tags to update (hand-typed prices stay as they are).'
          : 'Updated $n tag${n == 1 ? '' : 's'} with the current settings.'),
    ));
  }

  // ---------- build ----------

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyO, control: true):
            _openPhoto,
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): _export,
      },
      // Single keys (S, Delete) are handled here instead of as shortcuts:
      // a shortcut would swallow the key even inside a text box. This only
      // acts when no text box is being typed in, and otherwise lets the key
      // through ("ignored") so typing "s" or deleting text works normally.
      child: Focus(
        autofocus: true,
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent || _typing) return KeyEventResult.ignored;
          final mods = HardwareKeyboard.instance;
          if (mods.isControlPressed || mods.isAltPressed || mods.isMetaPressed) {
            return KeyEventResult.ignored;
          }
          final t = _tags.where((t) => t.id == _selectedId).firstOrNull;
          if (t == null) return KeyEventResult.ignored;
          if (event.logicalKey == LogicalKeyboardKey.delete) {
            _deleteTag(t);
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.keyS) {
            _toggleSold(t);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Scaffold(
          body: Row(
            children: [
              Expanded(child: _buildCanvas(context)),
              const VerticalDivider(width: 1),
              SizedBox(width: 380, child: _buildSidePanel(context)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCanvas(BuildContext context) {
    final image = _image;
    if (image == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.style_outlined, size: 72),
            const SizedBox(height: 12),
            const Text('Open a photo of the cards you are selling'),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _openPhoto,
              icon: const Icon(Icons.folder_open),
              label: const Text('Open photo  (Ctrl+O)'),
            ),
          ],
        ),
      );
    }

    return Container(
      color: const Color(0xFF1E1E1E),
      padding: const EdgeInsets.all(16),
      child: LayoutBuilder(builder: (context, box) {
        // Fit the image inside the available space (like BoxFit.contain).
        final iw = image.width.toDouble(), ih = image.height.toDouble();
        final scale = (box.maxWidth / iw) < (box.maxHeight / ih)
            ? box.maxWidth / iw
            : box.maxHeight / ih;
        final dw = iw * scale, dh = ih * scale;
        final fontSize = dw * kTagFontFraction * _s.tagScale;

        return Center(
          child: SizedBox(
            width: dw,
            height: dh,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: GestureDetector(
                    onTapUp: (d) => _addTagAt(Offset(
                      d.localPosition.dx / dw,
                      d.localPosition.dy / dh,
                    )),
                    child: MouseRegion(
                      cursor: SystemMouseCursors.precise,
                      child: Image.memory(_imageBytes!,
                          fit: BoxFit.fill, gaplessPlayback: true),
                    ),
                  ),
                ),
                for (final t in _tags) _buildTag(t, dw, dh, fontSize),
                if (_detecting)
                  Positioned.fill(
                    child: ColoredBox(
                      color: Colors.black54,
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const CircularProgressIndicator(),
                            const SizedBox(height: 16),
                            Text(_detectStatus,
                                style: const TextStyle(color: Colors.white)),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      }),
    );
  }

  Widget _buildTag(PriceTag t, double dw, double dh, double fontSize) {
    final text = tagText(t, _s);
    final size = measureTag(text, fontSize);
    // Extra room so the selection outline and shadow aren't clipped.
    final hit = Size(size.width + fontSize * 0.4, size.height + fontSize * 0.4);
    return Positioned(
      left: t.pos.dx * dw - hit.width / 2,
      top: t.pos.dy * dh - hit.height / 2,
      width: hit.width,
      height: hit.height,
      child: MouseRegion(
        cursor: SystemMouseCursors.move,
        child: Tooltip(
          message: [t.cardName, t.code, t.rarity]
                  .where((s) => s.isNotEmpty)
                  .join(' · ')
                  .ifEmpty('Price tag'),
          waitDuration: const Duration(milliseconds: 600),
          child: GestureDetector(
            onTap: () => setState(() => _selectedId = t.id),
            onDoubleTap: () => _editTag(t),
            onSecondaryTap: () => _deleteTag(t),
            onPanStart: (_) => setState(() => _selectedId = t.id),
            onPanUpdate: (d) => setState(() {
              t.pos = Offset(
                (t.pos.dx + d.delta.dx / dw).clamp(0.0, 1.0),
                (t.pos.dy + d.delta.dy / dh).clamp(0.0, 1.0),
              );
            }),
            child: CustomPaint(
              painter: TagPainter(
                text: text,
                fontSize: fontSize,
                background: Color(tagColorFor(t, _s)),
                textColor: Color(_s.tagTextColor),
                selected: t.id == _selectedId,
                needsReview: t.needsReview,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSidePanel(BuildContext context) {
    final theme = Theme.of(context);
    final hasImage = _image != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Text('TCG Price Tagger', style: theme.textTheme.titleLarge),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _openPhoto,
                icon: const Icon(Icons.folder_open),
                label: const Text('Open'),
              ),
              FilledButton.icon(
                onPressed: hasImage ? _export : null,
                icon: const Icon(Icons.save_alt),
                label: const Text('Export PNG'),
              ),
              OutlinedButton.icon(
                onPressed: _tags.isEmpty ? null : _copySummary,
                icon: const Icon(Icons.copy),
                label: const Text('Copy list'),
              ),
              FilledButton.tonalIcon(
                onPressed: hasImage && !_detecting ? _autoDetect : null,
                icon: const Icon(Icons.auto_awesome),
                label: const Text('Auto-detect prices'),
              ),
              TextButton.icon(
                onPressed: _tags.isEmpty || _detecting ? null : _clearTags,
                icon: const Icon(Icons.delete_sweep_outlined),
                label: const Text('Clear tags'),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: TextField(
            controller: _setHint,
            onChanged: (t) {
              _s.setHint = t.trim();
              _s.save();
            },
            decoration: const InputDecoration(
              labelText: 'Set / pack hint for Auto-detect (optional)',
              hintText: 'e.g. EB05   or   EX Vol.5   or   EB05, OP14',
              helperText: 'Set codes or words from the product name. '
                  'Needed for SP and promo cards.',
              isDense: true,
              border: OutlineInputBorder(),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text(
            hasImage
                ? 'Click a card to add a price. Drag tags to move them. '
                    'Double-click to edit, S to mark sold, right-click or Delete to remove.'
                : 'Open a photo to start.',
            style: theme.textTheme.bodySmall,
          ),
        ),
        if (_lastCost.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Text(_lastCost,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.primary)),
          ),
        const Divider(),
        Expanded(
          child: _tags.isEmpty
              ? Center(
                  child: Text('No tags yet',
                      style: TextStyle(color: theme.hintColor)))
              : ListView.builder(
                  itemCount: _tags.length,
                  itemBuilder: (_, i) {
                    final t = _tags[i];
                    final sub = [t.code, t.rarity]
                        .where((s) => s.isNotEmpty)
                        .join(' · ');
                    return ListTile(
                      dense: true,
                      selected: t.id == _selectedId,
                      leading: CircleAvatar(
                        radius: 14,
                        backgroundColor:
                            t.needsReview ? Colors.orange.shade700 : null,
                        child: Text('${i + 1}',
                            style: const TextStyle(fontSize: 12)),
                      ),
                      title: Text(t.cardName.isEmpty
                          ? (t.code.isEmpty ? 'Card' : t.code)
                          : t.cardName),
                      subtitle: Text(
                        [
                          if (sub.isNotEmpty) sub,
                          if (t.sold) 'sold',
                          if (t.needsReview) 'auto-detected, check',
                          if (t.source == null && t.pricePhp != null)
                            'manual price',
                        ].join('  ·  '),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(tagText(t, _s),
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: t.sold ? theme.disabledColor : null,
                              )),
                          IconButton(
                            tooltip: t.unit == PriceUnit.set
                                ? 'Per set: change to per pc'
                                : 'Per pc: change to per set',
                            isSelected: t.unit == PriceUnit.set,
                            icon: const Icon(Icons.style_outlined, size: 18),
                            selectedIcon: const Icon(Icons.layers, size: 18),
                            onPressed: t.sold ? null : () => _toggleUnit(t),
                          ),
                          IconButton(
                            tooltip: t.sold
                                ? 'Mark as for sale (S)'
                                : 'Mark as sold (S)',
                            isSelected: t.sold,
                            icon: const Icon(Icons.sell_outlined, size: 18),
                            selectedIcon: const Icon(Icons.sell, size: 18),
                            onPressed: () => _toggleSold(t),
                          ),
                          IconButton(
                            tooltip: 'Delete',
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () => _deleteTag(t),
                          ),
                        ],
                      ),
                      onTap: () => _editTag(t),
                    );
                  },
                ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Row(
            children: [
              Text(
                  '${totalQty(_tags)} cards'
                  '${soldQty(_tags) > 0 ? ' · ${soldQty(_tags)} sold' : ''}',
                  style: theme.textTheme.bodyMedium),
              const Spacer(),
              Text(
                'Total ${_s.currencySymbol}${formatThousands(totalPhp(_tags))}',
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w800),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        SettingsPanel(
          settings: _s,
          onChanged: () {
            _s.save();
            setState(() {});
          },
          onRecalculate: _tags.isEmpty ? null : _recalculate,
          learnedCount: _learnedCount,
          onForgetLearned: () async {
            await _learned.clear();
            if (!mounted) return;
            setState(() => _learnedCount = 0);
            _snack('Forgot all learned cards.');
          },
          onRefreshCatalog: () async {
            await _tcgcsv.clearCache();
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                content: Text(
                    'TCGplayer prices will be re-downloaded on the next Riftbound search.')));
          },
        ),
      ],
    );
  }
}

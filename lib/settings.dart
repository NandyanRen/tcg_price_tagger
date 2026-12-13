import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

class AppSettings {
  /// Yuyu-tei yen price × this = your peso price. (1,480 yen × 0.35 = ₱518)
  double yuyuteiMultiplier;

  /// TCGplayer USD × this = pesos.
  double usdToPhp;

  /// Extra multiplier on top of the converted TCGplayer price.
  double tcgplayerMultiplier;

  /// Round final prices to the nearest N pesos (1 = no rounding).
  int roundTo;

  /// Tag size relative to the image width.
  double tagScale;

  int tagColor;
  int tagTextColor;
  bool showQtyOnTag;
  bool exportTotal;
  String currencySymbol;

  /// TCGplayer category name to look up on tcgcsv.com.
  String riftboundCategory;

  Game lastGame;

  /// Claude API key for photo recognition (console.anthropic.com).
  String anthropicApiKey;
  /// Model that reads the photo (needs to be strong).
  String visionModel;

  /// Model for the simpler steps: picking from the card list and the
  /// picture check (comparing crops with store pictures).
  String matchModel;

  /// Bumped when defaults change, to migrate saved settings.
  int settingsVersion;

  /// Last set hint used for auto-detect (e.g. "EB05").
  String setHint;

  /// Text and color of tags marked as sold.
  String soldLabel;
  int soldColor;

  /// Unit for new tags, the text after the price for each unit, and
  /// whether to show it on tags.
  PriceUnit defaultUnit;
  String perPcLabel;
  String perSetLabel;
  bool showUnitOnTag;

  AppSettings({
    this.yuyuteiMultiplier = 0.35,
    this.usdToPhp = 58,
    this.tcgplayerMultiplier = 1.0,
    this.roundTo = 1,
    this.tagScale = 1.0,
    this.tagColor = 0xE6D32F2F,
    this.tagTextColor = 0xFFFFFFFF,
    this.showQtyOnTag = true,
    this.exportTotal = false,
    this.currencySymbol = '₱',
    this.riftboundCategory = 'Riftbound',
    this.lastGame = Game.onePiece,
    this.anthropicApiKey = '',
    this.visionModel = 'claude-sonnet-5-5',
    this.matchModel = 'claude-haiku-5-5',
    this.settingsVersion = 2,
    this.setHint = '',
    this.soldLabel = 'SOLD',
    this.soldColor = 0xE6424242,
    this.defaultUnit = PriceUnit.pc,
    this.perPcLabel = '/pc',
    this.perSetLabel = '/set',
    this.showUnitOnTag = true,
  });

  Map<String, dynamic> toJson() => {
        'yuyuteiMultiplier': yuyuteiMultiplier,
        'usdToPhp': usdToPhp,
        'tcgplayerMultiplier': tcgplayerMultiplier,
        'roundTo': roundTo,
        'tagScale': tagScale,
        'tagColor': tagColor,
        'tagTextColor': tagTextColor,
        'showQtyOnTag': showQtyOnTag,
        'exportTotal': exportTotal,
        'currencySymbol': currencySymbol,
        'riftboundCategory': riftboundCategory,
        'lastGame': lastGame.name,
        'anthropicApiKey': anthropicApiKey,
        'visionModel': visionModel,
        'matchModel': matchModel,
        'settingsVersion': settingsVersion,
        'setHint': setHint,
        'soldLabel': soldLabel,
        'soldColor': soldColor,
        'defaultUnit': defaultUnit.name,
        'perPcLabel': perPcLabel,
        'perSetLabel': perSetLabel,
        'showUnitOnTag': showUnitOnTag,
      };

  factory AppSettings.fromJson(Map<String, dynamic> j) {
    final d = AppSettings();
    double dbl(String k, double def) => (j[k] as num?)?.toDouble() ?? def;
    return AppSettings(
      yuyuteiMultiplier: dbl('yuyuteiMultiplier', d.yuyuteiMultiplier),
      usdToPhp: dbl('usdToPhp', d.usdToPhp),
      tcgplayerMultiplier: dbl('tcgplayerMultiplier', d.tcgplayerMultiplier),
      roundTo: (j['roundTo'] as num?)?.toInt() ?? d.roundTo,
      tagScale: dbl('tagScale', d.tagScale),
      tagColor: (j['tagColor'] as num?)?.toInt() ?? d.tagColor,
      tagTextColor: (j['tagTextColor'] as num?)?.toInt() ?? d.tagTextColor,
      showQtyOnTag: j['showQtyOnTag'] as bool? ?? d.showQtyOnTag,
      exportTotal: j['exportTotal'] as bool? ?? d.exportTotal,
      currencySymbol: j['currencySymbol'] as String? ?? d.currencySymbol,
      // Only a Riftbound category makes sense here; an edited value like
      // "One Piece" made every Riftbound lookup search the wrong catalog.
      riftboundCategory: ((j['riftboundCategory'] as String?) ?? '')
              .toLowerCase()
              .contains('riftbound')
          ? j['riftboundCategory'] as String
          : d.riftboundCategory,
      lastGame: Game.values.asNameMap()[j['lastGame']] ?? d.lastGame,
      anthropicApiKey: j['anthropicApiKey'] as String? ?? d.anthropicApiKey,
      visionModel: _migrateVision(j),
      matchModel: j['matchModel'] as String? ?? d.matchModel,
      settingsVersion: 2,
      setHint: j['setHint'] as String? ?? d.setHint,
      soldLabel: j['soldLabel'] as String? ?? d.soldLabel,
      soldColor: (j['soldColor'] as num?)?.toInt() ?? d.soldColor,
      defaultUnit:
          PriceUnit.values.asNameMap()[j['defaultUnit']] ?? d.defaultUnit,
      perPcLabel: j['perPcLabel'] as String? ?? d.perPcLabel,
      perSetLabel: j['perSetLabel'] as String? ?? d.perSetLabel,
      showUnitOnTag: j['showUnitOnTag'] as bool? ?? d.showUnitOnTag,
    );
  }

  /// Version 1 defaulted to Opus for every step. Version 2 uses Sonnet to
  /// read the photo and Haiku for the rest; a saved Opus left at the old
  /// default moves to Sonnet, a model you chose yourself is kept.
  static String _migrateVision(Map<String, dynamic> j) {
    final saved = j['visionModel'] as String?;
    final version = (j['settingsVersion'] as num?)?.toInt() ?? 1;
    if (saved == null) return 'claude-sonnet-5-5';
    if (version < 2 && saved == 'claude-opus-5-5') return 'claude-sonnet-5-5';
    return saved;
  }

  static const _key = 'app_settings_v1';

  static Future<AppSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return AppSettings();
    try {
      return AppSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return AppSettings();
    }
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(toJson()));
  }
}

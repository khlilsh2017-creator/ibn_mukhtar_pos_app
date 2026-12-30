import 'package:shared_preferences/shared_preferences.dart';

class PromoTier {
  final double minPrice;
  final double maxPrice;
  final double rate;
  final double step;
  final double minDisc;

  const PromoTier({
    required this.minPrice,
    required this.maxPrice,
    required this.rate,
    required this.step,
    required this.minDisc,
  });

  bool matches(double price) => price >= minPrice && price < maxPrice;
}

class PromoItemDisplayResult {
  final double priceBefore;
  final double priceAfter;
  final double unitSaving;
  final double lineSaving;
  final double grossLine;
  final double netLine;
  final bool isPromoApplied;
  final bool hasManualDiscount;

  const PromoItemDisplayResult({
    required this.priceBefore,
    required this.priceAfter,
    required this.unitSaving,
    required this.lineSaving,
    required this.grossLine,
    required this.netLine,
    required this.isPromoApplied,
    required this.hasManualDiscount,
  });
}

class PromoInvoiceDisplaySummary {
  final double grossBeforeDiscounts;
  final double productsDiscountTotal;
  final double invoiceDiscount;
  final double deliveryFee;
  final double netFinalTotal;

  const PromoInvoiceDisplaySummary({
    required this.grossBeforeDiscounts,
    required this.productsDiscountTotal,
    required this.invoiceDiscount,
    required this.deliveryFee,
    required this.netFinalTotal,
  });
}

class SmartPromoSettings {
  final bool posEnabled;
  final bool orderEnabled;
  final String level;

  const SmartPromoSettings({
    required this.posEnabled,
    required this.orderEnabled,
    required this.level,
  });
}

/// Display-only Smart Promo Pricing layer («عرض التوفير الذكي»).
/// Matches IbnMukhtarPOS-Dev server and web tiers 100%.
/// NEVER alters real unit_price, manual discount, cost, profit, or net totals.
class SmartPromoPricing {
  static const String levelLight = 'light';
  static const String levelBalanced = 'balanced';
  static const String levelStrong = 'strong';

  static const String prefPosEnabled = 'smart_promo_pos_enabled';
  static const String prefOrderEnabled = 'smart_promo_order_enabled';
  static const String prefLevel = 'smart_promo_level';

  static const double minEligiblePrice = 300.0;

  static const Map<String, List<PromoTier>> tiersByLevel = {
    levelLight: [
      PromoTier(minPrice: 300, maxPrice: 1000, rate: 0.08, step: 50, minDisc: 50),
      PromoTier(minPrice: 1000, maxPrice: 3000, rate: 0.08, step: 100, minDisc: 100),
      PromoTier(minPrice: 3000, maxPrice: 10000, rate: 0.07, step: 250, minDisc: 250),
      PromoTier(minPrice: 10000, maxPrice: 50000, rate: 0.06, step: 500, minDisc: 500),
      PromoTier(minPrice: 50000, maxPrice: double.infinity, rate: 0.05, step: 1000, minDisc: 2000),
    ],
    levelBalanced: [
      PromoTier(minPrice: 300, maxPrice: 1000, rate: 0.12, step: 50, minDisc: 50),
      PromoTier(minPrice: 1000, maxPrice: 3000, rate: 0.12, step: 100, minDisc: 150),
      PromoTier(minPrice: 3000, maxPrice: 10000, rate: 0.10, step: 250, minDisc: 300),
      PromoTier(minPrice: 10000, maxPrice: 50000, rate: 0.09, step: 500, minDisc: 1000),
      PromoTier(minPrice: 50000, maxPrice: double.infinity, rate: 0.07, step: 1000, minDisc: 3000),
    ],
    levelStrong: [
      PromoTier(minPrice: 300, maxPrice: 1000, rate: 0.18, step: 50, minDisc: 100),
      PromoTier(minPrice: 1000, maxPrice: 3000, rate: 0.18, step: 100, minDisc: 200),
      PromoTier(minPrice: 3000, maxPrice: 10000, rate: 0.15, step: 250, minDisc: 500),
      PromoTier(minPrice: 10000, maxPrice: 50000, rate: 0.13, step: 500, minDisc: 1500),
      PromoTier(minPrice: 50000, maxPrice: double.infinity, rate: 0.11, step: 1000, minDisc: 5000),
    ],
  };

  static String normalizeLevel(String? level) {
    final l = (level ?? '').trim().toLowerCase();
    if (l == levelLight || l == levelBalanced || l == levelStrong) return l;
    return levelBalanced;
  }

  static String levelLabel(String level) {
    switch (normalizeLevel(level)) {
      case levelLight:
        return 'خفيف (6%–8%)';
      case levelStrong:
        return 'قوي (14%–18%)';
      case levelBalanced:
      default:
        return 'متوازن (10%–12%)';
    }
  }

  /// Computes clean integer anchor (before-discount display) price for [actualPrice].
  /// Returns `null` if [actualPrice] < 300 or invalid.
  static double? computeAnchorPrice(double actualPrice, [String level = levelBalanced]) {
    if (actualPrice.isNaN || actualPrice.isInfinite || actualPrice < minEligiblePrice) {
      return null;
    }
    final tiers = tiersByLevel[normalizeLevel(level)] ?? tiersByLevel[levelBalanced]!;
    PromoTier? tier;
    for (final t in tiers) {
      if (t.matches(actualPrice)) {
        tier = t;
        break;
      }
    }
    if (tier == null) return null;

    final raw = actualPrice * (1.0 + tier.rate);
    double anchor = (raw / tier.step).round() * tier.step;
    while (anchor - actualPrice < tier.minDisc) {
      anchor += tier.step;
    }
    anchor = anchor.ceilToDouble();
    if (anchor <= actualPrice + 0.001) return null;
    return anchor;
  }

  /// Resolves `display_original_price` for a single cart item:
  /// - Excluded (`null`) when disabled or when item has a manual discount (`manualDiscount > 0`).
  /// - Manually edited `unitPrice` is NOT excluded (computed from current `unitPrice`).
  static double? computeDisplayOriginalPrice({
    required double unitPrice,
    double manualDiscount = 0.0,
    required bool enabled,
    String level = levelBalanced,
  }) {
    if (!enabled) return null;
    if (manualDiscount > 0.0001) return null;
    return computeAnchorPrice(unitPrice, level);
  }

  /// Resolves print/display figures for a single invoice line.
  static PromoItemDisplayResult computeItemDisplayPricing({
    required double unitPrice,
    required double quantity,
    double manualDiscount = 0.0,
    double? displayOriginalPrice,
  }) {
    final safeQty = quantity > 0 ? quantity : 0.0;
    if (manualDiscount > 0.0001) {
      final after = (unitPrice - manualDiscount).clamp(0.0, double.infinity);
      final savingPerUnit = (unitPrice - after).clamp(0.0, double.infinity);
      return PromoItemDisplayResult(
        priceBefore: unitPrice,
        priceAfter: after,
        unitSaving: savingPerUnit,
        lineSaving: savingPerUnit * safeQty,
        grossLine: unitPrice * safeQty,
        netLine: after * safeQty,
        isPromoApplied: false,
        hasManualDiscount: true,
      );
    }
    if (displayOriginalPrice != null &&
        !displayOriginalPrice.isNaN &&
        !displayOriginalPrice.isInfinite &&
        displayOriginalPrice > unitPrice + 0.001) {
      final savingPerUnit = displayOriginalPrice - unitPrice;
      return PromoItemDisplayResult(
        priceBefore: displayOriginalPrice,
        priceAfter: unitPrice,
        unitSaving: savingPerUnit,
        lineSaving: savingPerUnit * safeQty,
        grossLine: displayOriginalPrice * safeQty,
        netLine: unitPrice * safeQty,
        isPromoApplied: true,
        hasManualDiscount: false,
      );
    }
    return PromoItemDisplayResult(
      priceBefore: unitPrice,
      priceAfter: unitPrice,
      unitSaving: 0.0,
      lineSaving: 0.0,
      grossLine: unitPrice * safeQty,
      netLine: unitPrice * safeQty,
      isPromoApplied: false,
      hasManualDiscount: false,
    );
  }

  /// Computes balanced invoice summary ensuring:
  /// `netFinalTotal == grossBeforeDiscounts - productsDiscountTotal - invoiceDiscount (+ deliveryFee)`.
  static PromoInvoiceDisplaySummary computeInvoiceDisplaySummary({
    required List<PromoItemDisplayResult> items,
    double invoiceDiscount = 0.0,
    double deliveryFee = 0.0,
    bool includeDeliveryInTotal = true,
  }) {
    double gross = 0.0;
    double prodDisc = 0.0;
    for (final it in items) {
      gross += it.grossLine;
      prodDisc += it.lineSaving;
    }
    final safeInvDisc = invoiceDiscount > 0 ? invoiceDiscount : 0.0;
    final safeDel = deliveryFee > 0 ? deliveryFee : 0.0;
    final net = (gross - prodDisc - safeInvDisc + (includeDeliveryInTotal ? safeDel : 0.0))
        .clamp(0.0, double.infinity);
    return PromoInvoiceDisplaySummary(
      grossBeforeDiscounts: gross,
      productsDiscountTotal: prodDisc,
      invoiceDiscount: safeInvDisc,
      deliveryFee: safeDel,
      netFinalTotal: net,
    );
  }

  /// Checks whether an existing sale/order record had Smart Promo Display enabled.
  static bool isPromoEnabledFromRecord(
    Map<String, dynamic>? record,
    List<Map<String, dynamic>> items,
  ) {
    if (record != null) {
      final v = record['promo_display_enabled'];
      if (v == true || v == 1 || v?.toString().trim() == '1' || v?.toString().trim().toLowerCase() == 'true') {
        return true;
      }
    }
    for (final it in items) {
      final dop = _toNullableDouble(it['display_original_price']);
      final up = _toNullableDouble(it['unit_price'] ?? it['price']) ?? 0.0;
      if (dop != null && dop > up + 0.001) return true;
    }
    return false;
  }

  static double? _toNullableDouble(dynamic v) {
    if (v == null) return null;
    if (v is num) return v.toDouble();
    final s = v.toString().trim();
    if (s.isEmpty) return null;
    return double.tryParse(s);
  }

  static Future<SmartPromoSettings> loadSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return SmartPromoSettings(
        posEnabled: prefs.getBool(prefPosEnabled) ?? false,
        orderEnabled: prefs.getBool(prefOrderEnabled) ?? false,
        level: normalizeLevel(prefs.getString(prefLevel)),
      );
    } catch (_) {
      return const SmartPromoSettings(
        posEnabled: false,
        orderEnabled: false,
        level: levelBalanced,
      );
    }
  }

  static Future<void> savePosEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(prefPosEnabled, value);
  }

  static Future<void> saveOrderEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(prefOrderEnabled, value);
  }

  static Future<void> saveLevel(String level) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(prefLevel, normalizeLevel(level));
  }
}

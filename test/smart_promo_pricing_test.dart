import 'package:flutter_test/flutter_test.dart';
import 'package:ibn_mukhtar_pos_app/core/utils/smart_promo_pricing.dart';

void main() {
  group('SmartPromoPricing.computeAnchorPrice - balanced (default)', () {
    test('returns null for prices below 300 or invalid values', () {
      expect(SmartPromoPricing.computeAnchorPrice(0, SmartPromoPricing.levelBalanced), isNull);
      expect(SmartPromoPricing.computeAnchorPrice(-500, SmartPromoPricing.levelBalanced), isNull);
      expect(SmartPromoPricing.computeAnchorPrice(200, SmartPromoPricing.levelBalanced), isNull);
      expect(SmartPromoPricing.computeAnchorPrice(299.99, SmartPromoPricing.levelBalanced), isNull);
      expect(SmartPromoPricing.computeAnchorPrice(double.nan, SmartPromoPricing.levelBalanced), isNull);
      expect(SmartPromoPricing.computeAnchorPrice(double.infinity, SmartPromoPricing.levelBalanced), isNull);
    });

    test('matches exact specification examples for balanced level', () {
      expect(SmartPromoPricing.computeAnchorPrice(800, SmartPromoPricing.levelBalanced), 900);
      expect(SmartPromoPricing.computeAnchorPrice(1000, SmartPromoPricing.levelBalanced), 1200);
      expect(SmartPromoPricing.computeAnchorPrice(1100, SmartPromoPricing.levelBalanced), 1300);
      expect(SmartPromoPricing.computeAnchorPrice(1300, SmartPromoPricing.levelBalanced), 1500);
      expect(SmartPromoPricing.computeAnchorPrice(4500, SmartPromoPricing.levelBalanced), 5000);
      expect(SmartPromoPricing.computeAnchorPrice(5750, SmartPromoPricing.levelBalanced), 6250);
      expect(SmartPromoPricing.computeAnchorPrice(15000, SmartPromoPricing.levelBalanced), 16500);
    });

    test('covers all 5 price tiers in balanced level without fractions', () {
      final samples = [300.0, 999.0, 1000.0, 2999.0, 3000.0, 9999.0, 10000.0, 49999.0, 50000.0, 120000.0];
      for (final p in samples) {
        final anchor = SmartPromoPricing.computeAnchorPrice(p, SmartPromoPricing.levelBalanced);
        expect(anchor, isNotNull, reason: 'Price $p should produce anchor');
        expect(anchor! % 1, 0, reason: 'Anchor $anchor for $p must be clean integer');
        expect(anchor, greaterThan(p));
      }
    });
  });

  group('SmartPromoPricing.computeAnchorPrice - light & strong levels', () {
    test('light level covers all 5 tiers with minimum discounts', () {
      expect(SmartPromoPricing.computeAnchorPrice(500, SmartPromoPricing.levelLight), 550);
      expect(SmartPromoPricing.computeAnchorPrice(1000, SmartPromoPricing.levelLight), 1100);
      expect(SmartPromoPricing.computeAnchorPrice(4000, SmartPromoPricing.levelLight), 4250);
      expect(SmartPromoPricing.computeAnchorPrice(15000, SmartPromoPricing.levelLight), 16000);
      expect(SmartPromoPricing.computeAnchorPrice(60000, SmartPromoPricing.levelLight), 63000);
    });

    test('strong level covers all 5 tiers with minimum discounts', () {
      expect(SmartPromoPricing.computeAnchorPrice(500, SmartPromoPricing.levelStrong), 600);
      expect(SmartPromoPricing.computeAnchorPrice(1000, SmartPromoPricing.levelStrong), 1200);
      expect(SmartPromoPricing.computeAnchorPrice(4000, SmartPromoPricing.levelStrong), 4500);
      expect(SmartPromoPricing.computeAnchorPrice(15000, SmartPromoPricing.levelStrong), 17000);
      expect(SmartPromoPricing.computeAnchorPrice(60000, SmartPromoPricing.levelStrong), 67000);
    });

    test('strong >= balanced >= light for representative prices', () {
      for (final p in [500.0, 1500.0, 5000.0, 20000.0, 75000.0]) {
        final l = SmartPromoPricing.computeAnchorPrice(p, SmartPromoPricing.levelLight)!;
        final b = SmartPromoPricing.computeAnchorPrice(p, SmartPromoPricing.levelBalanced)!;
        final s = SmartPromoPricing.computeAnchorPrice(p, SmartPromoPricing.levelStrong)!;
        expect(b, greaterThanOrEqualTo(l));
        expect(s, greaterThanOrEqualTo(b));
      }
    });
  });

  group('Exclusion rules & Invoice accounting balance', () {
    test('excludes item with manual discount > 0', () {
      final dop = SmartPromoPricing.computeDisplayOriginalPrice(
        unitPrice: 4500,
        manualDiscount: 200,
        enabled: true,
        level: SmartPromoPricing.levelBalanced,
      );
      expect(dop, isNull);
    });

    test('does NOT exclude manually edited unit price when manualDiscount == 0', () {
      // Suppose catalog price was 5000 and cashier edited unit price to 4500 without discount
      final dop = SmartPromoPricing.computeDisplayOriginalPrice(
        unitPrice: 4500,
        manualDiscount: 0,
        enabled: true,
        level: SmartPromoPricing.levelBalanced,
      );
      expect(dop, 5000);
    });

    test('returns null when disabled', () {
      final dop = SmartPromoPricing.computeDisplayOriginalPrice(
        unitPrice: 4500,
        manualDiscount: 0,
        enabled: false,
        level: SmartPromoPricing.levelBalanced,
      );
      expect(dop, isNull);
    });

    test('invoice equation balances exactly with mixed promo, manual item discount, separate invoice discount, and delivery', () {
      // Item 1: promo applied (actual 4500 x 2 = 9000, anchor 5000 x 2 = 10000, saving = 1000)
      final dop1 = SmartPromoPricing.computeDisplayOriginalPrice(
        unitPrice: 4500,
        manualDiscount: 0,
        enabled: true,
      );
      final line1 = SmartPromoPricing.computeItemDisplayPricing(
        unitPrice: 4500,
        quantity: 2,
        manualDiscount: 0,
        displayOriginalPrice: dop1,
      );
      expect(line1.isPromoApplied, isTrue);
      expect(line1.priceBefore, 5000);
      expect(line1.priceAfter, 4500);
      expect(line1.lineSaving, 1000);

      // Item 2: manual item discount (unit 2000, manual discount 300, qty 1 => actual net 1700)
      final dop2 = SmartPromoPricing.computeDisplayOriginalPrice(
        unitPrice: 2000,
        manualDiscount: 300,
        enabled: true,
      );
      expect(dop2, isNull);
      final line2 = SmartPromoPricing.computeItemDisplayPricing(
        unitPrice: 2000,
        quantity: 1,
        manualDiscount: 300,
        displayOriginalPrice: dop2,
      );
      expect(line2.isPromoApplied, isFalse);
      expect(line2.hasManualDiscount, isTrue);
      expect(line2.priceBefore, 2000);
      expect(line2.priceAfter, 1700);
      expect(line2.lineSaving, 300);

      // Item 3: below 300 (actual 200 x 3 = 600, no promo)
      final dop3 = SmartPromoPricing.computeDisplayOriginalPrice(
        unitPrice: 200,
        manualDiscount: 0,
        enabled: true,
      );
      expect(dop3, isNull);
      final line3 = SmartPromoPricing.computeItemDisplayPricing(
        unitPrice: 200,
        quantity: 3,
        manualDiscount: 0,
        displayOriginalPrice: dop3,
      );
      expect(line3.lineSaving, 0);

      // Real net subtotal = 9000 + 1700 + 600 = 11300
      // Separate manual invoice discount = 500
      // Delivery fee = 1000 (not part of promo)
      // Real net final total = 11300 - 500 + 1000 = 11800
      const realNetTotal = 9000.0 + 1700.0 + 600.0 - 500.0 + 1000.0;
      final summary = SmartPromoPricing.computeInvoiceDisplaySummary(
        items: [line1, line2, line3],
        invoiceDiscount: 500,
        deliveryFee: 1000,
        includeDeliveryInTotal: true,
      );

      expect(summary.grossBeforeDiscounts, 10000 + 2000 + 600); // 12600
      expect(summary.productsDiscountTotal, 1000 + 300 + 0); // 1300
      expect(summary.invoiceDiscount, 500);
      expect(summary.deliveryFee, 1000);
      expect(summary.netFinalTotal, realNetTotal); // 11800 exact!
      expect(
        summary.grossBeforeDiscounts - summary.productsDiscountTotal - summary.invoiceDiscount + summary.deliveryFee,
        summary.netFinalTotal,
      );
    });
  });
}

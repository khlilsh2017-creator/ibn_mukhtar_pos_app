import 'package:flutter/material.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../core/local_store.dart';

/// Shared truthy helper for backend flags (`1`, `true`, `'1'`, `'true'`).
bool isTruthyFlag(dynamic v) {
  if (v == true || v == 1) return true;
  final s = (v ?? '').toString().trim().toLowerCase();
  return s == '1' || s == 'true';
}

/// True when the product is an independent variants product (`is_set == 1 && variant_mode == 'variants'`).
/// Such products MUST NEVER be sold as `full_set`; a specific `variant_id` with `sale_mode: 'size'` is required.
bool isIndependentVariants(Map<String, dynamic> p) {
  return isTruthyFlag(p['is_set']) &&
      (p['variant_mode'] ?? '').toString().trim().toLowerCase() == 'variants';
}

/// True when the product is a nested set (`is_set == 1` and `variant_mode != 'variants'`).
bool isNestedSet(Map<String, dynamic> p) {
  return isTruthyFlag(p['is_set']) && !isIndependentVariants(p);
}

/// True when the product is a bundle/offer (`is_bundle == 1`).
bool isBundleProduct(Map<String, dynamic> p) {
  return isTruthyFlag(p['is_bundle']);
}

/// Returns the true displayable stock for any product type:
/// - Bundle: `available_bundle_qty` (if provided)
/// - Nested Set (`variant_mode == 'set'`): `available_sets` (if provided)
/// - Independent Variants (`variant_mode == 'variants'`) & Regular: `stock_quantity`
double effectiveProductStock(Map<String, dynamic> p) {
  if (isBundleProduct(p)) {
    final rawBundle = p['available_bundle_qty'] ??
        p['available_bundles'] ??
        p['bundle_stock'] ??
        p['bundle_available'] ??
        p['available_qty'] ??
        p['available_quantity'] ??
        p['computed_stock'] ??
        p['effective_stock'] ??
        p['max_bundles'];
    if (rawBundle != null) {
      return Fmt.toDouble(rawBundle);
    }
    final rawComps = p['bundle_items'] ?? p['components'];
    if (rawComps is List && rawComps.isNotEmpty) {
      double? minPossible;
      final allProds = LocalDataStore.instance.products;
      for (final c in rawComps) {
        if (c is! Map) continue;
        final reqQty = Fmt.toDouble(c['quantity'] ?? c['qty'] ?? 1, 1);
        if (reqQty <= 0) continue;
        double compStock;
        if (c['stock_quantity'] != null || c['available_stock'] != null) {
          compStock = Fmt.toDouble(c['stock_quantity'] ?? c['available_stock']);
        } else {
          final cid = Fmt.toInt(c['component_product_id'] ?? c['product_id'] ?? c['child_product_id']);
          final match = allProds.where((mp) => Fmt.toInt(mp['id']) == cid);
          compStock = match.isNotEmpty ? Fmt.toDouble(match.first['stock_quantity'] ?? match.first['quantity']) : 0.0;
        }
        final possible = (compStock / reqQty).floorToDouble();
        if (minPossible == null || possible < minPossible) {
          minPossible = possible;
        }
      }
      if (minPossible != null) {
        return minPossible < 0 ? 0.0 : minPossible;
      }
    }
  }
  if (isNestedSet(p) && p['available_sets'] != null) {
    return Fmt.toDouble(p['available_sets']);
  }
  return Fmt.toDouble(p['stock_quantity'] ?? p['quantity'] ?? p['stock'] ?? 0);
}

/// Resolves the display label for a variant object from `/products/:id/variants`.
String variantDisplayLabel(Map<String, dynamic> v) {
  return (v['label'] ?? v['name'] ?? v['size_name'] ?? v['variant_name'] ?? '').toString().trim();
}

/// Resolves the selling price for a variant, falling back to `defaultPrice` or parent product price.
double variantDisplayPrice(Map<String, dynamic> v, Map<String, dynamic> parent, {double? defaultPrice}) {
  final raw = v['selling_price'] ?? v['sale_price'] ?? v['sell_price'] ?? v['price'];
  final vp = Fmt.toDouble(raw);
  if (raw != null && vp > 0) return vp;
  if (defaultPrice != null && defaultPrice > 0) return defaultPrice;
  return Fmt.toDouble(parent['sale_price'] ?? parent['sell_price'] ?? parent['price']);
}

/// Resolves the real cost for a variant without dividing parent cost.
double variantDisplayCost(Map<String, dynamic> v, Map<String, dynamic> parent) {
  final raw = v['cost'] ?? v['cost_price'] ?? v['purchase_price'];
  if (raw != null) return Fmt.toDouble(raw);
  return Fmt.toDouble(parent['cost'] ?? parent['cost_price'] ?? parent['purchase_price']);
}

/// Colored product type badges (`🎨 أشكال` / `📦 طقم` / `🎁 عرض`) matching the web/server UI.
class ProductTypeBadge extends StatelessWidget {
  final Map<String, dynamic> product;
  final bool compact;

  const ProductTypeBadge({
    super.key,
    required this.product,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final badges = <Widget>[];

    if (isIndependentVariants(product)) {
      badges.add(_pill(
        label: '🎨 أشكال',
        bg: const Color(0xFFF3E8FF),
        border: const Color(0xFFC084FC),
        fg: const Color(0xFF7E22CE),
      ));
    } else if (isNestedSet(product)) {
      badges.add(_pill(
        label: '📦 طقم',
        bg: const Color(0xFFE0F2FE),
        border: const Color(0xFF7DD3FC),
        fg: const Color(0xFF0369A1),
      ));
    }

    if (isBundleProduct(product)) {
      badges.add(_pill(
        label: '🎁 عرض',
        bg: const Color(0xFFFEF3C7),
        border: const Color(0xFFFCD34D),
        fg: const Color(0xFFB45309),
      ));
    }

    if (badges.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: 4,
      runSpacing: 2,
      children: badges,
    );
  }

  Widget _pill({
    required String label,
    required Color bg,
    required Color border,
    required Color fg,
  }) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: compact ? 5 : 6, vertical: compact ? 1 : 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: border, width: 0.9),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: compact ? 9.5 : 10.5,
          fontWeight: FontWeight.w800,
          color: fg,
          height: 1.15,
        ),
      ),
    );
  }
}

/// Compact badge showing the chosen variant label or `طقم كامل` under a cart/order line.
class VariantChipBadge extends StatelessWidget {
  final String? variantLabel;
  final String? saleMode;

  const VariantChipBadge({
    super.key,
    this.variantLabel,
    this.saleMode,
  });

  @override
  Widget build(BuildContext context) {
    final lbl = (variantLabel ?? '').trim();
    final mode = (saleMode ?? '').trim().toLowerCase();
    final isFullSet = mode == 'full_set';

    String display = lbl;
    if (display.isEmpty && isFullSet) {
      display = 'طقم كامل';
    }
    if (display.isEmpty) return const SizedBox.shrink();

    final Color bg = isFullSet ? const Color(0xFFE0F2FE) : const Color(0xFFF3E8FF);
    final Color border = isFullSet ? const Color(0xFF7DD3FC) : const Color(0xFFC084FC);
    final Color fg = isFullSet ? const Color(0xFF0369A1) : const Color(0xFF7E22CE);
    final String prefix = isFullSet ? '📦 ' : '🎨 ';

    return Container(
      margin: const EdgeInsets.only(top: 3),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: border, width: 0.8),
      ),
      child: Text(
        '$prefix$display',
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          color: fg,
        ),
      ),
    );
  }
}

/// Unified bottom-sheet picker for both Independent Variants (`variant_mode == 'variants'`)
/// and Nested Sets (`variant_mode == 'set'`).
///
/// Returns a Map with:
/// - `sale_mode`: `'size'` | `'full_set'`
/// - `variant_id`: `int?` (always non-null when `sale_mode == 'size'`)
/// - `variant_label`: `String`
/// - `unit_price`: `double` (in base currency)
/// - `cost`: `double` (in base currency)
/// - `stock`: `double`
Future<Map<String, dynamic>?> showProductVariantPicker(
  BuildContext context,
  Map<String, dynamic> product, {
  required List<Map<String, dynamic>> variants,
  required String variantMode,
  double? defaultPrice,
  double exchangeRate = 1.0,
  String? currencyCode,
}) async {
  final isVariantsOnly = variantMode.trim().toLowerCase() == 'variants';
  final pName = (product['name'] ?? 'صنف').toString();
  final rate = exchangeRate > 0 ? exchangeRate : 1.0;
  final fullSetPrice = defaultPrice != null && defaultPrice > 0
      ? defaultPrice
      : Fmt.toDouble(product['sale_price'] ?? product['sell_price'] ?? product['price']);
  final fullSetCost = Fmt.toDouble(product['cost_price'] ?? product['cost'] ?? product['purchase_price']);
  final fullSetStock = product['available_sets'] != null
      ? Fmt.toDouble(product['available_sets'])
      : Fmt.toDouble(product['stock_quantity']);

  String formatPrice(double basePrice) {
    final disp = basePrice / rate;
    if (currencyCode != null && currencyCode.isNotEmpty) {
      return '${Fmt.money(disp, symbol: '')} $currencyCode';
    }
    return Fmt.money(disp);
  }

  return showModalBottomSheet<Map<String, dynamic>>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) {
      final maxH = MediaQuery.of(ctx).size.height * 0.72;
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxH),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        isVariantsOnly ? '🎨 اختر الشكل / النوع' : '📦 اختر الطقم أو المقاس',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w900,
                          color: isVariantsOnly ? const Color(0xFF7E22CE) : const Color(0xFF0369A1),
                        ),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
                Text(
                  pName,
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 10),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      // Full Set option ONLY for nested sets (`variant_mode == 'set'`).
                      // NEVER shown for `variant_mode == 'variants'` (server rejects full_set with HTTP 400).
                      if (!isVariantsOnly) ...[
                        Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          decoration: BoxDecoration(
                            color: const Color(0xFFE0F2FE).withOpacity(0.55),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: const Color(0xFF0284C7), width: 1.2),
                          ),
                          child: ListTile(
                            dense: true,
                            leading: const CircleAvatar(
                              radius: 16,
                              backgroundColor: Color(0xFF0284C7),
                              child: Icon(Icons.inventory_2_outlined, size: 17, color: Colors.white),
                            ),
                            title: const Text(
                              '📦 بيع الطقم كاملاً',
                              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13.5, color: Color(0xFF0369A1)),
                            ),
                            subtitle: Text(
                              'أطقم متاحة: ${Fmt.qty(fullSetStock)}',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: fullSetStock > 0 ? AppTheme.success : AppTheme.danger,
                              ),
                            ),
                            trailing: Text(
                              formatPrice(fullSetPrice),
                              style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.primary, fontSize: 13.5),
                            ),
                            onTap: () => Navigator.pop(ctx, {
                              'sale_mode': 'full_set',
                              'variant_id': null,
                              'variant_label': 'طقم كامل',
                              'unit_price': fullSetPrice,
                              'cost': fullSetCost,
                              'stock': fullSetStock,
                            }),
                          ),
                        ),
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 4),
                          child: Text(
                            'أو اختر مقاساً منفرداً:',
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.grey),
                          ),
                        ),
                      ],
                      ...variants.map((v) {
                        final vid = Fmt.toInt(v['id']);
                        final vLabel = variantDisplayLabel(v);
                        final vStock = Fmt.toDouble(v['stock_quantity']);
                        final vPrice = variantDisplayPrice(v, product, defaultPrice: defaultPrice);
                        final vCost = variantDisplayCost(v, product);
                        final vBarcode = (v['barcode'] ?? '').toString().trim();
                        final stockColor = vStock <= 0
                            ? AppTheme.danger
                            : (vStock <= 3 ? AppTheme.warning : AppTheme.success);

                        return Card(
                          margin: const EdgeInsets.only(bottom: 6),
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(color: Colors.grey.withOpacity(0.25)),
                          ),
                          child: ListTile(
                            dense: true,
                            leading: CircleAvatar(
                              radius: 15,
                              backgroundColor: (isVariantsOnly ? const Color(0xFF7E22CE) : AppTheme.primary).withOpacity(0.12),
                              child: Icon(
                                isVariantsOnly ? Icons.palette_outlined : Icons.straighten_rounded,
                                size: 16,
                                color: isVariantsOnly ? const Color(0xFF7E22CE) : AppTheme.primary,
                              ),
                            ),
                            title: Text(
                              vLabel.isNotEmpty ? vLabel : 'شكل #$vid',
                              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                            ),
                            subtitle: Row(
                              children: [
                                Text(
                                  'المتاح: ${Fmt.qty(vStock)}',
                                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: stockColor),
                                ),
                                if (vBarcode.isNotEmpty) ...[
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      vBarcode,
                                      style: TextStyle(fontSize: 10.5, color: Colors.grey.shade600),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            trailing: Text(
                              formatPrice(vPrice),
                              style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.primary, fontSize: 13.5),
                            ),
                            onTap: () => Navigator.pop(ctx, {
                              'sale_mode': 'size',
                              'variant_id': vid,
                              'variant_label': vLabel.isNotEmpty ? vLabel : 'شكل #$vid',
                              'unit_price': vPrice,
                              'cost': vCost,
                              'stock': vStock,
                            }),
                          ),
                        );
                      }),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../core/pdf_invoice_service.dart';
import '../core/utils/smart_promo_pricing.dart';
import 'quick_toast.dart';

class OrderPaymentInfo {
  final String methodLabel;
  final String walletName;
  final bool isPrepaid;
  final bool isMixed;
  final bool isCashOnDelivery;
  final double total;
  final double paid;
  final double prepaidWalletAmount;
  final double prepaidCashAmount;
  final double remaining;
  final double deliveryFee;
  final String deliveryFeePayment;
  final String reference;

  const OrderPaymentInfo({
    required this.methodLabel,
    required this.walletName,
    required this.isPrepaid,
    required this.isMixed,
    required this.isCashOnDelivery,
    required this.total,
    required this.paid,
    required this.prepaidWalletAmount,
    required this.prepaidCashAmount,
    required this.remaining,
    required this.deliveryFee,
    required this.deliveryFeePayment,
    required this.reference,
  });

  String get shortBadgeText {
    if (isMixed) {
      return walletName.isNotEmpty ? 'مختلط • $walletName' : 'مدفوع مسبقاً (مختلط)';
    }
    if (isPrepaid) {
      return walletName.isNotEmpty ? 'مدفوع مسبقاً • $walletName' : 'مدفوع مسبقاً (محفظة)';
    }
    return 'عند الاستلام';
  }
}

class OrderUiHelpers {
  static bool isDeliveredStatus(String rawStatus) {
    final s = rawStatus.trim();
    final low = s.toLowerCase();
    return s == 'تم التوصيل' ||
        s == 'تم التسليم' ||
        low == 'delivered' ||
        low == 'completed';
  }

  static bool isCancelledOrFailedStatus(String rawStatus) {
    final s = rawStatus.trim();
    final low = s.toLowerCase();
    return s == 'ملغي' ||
        s == 'فشل التوصيل' ||
        s == 'فشل التسليم' ||
        low == 'cancelled' ||
        low == 'canceled' ||
        low == 'failed';
  }

  static bool isFinalizedStatus(String rawStatus) {
    return isDeliveredStatus(rawStatus) || isCancelledOrFailedStatus(rawStatus);
  }

  static Color statusColor(String st) {
    if (isDeliveredStatus(st)) return AppTheme.success;
    if (isCancelledOrFailedStatus(st)) return AppTheme.danger;
    switch (st.trim()) {
      case 'جديد':
      case 'pending':
      case 'قيد الانتظار':
      case 'معلق':
        return AppTheme.primary;
      case 'مُسند لمندوب':
        return AppTheme.purple;
      case 'قيد التوصيل':
        return AppTheme.warning;
      default:
        return Colors.grey;
    }
  }

  static String _normPhoneKey(String raw) {
    var p = Fmt.normalizePhone(raw);
    if (p.startsWith('00967')) p = p.substring(5);
    if (p.startsWith('967') && p.length >= 12) p = p.substring(3);
    if (p.startsWith('0') && p.length == 10) p = p.substring(1);
    return p;
  }

  static String _normNameKey(String raw) {
    return raw
        .trim()
        .toLowerCase()
        .replaceAll('أ', 'ا')
        .replaceAll('إ', 'ا')
        .replaceAll('آ', 'ا')
        .replaceAll('ة', 'ه')
        .replaceAll('ى', 'ي')
        .replaceAll(RegExp(r'\s+'), ' ');
  }

  static DateTime? _parseOrderDate(Map<String, dynamic> o) {
    final raw = (o['created_at'] ?? o['order_date'] ?? '').toString().trim();
    if (raw.isEmpty) return null;
    final direct = DateTime.tryParse(raw.replaceFirst(' ', 'T'));
    if (direct != null) return direct;
    if (raw.length >= 10) {
      return DateTime.tryParse(raw.substring(0, 10));
    }
    return null;
  }

  static String _dayKey(Map<String, dynamic> o) {
    final dt = _parseOrderDate(o);
    if (dt != null) {
      return '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
    }
    final raw = (o['order_date'] ?? o['created_at'] ?? '').toString().trim();
    return raw.length >= 10 ? raw.substring(0, 10) : '';
  }

  /// Detects duplicate non-cancelled orders by:
  /// 1) Same normalized phone on the same day, OR
  /// 2) Same normalized phone + same total amount within 72 hours, OR
  /// 3) (When phone is empty) Same customer name + same total amount within 48 hours.
  static Map<int, List<int>> findDuplicateOrderIds(List<Map<String, dynamic>> orders) {
    final dupMap = <int, Set<int>>{};
    final active = <Map<String, dynamic>>[];
    for (final o in orders) {
      final st = (o['status'] ?? '').toString();
      if (!isCancelledOrFailedStatus(st)) {
        active.add(o);
      }
    }

    for (int i = 0; i < active.length; i++) {
      final a = active[i];
      final idA = Fmt.toInt(a['id']);
      if (idA <= 0) continue;
      final phoneA = _normPhoneKey((a['customer_phone'] ?? a['phone'] ?? '').toString());
      final nameA = _normNameKey((a['customer_name'] ?? '').toString());
      final totalA = Fmt.toDouble(a['total_amount']);
      final dayA = _dayKey(a);
      final dtA = _parseOrderDate(a);

      for (int j = i + 1; j < active.length; j++) {
        final b = active[j];
        final idB = Fmt.toInt(b['id']);
        if (idB <= 0 || idB == idA) continue;
        final phoneB = _normPhoneKey((b['customer_phone'] ?? b['phone'] ?? '').toString());
        final nameB = _normNameKey((b['customer_name'] ?? '').toString());
        final totalB = Fmt.toDouble(b['total_amount']);
        final dayB = _dayKey(b);
        final dtB = _parseOrderDate(b);

        bool isDup = false;
        final sameTotal = (totalA - totalB).abs() <= 1.0 && totalA > 0;
        final hoursDiff = (dtA != null && dtB != null)
            ? dtA.difference(dtB).inHours.abs()
            : (dayA.isNotEmpty && dayA == dayB ? 0 : 999);

        if (phoneA.length >= 7 && phoneA == phoneB) {
          if ((dayA.isNotEmpty && dayA == dayB) || (sameTotal && hoursDiff <= 72)) {
            isDup = true;
          }
        } else if (phoneA.length < 7 &&
            nameA.length >= 3 &&
            nameA != 'عميل عام' &&
            nameA == nameB &&
            sameTotal &&
            hoursDiff <= 48) {
          isDup = true;
        }

        if (isDup) {
          dupMap.putIfAbsent(idA, () => <int>{}).add(idB);
          dupMap.putIfAbsent(idB, () => <int>{}).add(idA);
        }
      }
    }

    return dupMap.map((k, v) => MapEntry(k, v.toList()..sort()));
  }

  static OrderPaymentInfo resolvePaymentDetails(
    Map<String, dynamic> order,
    List<Map<String, dynamic>> wallets,
  ) {
    final pmRaw = (order['payment_method'] ?? 'عند الاستلام').toString().trim();
    final pmLow = pmRaw.toLowerCase();
    final prepaidPm = (order['prepaid_payment_method'] ?? '').toString().trim().toLowerCase();

    final total = Fmt.toDouble(order['total_amount']);
    final prepaidWalAmt = Fmt.toDouble(order['prepaid_wallet_amount']);
    final prepaidCashAmt = Fmt.toDouble(order['prepaid_cash_amount']);
    final rawPaid = Fmt.toDouble(order['paid_amount'] ?? order['prepaid_paid']);
    final deliveryFee = Fmt.toDouble(order['delivery_fee']);
    final deliveryFeePayment = (order['delivery_fee_payment'] ?? 'مع الطلب').toString().trim();

    final rawWalletId = order['prepaid_wallet_id'] ?? order['wallet_id'];
    final walletId = rawWalletId != null ? Fmt.toInt(rawWalletId) : null;

    String walletName = (order['prepaid_wallet_name'] ??
            order['wallet_name'] ??
            order['payment_wallet_name'] ??
            order['bank_name'] ??
            '')
        .toString()
        .trim();

    if (walletName.isEmpty && walletId != null && walletId > 0) {
      for (final w in wallets) {
        if (Fmt.toInt(w['id']) == walletId) {
          walletName = (w['name'] ?? w['wallet_name'] ?? w['title'] ?? '').toString().trim();
          break;
        }
      }
    }

    final isMixed = pmRaw.contains('مختلط') ||
        pmLow.contains('mixed') ||
        (prepaidWalAmt > 0 && prepaidCashAmt > 0);
    final isPrepaid = !isMixed &&
        (pmRaw.contains('مسبق') ||
            pmRaw.contains('محفظة') ||
            pmRaw.contains('تحويل') ||
            pmLow.contains('wallet') ||
            pmLow.contains('prepaid') ||
            pmLow.contains('transfer') ||
            prepaidPm == 'wallet' ||
            (walletId != null && walletId > 0 && rawPaid > 0));
    final isCod = !isMixed && !isPrepaid;

    final effectivePaid = rawPaid > 0
        ? rawPaid
        : (isPrepaid ? (prepaidWalAmt > 0 ? prepaidWalAmt : total) : prepaidWalAmt);
    final remaining = isPrepaid && effectivePaid >= total
        ? 0.0
        : (total - effectivePaid).clamp(0.0, double.infinity).toDouble();

    String methodLabel;
    if (isMixed) {
      methodLabel = 'مدفوع مسبقاً (مختلط: محفظة + نقد عند الاستلام)';
    } else if (isPrepaid) {
      methodLabel = walletName.isNotEmpty
          ? 'مدفوع مسبقاً عبر المحفظة ($walletName)'
          : 'مدفوع مسبقاً (محفظة / تحويل)';
    } else {
      methodLabel = pmRaw.isNotEmpty ? pmRaw : 'الدفع عند الاستلام';
    }

    final ref = (order['payment_reference'] ?? order['transfer_ref'] ?? order['reference_number'] ?? '')
        .toString()
        .trim();

    return OrderPaymentInfo(
      methodLabel: methodLabel,
      walletName: walletName,
      isPrepaid: isPrepaid,
      isMixed: isMixed,
      isCashOnDelivery: isCod,
      total: total,
      paid: effectivePaid,
      prepaidWalletAmount: prepaidWalAmt > 0 ? prepaidWalAmt : (isPrepaid ? effectivePaid : 0.0),
      prepaidCashAmount: prepaidCashAmt > 0 ? prepaidCashAmt : (isMixed ? remaining : 0.0),
      remaining: remaining,
      deliveryFee: deliveryFee,
      deliveryFeePayment: deliveryFeePayment.isEmpty ? 'مع الطلب' : deliveryFeePayment,
      reference: ref,
    );
  }

  static List<String> extractOrderImages(Map<String, dynamic> order) {
    final result = <String>[];
    void addRaw(dynamic raw) {
      if (raw == null) return;
      if (raw is List) {
        for (final item in raw) {
          addRaw(item);
        }
      } else if (raw is Map) {
        final u = (raw['url'] ?? raw['image_url'] ?? raw['data'] ?? raw['src'] ?? '').toString().trim();
        if (u.isNotEmpty && !result.contains(u)) result.add(u);
      } else if (raw is String) {
        final s = raw.trim();
        if (s.isEmpty || s == 'null' || s == '[]') return;
        if (s.startsWith('[')) {
          try {
            final parsed = jsonDecode(s);
            if (parsed is List) {
              addRaw(parsed);
              return;
            }
          } catch (_) {}
        }
        if (!result.contains(s)) result.add(s);
      }
    }

    addRaw(order['order_images']);
    addRaw(order['images']);
    addRaw(order['attachments']);
    return result;
  }

  static double resolveOrderDiscount(Map<String, dynamic> ord) {
    final discAmt = Fmt.toDouble(ord['discount_amount']);
    if (discAmt > 0) return discAmt;
    final raw = Fmt.toDouble(ord['discount']);
    if (raw <= 0) return 0.0;
    final dtype = (ord['discount_type'] ?? 'fixed').toString().trim().toLowerCase();
    if (dtype == 'percentage' || dtype == 'percent') {
      final sub = Fmt.toDouble(ord['subtotal'] ?? ord['total_amount']);
      return sub * (raw.clamp(0.0, 100.0) / 100.0);
    }
    return raw;
  }

  static Widget buildOrderImageWidget(String src, {BoxFit fit = BoxFit.cover}) {
    final trimmed = src.trim();
    if (trimmed.startsWith('data:image')) {
      try {
        final commaIdx = trimmed.indexOf(',');
        if (commaIdx > 0) {
          final Uint8List bytes = base64Decode(trimmed.substring(commaIdx + 1));
          return Image.memory(
            bytes,
            fit: fit,
            errorBuilder: (_, __, ___) => const Center(child: Icon(Icons.broken_image_outlined, color: Colors.grey)),
          );
        }
      } catch (_) {}
    }
    String url = trimmed;
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      final base = ApiClient.instance.activeBaseUrl;
      if (base.isNotEmpty) {
        url = url.startsWith('/') ? '$base$url' : '$base/$url';
      }
    }
    return Image.network(
      url,
      fit: fit,
      headers: ApiClient.instance.token != null && ApiClient.instance.token!.isNotEmpty
          ? {'Authorization': 'Bearer ${ApiClient.instance.token}'}
          : null,
      loadingBuilder: (_, child, progress) {
        if (progress == null) return child;
        return const Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)));
      },
      errorBuilder: (_, __, ___) => const Center(child: Icon(Icons.broken_image_outlined, color: Colors.grey)),
    );
  }

  static void openImageViewer(BuildContext context, List<String> images, int initialIndex) {
    if (images.isEmpty) return;
    final pageCtrl = PageController(initialPage: initialIndex.clamp(0, images.length - 1));
    int currentIdx = initialIndex.clamp(0, images.length - 1);
    showDialog(
      context: context,
      barrierColor: Colors.black.withOpacity(0.92),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => Dialog.fullscreen(
          backgroundColor: Colors.black,
          child: Stack(
            children: [
              PageView.builder(
                controller: pageCtrl,
                itemCount: images.length,
                onPageChanged: (idx) => setDlgState(() => currentIdx = idx),
                itemBuilder: (_, idx) => InteractiveViewer(
                  minScale: 0.8,
                  maxScale: 4.5,
                  child: Center(
                    child: buildOrderImageWidget(images[idx], fit: BoxFit.contain),
                  ),
                ),
              ),
              Positioned(
                top: MediaQuery.of(ctx).padding.top + 8,
                left: 12,
                right: 12,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Text(
                        'صورة ${currentIdx + 1} من ${images.length}',
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12.5),
                      ),
                    ),
                    IconButton(
                      style: IconButton.styleFrom(backgroundColor: Colors.black54),
                      icon: const Icon(Icons.close, color: Colors.white),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Professional Order Details Bottom Sheet shared by OrdersScreen and AddOrderScreen ("آخر الفواتير").
Future<void> showProfessionalOrderDetailsSheet(
  BuildContext context, {
  required Map<String, dynamic> order,
  List<Map<String, dynamic>> wallets = const [],
  List<Map<String, dynamic>> drivers = const [],
  List<int> duplicateOfIds = const [],
  VoidCallback? onEditOrder,
  Future<void> Function(Future<dynamic> Function() action, String okMsg)? onRunOrderAction,
  bool showOperationalControls = true,
}) async {
  final id = Fmt.toInt(order['id']);
  final initialStatus = (order['status'] ?? 'جديد').toString().trim();
  final rawDrv = order['assigned_driver_id'] ?? order['driver_id'];
  int? selectedDriver = rawDrv != null ? Fmt.toInt(rawDrv) : null;
  Map<String, dynamic> fullOrder = Map<String, dynamic>.from(order);
  List<Map<String, dynamic>> orderItems = ApiClient.extractList(order['items'], ['items', 'order_items', 'data']);
  List<Map<String, dynamic>> statusLog = [];
  List<Map<String, dynamic>> localWallets = List<Map<String, dynamic>>.from(wallets);
  bool detailFetched = false;
  bool loadingDetails = true;
  bool fetchingStarted = false;

  Future<List<Map<String, dynamic>>> resolveItemsWithPromo(
    Map<String, dynamic> ord,
    List<Map<String, dynamic>> rawItems,
  ) async {
    final enabled = SmartPromoPricing.isPromoEnabledFromRecord(ord, rawItems);
    if (!enabled) return rawItems;
    final settings = await SmartPromoPricing.loadSettings();
    return rawItems.map((it) {
      final copy = Map<String, dynamic>.from(it);
      final existingDop = Fmt.toDouble(copy['display_original_price']);
      if (existingDop <= 0) {
        final up = Fmt.toDouble(copy['unit_price'] ?? copy['price']);
        final disc = Fmt.toDouble(copy['discount'] ?? copy['item_discount']);
        final dop = SmartPromoPricing.computeDisplayOriginalPrice(
          unitPrice: up,
          manualDiscount: disc,
          enabled: true,
          level: settings.level,
        );
        if (dop != null) copy['display_original_price'] = dop;
      }
      return copy;
    }).toList();
  }

  Future<void> ensureOrderDetails(StateSetter? setSheetState, BuildContext? ctx) async {
    if (detailFetched) return;
    try {
      final futs = <Future<dynamic>>[
        ApiClient.instance.get('/online-orders/$id', query: {'no_filter': 1}, bypassCircuit: true),
        if (localWallets.isEmpty) ApiClient.instance.get('/wallets').catchError((_) => []),
      ];
      final results = await Future.wait(futs);
      final res = results[0];
      if (results.length > 1) {
        localWallets = ApiClient.extractList(results[1]);
      }
      final ordMap = (res is Map && res['order'] is Map)
          ? Map<String, dynamic>.from(res['order'])
          : (res is Map ? Map<String, dynamic>.from(res) : fullOrder);
      final list = ApiClient.extractList(ordMap['items'] ?? res, ['items', 'order_items', 'data']);
      final logs = ApiClient.extractList(ordMap['status_log'] ?? res, ['status_log']);
      fullOrder = {...fullOrder, ...ordMap};
      if (list.isNotEmpty) orderItems = list;
      statusLog = logs;
      detailFetched = true;
    } catch (_) {
    } finally {
      loadingDetails = false;
      if (setSheetState != null && ctx != null && ctx.mounted) {
        setSheetState(() {});
      }
    }
  }

  Future<void> callPhone(String phone) async {
    final clean = Fmt.normalizePhone(phone);
    if (clean.isEmpty) return;
    await launchUrl(Uri.parse('tel:$clean'));
  }

  Future<void> openWhatsApp(String phone) async {
    var clean = Fmt.normalizePhone(phone);
    if (clean.isEmpty) return;
    if (clean.length == 9 && clean.startsWith('7')) clean = '967$clean';
    await launchUrl(Uri.parse('https://wa.me/$clean'), mode: LaunchMode.externalApplication);
  }

  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheetState) {
        if (!fetchingStarted) {
          fetchingStarted = true;
          Future.microtask(() => ensureOrderDetails(setSheetState, ctx));
        }

        final status = (fullOrder['status'] ?? initialStatus).toString().trim();
        final stColor = OrderUiHelpers.statusColor(status);
        final isDelivered = OrderUiHelpers.isDeliveredStatus(status);
        final isFinalized = OrderUiHelpers.isFinalizedStatus(status);
        final isOperational = !isFinalized;
        final hasNoDriver = selectedDriver == null || (fullOrder['driver_name'] ?? '').toString().trim().isEmpty;

        final phone = (fullOrder['customer_phone'] ?? fullOrder['phone'] ?? '').toString();
        final pay = OrderUiHelpers.resolvePaymentDetails(fullOrder, localWallets);
        final images = OrderUiHelpers.extractOrderImages(fullOrder);
        final notesSplit = PdfInvoiceService.splitOrderAndDriverNotes((fullOrder['notes'] ?? '').toString(), null);
        final orderNote = (notesSplit['order'] ?? '').trim();
        final driverNote = (notesSplit['driver'] ?? '').trim();
        final orderDiscount = OrderUiHelpers.resolveOrderDiscount(fullOrder);
        final isDark = Theme.of(ctx).brightness == Brightness.dark;

        double itemsGrossSum = 0;
        for (final it in orderItems) {
          final qty = Fmt.toDouble(it['quantity'], 1);
          final unit = Fmt.toDouble(it['unit_price'] ?? it['price']);
          final disc = Fmt.toDouble(it['discount'] ?? it['item_discount']);
          itemsGrossSum += (unit * qty - disc).clamp(0, double.infinity);
        }

        return DraggableScrollableSheet(
          initialChildSize: 0.88,
          minChildSize: 0.55,
          maxChildSize: 0.96,
          builder: (_, scrollCtrl) => Container(
            decoration: BoxDecoration(
              color: Theme.of(ctx).scaffoldBackgroundColor,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            ),
            child: Column(
              children: [
                // Drag handle + Header
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  decoration: BoxDecoration(
                    color: isDelivered
                        ? AppTheme.success.withOpacity(isDark ? 0.22 : 0.1)
                        : AppTheme.primary.withOpacity(isDark ? 0.18 : 0.06),
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
                    border: Border(bottom: BorderSide(color: Colors.grey.withOpacity(0.18))),
                  ),
                  child: Column(
                    children: [
                      Container(
                        width: 40,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 10),
                        decoration: BoxDecoration(
                          color: Colors.grey.withOpacity(0.45),
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: isDelivered ? AppTheme.success : AppTheme.primary,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              'طلب #$id',
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 14),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  Fmt.dateShort(fullOrder['created_at'] ?? fullOrder['order_date']),
                                  style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600, fontWeight: FontWeight.w600),
                                ),
                                if ((fullOrder['driver_name'] ?? '').toString().trim().isNotEmpty)
                                  Text(
                                    'المندوب: ${fullOrder['driver_name']}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                                  ),
                              ],
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: stColor,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (isDelivered) ...[
                                  const Icon(Icons.check_circle, color: Colors.white, size: 14),
                                  const SizedBox(width: 4),
                                ],
                                Text(
                                  status,
                                  style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w800),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.close),
                            onPressed: () => Navigator.pop(ctx),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (loadingDetails) const LinearProgressIndicator(minHeight: 2),
                // Scrollable Body
                Expanded(
                  child: ListView(
                    controller: scrollCtrl,
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                    children: [
                      // Duplicate Warning Banner
                      if (duplicateOfIds.isNotEmpty) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                          margin: const EdgeInsets.only(bottom: 10),
                          decoration: BoxDecoration(
                            color: AppTheme.danger.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: AppTheme.danger.withOpacity(0.55)),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.warning_amber_rounded, color: AppTheme.danger, size: 20),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'تنبيه طلب مكرر: يوجد طلب مشابه لنفس العميل (${duplicateOfIds.map((e) => '#$e').join(' ، ')})',
                                  style: const TextStyle(
                                    color: AppTheme.danger,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],

                      // Customer Card
                      Card(
                        margin: EdgeInsets.zero,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            children: [
                              CircleAvatar(
                                radius: 20,
                                backgroundColor: AppTheme.primary.withOpacity(0.12),
                                child: const Icon(Icons.person_rounded, color: AppTheme.primary),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      (fullOrder['customer_name'] ?? 'عميل').toString(),
                                      style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15),
                                    ),
                                    if (phone.isNotEmpty)
                                      Text(phone, style: TextStyle(fontSize: 12.5, color: Colors.grey.shade600)),
                                    if ((fullOrder['governorate'] ?? '').toString().isNotEmpty ||
                                        (fullOrder['customer_address'] ?? '').toString().isNotEmpty)
                                      Text(
                                        '${fullOrder['governorate'] ?? ''}${(fullOrder['governorate'] ?? '').toString().isNotEmpty && (fullOrder['customer_address'] ?? '').toString().isNotEmpty ? ' - ' : ''}${fullOrder['customer_address'] ?? ''}',
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                  ],
                                ),
                              ),
                              IconButton.filledTonal(
                                tooltip: 'اتصال',
                                icon: const Icon(Icons.call, color: AppTheme.primary, size: 20),
                                onPressed: () => callPhone(phone),
                              ),
                              const SizedBox(width: 6),
                              IconButton.filledTonal(
                                tooltip: 'واتساب',
                                icon: const Icon(Icons.chat, color: AppTheme.success, size: 20),
                                onPressed: () => openWhatsApp(phone),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),

                      // Detailed Payment & Wallet Card
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: (pay.isPrepaid || pay.isMixed ? AppTheme.purple : AppTheme.primary).withOpacity(0.08),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: (pay.isPrepaid || pay.isMixed ? AppTheme.purple : AppTheme.primary).withOpacity(0.32),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  pay.isPrepaid || pay.isMixed
                                      ? Icons.account_balance_wallet_rounded
                                      : Icons.payments_outlined,
                                  color: pay.isPrepaid || pay.isMixed ? AppTheme.purple : AppTheme.primary,
                                  size: 19,
                                ),
                                const SizedBox(width: 7),
                                const Text(
                                  'تفاصيل الدفع والتحصيل',
                                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13.5),
                                ),
                                const Spacer(),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: (pay.isPrepaid || pay.isMixed ? AppTheme.purple : AppTheme.primary).withOpacity(0.16),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    pay.shortBadgeText,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                      color: pay.isPrepaid || pay.isMixed ? AppTheme.purple : AppTheme.primary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 12,
                              runSpacing: 6,
                              children: [
                                _infoChip(Icons.credit_card, 'الطريقة', pay.methodLabel),
                                if (pay.isPrepaid || pay.isMixed)
                                  _infoChip(
                                    Icons.account_balance_wallet,
                                    'المحفظة / الحساب',
                                    pay.walletName.isNotEmpty ? pay.walletName : 'غير محددة في السجل',
                                    highlight: true,
                                  ),
                                if (pay.deliveryFee > 0)
                                  _infoChip(
                                    Icons.local_shipping_outlined,
                                    'التوصيل',
                                    '${Fmt.money(pay.deliveryFee)} (${pay.deliveryFeePayment})',
                                  ),
                                if (orderDiscount > 0)
                                  _infoChip(Icons.discount_outlined, 'الخصم', Fmt.money(orderDiscount)),
                                if (pay.reference.isNotEmpty)
                                  _infoChip(Icons.tag, 'مرجع التحويل', pay.reference),
                              ],
                            ),
                            const Divider(height: 18),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceAround,
                              children: [
                                _miniStat('الإجمالي', Fmt.money(pay.total), AppTheme.primary),
                                _miniStat(
                                  pay.isMixed ? 'مدفوع (محفظة)' : 'المدفوع',
                                  Fmt.money(pay.paid),
                                  AppTheme.success,
                                ),
                                _miniStat('المتبقي', Fmt.money(pay.remaining), AppTheme.danger),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),

                      // Professional Products Table
                      Row(
                        children: [
                          const Icon(Icons.table_chart_outlined, size: 18, color: AppTheme.primary),
                          const SizedBox(width: 6),
                          Text(
                            'جدول المنتجات (${orderItems.length})',
                            style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      if (orderItems.isEmpty && !loadingDetails)
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: Colors.grey.withOpacity(0.08),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Center(
                            child: Text('لا توجد أصناف مسجلة لهذا الطلب', style: TextStyle(color: Colors.grey, fontSize: 12.5)),
                          ),
                        )
                      else if (orderItems.isNotEmpty)
                        Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.grey.withOpacity(0.28)),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: Column(
                            children: [
                              // Table Header
                              Container(
                                color: AppTheme.primary.withOpacity(isDark ? 0.35 : 0.12),
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                child: const Row(
                                  children: [
                                    Expanded(
                                      flex: 5,
                                      child: Text('الصنف والملاحظة', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 11.5)),
                                    ),
                                    Expanded(
                                      flex: 2,
                                      child: Text('الكمية', textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.w900, fontSize: 11.5)),
                                    ),
                                    Expanded(
                                      flex: 2,
                                      child: Text('السعر', textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.w900, fontSize: 11.5)),
                                    ),
                                    Expanded(
                                      flex: 3,
                                      child: Text('الإجمالي', textAlign: TextAlign.end, style: TextStyle(fontWeight: FontWeight.w900, fontSize: 11.5)),
                                    ),
                                  ],
                                ),
                              ),
                              // Table Rows
                              ...List.generate(orderItems.length, (idx) {
                                final it = orderItems[idx];
                                final baseName = (it['product_name'] ?? it['name'] ?? 'صنف').toString();
                                final vLbl = (it['variant_label'] ?? it['variant_name'] ?? '').toString().trim();
                                final sMode = (it['sale_mode'] ?? '').toString().trim().toLowerCase();
                                final variantTag = vLbl.isNotEmpty
                                    ? vLbl
                                    : (sMode == 'full_set' ? 'طقم كامل' : '');
                                final itemNote = (it['note'] ?? it['notes'] ?? '').toString().trim();
                                final qty = Fmt.toDouble(it['quantity'], 1);
                                final unitPrice = Fmt.toDouble(it['unit_price'] ?? it['price']);
                                final itemDisc = Fmt.toDouble(it['discount'] ?? it['item_discount']);
                                final lineTotal = (unitPrice * qty - itemDisc).clamp(0, double.infinity);

                                return Container(
                                  color: idx.isOdd
                                      ? Colors.grey.withOpacity(isDark ? 0.08 : 0.05)
                                      : Colors.transparent,
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Expanded(
                                        flex: 5,
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              baseName,
                                              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
                                            ),
                                            if (variantTag.isNotEmpty)
                                              Padding(
                                                padding: const EdgeInsets.only(top: 2),
                                                child: Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                                  decoration: BoxDecoration(
                                                    color: AppTheme.purple.withOpacity(0.12),
                                                    borderRadius: BorderRadius.circular(5),
                                                  ),
                                                  child: Text(
                                                    variantTag,
                                                    style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: AppTheme.purple),
                                                  ),
                                                ),
                                              ),
                                            if (itemNote.isNotEmpty)
                                              Padding(
                                                padding: const EdgeInsets.only(top: 3),
                                                child: Row(
                                                  crossAxisAlignment: CrossAxisAlignment.start,
                                                  children: [
                                                    const Icon(Icons.notes_rounded, size: 12, color: AppTheme.warning),
                                                    const SizedBox(width: 3),
                                                    Expanded(
                                                      child: Text(
                                                        itemNote,
                                                        style: TextStyle(
                                                          fontSize: 10.5,
                                                          color: isDark ? Colors.amber.shade200 : Colors.orange.shade900,
                                                          fontWeight: FontWeight.w600,
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            if (itemDisc > 0)
                                              Text(
                                                'خصم: -${Fmt.money(itemDisc)}',
                                                style: const TextStyle(fontSize: 10, color: AppTheme.danger, fontWeight: FontWeight.w700),
                                              ),
                                          ],
                                        ),
                                      ),
                                      Expanded(
                                        flex: 2,
                                        child: Text(
                                          Fmt.qty(qty),
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                                        ),
                                      ),
                                      Expanded(
                                        flex: 2,
                                        child: Text(
                                          Fmt.money(unitPrice),
                                          textAlign: TextAlign.center,
                                          style: TextStyle(fontSize: 11.5, color: Colors.grey.shade700),
                                        ),
                                      ),
                                      Expanded(
                                        flex: 3,
                                        child: Text(
                                          Fmt.money(lineTotal),
                                          textAlign: TextAlign.end,
                                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: AppTheme.primary),
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              }),
                              // Table Footer
                              Container(
                                color: AppTheme.primary.withOpacity(isDark ? 0.2 : 0.06),
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      'مجموع الأصناف (${orderItems.length})',
                                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
                                    ),
                                    Text(
                                      Fmt.money(itemsGrossSum),
                                      style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12.5, color: AppTheme.primary),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),

                      // Order & Driver Notes Box
                      if (orderNote.isNotEmpty || driverNote.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(11),
                          decoration: BoxDecoration(
                            color: AppTheme.warning.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: AppTheme.warning.withOpacity(0.45)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Row(
                                children: [
                                  Icon(Icons.sticky_note_2_outlined, size: 17, color: AppTheme.warning),
                                  SizedBox(width: 6),
                                  Text('الملاحظات', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13, color: AppTheme.warning)),
                                ],
                              ),
                              if (orderNote.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(orderNote, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                              ],
                              if (driverNote.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text('ملاحظة للمندوب: $driverNote', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                              ],
                            ],
                          ),
                        ),
                      ],

                      // Attached Images Gallery
                      if (images.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            const Icon(Icons.photo_library_outlined, size: 18, color: AppTheme.purple),
                            const SizedBox(width: 6),
                            Text(
                              'صور الألوان والملاحظات (${images.length})',
                              style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13.5),
                            ),
                            const Spacer(),
                            Text('اضغط للتكبير', style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        SizedBox(
                          height: 94,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: images.length,
                            separatorBuilder: (_, __) => const SizedBox(width: 8),
                            itemBuilder: (_, idx) => GestureDetector(
                              onTap: () => OrderUiHelpers.openImageViewer(ctx, images, idx),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(12),
                                child: Container(
                                  width: 94,
                                  height: 94,
                                  decoration: BoxDecoration(
                                    border: Border.all(color: Colors.grey.withOpacity(0.3)),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: OrderUiHelpers.buildOrderImageWidget(images[idx]),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],

                      const SizedBox(height: 14),
                      // Invoice Export Buttons
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              icon: const Icon(Icons.print, size: 17),
                              label: const Text('طباعة', style: TextStyle(fontSize: 12)),
                              onPressed: () async {
                                await ensureOrderDetails(setSheetState, ctx);
                                final printItems = await resolveItemsWithPromo(fullOrder, orderItems);
                                final bytes = await PdfInvoiceService.buildInvoicePdf(
                                  title: 'فاتورة طلب إنترنت',
                                  invoiceNumber: '#$id',
                                  dateStr: Fmt.dateShort(fullOrder['created_at']),
                                  customerName: (fullOrder['customer_name'] ?? '').toString(),
                                  customerPhone: phone,
                                  customerAddress: '${fullOrder['governorate'] ?? ''} - ${fullOrder['customer_address'] ?? ''}',
                                  paymentMethod: pay.methodLabel,
                                  driverName: (fullOrder['driver_name'] ?? '').toString(),
                                  statusText: status,
                                  items: printItems,
                                  subTotal: Fmt.toDouble(fullOrder['subtotal'] ?? pay.total),
                                  discount: orderDiscount,
                                  deliveryFee: pay.deliveryFee,
                                  grandTotal: pay.total,
                                  paidAmount: pay.paid,
                                  notes: (fullOrder['notes'] ?? '').toString(),
                                  statusLog: statusLog,
                                );
                                await PdfInvoiceService.printPdf(bytes, 'order_$id');
                              },
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: OutlinedButton.icon(
                              icon: const Icon(Icons.picture_as_pdf_outlined, size: 17),
                              label: const Text('PDF', style: TextStyle(fontSize: 12)),
                              onPressed: () async {
                                await ensureOrderDetails(setSheetState, ctx);
                                final printItems = await resolveItemsWithPromo(fullOrder, orderItems);
                                final bytes = await PdfInvoiceService.buildInvoicePdf(
                                  title: 'فاتورة طلب إنترنت',
                                  invoiceNumber: '#$id',
                                  dateStr: Fmt.dateShort(fullOrder['created_at']),
                                  customerName: (fullOrder['customer_name'] ?? '').toString(),
                                  customerPhone: phone,
                                  customerAddress: '${fullOrder['governorate'] ?? ''} - ${fullOrder['customer_address'] ?? ''}',
                                  paymentMethod: pay.methodLabel,
                                  driverName: (fullOrder['driver_name'] ?? '').toString(),
                                  statusText: status,
                                  items: printItems,
                                  subTotal: Fmt.toDouble(fullOrder['subtotal'] ?? pay.total),
                                  discount: orderDiscount,
                                  deliveryFee: pay.deliveryFee,
                                  grandTotal: pay.total,
                                  paidAmount: pay.paid,
                                  notes: (fullOrder['notes'] ?? '').toString(),
                                  statusLog: statusLog,
                                );
                                await PdfInvoiceService.savePdfToDevice(bytes, 'order_$id');
                                if (context.mounted) {
                                  QuickToast.show(context, 'تم حفظ الفاتورة كملف PDF في الملفات');
                                }
                              },
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: OutlinedButton.icon(
                              icon: const Icon(Icons.image_outlined, size: 17),
                              label: const Text('صورة', style: TextStyle(fontSize: 12)),
                              onPressed: () async {
                                await ensureOrderDetails(setSheetState, ctx);
                                final printItems = await resolveItemsWithPromo(fullOrder, orderItems);
                                final bytes = await PdfInvoiceService.buildInvoicePdf(
                                  title: 'فاتورة طلب إنترنت',
                                  invoiceNumber: '#$id',
                                  dateStr: Fmt.dateShort(fullOrder['created_at']),
                                  customerName: (fullOrder['customer_name'] ?? '').toString(),
                                  customerPhone: phone,
                                  customerAddress: '${fullOrder['governorate'] ?? ''} - ${fullOrder['customer_address'] ?? ''}',
                                  paymentMethod: pay.methodLabel,
                                  driverName: (fullOrder['driver_name'] ?? '').toString(),
                                  statusText: status,
                                  items: printItems,
                                  subTotal: Fmt.toDouble(fullOrder['subtotal'] ?? pay.total),
                                  discount: orderDiscount,
                                  deliveryFee: pay.deliveryFee,
                                  grandTotal: pay.total,
                                  paidAmount: pay.paid,
                                  notes: (fullOrder['notes'] ?? '').toString(),
                                  statusLog: statusLog,
                                );
                                await PdfInvoiceService.saveAndShareAsImage(bytes, 'order_$id');
                                if (context.mounted) {
                                  QuickToast.show(context, 'تم حفظ الفاتورة كصورة في المعرض');
                                }
                              },
                            ),
                          ),
                        ],
                      ),

                      if (isOperational && onEditOrder != null) ...[
                        const SizedBox(height: 8),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppTheme.primary,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 11),
                            ),
                            icon: const Icon(Icons.edit_note, size: 20),
                            label: const Text('تعديل الطلب (فتح في شاشة إنشاء الطلب)', style: TextStyle(fontWeight: FontWeight.w800)),
                            onPressed: () {
                              Navigator.pop(ctx);
                              onEditOrder();
                            },
                          ),
                        ),
                      ],

                      if (showOperationalControls && onRunOrderAction != null) ...[
                        const Divider(height: 24),
                        if (isOperational) ...[
                          Text(
                            hasNoDriver ? 'إسناد مندوب للطلب (لا يوجد مندوب حالياً):' : 'إسناد / تغيير المندوب:',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              color: hasNoDriver ? AppTheme.warning : null,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: DropdownButtonFormField<int?>(
                                  value: drivers.any((d) => Fmt.toInt(d['id']) == selectedDriver) ? selectedDriver : null,
                                  decoration: const InputDecoration(labelText: 'اختر المندوب', isDense: true),
                                  items: drivers
                                      .map((d) => DropdownMenuItem<int?>(
                                            value: Fmt.toInt(d['id']),
                                            child: Text((d['name'] ?? '').toString()),
                                          ))
                                      .toList(),
                                  onChanged: (v) => setSheetState(() => selectedDriver = v),
                                ),
                              ),
                              const SizedBox(width: 8),
                              ElevatedButton(
                                onPressed: selectedDriver == null
                                    ? null
                                    : () {
                                        Navigator.pop(ctx);
                                        onRunOrderAction(
                                          () => ApiClient.instance.post('/online-orders/assign-driver', {
                                            'order_id': id,
                                            'driver_id': selectedDriver,
                                          }),
                                          'تم إسناد المندوب بنجاح',
                                        );
                                      },
                                child: const Text('إسناد'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          const Text('تغيير الحالة التشغيلية:', style: TextStyle(fontWeight: FontWeight.w700)),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: ['جديد', 'مُسند لمندوب', 'قيد التوصيل']
                                .where((s) => s != status)
                                .map((target) => OutlinedButton(
                                      onPressed: () {
                                        Navigator.pop(ctx);
                                        onRunOrderAction(
                                          () => ApiClient.instance.post('/online-orders/update-status', {
                                            'order_id': id,
                                            'new_status': target,
                                          }),
                                          'تم تحديث الحالة إلى $target',
                                        );
                                      },
                                      child: Text(target),
                                    ))
                                .toList(),
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(foregroundColor: AppTheme.danger),
                              icon: const Icon(Icons.cancel_outlined),
                              label: const Text('إلغاء الطلب'),
                              onPressed: () {
                                Navigator.pop(ctx);
                                onRunOrderAction(
                                  () => ApiClient.instance.post('/online-orders/cancel', {'order_id': id}),
                                  'تم إلغاء الطلب #$id',
                                );
                              },
                            ),
                          ),
                        ] else ...[
                          Row(
                            children: [
                              if (isDelivered)
                                Expanded(
                                  child: OutlinedButton.icon(
                                    icon: const Icon(Icons.undo),
                                    label: const Text('تراجع عن التسليم'),
                                    onPressed: () {
                                      Navigator.pop(ctx);
                                      onRunOrderAction(
                                        () => ApiClient.instance.post('/online-orders/undo-delivery', {'order_id': id}),
                                        'تم التراجع عن التسليم',
                                      );
                                    },
                                  ),
                                ),
                              if (OrderUiHelpers.isCancelledOrFailedStatus(status))
                                Expanded(
                                  child: ElevatedButton.icon(
                                    icon: const Icon(Icons.restore),
                                    label: const Text('إعادة تفعيل الطلب'),
                                    onPressed: () {
                                      Navigator.pop(ctx);
                                      onRunOrderAction(
                                        () => ApiClient.instance.post('/online-orders/reopen', {'order_id': id}),
                                        'تمت إعادة تفعيل الطلب',
                                      );
                                    },
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

Widget _infoChip(IconData icon, String label, String value, {bool highlight = false}) {
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 14, color: highlight ? AppTheme.purple : Colors.grey.shade600),
      const SizedBox(width: 4),
      Text(
        '$label: ',
        style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600, fontWeight: FontWeight.w600),
      ),
      Flexible(
        child: Text(
          value,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w800,
            color: highlight ? AppTheme.purple : null,
          ),
        ),
      ),
    ],
  );
}

Widget _miniStat(String label, String val, Color color) {
  return Column(
    children: [
      Text(label, style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
      const SizedBox(height: 2),
      Text(val, style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w900, color: color)),
    ],
  );
}

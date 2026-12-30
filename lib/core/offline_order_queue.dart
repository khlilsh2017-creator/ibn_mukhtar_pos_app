import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api_client.dart';
import 'formatters.dart';
import 'offline_expense_queue.dart';

class OfflineOrderItem {
  final String localId;
  final String clientRequestId;
  Map<String, dynamic> customer;
  List<Map<String, dynamic>> items;
  String discountText;
  String discountType; // fixed | percentage
  bool promoDisplayEnabled;
  String deliveryFeeText;
  String deliveryFeePayment; // مع الطلب | عند الاستلام
  String paymentMethod; // عند الاستلام | مدفوع مسبقاً (محفظة) | مدفوع مسبقاً (مختلط)
  int? walletId;
  double prepaidWalletAmount;
  double prepaidCashAmount;
  int? driverId;
  String driverName;
  int? currencyId;
  String currencyCode;
  double exchangeRate;
  String notes;
  String driverNotes;
  List<String> orderImages;
  double grossSubtotalBase;
  double orderDiscountBase;
  double deliveryFeeBase;
  double totalBase;
  double paidBase;
  final String createdAt;
  String status; // pending | syncing | failed | synced
  int? serverOrderId;
  String? lastError;

  OfflineOrderItem({
    required this.localId,
    required this.clientRequestId,
    required this.customer,
    required this.items,
    required this.discountText,
    required this.discountType,
    this.promoDisplayEnabled = false,
    required this.deliveryFeeText,
    required this.deliveryFeePayment,
    required this.paymentMethod,
    this.walletId,
    this.prepaidWalletAmount = 0,
    this.prepaidCashAmount = 0,
    this.driverId,
    this.driverName = '',
    this.currencyId,
    this.currencyCode = 'ر.ي',
    this.exchangeRate = 1.0,
    this.notes = '',
    this.driverNotes = '',
    this.orderImages = const [],
    required this.grossSubtotalBase,
    required this.orderDiscountBase,
    required this.deliveryFeeBase,
    required this.totalBase,
    this.paidBase = 0,
    required this.createdAt,
    this.status = 'pending',
    this.serverOrderId,
    this.lastError,
  });

  String get customerName => (customer['name'] ?? customer['mainPhone'] ?? 'عميل').toString();
  String get customerPhone => (customer['mainPhone'] ?? '').toString();

  Map<String, dynamic> toStorageMap() => {
        'localId': localId,
        'clientRequestId': clientRequestId,
        'customer': customer,
        'items': items,
        'discountText': discountText,
        'discountType': discountType,
        'promoDisplayEnabled': promoDisplayEnabled,
        'deliveryFeeText': deliveryFeeText,
        'deliveryFeePayment': deliveryFeePayment,
        'paymentMethod': paymentMethod,
        'walletId': walletId,
        'prepaidWalletAmount': prepaidWalletAmount,
        'prepaidCashAmount': prepaidCashAmount,
        'driverId': driverId,
        'driverName': driverName,
        'currencyId': currencyId,
        'currencyCode': currencyCode,
        'exchangeRate': exchangeRate,
        'notes': notes,
        'driverNotes': driverNotes,
        'orderImages': orderImages,
        'grossSubtotalBase': grossSubtotalBase,
        'orderDiscountBase': orderDiscountBase,
        'deliveryFeeBase': deliveryFeeBase,
        'totalBase': totalBase,
        'paidBase': paidBase,
        'createdAt': createdAt,
        'status': status == 'syncing' ? 'pending' : status,
        'serverOrderId': serverOrderId,
        'lastError': lastError,
      };

  factory OfflineOrderItem.fromStorageMap(Map<String, dynamic> m) {
    final rawStatus = (m['status'] ?? 'pending').toString();
    return OfflineOrderItem(
      localId: (m['localId'] ?? '').toString(),
      clientRequestId: (m['clientRequestId'] ?? '').toString(),
      customer: m['customer'] is Map ? Map<String, dynamic>.from(m['customer']) : <String, dynamic>{},
      items: (m['items'] is List)
          ? (m['items'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
          : <Map<String, dynamic>>[],
      discountText: (m['discountText'] ?? '0').toString(),
      discountType: (m['discountType'] ?? 'fixed').toString(),
      promoDisplayEnabled: m['promoDisplayEnabled'] == true || m['promoDisplayEnabled'] == 1,
      deliveryFeeText: (m['deliveryFeeText'] ?? '0').toString(),
      deliveryFeePayment: (m['deliveryFeePayment'] ?? 'مع الطلب').toString(),
      paymentMethod: (m['paymentMethod'] ?? 'عند الاستلام').toString(),
      walletId: m['walletId'] != null ? Fmt.toInt(m['walletId']) : null,
      prepaidWalletAmount: Fmt.toDouble(m['prepaidWalletAmount']),
      prepaidCashAmount: Fmt.toDouble(m['prepaidCashAmount']),
      driverId: m['driverId'] != null ? Fmt.toInt(m['driverId']) : null,
      driverName: (m['driverName'] ?? '').toString(),
      currencyId: m['currencyId'] != null ? Fmt.toInt(m['currencyId']) : null,
      currencyCode: (m['currencyCode'] ?? 'ر.ي').toString(),
      exchangeRate: Fmt.toDouble(m['exchangeRate'], 1.0) > 0 ? Fmt.toDouble(m['exchangeRate'], 1.0) : 1.0,
      notes: (m['notes'] ?? '').toString(),
      driverNotes: (m['driverNotes'] ?? '').toString(),
      orderImages: (m['orderImages'] is List) ? (m['orderImages'] as List).map((e) => e.toString()).where((s) => s.isNotEmpty).toList() : const [],
      grossSubtotalBase: Fmt.toDouble(m['grossSubtotalBase']),
      orderDiscountBase: Fmt.toDouble(m['orderDiscountBase']),
      deliveryFeeBase: Fmt.toDouble(m['deliveryFeeBase']),
      totalBase: Fmt.toDouble(m['totalBase']),
      paidBase: Fmt.toDouble(m['paidBase']),
      createdAt: (m['createdAt'] ?? DateTime.now().toIso8601String()).toString(),
      status: rawStatus == 'syncing' ? 'pending' : rawStatus,
      serverOrderId: m['serverOrderId'] != null ? Fmt.toInt(m['serverOrderId']) : null,
      lastError: m['lastError']?.toString(),
    );
  }

  String get combinedNotes {
    final o = notes.trim();
    final d = driverNotes.trim();
    if (o.isNotEmpty && d.isNotEmpty) return '$o\n[ملاحظة المندوب]: $d';
    if (d.isNotEmpty) return '[ملاحظة المندوب]: $d';
    return o;
  }

  Map<String, dynamic> toApiPayload() {
    final mainPhone = (customer['mainPhone'] ?? '').toString().trim();
    final extra = (customer['extraPhones'] is List)
        ? (customer['extraPhones'] as List).map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList()
        : <String>[];
    final allPhones = [if (mainPhone.isNotEmpty) mainPhone, ...extra];
    final isWalletPrepaid = paymentMethod == 'مدفوع مسبقاً (محفظة)';
    final isMixedPrepaid = paymentMethod == 'مدفوع مسبقاً (مختلط)';
    final apiPaymentMethod = isMixedPrepaid ? 'مختلط' : paymentMethod;

    final itemsPayload = items.map((e) {
      final qty = Fmt.toDouble(e['quantity'], 1.0);
      final unit = Fmt.toDouble(e['unitPrice'] ?? e['unit_price'] ?? e['price']);
      final disc = Fmt.toDouble(e['discount']);
      final net = ((unit - disc).clamp(0.0, double.infinity)) * qty;
      final variantId = e['variant_id'] ?? e['variantId'];
      final variantLabel = e['variant_label'] ?? e['variantLabel'];
      final saleMode = e['sale_mode'] ?? e['saleMode'];
      final uomId = e['uom_id'] ?? e['uomId'];
      final uomName = e['uom_name'] ?? e['uomName'];
      final convFactor = e['conversion_factor'] ?? e['conversionFactor'];
      final displayOrig = e['display_original_price'] ?? e['displayOriginalPrice'];
      return <String, dynamic>{
        'product_id': Fmt.toInt(e['productId'] ?? e['product_id']),
        'product_name': (e['name'] ?? e['product_name'] ?? 'صنف').toString(),
        'quantity': qty,
        'unit_price': unit,
        'discount': disc,
        'display_original_price': displayOrig != null && Fmt.toDouble(displayOrig) > unit + 0.001 ? Fmt.toDouble(displayOrig) : null,
        'note': (e['note'] ?? e['notes'] ?? '').toString(),
        'notes': (e['note'] ?? e['notes'] ?? '').toString(),
        'line_total': net,
        if (variantId != null && Fmt.toInt(variantId) > 0) 'variant_id': Fmt.toInt(variantId),
        if (variantLabel != null && variantLabel.toString().trim().isNotEmpty)
          'variant_label': variantLabel.toString().trim(),
        if (saleMode != null && saleMode.toString().trim().isNotEmpty)
          'sale_mode': saleMode.toString().trim(),
        if (uomId != null && Fmt.toInt(uomId) > 0) 'uom_id': Fmt.toInt(uomId),
        if (uomName != null && uomName.toString().trim().isNotEmpty)
          'uom_name': uomName.toString().trim(),
        if (convFactor != null && Fmt.toDouble(convFactor) > 0)
          'conversion_factor': Fmt.toDouble(convFactor),
      };
    }).toList();

    return <String, dynamic>{
      if (customer['id'] != null) 'customer_id': Fmt.toInt(customer['id']),
      'customer_name': (customer['name'] ?? 'عميل عام').toString(),
      'customer_phone': mainPhone,
      'customer_phones': allPhones,
      'customer_address': (customer['address'] ?? '').toString(),
      'governorate': (customer['governorate'] ?? 'صنعاء').toString(),
      'delivery_type': (customer['deliveryType'] ?? 'داخل صنعاء').toString(),
      'delivery_fee': deliveryFeeBase,
      'delivery_fee_payment': deliveryFeePayment,
      'payment_method': apiPaymentMethod,
      if (isWalletPrepaid) 'prepaid_payment_method': 'wallet',
      if (isWalletPrepaid || isMixedPrepaid) ...{
        'prepaid_wallet_id': walletId,
        'prepaid_wallet_amount': prepaidWalletAmount,
        'prepaid_cash_amount': prepaidCashAmount,
      },
      if (currencyId != null) 'currency_id': currencyId,
      'discount': discountType == 'percentage' ? Fmt.toDouble(discountText) : orderDiscountBase,
      'discount_amount': orderDiscountBase,
      'discount_type': discountType,
      'promo_display_enabled': promoDisplayEnabled ? 1 : 0,
      'total_amount': totalBase,
      'notes': combinedNotes,
      if (driverId != null) 'driver_id': driverId,
      'client_request_id': clientRequestId,
      'items': itemsPayload,
      if (orderImages.isNotEmpty) 'order_images': orderImages,
    };
  }
}

class OfflineOrderQueue extends ChangeNotifier {
  OfflineOrderQueue._();
  static final OfflineOrderQueue instance = OfflineOrderQueue._();

  static const _storageKey = 'offline_orders_queue_v1';
  static const _customersCacheKey = 'offline_customers_cache_v1';

  final List<OfflineOrderItem> _items = [];
  final Set<String> _syncingIds = {};
  final Map<String, Map<String, dynamic>> _localCustomersByPhone = {};
  final Random _rng = Random();
  Timer? _autoSyncTimer;
  bool _initialized = false;
  bool _isSyncing = false;
  int _seq = 0;

  List<OfflineOrderItem> get allItems => List.unmodifiable(_items);
  List<OfflineOrderItem> get pendingItems =>
      _items.where((e) => e.status != 'synced').toList(growable: false);
  List<OfflineOrderItem> get syncedItems =>
      _items.where((e) => e.status == 'synced').toList(growable: false);
  int get pendingCount => _items.where((e) => e.status != 'synced').length;
  bool get hasPending => pendingCount > 0;
  bool get isSyncing => _isSyncing;

  static bool isNetworkError(Object e) => OfflineExpenseQueue.isNetworkError(e);

  String generateClientRequestId() {
    _seq++;
    final r = _rng.nextInt(900000) + 100000;
    return 'mob_ord_${DateTime.now().millisecondsSinceEpoch}_${_seq}_$r';
  }

  Future<void> init() async {
    if (_initialized) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _items
            ..clear()
            ..addAll(decoded.whereType<Map>().map((e) => OfflineOrderItem.fromStorageMap(Map<String, dynamic>.from(e))));
        }
      }
      final custRaw = prefs.getString(_customersCacheKey);
      if (custRaw != null && custRaw.isNotEmpty) {
        final decoded = jsonDecode(custRaw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (v is Map) _localCustomersByPhone[k.toString()] = Map<String, dynamic>.from(v);
          });
        }
      }
    } catch (_) {}
    _initialized = true;
    notifyListeners();
  }

  Future<void> _persist() async {
    try {
      // Keep max 20 synced history items to keep storage compact
      final pending = _items.where((e) => e.status != 'synced').toList();
      final synced = _items.where((e) => e.status == 'synced').take(20).toList();
      _items
        ..clear()
        ..addAll(pending)
        ..addAll(synced);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_storageKey, jsonEncode(_items.map((e) => e.toStorageMap()).toList()));
    } catch (_) {}
  }

  // ---- Local Offline Customers Directory ----
  Future<void> saveLocalCustomer(Map<String, dynamic> cust) async {
    final phone = Fmt.normalizePhone((cust['mainPhone'] ?? cust['phone'] ?? '').toString());
    if (phone.length < 7) return;
    final key = phone.length > 9 ? phone.substring(phone.length - 9) : phone;
    _localCustomersByPhone[key] = Map<String, dynamic>.from(cust);
    try {
      // Keep last 400 customers in local cache
      if (_localCustomersByPhone.length > 400) {
        final keys = _localCustomersByPhone.keys.toList();
        for (int i = 0; i < keys.length - 400; i++) {
          _localCustomersByPhone.remove(keys[i]);
        }
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_customersCacheKey, jsonEncode(_localCustomersByPhone));
    } catch (_) {}
  }

  Map<String, dynamic>? findLocalCustomerByPhone(String rawPhone) {
    final phone = Fmt.normalizePhone(rawPhone);
    if (phone.length < 7) return null;
    final key = phone.length > 9 ? phone.substring(phone.length - 9) : phone;
    final hit = _localCustomersByPhone[key];
    return hit != null ? Map<String, dynamic>.from(hit) : null;
  }

  // ---- Queue Operations ----
  Future<OfflineOrderItem> enqueue({
    String? clientRequestId,
    required Map<String, dynamic> customer,
    required List<Map<String, dynamic>> items,
    required String discountText,
    required String discountType,
    bool promoDisplayEnabled = false,
    required String deliveryFeeText,
    required String deliveryFeePayment,
    required String paymentMethod,
    int? walletId,
    double prepaidWalletAmount = 0,
    double prepaidCashAmount = 0,
    int? driverId,
    String driverName = '',
    int? currencyId,
    String currencyCode = 'ر.ي',
    double exchangeRate = 1.0,
    String notes = '',
    String driverNotes = '',
    List<String> orderImages = const [],
    required double grossSubtotalBase,
    required double orderDiscountBase,
    required double deliveryFeeBase,
    required double totalBase,
    double paidBase = 0,
  }) async {
    await init();
    final reqId = (clientRequestId != null && clientRequestId.isNotEmpty)
        ? clientRequestId
        : generateClientRequestId();
    // Deduplicate by clientRequestId if already enqueued
    final existingIdx = _items.indexWhere((e) => e.clientRequestId == reqId);
    if (existingIdx >= 0) {
      return _items[existingIdx];
    }

    _seq++;
    final item = OfflineOrderItem(
      localId: 'local_ord_${DateTime.now().millisecondsSinceEpoch}_$_seq',
      clientRequestId: reqId,
      customer: Map<String, dynamic>.from(customer),
      items: items.map((e) => Map<String, dynamic>.from(e)).toList(),
      discountText: discountText,
      discountType: discountType,
      promoDisplayEnabled: promoDisplayEnabled,
      deliveryFeeText: deliveryFeeText,
      deliveryFeePayment: deliveryFeePayment,
      paymentMethod: paymentMethod,
      walletId: walletId,
      prepaidWalletAmount: prepaidWalletAmount,
      prepaidCashAmount: prepaidCashAmount,
      driverId: driverId,
      driverName: driverName,
      currencyId: currencyId,
      currencyCode: currencyCode,
      exchangeRate: exchangeRate,
      notes: notes,
      driverNotes: driverNotes,
      orderImages: List<String>.from(orderImages),
      grossSubtotalBase: grossSubtotalBase,
      orderDiscountBase: orderDiscountBase,
      deliveryFeeBase: deliveryFeeBase,
      totalBase: totalBase,
      paidBase: paidBase,
      createdAt: DateTime.now().toIso8601String(),
      status: 'pending',
    );
    _items.insert(0, item);
    await saveLocalCustomer(customer);
    await _persist();
    notifyListeners();
    return item;
  }

  Future<bool> updatePending(
    String localId, {
    required Map<String, dynamic> customer,
    required List<Map<String, dynamic>> items,
    required String discountText,
    required String discountType,
    bool promoDisplayEnabled = false,
    required String deliveryFeeText,
    required String deliveryFeePayment,
    required String paymentMethod,
    int? walletId,
    double prepaidWalletAmount = 0,
    double prepaidCashAmount = 0,
    int? driverId,
    String driverName = '',
    int? currencyId,
    String currencyCode = 'ر.ي',
    double exchangeRate = 1.0,
    String notes = '',
    String driverNotes = '',
    List<String> orderImages = const [],
    required double grossSubtotalBase,
    required double orderDiscountBase,
    required double deliveryFeeBase,
    required double totalBase,
    double paidBase = 0,
  }) async {
    if (_syncingIds.contains(localId)) return false;
    final idx = _items.indexWhere((e) => e.localId == localId && e.status != 'synced');
    if (idx < 0) return false;
    final item = _items[idx];
    item.customer = Map<String, dynamic>.from(customer);
    item.items = items.map((e) => Map<String, dynamic>.from(e)).toList();
    item.discountText = discountText;
    item.discountType = discountType;
    item.promoDisplayEnabled = promoDisplayEnabled;
    item.deliveryFeeText = deliveryFeeText;
    item.deliveryFeePayment = deliveryFeePayment;
    item.paymentMethod = paymentMethod;
    item.walletId = walletId;
    item.prepaidWalletAmount = prepaidWalletAmount;
    item.prepaidCashAmount = prepaidCashAmount;
    item.driverId = driverId;
    item.driverName = driverName;
    item.currencyId = currencyId;
    item.currencyCode = currencyCode;
    item.exchangeRate = exchangeRate;
    item.notes = notes;
    item.driverNotes = driverNotes;
    item.orderImages = List<String>.from(orderImages);
    item.grossSubtotalBase = grossSubtotalBase;
    item.orderDiscountBase = orderDiscountBase;
    item.deliveryFeeBase = deliveryFeeBase;
    item.totalBase = totalBase;
    item.paidBase = paidBase;
    item.status = 'pending';
    item.lastError = null;
    await saveLocalCustomer(customer);
    await _persist();
    notifyListeners();
    return true;
  }

  Future<bool> remove(String localId) async {
    if (_syncingIds.contains(localId)) return false;
    final before = _items.length;
    _items.removeWhere((e) => e.localId == localId);
    if (_items.length != before) {
      await _persist();
      notifyListeners();
      return true;
    }
    return false;
  }

  Future<void> clearSynced() async {
    _items.removeWhere((e) => e.status == 'synced');
    await _persist();
    notifyListeners();
  }

  /// Checks if an order with the same `client_request_id` already landed on the server
  /// (protects against duplicates when connection drops after server saved but before response arrived).
  Future<int?> _findExistingServerOrder(OfflineOrderItem item) async {
    try {
      final phone = item.customerPhone.trim();
      if (phone.isEmpty) return null;
      final res = await ApiClient.instance.get(
        '/online-orders',
        query: {'page': 1, 'limit': 10, 'search': phone},
        retries: 0,
        timeout: const Duration(seconds: 10),
      );
      final list = ApiClient.extractList(res, ['orders', 'data', 'rows']);
      for (final o in list) {
        final reqId = (o['client_request_id'] ?? '').toString().trim();
        if (reqId.isNotEmpty && reqId == item.clientRequestId) {
          return Fmt.toInt(o['id']);
        }
      }
    } catch (_) {}
    return null;
  }

  Future<SyncResult> syncAll({bool includeFailed = false}) async {
    await init();
    if (_isSyncing || !ApiClient.instance.isLoggedIn) {
      return SyncResult(syncedCount: 0, failedCount: 0, remainingCount: pendingCount);
    }

    final targets = _items
        .where((e) => e.status == 'pending' || (includeFailed && e.status == 'failed'))
        .toList()
        .reversed
        .toList(); // FIFO: oldest first

    if (targets.isEmpty) {
      return SyncResult(syncedCount: 0, failedCount: 0, remainingCount: pendingCount);
    }

    _isSyncing = true;
    notifyListeners();

    int synced = 0;
    int failed = 0;

    try {
      // Ensure best connection (LAN or Tunnel) before syncing
      await ApiClient.instance.resolveBestConnection(allowSubnetScan: false, silent: true);

      for (final item in targets) {
        if (!_items.any((e) => e.localId == item.localId)) continue;
        if (_syncingIds.contains(item.localId)) continue;
        _syncingIds.add(item.localId);
        item.status = 'syncing';
        item.lastError = null;
        notifyListeners();

        try {
          // 1. Check if this client_request_id already succeeded on a previous timed-out attempt
          final alreadyId = await _findExistingServerOrder(item);
          if (alreadyId != null && alreadyId > 0) {
            item.status = 'synced';
            item.serverOrderId = alreadyId;
            item.lastError = null;
            synced++;
            await _persist();
            notifyListeners();
            continue;
          }

          // 2. Best-effort upsert customer if new offline customer
          if (item.customer['id'] == null && item.customerPhone.length == 9) {
            try {
              final cRes = await ApiClient.instance.post('/online-customers/upsert', {
                'name': (item.customer['name'] ?? 'عميل عام').toString(),
                'phone': item.customerPhone,
                'phones': [
                  item.customerPhone,
                  if (item.customer['extraPhones'] is List) ...(item.customer['extraPhones'] as List),
                ],
                'address': (item.customer['address'] ?? '').toString(),
                'governorate': (item.customer['governorate'] ?? 'صنعاء').toString(),
                'delivery_type': (item.customer['deliveryType'] ?? 'داخل صنعاء').toString(),
              });
              if (cRes is Map) {
                final cObj = cRes['customer'] is Map ? cRes['customer'] : cRes;
                if (cObj['id'] != null) {
                  item.customer['id'] = Fmt.toInt(cObj['id']);
                }
              }
            } catch (_) {}
          }

          // 3. Submit order with immutable client_request_id
          final res = await ApiClient.instance.post('/online-orders', item.toApiPayload(), operationId: item.clientRequestId, bypassCircuit: true);
          int? createdId;
          if (res is Map) {
            final rawId = res['order_id'] ?? res['id'] ?? (res['order'] is Map ? res['order']['id'] : null);
            if (rawId != null) createdId = Fmt.toInt(rawId);
          }
          item.status = 'synced';
          item.serverOrderId = createdId;
          item.lastError = null;
          synced++;
          await _persist();
          notifyListeners();
        } catch (e) {
          if (isNetworkError(e)) {
            item.status = 'pending';
            item.lastError = 'بانتظار استقرار الاتصال بالخادم';
            await _persist();
            notifyListeners();
            // Stop loop on network drop to avoid useless retries
            break;
          } else {
            item.status = 'failed';
            item.lastError = e.toString();
            failed++;
            await _persist();
            notifyListeners();
          }
        } finally {
          _syncingIds.remove(item.localId);
        }
      }
    } finally {
      _isSyncing = false;
      notifyListeners();
    }

    return SyncResult(syncedCount: synced, failedCount: failed, remainingCount: pendingCount);
  }

  void startAutoSync() {
    _autoSyncTimer?.cancel();
    _autoSyncTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (pendingCount > 0 && !_isSyncing && ApiClient.instance.isLoggedIn) {
        syncAll(includeFailed: false);
      }
    });
    if (pendingCount > 0 && ApiClient.instance.isLoggedIn) {
      unawaited(syncAll(includeFailed: false));
    }
  }

  void stopAutoSync() {
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;
  }
}

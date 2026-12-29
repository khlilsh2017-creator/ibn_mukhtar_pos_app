import 'dart:async';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../core/local_store.dart';
import 'quick_toast.dart';
import 'product_type_badge.dart';

/// Singleton controller to share live Store Inbox pending count and
/// deep-link navigation trigger (from notifications -> OrdersScreen Tab 1)
/// without adding extra bottom navigation buttons.
class StoreInboxController extends ChangeNotifier {
  StoreInboxController._();
  static final StoreInboxController instance = StoreInboxController._();

  int _pendingCount = 0;
  int _openInboxTick = 0;

  int get pendingCount => _pendingCount;
  int get openInboxTick => _openInboxTick;

  void setPendingCount(int count) {
    if (_pendingCount != count) {
      _pendingCount = count < 0 ? 0 : count;
      notifyListeners();
    }
  }

  void requestOpenInboxTab() {
    _openInboxTick++;
    notifyListeners();
  }

  Future<void> refreshPendingCount() async {
    if (!ApiClient.instance.isLoggedIn || ApiClient.instance.isCircuitOpen) return;
    try {
      final res = await ApiClient.instance.get('/api/store-orders/settings', retries: 0);
      if (res is Map) {
        final cnt = Fmt.toInt(res['pending_count']);
        setPendingCount(cnt);
      }
    } catch (_) {}
  }
}

/// Full-screen zoomable viewer for transfer receipt / payment proof images.
void showPaymentProofViewer(BuildContext context, String rawUrl) {
  final url = _resolveProofUrl(rawUrl);
  if (url.isEmpty) return;
  showDialog(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: Colors.black,
      insetPadding: const EdgeInsets.all(12),
      child: Stack(
        children: [
          InteractiveViewer(
            minScale: 0.5,
            maxScale: 5.0,
            child: Center(
              child: Image.network(
                url,
                fit: BoxFit.contain,
                loadingBuilder: (_, child, progress) =>
                    progress == null ? child : const Center(child: CircularProgressIndicator(color: Colors.white)),
                errorBuilder: (_, __, ___) => const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('تعذر تحميل صورة الإيصال', style: TextStyle(color: Colors.white)),
                ),
              ),
            ),
          ),
          Positioned(
            top: 8,
            left: 8,
            child: IconButton.filled(
              style: IconButton.styleFrom(backgroundColor: Colors.black54, foregroundColor: Colors.white),
              icon: const Icon(Icons.close),
              onPressed: () => Navigator.pop(ctx),
            ),
          ),
        ],
      ),
    ),
  );
}

String _resolveProofUrl(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return '';
  if (s.startsWith('http://') || s.startsWith('https://')) return s;
  final base = ApiClient.instance.activeBaseUrl;
  if (base.isEmpty) return s;
  return s.startsWith('/') ? '$base$s' : '$base/$s';
}

/// Reusable Reject dialog + Quick Review & Approve bottom sheet
class StoreOrderActions {
  static Future<bool> rejectOrder(BuildContext context, int storeOrderId, {String? storeRef}) async {
    final reasonCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('رفض طلب المتجر #${storeRef ?? storeOrderId}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'سيتم رفض الطلب دون أي أثر مخزني أو محاسبي، وتحديث حالته في المتجر إلى ملغي.',
              style: TextStyle(fontSize: 12.5),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: reasonCtrl,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'سبب الرفض (اختياري)',
                hintText: 'مثال: العميل لم يرد / طلب مكرر',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('تراجع')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('تأكيد الرفض'),
          ),
        ],
      ),
    );
    if (confirmed != true) return false;
    try {
      await ApiClient.instance.post('/api/store-orders/$storeOrderId/reject', {
        'reason': reasonCtrl.text.trim(),
      });
      unawaited(StoreInboxController.instance.refreshPendingCount());
      if (context.mounted) QuickToast.show(context, 'تم رفض طلب المتجر بنجاح');
      return true;
    } catch (e) {
      if (context.mounted) QuickToast.show(context, 'فشل رفض الطلب: $e', isError: true);
      return false;
    }
  }

  /// Opens quick-create product dialog and links it immediately to store_product_id.
  static Future<Map<String, dynamic>?> quickCreateProduct(
    BuildContext context, {
    required int storeOrderId,
    required dynamic storeProductId,
    required String defaultName,
    required double defaultPrice,
  }) async {
    final nameCtrl = TextEditingController(text: defaultName);
    final priceCtrl = TextEditingController(text: defaultPrice > 0 ? defaultPrice.toStringAsFixed(0) : '');
    final costCtrl = TextEditingController(text: '0');
    final stockCtrl = TextEditingController(text: '10');
    bool saveToStore = true;
    bool saving = false;

    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('إنشاء صنف محلي سريع وربطه'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'اسم الصنف *')),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: priceCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'سعر البيع *'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: costCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'التكلفة'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: stockCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'الكمية بالمخزون'),
                ),
                const SizedBox(height: 4),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: saveToStore,
                  onChanged: (v) => setDlg(() => saveToStore = v ?? true),
                  title: const Text('حفظ الربط دائماً في المتجر للمستقبل', style: TextStyle(fontSize: 12.5)),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: saving ? null : () => Navigator.pop(ctx), child: const Text('إلغاء')),
            ElevatedButton(
              onPressed: saving
                  ? null
                  : () async {
                      final name = nameCtrl.text.trim();
                      final price = Fmt.toDouble(priceCtrl.text);
                      if (name.isEmpty || price <= 0) {
                        QuickToast.show(context, 'أدخل اسم الصنف وسعر البيع', isError: true);
                        return;
                      }
                      setDlg(() => saving = true);
                      try {
                        final res = await ApiClient.instance.post(
                          '/api/store-orders/$storeOrderId/quick-create-product',
                          {
                            'store_product_id': storeProductId,
                            'name': name,
                            'price': price,
                            'cost': Fmt.toDouble(costCtrl.text),
                            'stock_quantity': Fmt.toDouble(stockCtrl.text, 10),
                            'save_to_store': saveToStore,
                          },
                        );
                        unawaited(ApiClient.instance.syncCatalogDelta(force: true, silent: true));
                        if (!ctx.mounted) return;
                        Navigator.pop(ctx, res is Map ? Map<String, dynamic>.from(res) : {'ok': true});
                      } catch (e) {
                        setDlg(() => saving = false);
                        if (context.mounted) QuickToast.show(context, 'فشل الإنشاء: $e', isError: true);
                      }
                    },
              child: saving
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('إنشاء وربط'),
            ),
          ],
        ),
      ),
    );
  }

  /// Opens local product search picker to link an unmatched store product.
  static Future<Map<String, dynamic>?> pickLocalProduct(BuildContext context, {String initialQuery = ''}) async {
    final qCtrl = TextEditingController(text: initialQuery);
    await LocalDataStore.instance.init();
    List<Map<String, dynamic>> allLocal = LocalDataStore.instance.products;

    return showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final q = qCtrl.text.trim().toLowerCase();
          final matches = allLocal.where((p) {
            if (q.isEmpty) return true;
            final hay = '${p['name'] ?? ''} ${p['product_code'] ?? ''} ${p['barcode'] ?? ''}'.toLowerCase();
            return hay.contains(q);
          }).take(35).toList();
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.72,
            maxChildSize: 0.92,
            builder: (_, scrollCtrl) => Padding(
              padding: EdgeInsets.fromLTRB(14, 14, 14, MediaQuery.of(ctx).viewInsets.bottom + 12),
              child: Column(
                children: [
                  const Text('اختر الصنف المحلي للربط', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
                  const SizedBox(height: 8),
                  TextField(
                    controller: qCtrl,
                    autofocus: true,
                    onChanged: (_) => setSheet(() {}),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'ابحث بالاسم أو الكود أو الباركود...',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: qCtrl.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear),
                              onPressed: () {
                                qCtrl.clear();
                                setSheet(() {});
                              },
                            )
                          : null,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: matches.isEmpty
                        ? const Center(child: Text('لا توجد أصناف مطابقة'))
                        : ListView.separated(
                            controller: scrollCtrl,
                            itemCount: matches.length,
                            separatorBuilder: (_, __) => const Divider(height: 1),
                            itemBuilder: (_, i) {
                              final p = matches[i];
                              return ListTile(
                                dense: true,
                                title: Row(
                                  children: [
                                    Flexible(
                                      child: Text((p['name'] ?? '').toString(),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                                    ),
                                    if (isTruthyFlag(p['is_set']) || isBundleProduct(p)) ...[
                                      const SizedBox(width: 6),
                                      ProductTypeBadge(product: p, compact: true),
                                    ],
                                  ],
                                ),
                                subtitle: Text(
                                    'كود: ${p['product_code'] ?? '-'} • متاح: ${Fmt.qty(effectiveProductStock(p))}'),
                                trailing: Text(Fmt.money(p['sale_price'] ?? p['price']),
                                    style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.primary)),
                                onTap: () => Navigator.pop(ctx, p),
                              );
                            },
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

  /// Opens the complete Quick Review & Approve bottom sheet (`GET /api/store-orders/:id`).
  static Future<bool> openQuickReviewSheet(
    BuildContext context, {
    required int storeOrderId,
    void Function(int storeOrderId)? onEditFull,
  }) async {
    final result = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => _StoreOrderReviewSheet(
        storeOrderId: storeOrderId,
        onEditFull: onEditFull,
      ),
    );
    return result == true;
  }
}

class _StoreOrderReviewSheet extends StatefulWidget {
  final int storeOrderId;
  final void Function(int storeOrderId)? onEditFull;

  const _StoreOrderReviewSheet({
    required this.storeOrderId,
    this.onEditFull,
  });

  @override
  State<_StoreOrderReviewSheet> createState() => _StoreOrderReviewSheetState();
}

class _StoreOrderReviewSheetState extends State<_StoreOrderReviewSheet> {
  bool _loading = true;
  bool _submitting = false;
  String? _error;

  Map<String, dynamic> _order = {};
  Map<String, dynamic> _settings = {};
  List<Map<String, dynamic>> _drivers = [];
  List<Map<String, dynamic>> _wallets = [];
  List<Map<String, dynamic>> _items = [];

  final _nameCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _govCtrl = TextEditingController();
  final _addrCtrl = TextEditingController();
  final _discCtrl = TextEditingController(text: '0');
  final _feeCtrl = TextEditingController(text: '0');
  final _prepaidCtrl = TextEditingController(text: '0');
  final _notesCtrl = TextEditingController();

  String _paymentMethod = 'عند الاستلام';
  String _deliveryFeePayment = 'مع الطلب';
  int? _driverId;
  int? _defaultDriverId;
  int? _walletId;
  bool _saveLinksToStore = true;

  @override
  void initState() {
    super.initState();
    _loadDetail();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    _govCtrl.dispose();
    _addrCtrl.dispose();
    _discCtrl.dispose();
    _feeCtrl.dispose();
    _prepaidCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadDetail({bool preserveForm = false}) async {
    if (!preserveForm) setState(() => _loading = true);
    try {
      final res = await ApiClient.instance.get('/api/store-orders/${widget.storeOrderId}');
      if (res is! Map) throw Exception('استجابة غير صالحة');
      final ord = res['order'] is Map ? Map<String, dynamic>.from(res['order']) : <String, dynamic>{};
      final sett = res['settings'] is Map ? Map<String, dynamic>.from(res['settings']) : <String, dynamic>{};
      final drvs = ApiClient.extractList(res['drivers']);
      final wals = ApiClient.extractList(res['wallets']);
      final rawItems = (ord['items'] is List)
          ? (ord['items'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
          : <Map<String, dynamic>>[];

      final defDrv = sett['default_driver_id'] != null ? Fmt.toInt(sett['default_driver_id']) : null;

      if (!mounted) return;
      setState(() {
        _order = ord;
        _settings = sett;
        _drivers = drvs;
        _wallets = wals;
        _items = rawItems;
        _defaultDriverId = (defDrv != null && defDrv > 0) ? defDrv : null;
        if (!preserveForm) {
          _nameCtrl.text = (ord['customer_name'] ?? '').toString();
          _phoneCtrl.text = (ord['phone'] ?? ord['whatsapp'] ?? '').toString();
          _govCtrl.text = (ord['region'] ?? ord['governorate'] ?? 'صنعاء').toString();
          _addrCtrl.text = (ord['address'] ?? '').toString();
          _discCtrl.text = Fmt.toDouble(ord['inferred_discount']).toStringAsFixed(0);
          _notesCtrl.text = '[طلب متجر #${ord['store_order_id'] ?? widget.storeOrderId}]';
          _driverId ??= _defaultDriverId;
          if (_wallets.isNotEmpty) _walletId ??= Fmt.toInt(_wallets.first['id']);
          final pm = (ord['payment_method'] ?? '').toString().toLowerCase();
          if (pm.contains('transfer') || pm.contains('wallet') || pm.contains('حوال') || pm.contains('محفظ')) {
            _paymentMethod = 'مدفوع مسبقاً (محفظة)';
          } else {
            _paymentMethod = 'عند الاستلام';
          }
        }
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  double get _itemsSubTotal {
    double sum = 0;
    for (final it in _items) {
      final qty = Fmt.toDouble(it['quantity'], 1);
      final price = Fmt.toDouble(it['unit_price'] ?? it['store_price'] ?? it['local_price']);
      sum += qty * price;
    }
    return sum;
  }

  double get _grandTotal {
    final disc = Fmt.toDouble(_discCtrl.text);
    final fee = _deliveryFeePayment == 'مع الطلب' ? Fmt.toDouble(_feeCtrl.text) : 0.0;
    return (_itemsSubTotal - disc + fee).clamp(0, double.infinity);
  }

  int get _unmatchedCount => _items.where((it) => it['matched'] != true && Fmt.toInt(it['local_product_id']) <= 0).length;

  Future<void> _linkProduct(Map<String, dynamic> item, int localProductId, {int? localVariantId}) async {
    try {
      await ApiClient.instance.post('/api/store-orders/${widget.storeOrderId}/link-product', {
        'store_product_id': item['store_product_id'],
        'local_product_id': localProductId,
        if (localVariantId != null) 'local_variant_id': localVariantId,
        'save_to_store': _saveLinksToStore,
      });
      if (mounted) QuickToast.show(context, 'تم ربط الصنف بنجاح ✓');
      await _loadDetail(preserveForm: true);
    } catch (e) {
      if (mounted) QuickToast.show(context, 'فشل الربط: $e', isError: true);
    }
  }

  Future<void> _approveOrder() async {
    if (_items.isEmpty) {
      QuickToast.show(context, 'لا توجد أصناف في الطلب', isError: true);
      return;
    }
    if (_unmatchedCount > 0) {
      QuickToast.show(context, 'يرجى ربط أو حذف الأصناف غير المربوطة أولاً ($_unmatchedCount)', isError: true);
      return;
    }
    for (final it in _items) {
      final isVarMode = (it['variant_mode'] ?? '').toString().trim().toLowerCase() == 'variants';
      final hasAvailVars = it['available_variants'] is List && (it['available_variants'] as List).isNotEmpty;
      if (isVarMode && hasAvailVars && (it['variant_id'] == null || Fmt.toInt(it['variant_id']) <= 0)) {
        QuickToast.show(
          context,
          'يرجى اختيار الشكل / اللون للصنف "${it['local_product_name'] ?? it['store_name'] ?? ''}" قبل الاعتماد',
          isError: true,
        );
        return;
      }
    }
    setState(() => _submitting = true);
    try {
      final payload = <String, dynamic>{
        'customer_name': _nameCtrl.text.trim(),
        'customer_phone': _phoneCtrl.text.trim(),
        'governorate': _govCtrl.text.trim().isEmpty ? 'صنعاء' : _govCtrl.text.trim(),
        'customer_address': _addrCtrl.text.trim(),
        'payment_method': _paymentMethod,
        if (_paymentMethod.contains('محفظة') || _paymentMethod.contains('مختلط')) ...{
          'prepaid_wallet_id': _walletId,
          'prepaid_wallet_amount': _paymentMethod.contains('محفظة')
              ? _grandTotal
              : Fmt.toDouble(_prepaidCtrl.text),
        },
        if (_driverId != null) 'driver_id': _driverId,
        'delivery_fee': Fmt.toDouble(_feeCtrl.text),
        'delivery_fee_payment': _deliveryFeePayment,
        'discount': Fmt.toDouble(_discCtrl.text),
        'total_amount': _grandTotal,
        'notes': _notesCtrl.text.trim(),
        'save_links_to_store': _saveLinksToStore,
        'items': _items.map((it) => {
              'store_product_id': it['store_product_id'],
              'product_id': Fmt.toInt(it['local_product_id']),
              'local_product_name': (it['local_product_name'] ?? it['store_name'] ?? '').toString(),
              'store_name': (it['store_name'] ?? '').toString(),
              'quantity': Fmt.toDouble(it['quantity'], 1),
              'unit_price': Fmt.toDouble(it['unit_price'] ?? it['store_price'] ?? it['local_price']),
              if (it['variant_id'] != null) 'variant_id': Fmt.toInt(it['variant_id']),
              if ((it['variant_label'] ?? '').toString().isNotEmpty) 'variant_label': it['variant_label'].toString(),
              if ((it['sale_mode'] ?? '').toString().isNotEmpty) 'sale_mode': it['sale_mode'].toString(),
              'save_link': _saveLinksToStore,
            }).toList(),
      };
      await ApiClient.instance.post('/api/store-orders/${widget.storeOrderId}/approve', payload);
      unawaited(StoreInboxController.instance.refreshPendingCount());
      if (!mounted) return;
      QuickToast.show(context, 'تم اعتماد طلب المتجر وتحويله لطلب رسمي ✓');
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) QuickToast.show(context, 'فشل الاعتماد: $e', isError: true);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final proofUrl = (_order['payment_proof_url'] ?? '').toString().trim();
    final storeRef = (_order['store_order_id'] ?? widget.storeOrderId).toString();

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.9,
      maxChildSize: 0.96,
      minChildSize: 0.5,
      builder: (_, scrollCtrl) => Column(
        children: [
          // Header
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
            child: Row(
              children: [
                const Icon(Icons.shopping_bag_rounded, color: Color(0xFFEA580C)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('مراجعة طلب المتجر #$storeRef',
                      style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w900)),
                ),
                if (widget.onEditFull != null)
                  TextButton.icon(
                    onPressed: () {
                      Navigator.pop(context, false);
                      widget.onEditFull!(widget.storeOrderId);
                    },
                    icon: const Icon(Icons.open_in_new, size: 16),
                    label: const Text('تعديل كامل', style: TextStyle(fontSize: 12)),
                  ),
                IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context, false)),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('تعذر تحميل الطلب: $_error', textAlign: TextAlign.center),
                            const SizedBox(height: 8),
                            ElevatedButton(onPressed: _loadDetail, child: const Text('إعادة المحاولة')),
                          ],
                        ),
                      )
                    : ListView(
                        controller: scrollCtrl,
                        padding: EdgeInsets.fromLTRB(14, 10, 14, MediaQuery.of(context).viewInsets.bottom + 20),
                        children: [
                          // Payment Proof Image Card
                          if (proofUrl.isNotEmpty) ...[
                            InkWell(
                              onTap: () => showPaymentProofViewer(context, proofUrl),
                              borderRadius: BorderRadius.circular(12),
                              child: Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: AppTheme.primary.withOpacity(0.07),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: AppTheme.primary.withOpacity(0.25)),
                                ),
                                child: Row(
                                  children: [
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(8),
                                      child: Image.network(
                                        _resolveProofUrl(proofUrl),
                                        width: 56,
                                        height: 56,
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, __, ___) =>
                                            const Icon(Icons.receipt_long, size: 36, color: AppTheme.primary),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    const Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text('إيصال التحويل مرفق',
                                              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                                          Text('اضغط لمعاينة وتكبير صورة الإيصال',
                                              style: TextStyle(fontSize: 11.5, color: AppTheme.primary)),
                                        ],
                                      ),
                                    ),
                                    const Icon(Icons.zoom_in, color: AppTheme.primary),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                          ],

                          // Customer Info
                          const Text('بيانات العميل', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _nameCtrl,
                                  decoration: const InputDecoration(isDense: true, labelText: 'اسم العميل'),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: TextField(
                                  controller: _phoneCtrl,
                                  keyboardType: TextInputType.phone,
                                  decoration: const InputDecoration(isDense: true, labelText: 'الهاتف'),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _govCtrl,
                                  decoration: const InputDecoration(isDense: true, labelText: 'المحافظة / المنطقة'),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                flex: 2,
                                child: TextField(
                                  controller: _addrCtrl,
                                  decoration: const InputDecoration(isDense: true, labelText: 'العنوان'),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),

                          // Items Section
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text('الأصناف (${_items.length})',
                                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
                              Row(
                                children: [
                                  Checkbox(
                                    visualDensity: VisualDensity.compact,
                                    value: _saveLinksToStore,
                                    onChanged: (v) => setState(() => _saveLinksToStore = v ?? true),
                                  ),
                                  const Text('حفظ الربط للمستقبل', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                                ],
                              ),
                            ],
                          ),
                          ..._items.asMap().entries.map((entry) {
                            final idx = entry.key;
                            final it = entry.value;
                            final matched = it['matched'] == true || Fmt.toInt(it['local_product_id']) > 0;
                            final belowCost = it['below_cost'] == true;
                            final stockOk = it['stock_ok'] != false;
                            final availVars = (it['available_variants'] is List)
                                ? (it['available_variants'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
                                : <Map<String, dynamic>>[];
                            final suggestions = (it['suggestions'] is List)
                                ? (it['suggestions'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
                                : <Map<String, dynamic>>[];
                            final qty = Fmt.toDouble(it['quantity'], 1);
                            final unitPrice = Fmt.toDouble(it['unit_price'] ?? it['store_price'] ?? it['local_price']);

                            return Card(
                              margin: const EdgeInsets.only(bottom: 8),
                              color: matched ? null : const Color(0xFFFFF7ED),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                                side: BorderSide(
                                  color: matched
                                      ? (belowCost || !stockOk ? AppTheme.warning : Colors.grey.withOpacity(0.2))
                                      : const Color(0xFFEA580C),
                                  width: matched ? 1 : 1.4,
                                ),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(10),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                (it['store_name'] ?? it['local_product_name'] ?? 'صنف').toString(),
                                                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                                              ),
                                              if ((it['size_name'] ?? '').toString().isNotEmpty)
                                                Text('المقاس المطلوب: ${it['size_name']}',
                                                    style: const TextStyle(fontSize: 11.5, color: AppTheme.primary, fontWeight: FontWeight.w700)),
                                              if (matched)
                                                Text(
                                                  'المحلي: ${it['local_product_name'] ?? ''} • سعر المحلي: ${Fmt.money(it['local_price'])} • المخزون: ${Fmt.qty(it['local_stock'])}',
                                                  style: TextStyle(fontSize: 11, color: Colors.grey.shade700),
                                                ),
                                            ],
                                          ),
                                        ),
                                        IconButton(
                                          visualDensity: VisualDensity.compact,
                                          tooltip: 'حذف الصنف',
                                          icon: const Icon(Icons.delete_outline, color: AppTheme.danger, size: 19),
                                          onPressed: () => setState(() => _items.removeAt(idx)),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 6),
                                    Row(
                                      children: [
                                        Text('الكمية: ${Fmt.qty(qty)}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                                        const SizedBox(width: 12),
                                        Text('سعر المتجر: ${Fmt.money(unitPrice)}',
                                            style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.primary, fontSize: 12.5)),
                                        const Spacer(),
                                        Text(Fmt.money(qty * unitPrice),
                                            style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13.5)),
                                      ],
                                    ),
                                    if (belowCost || !stockOk) ...[
                                      const SizedBox(height: 4),
                                      Wrap(
                                        spacing: 6,
                                        children: [
                                          if (belowCost)
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                              decoration: BoxDecoration(
                                                  color: AppTheme.danger.withOpacity(0.12),
                                                  borderRadius: BorderRadius.circular(6)),
                                              child: Text('⚠ أقل من التكلفة (${Fmt.money(it['local_cost'])})',
                                                  style: const TextStyle(fontSize: 10.5, color: AppTheme.danger, fontWeight: FontWeight.w800)),
                                            ),
                                          if (!stockOk)
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                              decoration: BoxDecoration(
                                                  color: AppTheme.warning.withOpacity(0.15),
                                                  borderRadius: BorderRadius.circular(6)),
                                              child: Text('⚠ نقص مخزون (متاح ${Fmt.qty(it['local_stock'])})',
                                                  style: const TextStyle(fontSize: 10.5, color: AppTheme.warning, fontWeight: FontWeight.w800)),
                                            ),
                                        ],
                                      ),
                                    ],
                                    // Variants dropdown for sets & independent variants
                                    if (matched && availVars.isNotEmpty) ...[
                                      const SizedBox(height: 6),
                                      Builder(
                                        builder: (_) {
                                          final isVarMode = (it['variant_mode'] ?? '').toString().trim().toLowerCase() == 'variants';
                                          final curVid = it['variant_id'] != null ? Fmt.toInt(it['variant_id']) : null;
                                          final validVid = (curVid != null && availVars.any((v) => Fmt.toInt(v['id']) == curVid))
                                              ? curVid
                                              : null;
                                          final ddValue = isVarMode
                                              ? validVid
                                              : (validVid ?? ((it['sale_mode'] ?? '').toString() == 'full_set' ? -1 : null));
                                          return DropdownButtonFormField<int?>(
                                            value: ddValue,
                                            isDense: true,
                                            decoration: InputDecoration(
                                              labelText: isVarMode ? '🎨 اختر الشكل / النوع (إلزامي)' : '📦 اختر الطقم أو المقاس',
                                              contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                            ),
                                            items: [
                                              if (!isVarMode)
                                                const DropdownMenuItem<int?>(
                                                  value: -1,
                                                  child: Text('📦 طقم كامل', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                                                ),
                                              ...availVars.map((v) => DropdownMenuItem<int?>(
                                                    value: Fmt.toInt(v['id']),
                                                    child: Text(
                                                      '${variantDisplayLabel(v)} (متاح: ${Fmt.qty(v['stock_quantity'])})',
                                                      style: const TextStyle(fontSize: 12),
                                                    ),
                                                  )),
                                            ],
                                            onChanged: (vid) {
                                              if (vid == null) return;
                                              if (vid == -1 && !isVarMode) {
                                                setState(() {
                                                  it['variant_id'] = null;
                                                  it['variant_label'] = 'طقم كامل';
                                                  it['sale_mode'] = 'full_set';
                                                });
                                                return;
                                              }
                                              final picked = availVars.firstWhere((v) => Fmt.toInt(v['id']) == vid);
                                              setState(() {
                                                it['variant_id'] = vid;
                                                it['variant_label'] = variantDisplayLabel(picked);
                                                it['sale_mode'] = 'size';
                                              });
                                            },
                                          );
                                        },
                                      ),
                                    ],
                                    // Unmatched item actions: suggestions + search + quick create
                                    if (!matched) ...[
                                      const SizedBox(height: 8),
                                      const Text('⚠ صنف غير مربوط — اربطه الآن:',
                                          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: Color(0xFFEA580C))),
                                      if (suggestions.isNotEmpty) ...[
                                        const SizedBox(height: 4),
                                        Wrap(
                                          spacing: 6,
                                          runSpacing: 4,
                                          children: suggestions.take(3).map((sug) {
                                            return ActionChip(
                                              visualDensity: VisualDensity.compact,
                                              avatar: const Icon(Icons.link, size: 14, color: AppTheme.primary),
                                              label: Text(
                                                '${sug['name']} (${Fmt.money(sug['price'])})',
                                                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                                              ),
                                              onPressed: () => _linkProduct(it, Fmt.toInt(sug['id'])),
                                            );
                                          }).toList(),
                                        ),
                                      ],
                                      const SizedBox(height: 6),
                                      Row(
                                        children: [
                                          Expanded(
                                            child: OutlinedButton.icon(
                                              style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                                              icon: const Icon(Icons.search, size: 16),
                                              label: const Text('بحث في المحلي', style: TextStyle(fontSize: 11.5)),
                                              onPressed: () async {
                                                final picked = await StoreOrderActions.pickLocalProduct(
                                                  context,
                                                  initialQuery: (it['store_name'] ?? '').toString(),
                                                );
                                                if (picked != null) {
                                                  await _linkProduct(it, Fmt.toInt(picked['id']));
                                                }
                                              },
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: FilledButton.tonalIcon(
                                              style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                                              icon: const Icon(Icons.add, size: 16),
                                              label: const Text('إنشاء سريع', style: TextStyle(fontSize: 11.5)),
                                              onPressed: () async {
                                                final created = await StoreOrderActions.quickCreateProduct(
                                                  context,
                                                  storeOrderId: widget.storeOrderId,
                                                  storeProductId: it['store_product_id'],
                                                  defaultName: (it['store_name'] ?? '').toString(),
                                                  defaultPrice: unitPrice,
                                                );
                                                if (created != null) {
                                                  await _loadDetail(preserveForm: true);
                                                }
                                              },
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            );
                          }),

                          const SizedBox(height: 10),
                          // Driver, Payment, Fees, Discount
                          DropdownButtonFormField<int?>(
                            value: _drivers.any((d) => Fmt.toInt(d['id']) == _driverId) ? _driverId : null,
                            isDense: true,
                            decoration: const InputDecoration(labelText: 'المندوب'),
                            items: [
                              const DropdownMenuItem<int?>(value: null, child: Text('بدون مندوب حالياً')),
                              ..._drivers.map((d) {
                                final did = Fmt.toInt(d['id']);
                                final isDef = _defaultDriverId == did;
                                return DropdownMenuItem<int?>(
                                  value: did,
                                  child: Text('${d['name'] ?? ''}${isDef ? ' ⭐ (افتراضي)' : ''}'),
                                );
                              }),
                            ],
                            onChanged: (v) => setState(() => _driverId = v),
                          ),
                          const SizedBox(height: 8),
                          DropdownButtonFormField<String>(
                            value: _paymentMethod,
                            isDense: true,
                            decoration: const InputDecoration(labelText: 'طريقة الدفع'),
                            items: const [
                              DropdownMenuItem(value: 'عند الاستلام', child: Text('عند الاستلام')),
                              DropdownMenuItem(value: 'مدفوع مسبقاً (محفظة)', child: Text('مدفوع مسبقاً (محفظة)')),
                              DropdownMenuItem(value: 'مدفوع مسبقاً (مختلط)', child: Text('مدفوع مسبقاً (مختلط)')),
                            ],
                            onChanged: (v) => setState(() => _paymentMethod = v ?? 'عند الاستلام'),
                          ),
                          if (_paymentMethod.contains('محفظة') || _paymentMethod.contains('مختلط')) ...[
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: DropdownButtonFormField<int?>(
                                    value: _wallets.any((w) => Fmt.toInt(w['id']) == _walletId) ? _walletId : null,
                                    isDense: true,
                                    decoration: const InputDecoration(labelText: 'المحفظة'),
                                    items: _wallets
                                        .map((w) => DropdownMenuItem<int?>(
                                              value: Fmt.toInt(w['id']),
                                              child: Text((w['name'] ?? '').toString()),
                                            ))
                                        .toList(),
                                    onChanged: (v) => setState(() => _walletId = v),
                                  ),
                                ),
                                if (_paymentMethod.contains('مختلط')) ...[
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: TextField(
                                      controller: _prepaidCtrl,
                                      keyboardType: TextInputType.number,
                                      decoration: const InputDecoration(isDense: true, labelText: 'المدفوع بالمحفظة'),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ],
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _discCtrl,
                                  keyboardType: TextInputType.number,
                                  onChanged: (_) => setState(() {}),
                                  decoration: const InputDecoration(isDense: true, labelText: 'الخصم'),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: TextField(
                                  controller: _feeCtrl,
                                  keyboardType: TextInputType.number,
                                  onChanged: (_) => setState(() {}),
                                  decoration: const InputDecoration(isDense: true, labelText: 'رسوم التوصيل'),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: _notesCtrl,
                            decoration: const InputDecoration(isDense: true, labelText: 'ملاحظات الطلب'),
                          ),
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: AppTheme.primary.withOpacity(0.08),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text('الإجمالي النهائي للاعتماد', style: TextStyle(fontWeight: FontWeight.w800)),
                                Text(Fmt.money(_grandTotal),
                                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: AppTheme.primary)),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppTheme.success,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 13),
                              ),
                              onPressed: _submitting ? null : _approveOrder,
                              icon: _submitting
                                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                                  : const Icon(Icons.check_circle),
                              label: Text(_unmatchedCount > 0
                                  ? 'اربط $_unmatchedCount أصناف أولاً للاعتماد'
                                  : 'اعتماد الطلب وتحويله للرسمي'),
                            ),
                          ),
                        ],
                      ),
          ),
        ],
      ),
    );
  }
}

/// Complete embeddable Store Inbox tab view (mounted directly inside OrdersScreen top TabBar).
class StoreInboxView extends StatefulWidget {
  final VoidCallback? onOrderApproved;
  final void Function(int storeOrderId)? onEditInAddOrder;

  const StoreInboxView({
    super.key,
    this.onOrderApproved,
    this.onEditInAddOrder,
  });

  @override
  State<StoreInboxView> createState() => _StoreInboxViewState();
}

class _StoreInboxViewState extends State<StoreInboxView> {
  bool _loading = true;
  bool _pulling = false;
  bool _savingSettings = false;
  bool _showSettingsBar = false;

  String _statusFilter = 'pending'; // pending | approved | rejected | all
  List<Map<String, dynamic>> _orders = [];
  Map<String, int> _counts = {'pending': 0, 'approved': 0, 'rejected': 0};
  List<Map<String, dynamic>> _drivers = [];

  int? _defaultDriverId;
  bool _useStorePriceDefault = true;
  bool _reverseStatusSync = true;
  bool _enabled = true;
  int _intervalMs = 60000;
  String? _lastPullAt;
  String? _lastError;

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  Future<void> _loadAll() async {
    setState(() => _loading = true);
    await Future.wait([_loadSettings(), _loadOrders()]);
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _loadSettings() async {
    try {
      final res = await ApiClient.instance.get('/api/store-orders/settings');
      if (res is Map) {
        final s = res['settings'] is Map ? Map<String, dynamic>.from(res['settings']) : <String, dynamic>{};
        final drvs = ApiClient.extractList(res['drivers']);
        final pending = Fmt.toInt(res['pending_count']);
        StoreInboxController.instance.setPendingCount(pending);
        if (!mounted) return;
        setState(() {
          _drivers = drvs;
          final rawDrv = s['default_driver_id'];
          _defaultDriverId = rawDrv != null && Fmt.toInt(rawDrv) > 0 ? Fmt.toInt(rawDrv) : null;
          _useStorePriceDefault = s['use_store_price_default'] != false && s['use_store_price_default'] != 0;
          _reverseStatusSync = s['reverse_status_sync'] != false && s['reverse_status_sync'] != 0;
          _enabled = s['enabled'] != false && s['enabled'] != 0;
          _intervalMs = Fmt.toInt(s['interval_ms'], 60000);
          _lastPullAt = (s['last_pull_at'] ?? '').toString();
          _lastError = (s['last_error'] ?? '').toString();
        });
      }
    } catch (_) {}
  }

  Future<void> _loadOrders() async {
    try {
      final res = await ApiClient.instance.get('/api/store-orders', query: {
        'status': _statusFilter,
        'limit': 50,
      });
      if (res is Map) {
        final list = ApiClient.extractList(res['orders']);
        final cnts = res['counts'] is Map ? Map<String, dynamic>.from(res['counts']) : <String, dynamic>{};
        final pending = Fmt.toInt(cnts['pending']);
        StoreInboxController.instance.setPendingCount(pending);
        if (!mounted) return;
        setState(() {
          _orders = list;
          _counts = {
            'pending': pending,
            'approved': Fmt.toInt(cnts['approved']),
            'rejected': Fmt.toInt(cnts['rejected']),
          };
        });
      }
    } catch (e) {
      if (mounted) QuickToast.show(context, 'تعذر تحميل وارد المتجر: $e', isError: true);
    }
  }

  Future<void> _saveSettings() async {
    setState(() => _savingSettings = true);
    try {
      await ApiClient.instance.put('/api/store-orders/settings', {
        'default_driver_id': _defaultDriverId,
        'use_store_price_default': _useStorePriceDefault,
        'reverse_status_sync': _reverseStatusSync,
        'enabled': _enabled,
        'interval_ms': _intervalMs,
      });
      if (mounted) QuickToast.show(context, 'تم حفظ إعدادات وارد المتجر ✓');
    } catch (e) {
      if (mounted) QuickToast.show(context, 'فشل حفظ الإعدادات: $e', isError: true);
    } finally {
      if (mounted) setState(() => _savingSettings = false);
    }
  }

  Future<void> _pullNow() async {
    if (_pulling) return;
    setState(() => _pulling = true);
    try {
      final res = await ApiClient.instance.post('/api/store-orders/pull', {});
      final fetched = res is Map ? Fmt.toInt(res['fetched']) : 0;
      final inserted = res is Map ? Fmt.toInt(res['inserted']) : 0;
      await _loadAll();
      if (mounted) {
        QuickToast.show(
          context,
          inserted > 0 ? 'تم سحب $inserted طلب جديد من المتجر ✓' : 'تم الفحص ($fetched) — لا توجد طلبات جديدة',
        );
      }
    } catch (e) {
      if (mounted) QuickToast.show(context, 'فشل السحب من المتجر: $e', isError: true);
    } finally {
      if (mounted) setState(() => _pulling = false);
    }
  }

  Future<void> _openWhatsAppConfirm(Map<String, dynamic> o) async {
    var clean = Fmt.normalizePhone((o['whatsapp'] ?? o['phone'] ?? '').toString());
    if (clean.isEmpty) return;
    if (clean.length == 9 && clean.startsWith('7')) clean = '967$clean';
    final msg = Uri.encodeComponent(
      'مرحباً ${o['customer_name'] ?? ''}، تم استلام طلبك رقم #${o['store_order_id'] ?? o['id']} من متجر لمسات منزلية بمبلغ ${Fmt.money(o['total_amount'])}، هل نؤكد تجهيزه وتوصيله؟',
    );
    await launchUrl(Uri.parse('https://wa.me/$clean?text=$msg'), mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        // Top Control Bar: Pull Now + Settings Toggle
        Container(
          color: Theme.of(context).cardColor,
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFFEA580C),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 10),
                      ),
                      onPressed: _pulling ? null : _pullNow,
                      icon: _pulling
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                            )
                          : const Icon(Icons.cloud_download_outlined, size: 18),
                      label: Text(_pulling ? 'جاري السحب...' : 'سحب الطلبات الآن',
                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: () => setState(() => _showSettingsBar = !_showSettingsBar),
                    icon: Icon(_showSettingsBar ? Icons.expand_less : Icons.tune_rounded, size: 18),
                    label: const Text('إعدادات المتجر', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                  ),
                ],
              ),
              if (_showSettingsBar) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.primary.withOpacity(0.05),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.primary.withOpacity(0.18)),
                  ),
                  child: Column(
                    children: [
                      DropdownButtonFormField<int?>(
                        value: _drivers.any((d) => Fmt.toInt(d['id']) == _defaultDriverId) ? _defaultDriverId : null,
                        isDense: true,
                        decoration: const InputDecoration(
                          labelText: 'المندوب الافتراضي للتنبيه والإسناد',
                          contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        ),
                        items: [
                          const DropdownMenuItem<int?>(value: null, child: Text('بدون مندوب افتراضي')),
                          ..._drivers.map((d) => DropdownMenuItem<int?>(
                                value: Fmt.toInt(d['id']),
                                child: Text('${d['name'] ?? ''}'),
                              )),
                        ],
                        onChanged: (v) {
                          setState(() => _defaultDriverId = v);
                          _saveSettings();
                        },
                      ),
                      const SizedBox(height: 6),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('اعتماد سعر المتجر افتراضياً', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                        value: _useStorePriceDefault,
                        onChanged: _savingSettings
                            ? null
                            : (v) {
                                setState(() => _useStorePriceDefault = v);
                                _saveSettings();
                              },
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('تحديث حالة المتجر تلقائياً (Reverse Sync)',
                            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                        value: _reverseStatusSync,
                        onChanged: _savingSettings
                            ? null
                            : (v) {
                                setState(() => _reverseStatusSync = v);
                                _saveSettings();
                              },
                      ),
                      if ((_lastPullAt ?? '').isNotEmpty)
                        Align(
                          alignment: Alignment.centerRight,
                          child: Text('آخر سحب: ${Fmt.dateShort(_lastPullAt)}',
                              style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
                        ),
                      if ((_lastError ?? '').isNotEmpty)
                        Align(
                          alignment: Alignment.centerRight,
                          child: Text('آخر خطأ: $_lastError',
                              style: const TextStyle(fontSize: 11, color: AppTheme.danger)),
                        ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 6),
              // Status Filter Chips
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    ('pending', 'بانتظار الاعتماد (${_counts['pending'] ?? 0})'),
                    ('approved', 'المعتمدة (${_counts['approved'] ?? 0})'),
                    ('rejected', 'المرفوضة (${_counts['rejected'] ?? 0})'),
                    ('all', 'الكل'),
                  ].map((opt) {
                    return Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: ChoiceChip(
                        visualDensity: VisualDensity.compact,
                        label: Text(opt.$2, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                        selected: _statusFilter == opt.$1,
                        onSelected: (_) {
                          setState(() => _statusFilter = opt.$1);
                          _loadOrders();
                        },
                      ),
                    );
                  }).toList(),
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: _loadAll,
                  child: _orders.isEmpty
                      ? ListView(
                          children: const [
                            SizedBox(height: 110),
                            Center(child: Text('لا توجد طلبات متجر في هذا القسم')),
                          ],
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 84),
                          itemCount: _orders.length,
                          itemBuilder: (_, i) {
                            final o = _orders[i];
                            final id = Fmt.toInt(o['id']);
                            final storeRef = (o['store_order_id'] ?? id).toString();
                            final revStatus = (o['review_status'] ?? 'pending').toString();
                            final isPending = revStatus == 'pending';
                            final unmatched = Fmt.toInt(o['unmatched_count']);
                            final stockIssues = Fmt.toInt(o['stock_issues_count']);
                            final belowCost = Fmt.toInt(o['below_cost_count']);
                            final ready = o['ready_to_approve'] == true && unmatched == 0;
                            final proofUrl = (o['payment_proof_url'] ?? '').toString().trim();

                            return Card(
                              margin: const EdgeInsets.only(bottom: 10),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                                side: BorderSide(
                                  color: isPending
                                      ? (ready ? AppTheme.success.withOpacity(0.45) : const Color(0xFFEA580C).withOpacity(0.45))
                                      : Colors.grey.withOpacity(0.2),
                                ),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFFEA580C).withOpacity(0.12),
                                            borderRadius: BorderRadius.circular(8),
                                          ),
                                          child: Text('🛍️ #$storeRef',
                                              style: const TextStyle(
                                                  fontWeight: FontWeight.w900, fontSize: 12, color: Color(0xFFEA580C))),
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text((o['customer_name'] ?? 'عميل متجر').toString(),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5)),
                                        ),
                                        Text(Fmt.money(o['total_amount']),
                                            style: const TextStyle(
                                                fontWeight: FontWeight.w900, fontSize: 15, color: AppTheme.primary)),
                                      ],
                                    ),
                                    const SizedBox(height: 5),
                                    Text(
                                      '${o['phone'] ?? ''} • ${o['region'] ?? ''} ${o['address'] ?? ''}',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                                    ),
                                    const SizedBox(height: 6),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 4,
                                      children: [
                                        _pill('${Fmt.toInt(o['items_count'])} أصناف', AppTheme.primary),
                                        if ((o['payment_method'] ?? '').toString().isNotEmpty)
                                          _pill(o['payment_method'].toString(), Colors.indigo),
                                        if (isPending && ready) _pill('✓ جاهز للاعتماد', AppTheme.success),
                                        if (unmatched > 0) _pill('⚠ غير مربوط: $unmatched', const Color(0xFFEA580C)),
                                        if (stockIssues > 0) _pill('⚠ نقص مخزون: $stockIssues', AppTheme.warning),
                                        if (belowCost > 0) _pill('⚠ أقل من التكلفة: $belowCost', AppTheme.danger),
                                        if (revStatus == 'approved')
                                          _pill('✓ معتمد (#${o['local_online_order_id'] ?? ''})', AppTheme.success),
                                        if (revStatus == 'rejected') _pill('✗ مرفوض', AppTheme.danger),
                                        if (proofUrl.isNotEmpty)
                                          InkWell(
                                            onTap: () => showPaymentProofViewer(context, proofUrl),
                                            child: _pill('📎 إيصال الدفع', Colors.teal),
                                          ),
                                      ],
                                    ),
                                    if (isPending) ...[
                                      const Divider(height: 14),
                                      Row(
                                        children: [
                                          Expanded(
                                            child: FilledButton.icon(
                                              style: FilledButton.styleFrom(
                                                backgroundColor: AppTheme.success,
                                                visualDensity: VisualDensity.compact,
                                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                                              ),
                                              icon: const Icon(Icons.fact_check_outlined, size: 16),
                                              label: const Text('مراجعة واعتماد', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800)),
                                              onPressed: () async {
                                                final ok = await StoreOrderActions.openQuickReviewSheet(
                                                  context,
                                                  storeOrderId: id,
                                                  onEditFull: widget.onEditInAddOrder,
                                                );
                                                if (ok) {
                                                  _loadAll();
                                                  widget.onOrderApproved?.call();
                                                }
                                              },
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: OutlinedButton.icon(
                                              style: OutlinedButton.styleFrom(
                                                visualDensity: VisualDensity.compact,
                                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                                              ),
                                              icon: const Icon(Icons.edit_note, size: 17),
                                              label: const Text('تعديل كامل', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800)),
                                              onPressed: () => widget.onEditInAddOrder?.call(id),
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          IconButton.filledTonal(
                                            visualDensity: VisualDensity.compact,
                                            tooltip: 'تأكيد عبر واتساب',
                                            icon: const Icon(Icons.chat, color: Colors.green, size: 18),
                                            onPressed: () => _openWhatsAppConfirm(o),
                                          ),
                                          IconButton(
                                            visualDensity: VisualDensity.compact,
                                            tooltip: 'رفض / إلغاء',
                                            icon: const Icon(Icons.cancel_outlined, color: AppTheme.danger, size: 20),
                                            onPressed: () async {
                                              final rejected = await StoreOrderActions.rejectOrder(context, id, storeRef: storeRef);
                                              if (rejected) _loadAll();
                                            },
                                          ),
                                        ],
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
        ),
      ],
    );
  }

  Widget _pill(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(text, style: TextStyle(color: color, fontSize: 10.5, fontWeight: FontWeight.w800)),
    );
  }
}

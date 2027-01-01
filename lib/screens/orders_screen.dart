import 'dart:async';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/api_client.dart';
import '../core/local_store.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../core/pdf_invoice_service.dart';
import '../core/utils/smart_promo_pricing.dart';
import '../widgets/quick_toast.dart';
import '../widgets/notifications_sheet.dart';
import '../widgets/store_inbox_view.dart';
import '../widgets/server_route_switcher.dart';
import 'add_order_screen.dart';
import 'drivers_screen.dart';

class OrdersScreen extends StatefulWidget {
  final int initialTabIndex;
  const OrdersScreen({super.key, this.initialTabIndex = 0});

  @override
  State<OrdersScreen> createState() => _OrdersScreenState();
}

class _OrdersScreenState extends State<OrdersScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;
  int _lastInboxTick = 0;
  final _searchCtrl = TextEditingController();
  Timer? _searchDebounce;
  bool _loading = true;
  String _statusFilter = '';
  int? _driverFilter;
  List<Map<String, dynamic>> _orders = [];
  List<Map<String, dynamic>> _drivers = [];

  static const _statusOptions = [
    ('', 'الكل'),
    ('جديد', 'جديد'),
    ('pending', 'قيد الانتظار'),
    ('مُسند لمندوب', 'مُسند'),
    ('قيد التوصيل', 'قيد التوصيل'),
    ('تم التوصيل', 'تم التوصيل'),
    ('ملغي', 'ملغي'),
  ];

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 2, vsync: this, initialIndex: widget.initialTabIndex.clamp(0, 1));
    _lastInboxTick = StoreInboxController.instance.openInboxTick;
    StoreInboxController.instance.addListener(_onStoreInboxSignal);
    _loadOrders();
    unawaited(StoreInboxController.instance.refreshPendingCount());
  }

  void _onStoreInboxSignal() {
    final tick = StoreInboxController.instance.openInboxTick;
    if (tick != _lastInboxTick) {
      _lastInboxTick = tick;
      if (mounted && _tabCtrl.index != 1) {
        _tabCtrl.animateTo(1);
      }
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    StoreInboxController.instance.removeListener(_onStoreInboxSignal);
    _tabCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  static String _normSearch(String s) {
    const arDigits = '٠١٢٣٤٥٦٧٨٩';
    const faDigits = '۰۱۲۳۴۵۶۷۸۹';
    final buf = StringBuffer();
    for (final ch in s.trim().toLowerCase().replaceAll('#', '').split('')) {
      final ai = arDigits.indexOf(ch);
      if (ai >= 0) {
        buf.write(ai);
      } else {
        final fi = faDigits.indexOf(ch);
        if (fi >= 0) {
          buf.write(fi);
        } else if (ch == 'أ' || ch == 'إ' || ch == 'آ') {
          buf.write('ا');
        } else if (ch == 'ة') {
          buf.write('ه');
        } else if (ch == 'ى') {
          buf.write('ي');
        } else {
          buf.write(ch);
        }
      }
    }
    return buf.toString();
  }

  List<Map<String, dynamic>> _filterLocalOrders(List<Map<String, dynamic>> src) {
    final q = _normSearch(_searchCtrl.text);
    return src.where((o) {
      if (_statusFilter.isNotEmpty && (o['status'] ?? '').toString() != _statusFilter) return false;
      if (_driverFilter != null && Fmt.toInt(o['driver_id']) != _driverFilter) return false;
      if (q.isNotEmpty) {
        final hay = _normSearch(
          '${o['id'] ?? ''} ${o['order_number'] ?? ''} ${o['customer_name'] ?? ''} '
          '${o['customer_phone'] ?? ''} ${o['phone'] ?? ''} ${o['customer_address'] ?? ''} '
          '${o['address'] ?? ''} ${o['driver_name'] ?? ''} ${o['notes'] ?? ''}',
        );
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList();
  }

  Future<List<Map<String, dynamic>>> _resolveItemsWithPromo(
    Map<String, dynamic> fullOrder,
    List<Map<String, dynamic>> rawItems,
  ) async {
    final enabled = SmartPromoPricing.isPromoEnabledFromRecord(fullOrder, rawItems);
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

  double _resolveOrderDiscount(Map<String, dynamic> ord) {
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

  Future<void> _loadOrders() async {
    final store = LocalDataStore.instance;
    final hasCached = store.recentOrders.isNotEmpty;
    if (hasCached && mounted) {
      setState(() {
        _orders = _filterLocalOrders(store.recentOrders);
        if (_drivers.isEmpty && store.drivers.isNotEmpty) {
          _drivers = List<Map<String, dynamic>>.from(store.drivers);
        }
        _loading = false;
      });
    } else if (mounted) {
      setState(() => _loading = true);
    }

    final api = ApiClient.instance;
    final isUnfiltered = _statusFilter.isEmpty && _driverFilter == null && _searchCtrl.text.trim().isEmpty;
    try {
      final rawQ = _searchCtrl.text.trim();
      final res = await Future.wait([
        api.get('/online-orders', query: {
          'page': 1,
          'limit': rawQ.isNotEmpty ? 150 : 80,
          if (_statusFilter.isNotEmpty) 'status': _statusFilter,
          if (_driverFilter != null) 'driver_id': _driverFilter,
          if (rawQ.isNotEmpty) 'search': rawQ,
          if (rawQ.isNotEmpty) 'q': rawQ,
        }),
        if (_drivers.isEmpty) api.get('/drivers').catchError((_) => []) else Future.value(_drivers),
      ]);
      final freshOrders = ApiClient.extractList(res[0]);
      final freshDrivers = _drivers.isEmpty ? ApiClient.extractList(res[1]) : _drivers;
      if (isUnfiltered && freshOrders.isNotEmpty) {
        unawaited(store.saveRecentOrders(freshOrders));
      }
      if (freshDrivers.isNotEmpty) {
        unawaited(store.saveDrivers(freshDrivers));
      }
      if (!mounted) return;
      setState(() {
        _orders = isUnfiltered ? freshOrders : _filterLocalOrders(freshOrders);
        _drivers = freshDrivers;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        if (hasCached) _orders = _filterLocalOrders(store.recentOrders);
        _loading = false;
      });
      if (!hasCached) {
        QuickToast.show(context, 'تعذر تحميل الطلبات: الخادم غير متصل', isError: true);
      }
    }
  }

  Color _statusColor(String st) {
    switch (st) {
      case 'جديد':
      case 'pending':
      case 'قيد الانتظار':
      case 'معلق':
        return AppTheme.primary;
      case 'مُسند لمندوب':
        return AppTheme.purple;
      case 'قيد التوصيل':
        return AppTheme.warning;
      case 'تم التوصيل':
        return AppTheme.success;
      case 'ملغي':
      case 'فشل التوصيل':
        return AppTheme.danger;
      default:
        return Colors.grey;
    }
  }

  Future<void> _callPhone(String phone) async {
    final clean = Fmt.normalizePhone(phone);
    if (clean.isEmpty) return;
    await launchUrl(Uri.parse('tel:$clean'));
  }

  Future<void> _openWhatsApp(String phone) async {
    var clean = Fmt.normalizePhone(phone);
    if (clean.isEmpty) return;
    if (clean.length == 9 && clean.startsWith('7')) clean = '967$clean';
    await launchUrl(Uri.parse('https://wa.me/$clean'), mode: LaunchMode.externalApplication);
  }

  Future<void> _runOrderAction(Future<dynamic> Function() action, String okMsg) async {
    try {
      await action();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(okMsg), backgroundColor: AppTheme.success));
      _loadOrders();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString()), backgroundColor: AppTheme.danger));
    }
  }

  Future<void> _openOrderSheet(Map<String, dynamic> order) async {
    final id = Fmt.toInt(order['id']);
    final status = (order['status'] ?? '').toString().trim();
    final rawDrv = order['assigned_driver_id'] ?? order['driver_id'];
    int? selectedDriver = rawDrv != null ? Fmt.toInt(rawDrv) : null;
    Map<String, dynamic> fullOrder = Map<String, dynamic>.from(order);
    List<Map<String, dynamic>> orderItems = [];
    List<Map<String, dynamic>> statusLog = [];
    bool detailFetched = false;
    bool fetchingStarted = false;

    Future<void> ensureOrderDetails(StateSetter? setSheetState, BuildContext? ctx) async {
      if (detailFetched) return;
      try {
        final res = await ApiClient.instance.get('/online-orders/$id', query: {'no_filter': 1});
        final ordMap = (res is Map && res['order'] is Map)
            ? Map<String, dynamic>.from(res['order'])
            : (res is Map ? Map<String, dynamic>.from(res) : fullOrder);
        final list = ApiClient.extractList(ordMap['items'] ?? res, ['items', 'order_items', 'data']);
        final logs = ApiClient.extractList(ordMap['status_log'] ?? res, ['status_log']);
        fullOrder = {...fullOrder, ...ordMap};
        orderItems = list;
        statusLog = logs;
        detailFetched = true;
        if (setSheetState != null && ctx != null && ctx.mounted) {
          setSheetState(() {});
        }
      } catch (_) {}
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          if (!fetchingStarted) {
            fetchingStarted = true;
            ensureOrderDetails(setSheetState, ctx);
          }

          final stLower = status.toLowerCase();
          final hasNoDriver = selectedDriver == null || (fullOrder['driver_name'] ?? '').toString().trim().isEmpty;
          final isFinalized = ['تم التوصيل', 'تم التسليم', 'ملغي', 'فشل التوصيل', 'فشل التسليم', 'delivered', 'cancelled', 'canceled', 'failed', 'completed'].contains(stLower) ||
              ['تم التوصيل', 'تم التسليم', 'ملغي', 'فشل التوصيل', 'فشل التسليم'].contains(status);
          final isOperational = !isFinalized;
          final phone = (order['customer_phone'] ?? '').toString();
          final total = Fmt.toDouble(order['total_amount']);
          final paid = Fmt.toDouble(order['paid_amount']);
          final remaining = (total - paid).clamp(0, double.infinity);

          return Padding(
            padding: const EdgeInsets.all(18),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('تفاصيل الطلب #$id', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
                      Chip(
                        label: Text(status, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
                        backgroundColor: _statusColor(status),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${order['customer_name'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                            Text(phone, style: TextStyle(color: Colors.grey.shade600)),
                            if ((order['customer_address'] ?? '').toString().isNotEmpty)
                              Text('${order['governorate'] ?? ''} - ${order['customer_address']}', style: const TextStyle(fontSize: 12.5)),
                          ],
                        ),
                      ),
                      IconButton.filledTonal(
                        tooltip: 'اتصال',
                        icon: const Icon(Icons.call, color: AppTheme.primary),
                        onPressed: () => _callPhone(phone),
                      ),
                      const SizedBox(width: 6),
                      IconButton.filledTonal(
                        tooltip: 'واتساب',
                        icon: const Icon(Icons.chat, color: AppTheme.success),
                        onPressed: () => _openWhatsApp(phone),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppTheme.primary.withOpacity(0.08),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        _miniStat('الإجمالي', Fmt.money(total), AppTheme.primary),
                        _miniStat('المدفوع', Fmt.money(paid), AppTheme.success),
                        _miniStat('المتبقي', Fmt.money(remaining), AppTheme.danger),
                      ],
                    ),
                  ),
                  if (orderItems.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    const Text('الأصناف:', style: TextStyle(fontWeight: FontWeight.w800)),
                    const SizedBox(height: 6),
                    ...orderItems.map((it) => Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Text(
                                  () {
                                    final baseName = (it['product_name'] ?? it['name'] ?? '').toString();
                                    final vLbl = (it['variant_label'] ?? it['variant_name'] ?? '').toString().trim();
                                    final sMode = (it['sale_mode'] ?? '').toString().trim().toLowerCase();
                                    final suffix = vLbl.isNotEmpty
                                        ? ' ($vLbl)'
                                        : (sMode == 'full_set' ? ' (طقم كامل)' : '');
                                    return '$baseName$suffix × ${Fmt.qty(Fmt.toDouble(it['quantity'], 1))}';
                                  }(),
                                ),
                              ),
                              Text(Fmt.money(Fmt.toDouble(it['unit_price']) * Fmt.toDouble(it['quantity'])),
                                  style: const TextStyle(fontWeight: FontWeight.w700)),
                            ],
                          ),
                        )),
                  ],
                  if ((order['notes'] ?? '').toString().isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text('ملاحظات: ${order['notes']}', style: const TextStyle(color: AppTheme.warning, fontWeight: FontWeight.w600)),
                  ],
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.print, size: 18),
                          label: const Text('طباعة الفاتورة'),
                          onPressed: () async {
                            await ensureOrderDetails(setSheetState, ctx);
                            final printItems = await _resolveItemsWithPromo(fullOrder, orderItems);
                            final bytes = await PdfInvoiceService.buildInvoicePdf(
                              title: 'فاتورة طلب إنترنت',
                              invoiceNumber: '#$id',
                              dateStr: Fmt.dateShort(fullOrder['created_at']),
                              customerName: (fullOrder['customer_name'] ?? '').toString(),
                              customerPhone: phone,
                              customerAddress: '${fullOrder['governorate'] ?? ''} - ${fullOrder['customer_address'] ?? ''}',
                              paymentMethod: (fullOrder['payment_method'] ?? '').toString(),
                              driverName: (fullOrder['driver_name'] ?? '').toString(),
                              statusText: (fullOrder['status'] ?? status).toString(),
                              items: printItems,
                              subTotal: Fmt.toDouble(fullOrder['subtotal'] ?? total),
                              discount: _resolveOrderDiscount(fullOrder),
                              deliveryFee: Fmt.toDouble(fullOrder['delivery_fee']),
                              grandTotal: Fmt.toDouble(fullOrder['total_amount'] ?? total),
                              paidAmount: Fmt.toDouble(fullOrder['paid_amount'] ?? fullOrder['prepaid_paid'] ?? paid),
                              notes: (fullOrder['notes'] ?? '').toString(),
                              statusLog: statusLog,
                            );
                            await PdfInvoiceService.printPdf(bytes, 'order_$id');
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.share, size: 18),
                          label: const Text('مشاركة PDF'),
                          onPressed: () async {
                            await ensureOrderDetails(setSheetState, ctx);
                            final printItems = await _resolveItemsWithPromo(fullOrder, orderItems);
                            final bytes = await PdfInvoiceService.buildInvoicePdf(
                              title: 'فاتورة طلب إنترنت',
                              invoiceNumber: '#$id',
                              dateStr: Fmt.dateShort(fullOrder['created_at']),
                              customerName: (fullOrder['customer_name'] ?? '').toString(),
                              customerPhone: phone,
                              customerAddress: '${fullOrder['governorate'] ?? ''} - ${fullOrder['customer_address'] ?? ''}',
                              paymentMethod: (fullOrder['payment_method'] ?? '').toString(),
                              driverName: (fullOrder['driver_name'] ?? '').toString(),
                              statusText: (fullOrder['status'] ?? status).toString(),
                              items: printItems,
                              subTotal: Fmt.toDouble(fullOrder['subtotal'] ?? total),
                              discount: _resolveOrderDiscount(fullOrder),
                              deliveryFee: Fmt.toDouble(fullOrder['delivery_fee']),
                              grandTotal: Fmt.toDouble(fullOrder['total_amount'] ?? total),
                              paidAmount: Fmt.toDouble(fullOrder['paid_amount'] ?? fullOrder['prepaid_paid'] ?? paid),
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
                          icon: const Icon(Icons.image_outlined, size: 18),
                          label: const Text('صورة'),
                          onPressed: () async {
                            await ensureOrderDetails(setSheetState, ctx);
                            final printItems = await _resolveItemsWithPromo(fullOrder, orderItems);
                            final bytes = await PdfInvoiceService.buildInvoicePdf(
                              title: 'فاتورة طلب إنترنت',
                              invoiceNumber: '#$id',
                              dateStr: Fmt.dateShort(fullOrder['created_at']),
                              customerName: (fullOrder['customer_name'] ?? '').toString(),
                              customerPhone: phone,
                              customerAddress: '${fullOrder['governorate'] ?? ''} - ${fullOrder['customer_address'] ?? ''}',
                              paymentMethod: (fullOrder['payment_method'] ?? '').toString(),
                              driverName: (fullOrder['driver_name'] ?? '').toString(),
                              statusText: (fullOrder['status'] ?? status).toString(),
                              items: printItems,
                              subTotal: Fmt.toDouble(fullOrder['subtotal'] ?? total),
                              discount: _resolveOrderDiscount(fullOrder),
                              deliveryFee: Fmt.toDouble(fullOrder['delivery_fee']),
                              grandTotal: Fmt.toDouble(fullOrder['total_amount'] ?? total),
                              paidAmount: Fmt.toDouble(fullOrder['paid_amount'] ?? fullOrder['prepaid_paid'] ?? paid),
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
                  if (isOperational) ...[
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
                        onPressed: () async {
                          Navigator.pop(ctx);
                          final updated = await Navigator.of(context).push<bool>(
                            MaterialPageRoute(
                              builder: (_) => AddOrderScreen(initialEditOrderId: id),
                            ),
                          );
                          if (updated == true && mounted) _loadOrders();
                        },
                      ),
                    ),
                  ],
                  const Divider(height: 22),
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
                            value: _drivers.any((d) => Fmt.toInt(d['id']) == selectedDriver) ? selectedDriver : null,
                            decoration: const InputDecoration(labelText: 'اختر المندوب'),
                            items: _drivers
                                .map((d) => DropdownMenuItem<int?>(value: Fmt.toInt(d['id']), child: Text((d['name'] ?? '').toString())))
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
                                  _runOrderAction(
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
                      children: ['جديد', 'مُسند لمندوب', 'قيد التوصيل']
                          .where((s) => s != status)
                          .map((target) => OutlinedButton(
                                onPressed: () {
                                  Navigator.pop(ctx);
                                  _runOrderAction(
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
                          _runOrderAction(
                            () => ApiClient.instance.post('/online-orders/cancel', {'order_id': id}),
                            'تم إلغاء الطلب #$id',
                          );
                        },
                      ),
                    ),
                  ] else ...[
                    Row(
                      children: [
                        if (status == 'تم التوصيل')
                          Expanded(
                            child: OutlinedButton.icon(
                              icon: const Icon(Icons.undo),
                              label: const Text('تراجع عن التسليم'),
                              onPressed: () {
                                Navigator.pop(ctx);
                                _runOrderAction(
                                  () => ApiClient.instance.post('/online-orders/undo-delivery', {'order_id': id}),
                                  'تم التراجع عن التسليم',
                                );
                              },
                            ),
                          ),
                        if (status == 'ملغي' || status == 'فشل التوصيل')
                          Expanded(
                            child: ElevatedButton.icon(
                              icon: const Icon(Icons.restore),
                              label: const Text('إعادة تفعيل الطلب'),
                              onPressed: () {
                                Navigator.pop(ctx);
                                _runOrderAction(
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
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _miniStat(String label, String val, Color color) {
    return Column(
      children: [
        Text(label, style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
        const SizedBox(height: 2),
        Text(val, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w900, color: color)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final totalSum = _orders.fold<double>(0, (s, o) => s + Fmt.toDouble(o['total_amount']));
    return Scaffold(
      appBar: AppBar(
        title: const Text('إدارة طلبات الإنترنت'),
        actions: [
          ServerRouteChipButton(
            onServerChanged: () {
              _loadOrders();
              StoreInboxController.instance.refreshPendingCount();
            },
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: () {
              _loadOrders();
              StoreInboxController.instance.refreshPendingCount();
            },
          ),
          const NotificationBellButton(),
        ],
        bottom: TabBar(
          controller: _tabCtrl,
          indicatorColor: Colors.white,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white70,
          tabs: [
            Tab(text: 'الطلبات (${_orders.length})'),
            Tab(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('🛍️ وارد المتجر', style: TextStyle(fontWeight: FontWeight.w800)),
                  if (StoreInboxController.instance.pendingCount > 0) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEA580C),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: Colors.white, width: 1),
                      ),
                      child: Text(
                        '${StoreInboxController.instance.pendingCount}',
                        style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w900),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text('طلب جديد'),
        onPressed: () async {
          final created = await Navigator.of(context).push<bool>(
            MaterialPageRoute(builder: (_) => const AddOrderScreen()),
          );
          if (created == true) _loadOrders();
        },
      ),
      body: TabBarView(
        controller: _tabCtrl,
        children: [
          Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: (_) {
                      final cached = LocalDataStore.instance.recentOrders;
                      if (cached.isNotEmpty) {
                        setState(() => _orders = _filterLocalOrders(cached));
                      } else {
                        setState(() {});
                      }
                      _searchDebounce?.cancel();
                      _searchDebounce = Timer(const Duration(milliseconds: 350), _loadOrders);
                    },
                    onSubmitted: (_) {
                      _searchDebounce?.cancel();
                      _loadOrders();
                    },
                    decoration: InputDecoration(
                      hintText: 'بحث باسم العميل أو الهاتف أو رقم الطلب...',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_searchCtrl.text.isNotEmpty)
                            IconButton(
                              tooltip: 'مسح البحث',
                              icon: const Icon(Icons.close, size: 18),
                              onPressed: () {
                                _searchCtrl.clear();
                                _searchDebounce?.cancel();
                                _loadOrders();
                              },
                            ),
                          IconButton(
                            tooltip: 'بحث',
                            icon: const Icon(Icons.send),
                            onPressed: () {
                              _searchDebounce?.cancel();
                              _loadOrders();
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                PopupMenuButton<int?>(
                  tooltip: 'فلتر المندوب',
                  icon: Icon(Icons.delivery_dining, color: _driverFilter != null ? AppTheme.primary : null),
                  onSelected: (v) {
                    setState(() => _driverFilter = v == -1 ? null : v);
                    _loadOrders();
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem<int?>(value: -1, child: Text('كل المناديب')),
                    ..._drivers.map((d) => PopupMenuItem<int?>(value: Fmt.toInt(d['id']), child: Text((d['name'] ?? '').toString()))),
                  ],
                ),
              ],
            ),
          ),
          SizedBox(
            height: 42,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: _statusOptions.map((opt) {
                return Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: FilterChip(
                    label: Text(opt.$2),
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
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('العدد: ${_orders.length} طلب', style: TextStyle(fontSize: 12, color: Colors.grey.shade600, fontWeight: FontWeight.w700)),
                Text('الإجمالي: ${Fmt.money(totalSum)}', style: const TextStyle(fontSize: 13, color: AppTheme.primary, fontWeight: FontWeight.w800)),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    onRefresh: _loadOrders,
                    child: _orders.isEmpty
                        ? const Center(child: Text('لا توجد طلبات مطابقة'))
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(12, 2, 12, 84),
                            itemCount: _orders.length,
                            itemBuilder: (_, i) {
                              final o = _orders[i];
                              final st = (o['status'] ?? '').toString().trim();
                              final stCol = _statusColor(st);
                              final total = Fmt.toDouble(o['total_amount']);
                              final paid = Fmt.toDouble(o['paid_amount']);
                              final rem = (total - paid).clamp(0, double.infinity);

                              return Card(
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(16),
                                  onTap: () => _openOrderSheet(o),
                                  child: Padding(
                                    padding: const EdgeInsets.all(13),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Text('#${o['id']}', style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.primary)),
                                            if ((o['order_source'] ?? '').toString().toLowerCase() == 'store' ||
                                                o['external_store_order_id'] != null) ...[
                                              const SizedBox(width: 5),
                                              Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                                                decoration: BoxDecoration(
                                                  color: const Color(0xFFEA580C).withOpacity(0.14),
                                                  borderRadius: BorderRadius.circular(6),
                                                ),
                                                child: Text(
                                                  '🛍️ متجر #${o['external_store_order_id'] ?? ''}',
                                                  style: const TextStyle(
                                                    color: Color(0xFFEA580C),
                                                    fontSize: 10,
                                                    fontWeight: FontWeight.w900,
                                                  ),
                                                ),
                                              ),
                                            ],
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text((o['customer_name'] ?? '').toString(),
                                                  maxLines: 1, overflow: TextOverflow.ellipsis,
                                                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                                            ),
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                                              decoration: BoxDecoration(color: stCol.withOpacity(0.14), borderRadius: BorderRadius.circular(999)),
                                              child: Text(st, style: TextStyle(color: stCol, fontSize: 11, fontWeight: FontWeight.w800)),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          '${o['customer_phone'] ?? ''} • ${o['governorate'] ?? ''} ${o['customer_address'] ?? ''}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(fontSize: 12.5, color: Colors.grey.shade600),
                                        ),
                                        const SizedBox(height: 6),
                                        Row(
                                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                          children: [
                                            Text('المندوب: ${o['driver_name'] ?? 'غير مسند'}',
                                                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                                            Text(
                                              rem > 0 && paid > 0
                                                  ? 'إجمالي ${Fmt.money(total)} • متبقي ${Fmt.money(rem)}'
                                                  : Fmt.money(total),
                                              style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.primary),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
          ),
        ],
      ),
          StoreInboxView(
            onOrderApproved: _loadOrders,
            onEditInAddOrder: (storeOrderId) async {
              final saved = await Navigator.of(context).push<bool>(
                MaterialPageRoute(builder: (_) => AddOrderScreen(initialStoreOrderId: storeOrderId)),
              );
              if (saved == true) {
                _loadOrders();
                StoreInboxController.instance.refreshPendingCount();
              }
            },
          ),
        ],
      ),
    );
  }
}

import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../core/pdf_invoice_service.dart';
import '../widgets/barcode_scanner_sheet.dart';
import '../widgets/notifications_sheet.dart';

class _CartLine {
  final int productId;
  final String name;
  final String code;
  final double costPrice;
  final double availableStock;
  double quantity;
  double unitPrice;
  double discount;
  int? variantId;
  String? variantName;

  _CartLine({
    required this.productId,
    required this.name,
    required this.code,
    required this.unitPrice,
    required this.costPrice,
    required this.availableStock,
    this.quantity = 1,
    this.discount = 0,
    this.variantId,
    this.variantName,
  });

  double get lineTotal => ((unitPrice - discount) * quantity).clamp(0, double.infinity);
}

class SaleScreen extends StatefulWidget {
  const SaleScreen({super.key});

  @override
  State<SaleScreen> createState() => _SaleScreenState();
}

class _SaleScreenState extends State<SaleScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;
  final _searchCtrl = TextEditingController();
  final _discountCtrl = TextEditingController(text: '0');
  final _noteCtrl = TextEditingController();
  final _cashMixedCtrl = TextEditingController();
  final _walletMixedCtrl = TextEditingController();
  final _wallet2MixedCtrl = TextEditingController();
  final _downPaymentCtrl = TextEditingController(text: '0');
  final _receivedCtrl = TextEditingController();

  bool _loadingCatalog = true;
  bool _syncingProducts = false;
  bool _loadingRecent = false;
  bool _submitting = false;
  bool _gridMode = true;
  bool _showCost = false;
  bool _onlyInStock = false;
  int? _selectedCategoryId;

  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _categories = [];
  List<Map<String, dynamic>> _customers = [];
  List<Map<String, dynamic>> _wallets = [];
  List<Map<String, dynamic>> _currencies = [];
  List<Map<String, dynamic>> _recentSales = [];
  final List<_CartLine> _cart = [];

  String _paymentMethod = 'cash';
  String _discountType = 'fixed';
  int? _selectedCustomerId;
  int? _selectedWalletId;
  int? _selectedWallet2Id;
  int? _selectedCurrencyId;
  int? _baseCurrencyId;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 3, vsync: this);
    _loadInitialData();
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    _searchCtrl.dispose();
    _discountCtrl.dispose();
    _noteCtrl.dispose();
    _cashMixedCtrl.dispose();
    _walletMixedCtrl.dispose();
    _wallet2MixedCtrl.dispose();
    _downPaymentCtrl.dispose();
    _receivedCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadInitialData() async {
    final api = ApiClient.instance;
    if (mounted) {
      setState(() {
        if (_products.isEmpty) _loadingCatalog = true;
        _syncingProducts = true;
      });
    }

    // Load metadata (categories, customers, wallets, currencies) in parallel without blocking products
    Future<void> loadMeta() async {
      try {
        final res = await Future.wait([
          api.get('/categories', query: {'flat': 1}).catchError((_) => []),
          api.get('/customers', query: {'limit': 1500}).catchError((_) => []),
          api.get('/wallets').catchError((_) => []),
          api.get('/currencies').catchError((_) => []),
        ]);
        final cats = ApiClient.extractList(res[0]);
        final custs = ApiClient.extractList(res[1]);
        final walls = ApiClient.extractList(res[2]);
        final currs = ApiClient.extractList(res[3]);

        int? baseCur;
        for (final c in currs) {
          if (Fmt.toInt(c['is_base']) == 1 || Fmt.toDouble(c['rate_to_base']) == 1.0) {
            baseCur = Fmt.toInt(c['id']);
            break;
          }
        }
        baseCur ??= currs.isNotEmpty ? Fmt.toInt(currs.first['id']) : null;

        if (!mounted) return;
        setState(() {
          if (cats.isNotEmpty) _categories = cats;
          if (custs.isNotEmpty) _customers = custs;
          if (walls.isNotEmpty) _wallets = walls;
          if (currs.isNotEmpty) _currencies = currs;
          _baseCurrencyId = baseCur ?? _baseCurrencyId;
          _selectedCurrencyId ??= _baseCurrencyId;
          if (_selectedWalletId == null && _wallets.isNotEmpty) {
            _selectedWalletId = Fmt.toInt(_wallets.first['id']);
          }
        });
      } catch (_) {}
    }

    loadMeta();
    _loadRecentSales();

    try {
      await api.fetchProductsProgressive(
        onUpdate: (items, isDone, fromCache) {
          if (!mounted) return;
          setState(() {
            _products = items;
            if (items.isNotEmpty || isDone) _loadingCatalog = false;
            _syncingProducts = !isDone;
          });
        },
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingCatalog = false;
        _syncingProducts = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('تعذر تحميل الأصناف: $e'),
          action: SnackBarAction(label: 'إعادة المحاولة', onPressed: _loadInitialData),
        ),
      );
    }
  }

  Future<void> _loadRecentSales() async {
    setState(() => _loadingRecent = true);
    try {
      final res = await ApiClient.instance.get('/sales', query: {'limit': 25, 'exclude_online': 1});
      if (!mounted) return;
      setState(() {
        _recentSales = ApiClient.extractList(res);
        _loadingRecent = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingRecent = false);
    }
  }

  double get _subTotal => _cart.fold(0.0, (s, item) => s + item.lineTotal);
  double get _invoiceDiscount {
    final raw = Fmt.toDouble(_discountCtrl.text);
    if (raw <= 0) return 0;
    if (_discountType == 'percent') return _subTotal * (raw.clamp(0, 100) / 100.0);
    return raw.clamp(0, _subTotal);
  }

  double get _grandTotal => (_subTotal - _invoiceDiscount).clamp(0, double.infinity);

  double _qtyInCart(int productId) {
    return _cart.where((e) => e.productId == productId).fold(0.0, (s, e) => s + e.quantity);
  }

  Future<void> _addProductToCart(Map<String, dynamic> p) async {
    final id = Fmt.toInt(p['id']);
    if (id <= 0) return;

    // If product is a multi-size set / has variants, let user pick variant
    if (Fmt.toInt(p['is_set']) == 1 || Fmt.toInt(p['has_variants']) == 1) {
      try {
        final vRes = await ApiClient.instance.get('/products/$id/variants');
        final variants = ApiClient.extractList(vRes, ['variants', 'data', 'items']);
        if (variants.isNotEmpty && mounted) {
          final picked = await showModalBottomSheet<Map<String, dynamic>>(
            context: context,
            shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
            builder: (_) => Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('اختر المقاس / النوع: ${p['name']}',
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 10),
                  ...variants.map((v) => ListTile(
                        title: Text((v['name'] ?? v['size_name'] ?? v['variant_name'] ?? '').toString()),
                        subtitle: Text('المتاح: ${Fmt.money(v['stock_quantity'])}'),
                        trailing: Text(Fmt.money(v['sale_price'] ?? p['sale_price']),
                            style: const TextStyle(fontWeight: FontWeight.w800, color: AppTheme.primary)),
                        onTap: () => Navigator.pop(context, v),
                      )),
                ],
              ),
            ),
          );
          if (picked == null) return;
          final vid = Fmt.toInt(picked['id']);
          final vName = (picked['name'] ?? picked['size_name'] ?? '').toString();
          final idx = _cart.indexWhere((e) => e.productId == id && e.variantId == vid);
          setState(() {
            if (idx >= 0) {
              _cart[idx].quantity += 1;
            } else {
              _cart.add(_CartLine(
                productId: id,
                variantId: vid,
                variantName: vName,
                name: '${p['name']} ($vName)',
                code: (p['product_code'] ?? p['barcode'] ?? '').toString(),
                unitPrice: Fmt.toDouble(picked['sale_price'] ?? p['sale_price'] ?? p['price']),
                costPrice: Fmt.toDouble(picked['cost_price'] ?? p['cost_price']),
                availableStock: Fmt.toDouble(picked['stock_quantity'] ?? p['stock_quantity']),
              ));
            }
          });
          return;
        }
      } catch (_) {}
    }

    final idx = _cart.indexWhere((e) => e.productId == id && e.variantId == null);
    setState(() {
      if (idx >= 0) {
        _cart[idx].quantity += 1;
      } else {
        _cart.add(_CartLine(
          productId: id,
          name: (p['name'] ?? 'منتج #$id').toString(),
          code: (p['product_code'] ?? p['barcode'] ?? '').toString(),
          unitPrice: Fmt.toDouble(p['sale_price'] ?? p['price']),
          costPrice: Fmt.toDouble(p['cost_price'] ?? p['purchase_price']),
          availableStock: Fmt.toDouble(p['stock_quantity']),
        ));
      }
    });
  }

  void _editCartLine(_CartLine item) {
    final qtyCtrl = TextEditingController(text: Fmt.money(item.quantity).replaceAll(',', ''));
    final priceCtrl = TextEditingController(text: item.unitPrice.toStringAsFixed(2));
    final discCtrl = TextEditingController(text: item.discount.toStringAsFixed(2));

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(item.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            if (_showCost)
              Text('سعر التكلفة: ${Fmt.money(item.costPrice)}',
                  style: const TextStyle(color: AppTheme.warning, fontSize: 12, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: qtyCtrl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'الكمية'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: priceCtrl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'سعر الوحدة'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: discCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'خصم على الوحدة'),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: () {
                  final q = Fmt.toDouble(qtyCtrl.text, item.quantity);
                  final pr = Fmt.toDouble(priceCtrl.text, item.unitPrice);
                  final ds = Fmt.toDouble(discCtrl.text, 0);
                  if (q <= 0) return;
                  setState(() {
                    item.quantity = q;
                    item.unitPrice = pr;
                    item.discount = ds.clamp(0, pr);
                  });
                  Navigator.pop(ctx);
                },
                icon: const Icon(Icons.check),
                label: const Text('تطبيق التعديلات'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  bool _matchesBarcode(Map<String, dynamic> p, String code) {
    final target = code.trim().toLowerCase();
    if (target.isEmpty) return false;
    for (final c in [p['barcode'], p['product_code'], p['sku'], p['secondary_barcode']]) {
      if (c != null && c.toString().trim().toLowerCase() == target) return true;
    }
    if (p['barcodes'] is List) {
      for (final b in p['barcodes']) {
        final s = (b is Map ? (b['barcode'] ?? b['code']) : b)?.toString().trim().toLowerCase();
        if (s == target) return true;
      }
    }
    return false;
  }

  Future<void> _scanBarcode() async {
    final scanned = await BarcodeScannerSheet.scan(context, title: 'مسح باركود منتج للبيع');
    if (scanned == null || scanned.trim().isEmpty) return;

    Map<String, dynamic>? match;
    for (final p in _products) {
      if (_matchesBarcode(p, scanned)) {
        match = p;
        break;
      }
    }
    if (match != null) {
      await _addProductToCart(match);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('أُضيف للسلة: ${match['name']}'), backgroundColor: AppTheme.success, duration: const Duration(seconds: 1)),
      );
      return;
    }
    try {
      final res = await ApiClient.instance.get('/products', query: {'search': scanned, 'limit': 10});
      final found = ApiClient.extractList(res);
      if (found.isNotEmpty) {
        await _addProductToCart(found.first);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('أُضيف للسلة: ${found.first['name']}'), backgroundColor: AppTheme.success),
        );
        return;
      }
    } catch (_) {}
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('لم يُعثر على باركود: $scanned'), backgroundColor: AppTheme.danger),
    );
  }

  Future<void> _quickAddCustomer() async {
    final nameCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final created = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إضافة عميل جديد سريع'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'اسم العميل *')),
            const SizedBox(height: 10),
            TextField(controller: phoneCtrl, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'رقم الهاتف')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          ElevatedButton(
            onPressed: () async {
              if (nameCtrl.text.trim().isEmpty) return;
              try {
                final res = await ApiClient.instance.post('/customers', {
                  'name': nameCtrl.text.trim(),
                  'phone': Fmt.normalizePhone(phoneCtrl.text),
                });
                if (!mounted) return;
                Navigator.pop(ctx, res is Map<String, dynamic> ? res : {'id': res});
              } catch (e) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'), backgroundColor: AppTheme.danger));
              }
            },
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    if (created != null) {
      await _loadInitialData();
      final newId = Fmt.toInt(created['id'] ?? created['customer']?['id']);
      if (newId > 0) setState(() => _selectedCustomerId = newId);
    }
  }

  List<Map<String, dynamic>> get _filteredProducts {
    final q = _searchCtrl.text.trim().toLowerCase();
    return _products.where((p) {
      if (_onlyInStock && Fmt.toDouble(p['stock_quantity']) <= 0) return false;
      if (_selectedCategoryId != null && Fmt.toInt(p['category_id']) != _selectedCategoryId) return false;
      if (q.isEmpty) return true;
      final name = (p['name'] ?? '').toString().toLowerCase();
      final code = (p['product_code'] ?? '').toString().toLowerCase();
      final bar = (p['barcode'] ?? '').toString().toLowerCase();
      return name.contains(q) || code.contains(q) || bar.contains(q);
    }).take(60).toList();
  }

  Future<void> _checkout() async {
    if (_cart.isEmpty) return;
    if (_paymentMethod == 'credit' && _selectedCustomerId == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('يجب اختيار عميل للبيع الآجل')));
      return;
    }
    if ((_paymentMethod == 'wallet' || _paymentMethod == 'mixed') && _selectedWalletId == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('يجب اختيار المحفظة')));
      return;
    }

    final curId = _selectedCurrencyId ?? _baseCurrencyId;
    final payload = <String, dynamic>{
      'customer_id': _selectedCustomerId,
      'payment_method': _paymentMethod,
      'discount': Fmt.toDouble(_discountCtrl.text),
      'discount_type': _discountType,
      'note': _noteCtrl.text.trim(),
      'items': _cart
          .map((e) => {
                'product_id': e.productId,
                if (e.variantId != null) 'variant_id': e.variantId,
                'quantity': e.quantity,
                'unit_price': e.unitPrice,
                'discount': e.discount,
              })
          .toList(),
    };

    if (_paymentMethod == 'cash') {
      payload['cash_amount'] = _grandTotal;
      payload['cash_currency_id'] = curId;
    } else if (_paymentMethod == 'wallet') {
      payload['wallet_id'] = _selectedWalletId;
      payload['wallet_amount'] = _grandTotal;
      payload['wallet_currency_id'] = curId;
    } else if (_paymentMethod == 'mixed') {
      payload['cash_amount'] = Fmt.toDouble(_cashMixedCtrl.text);
      payload['cash_currency_id'] = curId;
      payload['wallet_id'] = _selectedWalletId;
      payload['wallet_amount'] = Fmt.toDouble(_walletMixedCtrl.text);
      payload['wallet_currency_id'] = curId;
      final w2Amt = Fmt.toDouble(_wallet2MixedCtrl.text);
      if (_selectedWallet2Id != null && w2Amt > 0) {
        payload['wallet2_id'] = _selectedWallet2Id;
        payload['wallet2_amount'] = w2Amt;
        payload['wallet2_currency_id'] = curId;
      }
    } else if (_paymentMethod == 'credit') {
      final dp = Fmt.toDouble(_downPaymentCtrl.text);
      if (dp > 0) {
        payload['down_payment_amount'] = dp;
        payload['down_payment_method'] = 'cash';
        payload['down_payment_currency_id'] = curId;
      }
    }

    setState(() => _submitting = true);
    try {
      final res = await ApiClient.instance.post('/sales', payload);
      final invNo = (res is Map ? (res['invoice_number'] ?? res['sale_id'] ?? res['id'] ?? '') : '').toString();
      if (!mounted) return;
      final savedItems = _cart.map((e) => {'name': e.name, 'variant_name': e.variantName ?? '', 'quantity': e.quantity, 'unit_price': e.unitPrice, 'discount': e.discount}).toList();
      final savedSub = _subTotal;
      final savedDisc = _invoiceDiscount;
      final savedGrand = _grandTotal;
      final savedPm = _paymentMethod;
      final savedNote = _noteCtrl.text.trim();
      String savedCustName = 'عميل نقدي';
      for (final c in _customers) {
        if (Fmt.toInt(c['id']) == _selectedCustomerId) {
          savedCustName = (c['name'] ?? 'عميل نقدي').toString();
          break;
        }
      }
      setState(() {
        _cart.clear();
        _discountCtrl.text = '0';
        _noteCtrl.clear();
        _cashMixedCtrl.clear();
        _walletMixedCtrl.clear();
        _wallet2MixedCtrl.clear();
        _downPaymentCtrl.text = '0';
        _receivedCtrl.clear();
      });
      await showDialog(
        context: context,
        builder: (_) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.check_circle, color: AppTheme.success),
              SizedBox(width: 8),
              Text('تم حفظ الفاتورة بنجاح'),
            ],
          ),
          content: Text('رقم الفاتورة: $invNo'),
          actions: [
            OutlinedButton.icon(
              icon: const Icon(Icons.print),
              label: const Text('طباعة'),
              onPressed: () async {
                final bytes = await PdfInvoiceService.buildInvoicePdf(
                  title: 'فاتورة مبيعات',
                  invoiceNumber: invNo,
                  dateStr: Fmt.todayIso(),
                  customerName: savedCustName,
                  paymentMethod: savedPm,
                  items: savedItems,
                  subTotal: savedSub,
                  discount: savedDisc,
                  grandTotal: savedGrand,
                  notes: savedNote,
                );
                await PdfInvoiceService.printPdf(bytes, 'invoice_$invNo');
              },
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.share),
              label: const Text('PDF'),
              onPressed: () async {
                final bytes = await PdfInvoiceService.buildInvoicePdf(
                  title: 'فاتورة مبيعات',
                  invoiceNumber: invNo,
                  dateStr: Fmt.todayIso(),
                  customerName: savedCustName,
                  paymentMethod: savedPm,
                  items: savedItems,
                  subTotal: savedSub,
                  discount: savedDisc,
                  grandTotal: savedGrand,
                  notes: savedNote,
                );
                await PdfInvoiceService.savePdfToDevice(bytes, 'invoice_$invNo');
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('تم حفظ ملف PDF في التنزيلات (Download/LamasatInvoices)'),
                      backgroundColor: AppTheme.success,
                    ),
                  );
                }
              },
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.image_outlined),
              label: const Text('صورة'),
              onPressed: () async {
                final bytes = await PdfInvoiceService.buildInvoicePdf(
                  title: 'فاتورة مبيعات',
                  invoiceNumber: invNo,
                  dateStr: Fmt.todayIso(),
                  customerName: savedCustName,
                  paymentMethod: savedPm,
                  items: savedItems,
                  subTotal: savedSub,
                  discount: savedDisc,
                  grandTotal: savedGrand,
                  notes: savedNote,
                );
                await PdfInvoiceService.saveAndShareAsImage(bytes, 'invoice_$invNo');
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('تم حفظ صورة الفاتورة في معرض الصور (LamasatInvoices)'),
                      backgroundColor: AppTheme.success,
                    ),
                  );
                }
              },
            ),
            ElevatedButton(onPressed: () => Navigator.pop(context), child: const Text('متابعة')),
          ],
        ),
      );
      _loadInitialData();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('فشل حفظ الفاتورة: $e'), backgroundColor: AppTheme.danger),
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _openCheckoutSheet() {
    if (_cart.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('أضف منتجات للسلة أولاً')));
      return;
    }
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final received = Fmt.toDouble(_receivedCtrl.text);
          final change = (received - _grandTotal);
          return Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('إتمام الفاتورة', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: AppTheme.primary.withOpacity(0.12),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          'الصافي: ${Fmt.money(_grandTotal)}',
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: AppTheme.primary),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    children: [
                      ('cash', 'نقداً'),
                      ('wallet', 'محفظة'),
                      ('credit', 'آجل'),
                      ('mixed', 'مختلط'),
                    ].map((e) {
                      return ChoiceChip(
                        label: Text(e.$2),
                        selected: _paymentMethod == e.$1,
                        onSelected: (_) {
                          setState(() => _paymentMethod = e.$1);
                          setSheetState(() {});
                        },
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<int?>(
                          value: _selectedCustomerId,
                          decoration: const InputDecoration(labelText: 'العميل'),
                          items: [
                            const DropdownMenuItem<int?>(value: null, child: Text('عميل نقدي عام')),
                            ..._customers.map((c) => DropdownMenuItem<int?>(
                                  value: Fmt.toInt(c['id']),
                                  child: Text((c['name'] ?? '').toString(), overflow: TextOverflow.ellipsis),
                                )),
                          ],
                          onChanged: (v) {
                            setState(() => _selectedCustomerId = v);
                            setSheetState(() {});
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filledTonal(
                        tooltip: 'عميل جديد',
                        icon: const Icon(Icons.person_add),
                        onPressed: () async {
                          await _quickAddCustomer();
                          setSheetState(() {});
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<int?>(
                    value: _selectedCurrencyId,
                    decoration: const InputDecoration(labelText: 'العملة'),
                    items: _currencies
                        .map((c) => DropdownMenuItem<int?>(
                              value: Fmt.toInt(c['id']),
                              child: Text('${c['code'] ?? ''} - ${c['name'] ?? ''}'),
                            ))
                        .toList(),
                    onChanged: (v) {
                      setState(() => _selectedCurrencyId = v);
                      setSheetState(() {});
                    },
                  ),
                  if (_paymentMethod == 'cash') ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: _receivedCtrl,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setSheetState(() {}),
                      decoration: InputDecoration(
                        labelText: 'المبلغ المستلم من العميل (لحساب الباقي)',
                        suffixText: received > 0 ? 'الباقي: ${Fmt.money(change)}' : null,
                      ),
                    ),
                  ],
                  if (_paymentMethod == 'wallet' || _paymentMethod == 'mixed') ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<int?>(
                      value: _selectedWalletId,
                      decoration: const InputDecoration(labelText: 'المحفظة الأولى'),
                      items: _wallets
                          .map((w) => DropdownMenuItem<int?>(
                                value: Fmt.toInt(w['id']),
                                child: Text((w['name'] ?? '').toString()),
                              ))
                          .toList(),
                      onChanged: (v) {
                        setState(() => _selectedWalletId = v);
                        setSheetState(() {});
                      },
                    ),
                  ],
                  if (_paymentMethod == 'mixed') ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _cashMixedCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'المبلغ النقدي'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: _walletMixedCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'مبلغ المحفظة 1'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<int?>(
                            value: _selectedWallet2Id,
                            decoration: const InputDecoration(labelText: 'محفظة ثانية (اختياري)'),
                            items: [
                              const DropdownMenuItem<int?>(value: null, child: Text('بدون')),
                              ..._wallets.map((w) => DropdownMenuItem<int?>(
                                    value: Fmt.toInt(w['id']),
                                    child: Text((w['name'] ?? '').toString()),
                                  )),
                            ],
                            onChanged: (v) {
                              setState(() => _selectedWallet2Id = v);
                              setSheetState(() {});
                            },
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: _wallet2MixedCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'مبلغ المحفظة 2'),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (_paymentMethod == 'credit') ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: _downPaymentCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'دفعة مقدمة نقدية (اختياري)'),
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(controller: _noteCtrl, decoration: const InputDecoration(labelText: 'ملاحظة الفاتورة')),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: _submitting
                          ? null
                          : () {
                              Navigator.pop(ctx);
                              _checkout();
                            },
                      icon: const Icon(Icons.check_circle),
                      label: Text('تأكيد وحفظ الفاتورة (${Fmt.money(_grandTotal)})'),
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

  Future<void> _returnSaleFull(int saleId) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('مرتجع فاتورة كامل'),
        content: Text('هل تريد عمل مرتجع كامل للفاتورة #$saleId وإرجاع الأصناف للمخزون؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('تراجع')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.danger),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('تأكيد المرتجع'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ApiClient.instance.post('/sales/full-return', {'sale_id': saleId});
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم تنفيذ المرتجع بنجاح ✓'), backgroundColor: AppTheme.success),
      );
      _loadRecentSales();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'), backgroundColor: AppTheme.danger));
    }
  }

  @override
  Widget build(BuildContext context) {
    final totalQty = _cart.fold<double>(0, (s, e) => s + e.quantity);
    return Scaffold(
      appBar: AppBar(
        title: const Text('نقطة البيع POS'),
        actions: [
          IconButton(
            tooltip: _showCost ? 'إخفاء التكلفة' : 'إظهار التكلفة',
            icon: Icon(_showCost ? Icons.visibility : Icons.visibility_off_outlined),
            onPressed: () => setState(() => _showCost = !_showCost),
          ),
          IconButton(
            tooltip: 'مسح باركود بالكاميرا',
            icon: const Icon(Icons.qr_code_scanner),
            onPressed: _scanBarcode,
          ),
          const NotificationBellButton(),
        ],
        bottom: TabBar(
          controller: _tabCtrl,
          indicatorColor: Colors.white,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white70,
          tabs: [
            const Tab(icon: Icon(Icons.grid_view, size: 18), text: 'الأصناف'),
            Tab(
              icon: Badge(
                isLabelVisible: _cart.isNotEmpty,
                label: Text(Fmt.money(totalQty)),
                child: const Icon(Icons.shopping_cart_outlined, size: 18),
              ),
              text: 'السلة (${_cart.length})',
            ),
            const Tab(icon: Icon(Icons.history, size: 18), text: 'آخر الفواتير'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabCtrl,
        children: [
          _buildCatalogTab(),
          _buildCartTab(),
          _buildRecentSalesTab(),
        ],
      ),
      bottomNavigationBar: _cart.isEmpty
          ? null
          : SafeArea(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: Theme.of(context).cardColor,
                  border: Border(top: BorderSide(color: Colors.grey.withOpacity(0.2))),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => _tabCtrl.animateTo(1),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('السلة: ${_cart.length} أصناف (${Fmt.money(totalQty)} قطعة)',
                                style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600)),
                            Text(Fmt.money(_grandTotal),
                                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: AppTheme.primary)),
                          ],
                        ),
                      ),
                    ),
                    ElevatedButton.icon(
                      onPressed: _submitting ? null : _openCheckoutSheet,
                      icon: const Icon(Icons.payment),
                      label: const Text('الدفع والحفظ'),
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  Widget _buildCatalogTab() {
    final list = _filteredProducts;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: 'ابحث بالاسم أو الكود أو الباركود...',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _searchCtrl.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() {});
                            },
                          )
                        : null,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                style: IconButton.styleFrom(backgroundColor: AppTheme.primary, foregroundColor: Colors.white),
                tooltip: 'مسح باركود',
                onPressed: _scanBarcode,
                icon: const Icon(Icons.qr_code_scanner),
              ),
              const SizedBox(width: 4),
              IconButton.filledTonal(
                tooltip: _gridMode ? 'عرض قائمة' : 'عرض شبكة',
                onPressed: () => setState(() => _gridMode = !_gridMode),
                icon: Icon(_gridMode ? Icons.view_list : Icons.grid_view),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 40,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 6),
                child: FilterChip(
                  label: const Text('المتوفر فقط'),
                  selected: _onlyInStock,
                  onSelected: (v) => setState(() => _onlyInStock = v),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(left: 6),
                child: ChoiceChip(
                  label: const Text('الكل'),
                  selected: _selectedCategoryId == null,
                  onSelected: (_) => setState(() => _selectedCategoryId = null),
                ),
              ),
              ..._categories.map((c) {
                final cid = Fmt.toInt(c['id']);
                return Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: ChoiceChip(
                    label: Text((c['name'] ?? '').toString()),
                    selected: _selectedCategoryId == cid,
                    onSelected: (_) => setState(() => _selectedCategoryId = cid),
                  ),
                );
              }),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: _loadingCatalog
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: _loadInitialData,
                  child: _gridMode ? _buildProductGrid(list) : _buildProductList(list),
                ),
        ),
      ],
    );
  }

  Widget _buildProductGrid(List<Map<String, dynamic>> list) {
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 20),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
        childAspectRatio: 1.05,
      ),
      itemCount: list.length,
      itemBuilder: (_, i) {
        final p = list[i];
        final id = Fmt.toInt(p['id']);
        final stock = Fmt.toDouble(p['stock_quantity']);
        final reserved = Fmt.toDouble(p['reserved_quantity']);
        final inCart = _qtyInCart(id);
        final stockColor = stock <= 0 ? AppTheme.danger : (stock <= 3 ? AppTheme.warning : AppTheme.success);

        return InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _addProductToCart(p),
          child: Card(
            margin: EdgeInsets.zero,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: inCart > 0 ? AppTheme.primary : Colors.grey.withOpacity(0.2), width: inCart > 0 ? 1.8 : 1),
            ),
            child: Padding(
              padding: const EdgeInsets.all(11),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(color: stockColor.withOpacity(0.13), borderRadius: BorderRadius.circular(8)),
                        child: Text(
                          reserved > 0 ? 'متاح: ${Fmt.money(stock)} (محجوز ${Fmt.money(reserved)})' : 'متاح: ${Fmt.money(stock)}',
                          style: TextStyle(color: stockColor, fontSize: 10, fontWeight: FontWeight.w800),
                        ),
                      ),
                      if (inCart > 0)
                        CircleAvatar(
                          radius: 12,
                          backgroundColor: AppTheme.primary,
                          child: Text(Fmt.money(inCart),
                              style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w800)),
                        ),
                    ],
                  ),
                  Text(
                    (p['name'] ?? '').toString(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_showCost)
                        Text('التكلفة: ${Fmt.money(p['cost_price'] ?? p['purchase_price'])}',
                            style: const TextStyle(fontSize: 11, color: AppTheme.warning, fontWeight: FontWeight.w700)),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            Fmt.money(p['sale_price'] ?? p['price']),
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: AppTheme.primary),
                          ),
                          Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              color: AppTheme.primary.withOpacity(0.12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Icon(Icons.add, size: 18, color: AppTheme.primary),
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildProductList(List<Map<String, dynamic>> list) {
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 20),
      itemCount: list.length,
      itemBuilder: (_, i) {
        final p = list[i];
        final id = Fmt.toInt(p['id']);
        final stock = Fmt.toDouble(p['stock_quantity']);
        final inCart = _qtyInCart(id);
        return Card(
          child: ListTile(
            onTap: () => _addProductToCart(p),
            title: Text((p['name'] ?? '').toString(), style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(
              'المتاح: ${Fmt.money(stock)}${_showCost ? ' • التكلفة: ${Fmt.money(p['cost_price'])}' : ''}',
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(Fmt.money(p['sale_price'] ?? p['price']),
                    style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.primary, fontSize: 15)),
                const SizedBox(width: 8),
                if (inCart > 0)
                  CircleAvatar(
                    radius: 13,
                    backgroundColor: AppTheme.primary,
                    child: Text(Fmt.money(inCart), style: const TextStyle(color: Colors.white, fontSize: 11)),
                  )
                else
                  const Icon(Icons.add_circle, color: AppTheme.primary),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildCartTab() {
    if (_cart.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.shopping_cart_outlined, size: 64, color: Colors.grey.shade400),
            const SizedBox(height: 10),
            Text('السلة فارغة — أضف أصنافاً من التبويب الأول أو بالكاميرا',
                style: TextStyle(color: Colors.grey.shade600)),
            const SizedBox(height: 14),
            ElevatedButton.icon(
              onPressed: _scanBarcode,
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('مسح باركود بالكاميرا'),
            ),
          ],
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('أصناف السلة (${_cart.length})', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
            TextButton.icon(
              onPressed: () => setState(() => _cart.clear()),
              icon: const Icon(Icons.delete_outline, color: AppTheme.danger, size: 18),
              label: const Text('تفريغ السلة', style: TextStyle(color: AppTheme.danger)),
            ),
          ],
        ),
        ..._cart.asMap().entries.map((entry) {
          final i = entry.key;
          final item = entry.value;
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(item.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5)),
                            const SizedBox(height: 3),
                            Text(
                              'السعر: ${Fmt.money(item.unitPrice)}${item.discount > 0 ? ' (خصم ${Fmt.money(item.discount)})' : ''} • متاح: ${Fmt.money(item.availableStock)}',
                              style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'تعديل السعر والخصم',
                        icon: const Icon(Icons.edit_outlined, color: AppTheme.primary),
                        onPressed: () => _editCartLine(item),
                      ),
                      IconButton(
                        tooltip: 'حذف',
                        icon: const Icon(Icons.close, color: AppTheme.danger, size: 20),
                        onPressed: () => setState(() => _cart.removeAt(i)),
                      ),
                    ],
                  ),
                  const Divider(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          IconButton.filledTonal(
                            icon: const Icon(Icons.remove, size: 18),
                            onPressed: () => setState(() {
                              if (item.quantity > 1) {
                                item.quantity -= 1;
                              } else {
                                _cart.removeAt(i);
                              }
                            }),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            child: Text(Fmt.money(item.quantity),
                                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
                          ),
                          IconButton.filledTonal(
                            icon: const Icon(Icons.add, size: 18),
                            onPressed: () => setState(() => item.quantity += 1),
                          ),
                        ],
                      ),
                      Text(
                        Fmt.money(item.lineTotal),
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900, color: AppTheme.primary),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        }),
        const SizedBox(height: 10),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _discountCtrl,
                        keyboardType: TextInputType.number,
                        onChanged: (_) => setState(() {}),
                        decoration: const InputDecoration(labelText: 'خصم على إجمالي الفاتورة'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    DropdownButton<String>(
                      value: _discountType,
                      items: const [
                        DropdownMenuItem(value: 'fixed', child: Text('مبلغ ثابت')),
                        DropdownMenuItem(value: 'percent', child: Text('نسبة %')),
                      ],
                      onChanged: (v) => setState(() => _discountType = v ?? 'fixed'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _summaryRow('المجموع الفرعي', Fmt.money(_subTotal)),
                if (_invoiceDiscount > 0) _summaryRow('الخصم', '-${Fmt.money(_invoiceDiscount)}', color: AppTheme.danger),
                const Divider(),
                _summaryRow('الإجمالي النهائي', Fmt.money(_grandTotal), bold: true, color: AppTheme.primary),
              ],
            ),
          ),
        ),
        const SizedBox(height: 18),
      ],
    );
  }

  Widget _summaryRow(String label, String val, {bool bold = false, Color? color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w600)),
          Text(val,
              style: TextStyle(
                fontSize: bold ? 18 : 14,
                fontWeight: bold ? FontWeight.w900 : FontWeight.w700,
                color: color,
              )),
        ],
      ),
    );
  }

  Widget _buildRecentSalesTab() {
    if (_loadingRecent) return const Center(child: CircularProgressIndicator());
    return RefreshIndicator(
      onRefresh: _loadRecentSales,
      child: _recentSales.isEmpty
          ? const Center(child: Text('لا توجد فواتير حديثة'))
          : ListView.builder(
              padding: const EdgeInsets.all(12),
              itemCount: _recentSales.length,
              itemBuilder: (_, i) {
                final s = _recentSales[i];
                final id = Fmt.toInt(s['id']);
                return Card(
                  child: ListTile(
                    title: Text('فاتورة #${s['invoice_number'] ?? id}',
                        style: const TextStyle(fontWeight: FontWeight.w800)),
                    subtitle: Text(
                      '${s['customer_name'] ?? 'عميل نقدي'} • ${s['payment_method'] ?? ''} • ${Fmt.dateShort(s['created_at'])}',
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(Fmt.money(s['total_amount'] ?? s['net_total']),
                            style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.primary)),
                        IconButton(
                          tooltip: 'طباعة / PDF',
                          icon: const Icon(Icons.picture_as_pdf_outlined, color: AppTheme.primary, size: 20),
                          onPressed: () async {
                            try {
                              final invKey = (s['invoice_number'] ?? id).toString();
                              final detail = await ApiClient.instance.get('/sales/$invKey', query: {'no_filter': 1});
                              final full = (detail is Map && detail['sale'] is Map)
                                  ? Map<String, dynamic>.from(detail['sale'])
                                  : (detail is Map ? Map<String, dynamic>.from(detail) : s);
                              final items = ApiClient.extractList(full['items'] ?? detail, ['items', 'sale_items', 'data']);
                              final totalAmt = Fmt.toDouble(full['total_amount'] ?? s['total_amount'] ?? s['net_total']);
                              final discAmt = Fmt.toDouble(full['discount'] ?? s['discount']);
                              final paidAmt = Fmt.toDouble(full['paid_amount'] ?? s['paid_amount']);
                              final bytes = await PdfInvoiceService.buildInvoicePdf(
                                title: 'فاتورة مبيعات',
                                invoiceNumber: (full['invoice_number'] ?? s['invoice_number'] ?? id).toString(),
                                dateStr: Fmt.dateShort(full['created_at'] ?? s['created_at']),
                                customerName: (full['customer_name'] ?? s['customer_name'] ?? 'عميل نقدي').toString(),
                                customerPhone: (full['customer_phone'] ?? s['customer_phone'] ?? '').toString(),
                                paymentMethod: (full['payment_method'] ?? s['payment_method'] ?? '').toString(),
                                items: items,
                                subTotal: totalAmt + discAmt,
                                discount: discAmt,
                                grandTotal: totalAmt,
                                paidAmount: paidAmt,
                                notes: (full['note'] ?? full['notes'] ?? s['note'] ?? '').toString(),
                              );
                              if (!mounted) return;
                              await showModalBottomSheet(
                                context: context,
                                shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
                                builder: (bCtx) => SafeArea(
                                  child: Padding(
                                    padding: const EdgeInsets.all(16),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: ElevatedButton.icon(
                                            icon: const Icon(Icons.print),
                                            label: const Text('طباعة الفاتورة'),
                                            onPressed: () async {
                                              Navigator.pop(bCtx);
                                              await PdfInvoiceService.printPdf(bytes, 'invoice_$invKey');
                                            },
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: OutlinedButton.icon(
                                            icon: const Icon(Icons.picture_as_pdf_outlined),
                                            label: const Text('حفظ PDF'),
                                            onPressed: () async {
                                              Navigator.pop(bCtx);
                                              await PdfInvoiceService.savePdfToDevice(bytes, 'invoice_$invKey');
                                              if (mounted) {
                                                ScaffoldMessenger.of(context).showSnackBar(
                                                  const SnackBar(
                                                    content: Text('تم حفظ ملف PDF في التنزيلات (Download/LamasatInvoices)'),
                                                    backgroundColor: AppTheme.success,
                                                  ),
                                                );
                                              }
                                            },
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            } catch (e) {
                              if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
                            }
                          },
                        ),
                        IconButton(
                          tooltip: 'مرتجع كامل',
                          icon: const Icon(Icons.assignment_return_outlined, color: AppTheme.danger, size: 20),
                          onPressed: () => _returnSaleFull(id),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}

import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../widgets/barcode_scanner_sheet.dart';

class _CartLine {
  final int productId;
  final String name;
  final String code;
  double quantity;
  double unitPrice;
  double discount;
  final double availableStock;

  _CartLine({
    required this.productId,
    required this.name,
    required this.code,
    required this.unitPrice,
    required this.availableStock,
    this.quantity = 1,
    this.discount = 0,
  });

  double get lineTotal => ((unitPrice - discount) * quantity).clamp(0, double.infinity);
}

class SaleScreen extends StatefulWidget {
  const SaleScreen({super.key});

  @override
  State<SaleScreen> createState() => _SaleScreenState();
}

class _SaleScreenState extends State<SaleScreen> {
  final _searchCtrl = TextEditingController();
  final _discountCtrl = TextEditingController(text: '0');
  final _noteCtrl = TextEditingController();
  final _cashMixedCtrl = TextEditingController();
  final _walletMixedCtrl = TextEditingController();
  final _downPaymentCtrl = TextEditingController(text: '0');

  bool _loadingCatalog = true;
  bool _submitting = false;
  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _customers = [];
  List<Map<String, dynamic>> _wallets = [];
  List<Map<String, dynamic>> _currencies = [];
  final List<_CartLine> _cart = [];

  String _paymentMethod = 'cash'; // cash | wallet | credit | mixed
  String _discountType = 'fixed'; // fixed | percent
  int? _selectedCustomerId;
  int? _selectedWalletId;
  int? _baseCurrencyId;

  @override
  void initState() {
    super.initState();
    _loadInitialData();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _discountCtrl.dispose();
    _noteCtrl.dispose();
    _cashMixedCtrl.dispose();
    _walletMixedCtrl.dispose();
    _downPaymentCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadInitialData() async {
    setState(() => _loadingCatalog = true);
    final api = ApiClient.instance;
    try {
      final res = await Future.wait([
        api.get('/products', query: {'limit': 3000}),
        api.get('/customers', query: {'limit': 2000}).catchError((_) => []),
        api.get('/wallets').catchError((_) => []),
        api.get('/currencies').catchError((_) => []),
      ]);
      final prods = ApiClient.extractList(res[0]);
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
        _products = prods;
        _customers = custs;
        _wallets = walls;
        _currencies = currs;
        _baseCurrencyId = baseCur;
        if (_selectedWalletId == null && walls.isNotEmpty) {
          _selectedWalletId = Fmt.toInt(walls.first['id']);
        }
        _loadingCatalog = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingCatalog = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('فشل تحميل الأصناف: $e')));
    }
  }

  double get _subTotal => _cart.fold(0.0, (s, item) => s + item.lineTotal);

  double get _invoiceDiscount {
    final raw = Fmt.toDouble(_discountCtrl.text);
    if (raw <= 0) return 0;
    if (_discountType == 'percent') {
      return (_subTotal * (raw.clamp(0, 100) / 100.0));
    }
    return raw.clamp(0, _subTotal);
  }

  double get _grandTotal => (_subTotal - _invoiceDiscount).clamp(0, double.infinity);

  void _addProductToCart(Map<String, dynamic> p) {
    final id = Fmt.toInt(p['id']);
    if (id <= 0) return;
    final idx = _cart.indexWhere((e) => e.productId == id);
    setState(() {
      if (idx >= 0) {
        _cart[idx].quantity += 1;
      } else {
        _cart.add(_CartLine(
          productId: id,
          name: (p['name'] ?? 'منتج #$id').toString(),
          code: (p['product_code'] ?? p['barcode'] ?? '').toString(),
          unitPrice: Fmt.toDouble(p['sale_price'] ?? p['price']),
          availableStock: Fmt.toDouble(p['stock_quantity']),
        ));
      }
    });
  }

  bool _matchesBarcode(Map<String, dynamic> p, String code) {
    final target = code.trim().toLowerCase();
    if (target.isEmpty) return false;
    final candidates = [
      p['barcode'],
      p['product_code'],
      p['sku'],
      p['secondary_barcode'],
    ];
    for (final c in candidates) {
      if (c != null && c.toString().trim().toLowerCase() == target) return true;
    }
    final extra = p['barcodes'];
    if (extra is List) {
      for (final b in extra) {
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
      _addProductToCart(match);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('تمت إضافة: ${match['name']}'),
          duration: const Duration(seconds: 1),
          backgroundColor: AppTheme.success,
        ),
      );
    } else {
      // Fallback: search server directly in case it's beyond cached list
      try {
        final res = await ApiClient.instance.get('/products', query: {'search': scanned, 'limit': 10});
        final found = ApiClient.extractList(res);
        if (found.isNotEmpty) {
          _addProductToCart(found.first);
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('تمت إضافة: ${found.first['name']}'), backgroundColor: AppTheme.success),
          );
          return;
        }
      } catch (_) {}
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('لم يتم العثور على منتج بالباركود: $scanned'), backgroundColor: AppTheme.danger),
      );
    }
  }

  List<Map<String, dynamic>> get _filteredProducts {
    final q = _searchCtrl.text.trim().toLowerCase();
    if (q.isEmpty) return _products.take(20).toList();
    return _products
        .where((p) {
          final name = (p['name'] ?? '').toString().toLowerCase();
          final code = (p['product_code'] ?? '').toString().toLowerCase();
          final bar = (p['barcode'] ?? '').toString().toLowerCase();
          return name.contains(q) || code.contains(q) || bar.contains(q);
        })
        .take(30)
        .toList();
  }

  Future<void> _checkout() async {
    if (_cart.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('السلة فارغة')));
      return;
    }
    if (_paymentMethod == 'credit' && _selectedCustomerId == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('يجب اختيار عميل للبيع الآجل')));
      return;
    }
    if ((_paymentMethod == 'wallet' || _paymentMethod == 'mixed') && _selectedWalletId == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('يجب اختيار المحفظة')));
      return;
    }

    final payload = <String, dynamic>{
      'customer_id': _selectedCustomerId,
      'payment_method': _paymentMethod,
      'discount': Fmt.toDouble(_discountCtrl.text),
      'discount_type': _discountType,
      'note': _noteCtrl.text.trim(),
      'items': _cart
          .map((e) => {
                'product_id': e.productId,
                'quantity': e.quantity,
                'unit_price': e.unitPrice,
                'discount': e.discount,
              })
          .toList(),
    };

    if (_paymentMethod == 'cash') {
      payload['cash_amount'] = _grandTotal;
      payload['cash_currency_id'] = _baseCurrencyId;
    } else if (_paymentMethod == 'wallet') {
      payload['wallet_id'] = _selectedWalletId;
      payload['wallet_amount'] = _grandTotal;
      payload['wallet_currency_id'] = _baseCurrencyId;
    } else if (_paymentMethod == 'mixed') {
      final cAmt = Fmt.toDouble(_cashMixedCtrl.text);
      final wAmt = Fmt.toDouble(_walletMixedCtrl.text);
      payload['cash_amount'] = cAmt;
      payload['cash_currency_id'] = _baseCurrencyId;
      payload['wallet_id'] = _selectedWalletId;
      payload['wallet_amount'] = wAmt;
      payload['wallet_currency_id'] = _baseCurrencyId;
    } else if (_paymentMethod == 'credit') {
      final dp = Fmt.toDouble(_downPaymentCtrl.text);
      if (dp > 0) {
        payload['down_payment_amount'] = dp;
        payload['down_payment_method'] = 'cash';
        payload['down_payment_currency_id'] = _baseCurrencyId;
      }
    }

    setState(() => _submitting = true);
    try {
      final res = await ApiClient.instance.post('/sales', payload);
      final invNo = (res is Map ? (res['invoice_number'] ?? res['sale_id'] ?? res['id'] ?? '') : '').toString();
      if (!mounted) return;
      setState(() {
        _cart.clear();
        _discountCtrl.text = '0';
        _noteCtrl.clear();
        _cashMixedCtrl.clear();
        _walletMixedCtrl.clear();
        _downPaymentCtrl.text = '0';
      });
      await showDialog(
        context: context,
        builder: (_) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.check_circle, color: AppTheme.success),
              SizedBox(width: 8),
              Text('تم حفظ الفاتورة'),
            ],
          ),
          content: Text('رقم الفاتورة: $invNo'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('حسناً')),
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
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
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
                      Text(
                        'الإجمالي: ${Fmt.money(_grandTotal)}',
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: AppTheme.primary),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('نقداً'),
                        selected: _paymentMethod == 'cash',
                        onSelected: (_) {
                          setState(() => _paymentMethod = 'cash');
                          setSheetState(() {});
                        },
                      ),
                      ChoiceChip(
                        label: const Text('محفظة'),
                        selected: _paymentMethod == 'wallet',
                        onSelected: (_) {
                          setState(() => _paymentMethod = 'wallet');
                          setSheetState(() {});
                        },
                      ),
                      ChoiceChip(
                        label: const Text('آجل'),
                        selected: _paymentMethod == 'credit',
                        onSelected: (_) {
                          setState(() => _paymentMethod = 'credit');
                          setSheetState(() {});
                        },
                      ),
                      ChoiceChip(
                        label: const Text('مختلط'),
                        selected: _paymentMethod == 'mixed',
                        onSelected: (_) {
                          setState(() => _paymentMethod = 'mixed');
                          setSheetState(() {});
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<int?>(
                    value: _selectedCustomerId,
                    decoration: const InputDecoration(labelText: 'العميل (إلزامي للآجل)'),
                    items: [
                      const DropdownMenuItem<int?>(value: null, child: Text('عميل نقدي عام')),
                      ..._customers.map((c) => DropdownMenuItem<int?>(
                            value: Fmt.toInt(c['id']),
                            child: Text((c['name'] ?? '').toString()),
                          )),
                    ],
                    onChanged: (v) {
                      setState(() => _selectedCustomerId = v);
                      setSheetState(() {});
                    },
                  ),
                  if (_paymentMethod == 'wallet' || _paymentMethod == 'mixed') ...[
                    const SizedBox(height: 12),
                    DropdownButtonFormField<int?>(
                      value: _selectedWalletId,
                      decoration: const InputDecoration(labelText: 'المحفظة'),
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
                    const SizedBox(height: 12),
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
                            decoration: const InputDecoration(labelText: 'مبلغ المحفظة'),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (_paymentMethod == 'credit') ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: _downPaymentCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'دفعة مقدمة نقدية (اختياري)'),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _discountCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'خصم الفاتورة'),
                          onChanged: (_) {
                            setState(() {});
                            setSheetState(() {});
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      DropdownButton<String>(
                        value: _discountType,
                        items: const [
                          DropdownMenuItem(value: 'fixed', child: Text('مبلغ ثابت')),
                          DropdownMenuItem(value: 'percent', child: Text('نسبة %')),
                        ],
                        onChanged: (v) {
                          if (v == null) return;
                          setState(() => _discountType = v);
                          setSheetState(() {});
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _noteCtrl,
                    decoration: const InputDecoration(labelText: 'ملاحظة (اختياري)'),
                  ),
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
                      icon: const Icon(Icons.check),
                      label: Text('تأكيد البيع (${Fmt.money(_grandTotal)})'),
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

  @override
  Widget build(BuildContext context) {
    final results = _filteredProducts;
    return Scaffold(
      appBar: AppBar(
        title: const Text('نقطة البيع'),
        actions: [
          IconButton(
            tooltip: 'مسح باركود بالكاميرا',
            icon: const Icon(Icons.qr_code_scanner),
            onPressed: _scanBarcode,
          ),
          IconButton(
            tooltip: 'تحديث الأصناف',
            icon: const Icon(Icons.refresh),
            onPressed: _loadInitialData,
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      hintText: 'ابحث باسم المنتج أو الباركود...',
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
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.accent,
                    padding: const EdgeInsets.all(14),
                  ),
                  onPressed: _scanBarcode,
                  child: const Icon(Icons.qr_code_scanner, color: Colors.white),
                ),
              ],
            ),
          ),
          if (_loadingCatalog)
            const LinearProgressIndicator()
          else if (_searchCtrl.text.trim().isNotEmpty || _cart.isEmpty)
            Expanded(
              flex: _cart.isEmpty ? 3 : 2,
              child: ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                itemCount: results.length,
                itemBuilder: (_, i) {
                  final p = results[i];
                  final stock = Fmt.toDouble(p['stock_quantity']);
                  return Card(
                    child: ListTile(
                      dense: true,
                      title: Text(
                        (p['name'] ?? '').toString(),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: Text(
                        'السعر: ${Fmt.money(p['sale_price'] ?? p['price'])} • المتوفر: ${Fmt.money(stock)}',
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.add_circle, color: AppTheme.primary),
                        onPressed: () => _addProductToCart(p),
                      ),
                      onTap: () => _addProductToCart(p),
                    ),
                  );
                },
              ),
            ),
          if (_cart.isNotEmpty) ...[
            Container(
              width: double.infinity,
              color: Colors.grey.shade200,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('السلة (${_cart.length} أصناف)', style: const TextStyle(fontWeight: FontWeight.w700)),
                  TextButton(
                    onPressed: () => setState(() => _cart.clear()),
                    child: const Text('تفريغ', style: TextStyle(color: AppTheme.danger)),
                  ),
                ],
              ),
            ),
            Expanded(
              flex: 3,
              child: ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                itemCount: _cart.length,
                itemBuilder: (_, i) {
                  final item = _cart[i];
                  return Card(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(item.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                                Text(
                                  '${Fmt.money(item.unitPrice)} × ${Fmt.money(item.quantity)} = ${Fmt.money(item.lineTotal)}',
                                  style: TextStyle(color: Colors.grey.shade700, fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.remove_circle_outline, color: AppTheme.danger),
                            onPressed: () {
                              setState(() {
                                if (item.quantity > 1) {
                                  item.quantity -= 1;
                                } else {
                                  _cart.removeAt(i);
                                }
                              });
                            },
                          ),
                          Text(Fmt.money(item.quantity), style: const TextStyle(fontWeight: FontWeight.w800)),
                          IconButton(
                            icon: const Icon(Icons.add_circle_outline, color: AppTheme.success),
                            onPressed: () => setState(() => item.quantity += 1),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white,
              boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.08), blurRadius: 8, offset: const Offset(0, -2))],
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('الإجمالي النهائي', style: TextStyle(fontSize: 12, color: Colors.grey)),
                      Text(
                        Fmt.money(_grandTotal),
                        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppTheme.primary),
                      ),
                    ],
                  ),
                ),
                ElevatedButton.icon(
                  onPressed: _submitting ? null : _openCheckoutSheet,
                  icon: _submitting
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.payment),
                  label: const Text('الدفع والحفظ'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

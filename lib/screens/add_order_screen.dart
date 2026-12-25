import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../widgets/barcode_scanner_sheet.dart';

class _OrderLine {
  final int productId;
  final String name;
  double quantity;
  double unitPrice;

  _OrderLine({
    required this.productId,
    required this.name,
    required this.unitPrice,
    this.quantity = 1,
  });

  double get total => quantity * unitPrice;
}

class AddOrderScreen extends StatefulWidget {
  const AddOrderScreen({super.key});

  @override
  State<AddOrderScreen> createState() => _AddOrderScreenState();
}

class _AddOrderScreenState extends State<AddOrderScreen> {
  final _phoneCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _deliveryFeeCtrl = TextEditingController(text: '0');
  final _discountCtrl = TextEditingController(text: '0');
  final _prepaidAmountCtrl = TextEditingController(text: '0');
  final _notesCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();

  String _governorate = 'صنعاء';
  String _deliveryType = 'داخل صنعاء';
  String _paymentMethod = 'عند الاستلام';
  int? _driverId;
  int? _walletId;
  int? _customerId;

  bool _loading = true;
  bool _submitting = false;
  bool _lookingUpPhone = false;

  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _drivers = [];
  List<Map<String, dynamic>> _wallets = [];
  final List<_OrderLine> _items = [];

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    _phoneCtrl.dispose();
    _nameCtrl.dispose();
    _addressCtrl.dispose();
    _deliveryFeeCtrl.dispose();
    _discountCtrl.dispose();
    _prepaidAmountCtrl.dispose();
    _notesCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() => _loading = true);
    final api = ApiClient.instance;
    try {
      final res = await Future.wait([
        api.get('/products', query: {'limit': 3000}),
        api.get('/drivers').catchError((_) => []),
        api.get('/wallets').catchError((_) => []),
      ]);
      if (!mounted) return;
      final walls = ApiClient.extractList(res[2]);
      setState(() {
        _products = ApiClient.extractList(res[0]);
        _drivers = ApiClient.extractList(res[1]);
        _wallets = walls;
        if (walls.isNotEmpty) _walletId = Fmt.toInt(walls.first['id']);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('خطأ في تحميل البيانات: $e')));
    }
  }

  Future<void> _lookupCustomerByPhone() async {
    final phone = Fmt.normalizePhone(_phoneCtrl.text);
    if (phone.length < 7) return;
    setState(() => _lookingUpPhone = true);
    try {
      final res = await ApiClient.instance.get('/online-customers/by-phone', query: {'phone': phone});
      final cust = (res is Map && res['customer'] is Map)
          ? Map<String, dynamic>.from(res['customer'])
          : (res is Map && res['id'] != null ? Map<String, dynamic>.from(res) : null);
      if (cust != null && mounted) {
        setState(() {
          _customerId = Fmt.toInt(cust['id']);
          if (_nameCtrl.text.trim().isEmpty && cust['name'] != null) {
            _nameCtrl.text = cust['name'].toString();
          }
          if (_addressCtrl.text.trim().isEmpty && cust['address'] != null) {
            _addressCtrl.text = cust['address'].toString();
          }
          if (cust['governorate'] != null && cust['governorate'].toString().isNotEmpty) {
            _governorate = cust['governorate'].toString();
          }
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تم جلب بيانات العميل: ${cust['name'] ?? phone}'), duration: const Duration(seconds: 2)),
        );
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _lookingUpPhone = false);
    }
  }

  void _addProduct(Map<String, dynamic> p) {
    final id = Fmt.toInt(p['id']);
    if (id <= 0) return;
    final idx = _items.indexWhere((e) => e.productId == id);
    setState(() {
      if (idx >= 0) {
        _items[idx].quantity += 1;
      } else {
        _items.add(_OrderLine(
          productId: id,
          name: (p['name'] ?? '').toString(),
          unitPrice: Fmt.toDouble(p['sale_price'] ?? p['price']),
        ));
      }
    });
  }

  Future<void> _scanBarcode() async {
    final scanned = await BarcodeScannerSheet.scan(context, title: 'مسح باركود لإضافة للطلب');
    if (scanned == null || scanned.trim().isEmpty) return;
    final target = scanned.trim().toLowerCase();
    for (final p in _products) {
      final b = (p['barcode'] ?? '').toString().trim().toLowerCase();
      final c = (p['product_code'] ?? '').toString().trim().toLowerCase();
      if (b == target || c == target) {
        _addProduct(p);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تمت إضافة: ${p['name']}')));
        return;
      }
    }
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('لم يُعثر على باركود: $scanned')));
  }

  double get _itemsTotal => _items.fold(0.0, (s, e) => s + e.total);
  double get _grandTotal => (_itemsTotal - Fmt.toDouble(_discountCtrl.text) + Fmt.toDouble(_deliveryFeeCtrl.text)).clamp(0, double.infinity);

  Future<void> _submitOrder() async {
    final phone = Fmt.normalizePhone(_phoneCtrl.text);
    final name = _nameCtrl.text.trim();
    if (name.isEmpty || phone.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('اسم العميل ورقم الهاتف مطلوبان')));
      return;
    }
    if (_items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('أضف منتجاً واحداً على الأقل')));
      return;
    }

    final reqId = 'mob-${DateTime.now().millisecondsSinceEpoch}';
    final payload = <String, dynamic>{
      'client_request_id': reqId,
      'customer_id': _customerId,
      'customer_name': name,
      'customer_phone': phone,
      'customer_address': _addressCtrl.text.trim(),
      'governorate': _governorate,
      'delivery_type': _deliveryType,
      'payment_method': _paymentMethod,
      'driver_id': _driverId,
      'delivery_fee': Fmt.toDouble(_deliveryFeeCtrl.text),
      'discount': Fmt.toDouble(_discountCtrl.text),
      'discount_type': 'fixed',
      'notes': _notesCtrl.text.trim(),
      'total_amount': _grandTotal,
      'items': _items
          .map((e) => {
                'product_id': e.productId,
                'quantity': e.quantity,
                'unit_price': e.unitPrice,
                'discount': 0,
              })
          .toList(),
    };

    if (_paymentMethod == 'مدفوع مسبقاً (محفظة)') {
      payload['prepaid_wallet_id'] = _walletId;
      payload['prepaid_wallet_amount'] = _grandTotal;
    } else if (_paymentMethod == 'مدفوع مسبقاً (مختلط)') {
      payload['prepaid_wallet_id'] = _walletId;
      payload['prepaid_wallet_amount'] = Fmt.toDouble(_prepaidAmountCtrl.text);
    }

    setState(() => _submitting = true);
    try {
      await ApiClient.instance.post('/online-orders', payload);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم إنشاء طلب الإنترنت بنجاح ✓'), backgroundColor: AppTheme.success),
      );
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('فشل إنشاء الطلب: $e'), backgroundColor: AppTheme.danger),
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = _searchCtrl.text.trim().toLowerCase();
    final filtered = q.isEmpty
        ? <Map<String, dynamic>>[]
        : _products
            .where((p) =>
                (p['name'] ?? '').toString().toLowerCase().contains(q) ||
                (p['barcode'] ?? '').toString().toLowerCase().contains(q))
            .take(15)
            .toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('إنشاء طلب إنترنت'),
        actions: [
          IconButton(
            tooltip: 'مسح باركود',
            icon: const Icon(Icons.qr_code_scanner),
            onPressed: _scanBarcode,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(14),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('بيانات العميل والتوصيل', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _phoneCtrl,
                          keyboardType: TextInputType.phone,
                          decoration: InputDecoration(
                            labelText: 'رقم هاتف العميل *',
                            prefixIcon: const Icon(Icons.phone),
                            suffixIcon: _lookingUpPhone
                                ? const Padding(
                                    padding: EdgeInsets.all(12),
                                    child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                                  )
                                : IconButton(
                                    tooltip: 'جلب بيانات العميل',
                                    icon: const Icon(Icons.person_search),
                                    onPressed: _lookupCustomerByPhone,
                                  ),
                          ),
                          onEditingComplete: _lookupCustomerByPhone,
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _nameCtrl,
                          decoration: const InputDecoration(labelText: 'اسم العميل *', prefixIcon: Icon(Icons.person)),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _addressCtrl,
                          decoration: const InputDecoration(labelText: 'العنوان التفصيلي', prefixIcon: Icon(Icons.location_on_outlined)),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: DropdownButtonFormField<String>(
                                value: _deliveryType,
                                decoration: const InputDecoration(labelText: 'نوع التوصيل'),
                                items: const [
                                  DropdownMenuItem(value: 'داخل صنعاء', child: Text('داخل صنعاء')),
                                  DropdownMenuItem(value: 'محافظات', child: Text('محافظات / شحن')),
                                ],
                                onChanged: (v) {
                                  if (v == null) return;
                                  setState(() {
                                    _deliveryType = v;
                                    if (v == 'داخل صنعاء') _governorate = 'صنعاء';
                                  });
                                },
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextField(
                                controller: _deliveryFeeCtrl,
                                keyboardType: TextInputType.number,
                                onChanged: (_) => setState(() {}),
                                decoration: const InputDecoration(labelText: 'رسوم التوصيل'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        DropdownButtonFormField<int?>(
                          value: _driverId,
                          decoration: const InputDecoration(labelText: 'إسناد لمندوب (اختياري)'),
                          items: [
                            const DropdownMenuItem<int?>(value: null, child: Text('بدون مندوب حالياً')),
                            ..._drivers.map((d) => DropdownMenuItem<int?>(
                                  value: Fmt.toInt(d['id']),
                                  child: Text((d['name'] ?? '').toString()),
                                )),
                          ],
                          onChanged: (v) => setState(() => _driverId = v),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('المنتجات', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _searchCtrl,
                                onChanged: (_) => setState(() {}),
                                decoration: const InputDecoration(
                                  hintText: 'ابحث لإضافة منتج...',
                                  prefixIcon: Icon(Icons.search),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton.filled(
                              onPressed: _scanBarcode,
                              icon: const Icon(Icons.qr_code_scanner),
                            ),
                          ],
                        ),
                        if (filtered.isNotEmpty)
                          ...filtered.map((p) => ListTile(
                                dense: true,
                                title: Text((p['name'] ?? '').toString()),
                                subtitle: Text('السعر: ${Fmt.money(p['sale_price'] ?? p['price'])}'),
                                trailing: const Icon(Icons.add_circle, color: AppTheme.primary),
                                onTap: () {
                                  _addProduct(p);
                                  _searchCtrl.clear();
                                },
                              )),
                        if (_items.isNotEmpty) ...[
                          const Divider(),
                          ..._items.asMap().entries.map((entry) {
                            final idx = entry.key;
                            final item = entry.value;
                            return ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: Text(item.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                              subtitle: Text('${Fmt.money(item.unitPrice)} × ${Fmt.money(item.quantity)} = ${Fmt.money(item.total)}'),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    icon: const Icon(Icons.remove_circle_outline, color: AppTheme.danger),
                                    onPressed: () => setState(() {
                                      if (item.quantity > 1) {
                                        item.quantity -= 1;
                                      } else {
                                        _items.removeAt(idx);
                                      }
                                    }),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.add_circle_outline, color: AppTheme.success),
                                    onPressed: () => setState(() => item.quantity += 1),
                                  ),
                                ],
                              ),
                            );
                          }),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('الدفع والملاحظات', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                        const SizedBox(height: 10),
                        DropdownButtonFormField<String>(
                          value: _paymentMethod,
                          decoration: const InputDecoration(labelText: 'طريقة الدفع'),
                          items: const [
                            DropdownMenuItem(value: 'عند الاستلام', child: Text('عند الاستلام')),
                            DropdownMenuItem(value: 'مدفوع مسبقاً (محفظة)', child: Text('مدفوع مسبقاً (محفظة)')),
                            DropdownMenuItem(value: 'مدفوع مسبقاً (مختلط)', child: Text('مختلط (محفظة مسبق + باقي عند الاستلام)')),
                          ],
                          onChanged: (v) => setState(() => _paymentMethod = v ?? 'عند الاستلام'),
                        ),
                        if (_paymentMethod != 'عند الاستلام') ...[
                          const SizedBox(height: 10),
                          DropdownButtonFormField<int?>(
                            value: _walletId,
                            decoration: const InputDecoration(labelText: 'المحفظة المستلمة'),
                            items: _wallets
                                .map((w) => DropdownMenuItem<int?>(
                                      value: Fmt.toInt(w['id']),
                                      child: Text((w['name'] ?? '').toString()),
                                    ))
                                .toList(),
                            onChanged: (v) => setState(() => _walletId = v),
                          ),
                        ],
                        if (_paymentMethod == 'مدفوع مسبقاً (مختلط)') ...[
                          const SizedBox(height: 10),
                          TextField(
                            controller: _prepaidAmountCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'المبلغ المدفوع مسبقاً بالمحفظة'),
                          ),
                        ],
                        const SizedBox(height: 10),
                        TextField(
                          controller: _discountCtrl,
                          keyboardType: TextInputType.number,
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(labelText: 'خصم ثابت (اختياري)'),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _notesCtrl,
                          maxLines: 2,
                          decoration: const InputDecoration(labelText: 'ملاحظات الطلب'),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                ElevatedButton.icon(
                  onPressed: _submitting ? null : _submitOrder,
                  icon: _submitting
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.check_circle_outline),
                  label: Text('حفظ طلب الإنترنت (${Fmt.money(_grandTotal)})'),
                ),
                const SizedBox(height: 24),
              ],
            ),
    );
  }
}

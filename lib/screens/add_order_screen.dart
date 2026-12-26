import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../widgets/barcode_scanner_sheet.dart';

class _OrderLine {
  final int productId;
  final String name;
  double quantity;
  double unitPrice;

  _OrderLine({required this.productId, required this.name, required this.unitPrice, this.quantity = 1});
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
  final _prepaidWalletCtrl = TextEditingController(text: '0');
  final _prepaidCashCtrl = TextEditingController(text: '0');
  final _couponCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();

  static const _governorates = [
    'صنعاء',
    'عدن',
    'تعز',
    'إب',
    'الحديدة',
    'ذمار',
    'حضرموت',
    'مأرب',
    'عمران',
    'حجة',
    'صعدة',
    'البيضاء',
    'الضالع',
    'لحج',
    'أبين',
    'شبوة',
    'المحويت',
    'ريمة',
    'الجوف',
    'المهرة',
  ];

  String _governorate = 'صنعاء';
  String _deliveryType = 'داخل صنعاء';
  String _paymentMethod = 'عند الاستلام';
  int? _driverId;
  int? _walletId;
  int? _customerId;

  bool _loading = true;
  bool _submitting = false;
  bool _lookingUpPhone = false;
  String _lastLookedUpPhone = '';
  bool _handlingPhoneChange = false;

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
    _prepaidWalletCtrl.dispose();
    _prepaidCashCtrl.dispose();
    _couponCtrl.dispose();
    _notesCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    final api = ApiClient.instance;
    if (_products.isEmpty && mounted) {
      setState(() => _loading = true);
    }
    Future<void> loadMeta() async {
      try {
        final res = await Future.wait([
          api.get('/drivers').catchError((_) => []),
          api.get('/wallets').catchError((_) => []),
        ]);
        if (!mounted) return;
        final walls = ApiClient.extractList(res[1]);
        setState(() {
          _drivers = ApiClient.extractList(res[0]);
          _wallets = walls;
          if (_walletId == null && walls.isNotEmpty) _walletId = Fmt.toInt(walls.first['id']);
        });
      } catch (_) {}
    }
    loadMeta();
    try {
      await api.fetchProductsProgressive(
        onUpdate: (items, isDone, fromCache) {
          if (!mounted) return;
          setState(() {
            _products = items;
            if (items.isNotEmpty || isDone) _loading = false;
          });
        },
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('خطأ في تحميل البيانات: $e')));
    }
  }

  Future<void> _smartPaste() async {
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    final text = clip?.text?.trim() ?? '';
    if (text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('الحافظة فارغة')));
      return;
    }
    final normalized = Fmt.normalizeDigits(text);
    final phoneMatch = RegExp(r'(?:967|0)?(7[01378]\d{7})').firstMatch(normalized.replaceAll(RegExp(r'[\s\-]'), ''));
    if (phoneMatch != null) {
      _phoneCtrl.text = phoneMatch.group(1)!;
    }
    final lines = text.split(RegExp(r'[\r\n]+')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    for (final line in lines) {
      if (_nameCtrl.text.trim().isEmpty && !RegExp(r'\d{7,}').hasMatch(Fmt.normalizeDigits(line))) {
        _nameCtrl.text = line.replaceFirst(RegExp(r'^(الاسم|اسم|العميل)\s*[:\-]?\s*'), '');
      } else if (_addressCtrl.text.trim().isEmpty &&
          !RegExp(r'\d{7,}').hasMatch(Fmt.normalizeDigits(line)) &&
          line != _nameCtrl.text) {
        _addressCtrl.text = line.replaceFirst(RegExp(r'^(العنوان|الموقع|المنطقة)\s*[:\-]?\s*'), '');
      }
    }
    setState(() {});
    if (_phoneCtrl.text.isNotEmpty) {
      await _lookupCustomerByPhone();
    }
  }

  
  void _onPhoneChanged(String raw) {
    if (_handlingPhoneChange) return;
    _handlingPhoneChange = true;
    try {
      final normalized = Fmt.normalizeDigits(raw);
      // Match Yemeni mobile with optional +967 / 00967 / 967 / 0 prefix, or any 9+ digit number
      final match = RegExp(r'(?:\+967|00967|967|0)?[\s\-]*?(7[01378](?:[\s\-]*\d){7})').firstMatch(normalized);
      String cleanPhone = '';
      String remainingText = '';

      if (match != null) {
        cleanPhone = match.group(1)!.replaceAll(RegExp(r'[^0-9]'), '');
        remainingText = normalized.replaceRange(match.start, match.end, ' ');
      } else {
        final digitsOnly = normalized.replaceAll(RegExp(r'[^0-9]'), '');
        if (digitsOnly.startsWith('00967') && digitsOnly.length >= 14) {
          cleanPhone = digitsOnly.substring(5, 14);
        } else if (digitsOnly.startsWith('967') && digitsOnly.length >= 12) {
          cleanPhone = digitsOnly.substring(3, 12);
        } else if (digitsOnly.startsWith('0') && digitsOnly.length == 10) {
          cleanPhone = digitsOnly.substring(1);
        } else {
          cleanPhone = digitsOnly;
        }
        remainingText = normalized.replaceAll(RegExp(r'[0-9\+\-\(\)\s]+'), ' ');
      }

      // Clean leftover Arabic/text and move it automatically to Address field
      remainingText = remainingText
          .replaceAll(RegExp(r'[\+\-_:;\|]+'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();

      if (remainingText.isNotEmpty) {
        final currentAddr = _addressCtrl.text.trim();
        if (currentAddr.isEmpty) {
          _addressCtrl.text = remainingText;
        } else if (!currentAddr.contains(remainingText)) {
          _addressCtrl.text = '$currentAddr - $remainingText';
        }
      }

      if (cleanPhone != raw) {
        _phoneCtrl.value = TextEditingValue(
          text: cleanPhone,
          selection: TextSelection.collapsed(offset: cleanPhone.length),
        );
      }

      // Auto-lookup automatically as soon as phone reaches 9 digits
      if (cleanPhone.length == 9 && cleanPhone != _lastLookedUpPhone) {
        _lastLookedUpPhone = cleanPhone;
        _lookupCustomerByPhone();
      }
    } finally {
      _handlingPhoneChange = false;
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
          if (_nameCtrl.text.trim().isEmpty && cust['name'] != null) _nameCtrl.text = cust['name'].toString();
          if (_addressCtrl.text.trim().isEmpty && cust['address'] != null) _addressCtrl.text = cust['address'].toString();
          final g = (cust['governorate'] ?? '').toString();
          if (_governorates.contains(g)) _governorate = g;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('عميل مسجل: ${cust['name'] ?? phone}'), backgroundColor: AppTheme.success),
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
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('أُضيف للطلب: ${p['name']}'), backgroundColor: AppTheme.success),
        );
        return;
      }
    }
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('لم يُعثر على باركود: $scanned')));
  }

  double get _itemsTotal => _items.fold(0.0, (s, e) => s + e.total);
  double get _grandTotal => (_itemsTotal - Fmt.toDouble(_discountCtrl.text) + Fmt.toDouble(_deliveryFeeCtrl.text)).clamp(0, double.infinity);
  double get _prepaidTotal {
    if (_paymentMethod == 'مدفوع مسبقاً (محفظة)') return _grandTotal;
    if (_paymentMethod == 'مدفوع مسبقاً (مختلط)') {
      return Fmt.toDouble(_prepaidWalletCtrl.text) + Fmt.toDouble(_prepaidCashCtrl.text);
    }
    return 0;
  }

  double get _codRemaining => (_grandTotal - _prepaidTotal).clamp(0, double.infinity);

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

    final payload = <String, dynamic>{
      'client_request_id': 'mob-${DateTime.now().millisecondsSinceEpoch}',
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
      'coupon_code': _couponCtrl.text.trim(),
      'notes': _notesCtrl.text.trim(),
      'total_amount': _grandTotal,
      'items': _items
          .map((e) => {'product_id': e.productId, 'quantity': e.quantity, 'unit_price': e.unitPrice, 'discount': 0})
          .toList(),
    };

    if (_paymentMethod == 'مدفوع مسبقاً (محفظة)') {
      payload['prepaid_wallet_id'] = _walletId;
      payload['prepaid_wallet_amount'] = _grandTotal;
    } else if (_paymentMethod == 'مدفوع مسبقاً (مختلط)') {
      payload['prepaid_wallet_id'] = _walletId;
      payload['prepaid_wallet_amount'] = Fmt.toDouble(_prepaidWalletCtrl.text);
      payload['prepaid_cash_amount'] = Fmt.toDouble(_prepaidCashCtrl.text);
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
                (p['barcode'] ?? '').toString().toLowerCase().contains(q) ||
                (p['product_code'] ?? '').toString().toLowerCase().contains(q))
            .take(15)
            .toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('إنشاء طلب إنترنت'),
        actions: [
          TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: Colors.white),
            onPressed: _smartPaste,
            icon: const Icon(Icons.content_paste_go, size: 18),
            label: const Text('لصق ذكي'),
          ),
          IconButton(icon: const Icon(Icons.qr_code_scanner), onPressed: _scanBarcode),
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
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('بيانات العميل والتوصيل', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                            TextButton.icon(
                              onPressed: _smartPaste,
                              icon: const Icon(Icons.auto_fix_high, size: 16),
                              label: const Text('لصق من واتساب'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _phoneCtrl,
                          keyboardType: TextInputType.text,
                          onChanged: _onPhoneChanged,
                          decoration: InputDecoration(
                            labelText: 'رقم هاتف العميل *',
                            prefixIcon: const Icon(Icons.phone),
                            suffixIcon: _lookingUpPhone
                                ? const Padding(
                                    padding: EdgeInsets.all(12),
                                    child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                                  )
                                : IconButton(icon: const Icon(Icons.person_search), onPressed: _lookupCustomerByPhone),
                          ),
                          onEditingComplete: _lookupCustomerByPhone,
                        ),
                        const SizedBox(height: 10),
                        TextField(controller: _nameCtrl, decoration: const InputDecoration(labelText: 'اسم العميل *', prefixIcon: Icon(Icons.person))),
                        const SizedBox(height: 10),
                        TextField(controller: _addressCtrl, decoration: const InputDecoration(labelText: 'العنوان التفصيلي', prefixIcon: Icon(Icons.location_on_outlined))),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: DropdownButtonFormField<String>(
                                value: _governorate,
                                decoration: const InputDecoration(labelText: 'المحافظة'),
                                items: _governorates.map((g) => DropdownMenuItem(value: g, child: Text(g))).toList(),
                                onChanged: (v) {
                                  if (v == null) return;
                                  setState(() {
                                    _governorate = v;
                                    _deliveryType = v == 'صنعاء' ? 'داخل صنعاء' : 'محافظات';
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
                            ..._drivers.map((d) => DropdownMenuItem<int?>(value: Fmt.toInt(d['id']), child: Text((d['name'] ?? '').toString()))),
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
                        Text('الأصناف (${_items.length})', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _searchCtrl,
                                onChanged: (_) => setState(() {}),
                                decoration: const InputDecoration(hintText: 'ابحث باسم الصنف أو الباركود...', prefixIcon: Icon(Icons.search)),
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton.filled(onPressed: _scanBarcode, icon: const Icon(Icons.qr_code_scanner)),
                          ],
                        ),
                        if (filtered.isNotEmpty)
                          ...filtered.map((p) => ListTile(
                                dense: true,
                                title: Text((p['name'] ?? '').toString(), style: const TextStyle(fontWeight: FontWeight.w700)),
                                subtitle: Text('السعر: ${Fmt.money(p['sale_price'] ?? p['price'])} • متاح: ${Fmt.money(p['stock_quantity'])}'),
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
                        const Text('الدفع والخصومات', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                        const SizedBox(height: 10),
                        DropdownButtonFormField<String>(
                          value: _paymentMethod,
                          decoration: const InputDecoration(labelText: 'طريقة الدفع'),
                          items: const [
                            DropdownMenuItem(value: 'عند الاستلام', child: Text('عند الاستلام (COD)')),
                            DropdownMenuItem(value: 'مدفوع مسبقاً (محفظة)', child: Text('مدفوع مسبقاً بالكامل (محفظة)')),
                            DropdownMenuItem(value: 'مدفوع مسبقاً (مختلط)', child: Text('مختلط (مسبق + باقي عند الاستلام)')),
                          ],
                          onChanged: (v) => setState(() => _paymentMethod = v ?? 'عند الاستلام'),
                        ),
                        if (_paymentMethod != 'عند الاستلام') ...[
                          const SizedBox(height: 10),
                          DropdownButtonFormField<int?>(
                            value: _walletId,
                            decoration: const InputDecoration(labelText: 'المحفظة المستلمة'),
                            items: _wallets
                                .map((w) => DropdownMenuItem<int?>(value: Fmt.toInt(w['id']), child: Text((w['name'] ?? '').toString())))
                                .toList(),
                            onChanged: (v) => setState(() => _walletId = v),
                          ),
                        ],
                        if (_paymentMethod == 'مدفوع مسبقاً (مختلط)') ...[
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _prepaidWalletCtrl,
                                  keyboardType: TextInputType.number,
                                  onChanged: (_) => setState(() {}),
                                  decoration: const InputDecoration(labelText: 'مسبق محفظة'),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: TextField(
                                  controller: _prepaidCashCtrl,
                                  keyboardType: TextInputType.number,
                                  onChanged: (_) => setState(() {}),
                                  decoration: const InputDecoration(labelText: 'مسبق نقداً'),
                                ),
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _discountCtrl,
                                keyboardType: TextInputType.number,
                                onChanged: (_) => setState(() {}),
                                decoration: const InputDecoration(labelText: 'خصم ثابت'),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextField(
                                controller: _couponCtrl,
                                decoration: const InputDecoration(labelText: 'كود كوبون'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        TextField(controller: _notesCtrl, maxLines: 2, decoration: const InputDecoration(labelText: 'ملاحظات الطلب')),
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: AppTheme.primary.withOpacity(0.08),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Column(
                            children: [
                              Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                                const Text('إجمالي الطلب:'),
                                Text(Fmt.money(_grandTotal), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
                              ]),
                              if (_prepaidTotal > 0) ...[
                                const SizedBox(height: 4),
                                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                                  const Text('المدفوع مسبقاً:', style: TextStyle(color: AppTheme.success)),
                                  Text(Fmt.money(_prepaidTotal), style: const TextStyle(color: AppTheme.success, fontWeight: FontWeight.w800)),
                                ]),
                              ],
                              const SizedBox(height: 4),
                              Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                                const Text('المتبقي عند الاستلام:', style: TextStyle(fontWeight: FontWeight.w700)),
                                Text(Fmt.money(_codRemaining),
                                    style: const TextStyle(color: AppTheme.primary, fontWeight: FontWeight.w900, fontSize: 16)),
                              ]),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),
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

import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../core/pdf_invoice_service.dart';
import '../widgets/notifications_sheet.dart';
import '../widgets/quick_toast.dart';

class SuppliersScreen extends StatefulWidget {
  const SuppliersScreen({super.key});

  @override
  State<SuppliersScreen> createState() => _SuppliersScreenState();
}

class _SuppliersScreenState extends State<SuppliersScreen> {
  final _searchCtrl = TextEditingController();
  bool _loading = true;
  bool _syncing = false;
  String _balanceFilter = 'all'; // all | positive | negative | zero
  String _sortBy = 'debt_desc'; // debt_desc | debt_asc | oldest | newest | name
  double _totalDebt = 0;

  List<Map<String, dynamic>> _suppliers = [];
  List<Map<String, dynamic>> _wallets = [];
  List<Map<String, dynamic>> _currencies = [];

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    final api = ApiClient.instance;
    if (_suppliers.isEmpty) {
      final cached = await api.loadCache('suppliers_list');
      final list = ApiClient.extractList(cached, ['suppliers', 'data', 'items', 'rows']);
      if (list.isNotEmpty && mounted) {
        double d = 0;
        for (final s in list) {
          final b = Fmt.toDouble(s['balance']);
          if (b > 0) d += b;
        }
        setState(() {
          _suppliers = list;
          _totalDebt = d;
          _loading = false;
          _syncing = true;
        });
      }
    }
    if (mounted) {
      setState(() {
        if (_suppliers.isEmpty) _loading = true;
        _syncing = true;
      });
    }
    try {
      final res = await Future.wait([
        api.get('/suppliers', query: {
          'limit': 500,
          'balance_filter': _balanceFilter,
          if (_searchCtrl.text.trim().isNotEmpty) 'search': _searchCtrl.text.trim(),
        }),
        api.get('/suppliers/total-debt').catchError((_) => {}),
        if (_wallets.isEmpty) api.get('/wallets').catchError((_) => []) else Future.value(_wallets),
        if (_currencies.isEmpty) api.get('/currencies').catchError((_) => []) else Future.value(_currencies),
      ]);

      final list = ApiClient.extractList(res[0], ['suppliers', 'data', 'items', 'rows']);
      double debt = 0;
      final debtRes = res[1];
      if (debtRes is Map) {
        debt = Fmt.toDouble(debtRes['total_supplier_debt'] ?? debtRes['total_debt'] ?? debtRes['total'] ?? debtRes['debt']);
      }
      if (debt == 0) {
        for (final s in list) {
          final b = Fmt.toDouble(s['balance']);
          if (b > 0) debt += b;
        }
      }

      if (_balanceFilter == 'all' && _searchCtrl.text.trim().isEmpty && list.isNotEmpty) {
        api.saveCache('suppliers_list', list);
      }
      if (!mounted) return;
      setState(() {
        _suppliers = list;
        _totalDebt = debt;
        if (_wallets.isEmpty) _wallets = ApiClient.extractList(res[2]);
        if (_currencies.isEmpty) _currencies = ApiClient.extractList(res[3]);
        _loading = false;
        _syncing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _syncing = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('فشل تحميل الموردين: $e')));
    }
  }

  int? _baseCurrencyId() {
    if (_currencies.isEmpty) return null;
    for (final c in _currencies) {
      final isBase = c['is_base'] == true || c['is_base'] == 1 || c['is_base'] == '1';
      if (isBase) return Fmt.toInt(c['id']);
    }
    for (final c in _currencies) {
      final code = (c['code'] ?? '').toString().trim().toUpperCase();
      final name = (c['name'] ?? '').toString().trim();
      if (code == 'YER' || code == 'ر.ي' || name.contains('يمني')) {
        return Fmt.toInt(c['id']);
      }
    }
    for (final c in _currencies) {
      final rate = Fmt.toDouble(c['rate_to_base'], 0);
      if ((rate - 1.0).abs() < 0.0001) return Fmt.toInt(c['id']);
    }
    return Fmt.toInt(_currencies.first['id']);
  }

  void _openAddEditSupplier({Map<String, dynamic>? existing}) {
    final nameCtrl = TextEditingController(text: (existing?['name'] ?? '').toString());
    final phoneCtrl = TextEditingController(text: (existing?['phone'] ?? '').toString());
    final addrCtrl = TextEditingController(text: (existing?['address'] ?? '').toString());
    final prefixCtrl = TextEditingController(text: (existing?['sku_prefix'] ?? '').toString());
    final rawEditCurr = existing?['currency_id'] != null ? Fmt.toInt(existing!['currency_id']) : 0;
    int? currencyId = (rawEditCurr > 0 && _currencies.any((c) => Fmt.toInt(c['id']) == rawEditCurr))
        ? rawEditCurr
        : _baseCurrencyId();
    bool saving = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          return Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(existing == null ? 'إضافة مورد جديد' : 'تعديل بيانات المورد',
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
                  const SizedBox(height: 12),
                  TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'اسم المورد *')),
                  const SizedBox(height: 10),
                  TextField(controller: phoneCtrl, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'رقم الهاتف')),
                  const SizedBox(height: 10),
                  TextField(controller: addrCtrl, decoration: const InputDecoration(labelText: 'العنوان')),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: prefixCtrl,
                          textCapitalization: TextCapitalization.characters,
                          decoration: const InputDecoration(labelText: 'بادئة SKU (2-3 أحرف اختياري)'),
                        ),
                      ),
                      if (existing == null && _currencies.isNotEmpty) ...[
                        const SizedBox(width: 10),
                        Expanded(
                          child: DropdownButtonFormField<int?>(
                            value: currencyId,
                            decoration: const InputDecoration(labelText: 'عملة المورد'),
                            items: _currencies
                                .map((c) => DropdownMenuItem<int?>(
                                      value: Fmt.toInt(c['id']),
                                      child: Text((c['code'] ?? c['name'] ?? '').toString()),
                                    ))
                                .toList(),
                            onChanged: (v) => setSheetState(() => currencyId = v),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: saving
                          ? null
                          : () async {
                              if (nameCtrl.text.trim().isEmpty) return;
                              setSheetState(() => saving = true);
                              try {
                                final body = {
                                  'name': nameCtrl.text.trim(),
                                  'phone': Fmt.normalizePhone(phoneCtrl.text),
                                  'address': addrCtrl.text.trim(),
                                  'sku_prefix': prefixCtrl.text.trim().toUpperCase(),
                                  if (existing == null && currencyId != null) 'currency_id': currencyId,
                                };
                                if (existing == null) {
                                  await ApiClient.instance.post('/suppliers', body);
                                } else {
                                  await ApiClient.instance.put('/suppliers/${existing['id']}', body);
                                }
                                if (!mounted) return;
                                Navigator.pop(ctx);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('تم حفظ بيانات المورد بنجاح ✓'), backgroundColor: AppTheme.success),
                                );
                                _loadData();
                              } catch (e) {
                                setSheetState(() => saving = false);
                                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'), backgroundColor: AppTheme.danger));
                              }
                            },
                      icon: const Icon(Icons.save),
                      label: Text(saving ? 'جاري الحفظ...' : 'حفظ المورد'),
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

  void _openQuickVoucherPicker() {
    final pickSearchCtrl = TextEditingController();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final q = pickSearchCtrl.text.trim().toLowerCase();
          final matches = _suppliers.where((s) {
            if (q.isEmpty) return true;
            return (s['name'] ?? '').toString().toLowerCase().contains(q) ||
                (s['phone'] ?? '').toString().toLowerCase().contains(q);
          }).toList()
            ..sort((a, b) => Fmt.toDouble(b['balance']).compareTo(Fmt.toDouble(a['balance'])));
          return SizedBox(
            height: MediaQuery.of(ctx).size.height * 0.72,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('اختر المورد لعمل سند صرف / قبض', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
                  const SizedBox(height: 10),
                  TextField(
                    controller: pickSearchCtrl,
                    onChanged: (_) => setSheetState(() {}),
                    decoration: const InputDecoration(
                      hintText: 'ابحث باسم المورد أو الرقم...',
                      prefixIcon: Icon(Icons.search),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: ListView.builder(
                      itemCount: matches.length,
                      itemBuilder: (_, i) {
                        final s = matches[i];
                        final bal = Fmt.toDouble(s['balance']);
                        return ListTile(
                          title: Text((s['name'] ?? '').toString(), style: const TextStyle(fontWeight: FontWeight.w800)),
                          subtitle: Text((s['phone'] ?? '').toString()),
                          trailing: Text(Fmt.money(bal),
                              style: TextStyle(fontWeight: FontWeight.w900, color: bal > 0 ? AppTheme.danger : AppTheme.success)),
                          onTap: () {
                            Navigator.pop(ctx);
                            _openPaymentSheet(s);
                          },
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

  void _openPaymentSheet(Map<String, dynamic> supplier) {
    final supId = Fmt.toInt(supplier['id']);
    final supName = (supplier['name'] ?? '').toString();
    final supPhone = (supplier['phone'] ?? '').toString();
    final curBal = Fmt.toDouble(supplier['balance']);

    final amountCtrl = TextEditingController();
    final cashCtrl = TextEditingController();
    final walletCtrl = TextEditingController();
    final wallet2Ctrl = TextEditingController();
    final feeCtrl = TextEditingController(text: '0');
    final rateCtrl = TextEditingController();
    final dateCtrl = TextEditingController(text: Fmt.todayIso());
    final noteCtrl = TextEditingController();

    String paymentMethod = 'cash'; // cash | wallet | mixed
    String type = 'payment'; // payment (سند صرف) | receipt (سند قبض / استرداد)
    bool feeDeducted = false;
    int? walletId = _wallets.isNotEmpty ? Fmt.toInt(_wallets.first['id']) : null;
    int? wallet2Id;
    int? currencyId = _baseCurrencyId();

    double rateForCurrency(int? cid) {
      if (cid == null) return 1.0;
      final m = _currencies.where((c) => Fmt.toInt(c['id']) == cid);
      if (m.isEmpty) return 1.0;
      final r = Fmt.toDouble(m.first['rate_to_base'], 1.0);
      return r > 0 ? r : 1.0;
    }

    String currCodeById(int? cid) {
      if (cid == null) return '';
      final m = _currencies.where((c) => Fmt.toInt(c['id']) == cid);
      return m.isNotEmpty ? (m.first['code'] ?? m.first['name'] ?? '').toString() : '';
    }

    String walletNameById(int? wid) {
      if (wid == null) return '';
      final m = _wallets.where((w) => Fmt.toInt(w['id']) == wid);
      return m.isNotEmpty ? (m.first['name'] ?? '').toString() : '';
    }

    rateCtrl.text = rateForCurrency(currencyId).toString();
    bool saving = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final feeVal = Fmt.toDouble(feeCtrl.text);
          final amtVal = paymentMethod == 'mixed'
              ? (Fmt.toDouble(cashCtrl.text) + Fmt.toDouble(walletCtrl.text) + Fmt.toDouble(wallet2Ctrl.text))
              : Fmt.toDouble(amountCtrl.text);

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
                      Expanded(
                        child: Text('سند صرف / قبض: $supName',
                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
                      ),
                      if (curBal > 0)
                        TextButton(
                          onPressed: () => setSheetState(() => amountCtrl.text = curBal.toStringAsFixed(0)),
                          child: const Text('سداد كامل الرصيد'),
                        ),
                    ],
                  ),
                  Text('الرصيد الحالي: ${Fmt.money(curBal)}',
                      style: TextStyle(color: curBal > 0 ? AppTheme.danger : AppTheme.success, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 10),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'payment', icon: Icon(Icons.outbox, size: 16), label: Text('سند صرف للمورد')),
                      ButtonSegment(value: 'receipt', icon: Icon(Icons.move_to_inbox, size: 16), label: Text('سند قبض / استرداد')),
                    ],
                    selected: {type},
                    onSelectionChanged: (s) => setSheetState(() => type = s.first),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: amountCtrl,
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          onChanged: (_) => setSheetState(() {}),
                          decoration: InputDecoration(
                            labelText: paymentMethod == 'mixed' ? 'الإجمالي (يُحسب تلقائياً)' : 'المبلغ *',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<int?>(
                          value: currencyId,
                          decoration: const InputDecoration(labelText: 'العملة'),
                          items: _currencies
                              .map((c) => DropdownMenuItem<int?>(
                                    value: Fmt.toInt(c['id']),
                                    child: Text((c['code'] ?? c['name'] ?? '').toString()),
                                  ))
                              .toList(),
                          onChanged: (v) => setSheetState(() {
                            currencyId = v;
                            rateCtrl.text = rateForCurrency(v).toString();
                          }),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: rateCtrl,
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'سعر الصرف'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: dateCtrl,
                          readOnly: true,
                          decoration: const InputDecoration(labelText: 'تاريخ السند', suffixIcon: Icon(Icons.calendar_today, size: 17)),
                          onTap: () async {
                            final picked = await showDatePicker(
                              context: ctx,
                              initialDate: DateTime.now(),
                              firstDate: DateTime(2020),
                              lastDate: DateTime(2035),
                            );
                            if (picked != null) {
                              setSheetState(() {
                                dateCtrl.text = '${picked.year}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
                              });
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: paymentMethod,
                    decoration: const InputDecoration(labelText: 'طريقة الدفع / الصرف'),
                    items: const [
                      DropdownMenuItem(value: 'cash', child: Text('نقداً (الصندوق)')),
                      DropdownMenuItem(value: 'wallet', child: Text('محفظة / حوالة بنكية')),
                      DropdownMenuItem(value: 'mixed', child: Text('مختلط (صندوق + محفظة / محفظتين)')),
                    ],
                    onChanged: (v) => setSheetState(() => paymentMethod = v ?? 'cash'),
                  ),
                  if (paymentMethod == 'wallet') ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<int?>(
                      value: walletId,
                      decoration: const InputDecoration(labelText: 'اختر المحفظة *'),
                      items: _wallets
                          .map((w) => DropdownMenuItem<int?>(value: Fmt.toInt(w['id']), child: Text((w['name'] ?? '').toString())))
                          .toList(),
                      onChanged: (v) => setSheetState(() => walletId = v),
                    ),
                  ],
                  if (paymentMethod == 'mixed') ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: cashCtrl,
                      textDirection: TextDirection.ltr,
                      textAlign: TextAlign.right,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setSheetState(() {}),
                      decoration: const InputDecoration(labelText: 'المبلغ النقدي (الصندوق)'),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: DropdownButtonFormField<int?>(
                            value: walletId,
                            decoration: const InputDecoration(labelText: 'المحفظة الأولى'),
                            items: _wallets
                                .map((w) => DropdownMenuItem<int?>(value: Fmt.toInt(w['id']), child: Text((w['name'] ?? '').toString())))
                                .toList(),
                            onChanged: (v) => setSheetState(() => walletId = v),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: walletCtrl,
                            textDirection: TextDirection.ltr,
                            textAlign: TextAlign.right,
                            keyboardType: TextInputType.number,
                            onChanged: (_) => setSheetState(() {}),
                            decoration: const InputDecoration(labelText: 'المبلغ'),
                          ),
                        ),
                      ],
                    ),
                    if (_wallets.length > 1) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            flex: 2,
                            child: DropdownButtonFormField<int?>(
                              value: wallet2Id,
                              decoration: const InputDecoration(labelText: 'المحفظة الثانية (اختياري)'),
                              items: [
                                const DropdownMenuItem<int?>(value: null, child: Text('بدون')),
                                ..._wallets.map((w) => DropdownMenuItem<int?>(value: Fmt.toInt(w['id']), child: Text((w['name'] ?? '').toString()))),
                              ],
                              onChanged: (v) => setSheetState(() => wallet2Id = v),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: wallet2Ctrl,
                              textDirection: TextDirection.ltr,
                              textAlign: TextAlign.right,
                              keyboardType: TextInputType.number,
                              onChanged: (_) => setSheetState(() {}),
                              decoration: const InputDecoration(labelText: 'المبلغ'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: feeCtrl,
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          onChanged: (_) => setSheetState(() {}),
                          decoration: const InputDecoration(labelText: 'رسوم التحويل / الحوالة'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: const Text('خصم الرسوم من المبلغ', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                          value: feeDeducted,
                          onChanged: (v) => setSheetState(() => feeDeducted = v),
                        ),
                      ),
                    ],
                  ),
                  if (feeVal > 0 && amtVal > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        feeDeducted
                            ? 'المخصوم من حساب المورد: ${Fmt.money(amtVal)} | الصافي المحول: ${Fmt.money((amtVal - feeVal).clamp(0, double.infinity))}'
                            : 'المخصوم من حساب المورد: ${Fmt.money(amtVal)} | إجمالي الخارج مع الرسوم: ${Fmt.money(amtVal + feeVal)}',
                        style: const TextStyle(fontSize: 11.5, color: AppTheme.primary, fontWeight: FontWeight.w700),
                      ),
                    ),
                  const SizedBox(height: 10),
                  TextField(controller: noteCtrl, maxLines: 2, decoration: const InputDecoration(labelText: 'البيان / ملاحظات السند')),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(backgroundColor: type == 'payment' ? AppTheme.primary : AppTheme.success),
                      onPressed: saving
                          ? null
                          : () async {
                              final cAmt = Fmt.toDouble(cashCtrl.text);
                              final w1Amt = Fmt.toDouble(walletCtrl.text);
                              final w2Amt = Fmt.toDouble(wallet2Ctrl.text);
                              final finalAmt = paymentMethod == 'mixed'
                                  ? (cAmt + w1Amt + w2Amt)
                                  : Fmt.toDouble(amountCtrl.text);
                              if (finalAmt <= 0) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('أدخل مبلغاً صحيحاً')),
                                );
                                return;
                              }
                              setSheetState(() => saving = true);
                              try {
                                final body = <String, dynamic>{
                                  'supplier_id': supId,
                                  'amount': finalAmt,
                                  'type': type,
                                  'payment_method': paymentMethod,
                                  'transfer_fee': Fmt.toDouble(feeCtrl.text),
                                  'fee_deducted_from_amount': feeDeducted,
                                  'payment_date': dateCtrl.text.trim(),
                                  'note': noteCtrl.text.trim(),
                                  if (currencyId != null) 'currency_id': currencyId,
                                  if (Fmt.toDouble(rateCtrl.text) > 0) 'exchange_rate': Fmt.toDouble(rateCtrl.text),
                                  if (paymentMethod == 'wallet' || paymentMethod == 'mixed') 'wallet_id': walletId,
                                  if (paymentMethod == 'mixed') ...{
                                    'cash_amount': cAmt,
                                    'wallet_amount': w1Amt,
                                    if (wallet2Id != null && w2Amt > 0) 'wallet2_id': wallet2Id,
                                    if (wallet2Id != null && w2Amt > 0) 'wallet2_amount': w2Amt,
                                  },
                                };
                                await ApiClient.instance.post('/suppliers/payments', body);
                                if (!ctx.mounted) return;
                                Navigator.pop(ctx);
                                final walSummary = paymentMethod == 'wallet'
                                    ? walletNameById(walletId)
                                    : (paymentMethod == 'mixed'
                                        ? 'نقد: ${Fmt.money(cAmt)} | ${walletNameById(walletId)}: ${Fmt.money(w1Amt)}${w2Amt > 0 ? " | ${walletNameById(wallet2Id)}: ${Fmt.money(w2Amt)}" : ""}'
                                        : 'الصندوق الرئيسي');
                                final vTitle = type == 'payment' ? 'سند صرف لمورد' : 'سند قبض / استرداد من مورد';
                                final afterBal = type == 'payment' ? curBal - finalAmt : curBal + finalAmt;
                                await showDialog(
                                  context: context,
                                  builder: (dCtx) => AlertDialog(
                                    title: Row(
                                      children: [
                                        const Icon(Icons.check_circle, color: AppTheme.success),
                                        const SizedBox(width: 8),
                                        Expanded(child: Text('تم حفظ $vTitle بنجاح')),
                                      ],
                                    ),
                                    content: Text('المورد: $supName\nالمبلغ: ${Fmt.money(finalAmt)} ${currCodeById(currencyId)}'),
                                    actions: [
                                      OutlinedButton.icon(
                                        icon: const Icon(Icons.print),
                                        label: const Text('طباعة السند'),
                                        onPressed: () async {
                                          final bytes = await PdfInvoiceService.buildVoucherPdf(
                                            title: vTitle,
                                            partyLabel: 'المورد',
                                            partyName: supName,
                                            partyPhone: supPhone,
                                            amount: finalAmt,
                                            currencyCode: currCodeById(currencyId),
                                            paymentMethod: paymentMethod,
                                            walletSummary: walSummary,
                                            transferFee: Fmt.toDouble(feeCtrl.text),
                                            feeDeducted: feeDeducted,
                                            dateStr: dateCtrl.text.trim(),
                                            notes: noteCtrl.text.trim(),
                                            balanceBefore: curBal,
                                            balanceAfter: afterBal,
                                          );
                                          await PdfInvoiceService.printPdf(bytes, 'supplier_voucher_$supId');
                                        },
                                      ),
                                      OutlinedButton.icon(
                                        icon: const Icon(Icons.picture_as_pdf_outlined),
                                        label: const Text('حفظ PDF'),
                                        onPressed: () async {
                                          final bytes = await PdfInvoiceService.buildVoucherPdf(
                                            title: vTitle,
                                            partyLabel: 'المورد',
                                            partyName: supName,
                                            partyPhone: supPhone,
                                            amount: finalAmt,
                                            currencyCode: currCodeById(currencyId),
                                            paymentMethod: paymentMethod,
                                            walletSummary: walSummary,
                                            transferFee: Fmt.toDouble(feeCtrl.text),
                                            feeDeducted: feeDeducted,
                                            dateStr: dateCtrl.text.trim(),
                                            notes: noteCtrl.text.trim(),
                                            balanceBefore: curBal,
                                            balanceAfter: afterBal,
                                          );
                                          await PdfInvoiceService.savePdfToDevice(bytes, 'supplier_voucher_$supId');
                                          if (context.mounted) {
                                            QuickToast.show(context, 'تم حفظ السند كملف PDF في الملفات');
                                          }
                                        },
                                      ),
                                      ElevatedButton(onPressed: () => Navigator.pop(dCtx), child: const Text('تم')),
                                    ],
                                  ),
                                );
                                _loadData();
                              } catch (e) {
                                setSheetState(() => saving = false);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('فشل حفظ السند: $e'), backgroundColor: AppTheme.danger),
                                );
                              }
                            },
                      icon: const Icon(Icons.save_outlined),
                      label: Text(saving ? 'جاري الحفظ...' : (type == 'payment' ? 'حفظ سند الصرف' : 'حفظ سند القبض')),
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

  Future<void> _openSupplierDetails(Map<String, dynamic> supplier) async {
    final id = Fmt.toInt(supplier['id']);
    final phone = (supplier['phone'] ?? '').toString();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (_) => _SupplierDetailSheet(
        supplier: supplier,
        onEdit: () {
          Navigator.pop(context);
          _openAddEditSupplier(existing: supplier);
        },
        onChanged: _loadData,
        onPay: () {
          Navigator.pop(context);
          _openPaymentSheet(supplier);
        },
        onCall: () async {
          final c = Fmt.normalizePhone(phone);
          if (c.isNotEmpty) await launchUrl(Uri.parse('tel:$c'));
        },
        onWhatsApp: () async {
          var c = Fmt.normalizePhone(phone);
          if (c.length == 9 && c.startsWith('7')) c = '967$c';
          if (c.isNotEmpty) await launchUrl(Uri.parse('https://wa.me/$c'), mode: LaunchMode.externalApplication);
        },
      ),
    );
  }

  List<Map<String, dynamic>> get _visibleSuppliers {
    final q = _searchCtrl.text.trim().toLowerCase();
    final list = _suppliers.where((s) {
      if (q.isEmpty) return true;
      final name = (s['name'] ?? '').toString().toLowerCase();
      final phone = (s['phone'] ?? '').toString().toLowerCase();
      final addr = (s['address'] ?? '').toString().toLowerCase();
      return name.contains(q) || phone.contains(q) || addr.contains(q);
    }).toList();

    int dateCmp(Map<String, dynamic> a, Map<String, dynamic> b) {
      final da = (a['created_at'] ?? '').toString();
      final db = (b['created_at'] ?? '').toString();
      if (da.isNotEmpty && db.isNotEmpty) return da.compareTo(db);
      return Fmt.toInt(a['id']).compareTo(Fmt.toInt(b['id']));
    }

    list.sort((a, b) {
      switch (_sortBy) {
        case 'debt_asc':
          return Fmt.toDouble(a['balance']).compareTo(Fmt.toDouble(b['balance']));
        case 'oldest':
          return dateCmp(a, b);
        case 'newest':
          return dateCmp(b, a);
        case 'name':
          return (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString());
        case 'debt_desc':
        default:
          return Fmt.toDouble(b['balance']).compareTo(Fmt.toDouble(a['balance']));
      }
    });
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visibleSuppliers;
    return Scaffold(
      appBar: AppBar(
        title: const Text('الموردون'),
        actions: [
          TextButton.icon(
            onPressed: _openQuickVoucherPicker,
            icon: const Icon(Icons.outbox, color: Colors.white, size: 18),
            label: const Text('سند صرف', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
          ),
          IconButton(icon: const Icon(Icons.refresh), onPressed: _loadData),
          const NotificationBellButton(),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.person_add),
        label: const Text('مورد جديد'),
        onPressed: () => _openAddEditSupplier(),
      ),
      body: Column(
        children: [
          if (_syncing) const LinearProgressIndicator(minHeight: 2),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            color: AppTheme.primary.withOpacity(0.08),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('عدد الموردين: ${visible.length}', style: const TextStyle(fontWeight: FontWeight.w700)),
                Text('إجمالي الديون: ${Fmt.money(_totalDebt)}',
                    style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.danger, fontSize: 15)),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _loadData(),
              decoration: InputDecoration(
                hintText: 'ابحث باسم المورد أو الهاتف...',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_searchCtrl.text.isNotEmpty)
                      IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() {});
                          _loadData();
                        },
                      ),
                    IconButton(icon: const Icon(Icons.send), onPressed: _loadData),
                  ],
                ),
              ),
            ),
          ),
          SizedBox(
            height: 38,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final f in [('all', 'الكل'), ('positive', 'لهم رصيد (دائن)'), ('negative', 'عليهم رصيد'), ('zero', 'متصفر')])
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: ChoiceChip(
                      label: Text(f.$2, style: const TextStyle(fontSize: 12)),
                      selected: _balanceFilter == f.$1,
                      onSelected: (_) {
                        setState(() => _balanceFilter = f.$1);
                        _loadData();
                      },
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: 36,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                const Padding(
                  padding: EdgeInsets.only(left: 6, top: 7),
                  child: Row(
                    children: [
                      Icon(Icons.sort, size: 16, color: Colors.grey),
                      SizedBox(width: 4),
                      Text('الفرز:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.grey)),
                    ],
                  ),
                ),
                for (final sOpt in [
                  ('debt_desc', 'الأكثر ديناً'),
                  ('oldest', 'الأقدم'),
                  ('newest', 'الأحدث'),
                  ('debt_asc', 'الأقل ديناً'),
                  ('name', 'الاسم'),
                ])
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: ChoiceChip(
                      label: Text(sOpt.$2, style: const TextStyle(fontSize: 11.5)),
                      selected: _sortBy == sOpt.$1,
                      onSelected: (_) => setState(() => _sortBy = sOpt.$1),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    onRefresh: _loadData,
                    child: visible.isEmpty
                        ? const Center(child: Text('لا يوجد موردون'))
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 84),
                            itemCount: visible.length,
                            itemBuilder: (_, i) {
                              final s = visible[i];
                              final bal = Fmt.toDouble(s['balance']);
                              final col = bal > 0 ? AppTheme.danger : (bal < 0 ? AppTheme.success : Colors.grey);
                              final pfx = (s['sku_prefix'] ?? '').toString().trim();
                              final sName = (s['name'] ?? '').toString().trim();
                              final avatarChar = pfx.isNotEmpty
                                  ? pfx.substring(0, 1)
                                  : (sName.isNotEmpty ? sName.substring(0, 1) : 'م');
                              return Card(
                                child: ListTile(
                                  onTap: () => _openSupplierDetails(s),
                                  leading: CircleAvatar(
                                    backgroundColor: AppTheme.primary.withOpacity(0.12),
                                    child: Text(avatarChar,
                                        style: const TextStyle(color: AppTheme.primary, fontWeight: FontWeight.w800)),
                                  ),
                                  title: Text((s['name'] ?? '').toString(), style: const TextStyle(fontWeight: FontWeight.w800)),
                                  subtitle: Text('${s['phone'] ?? 'بدون هاتف'}${(s['address'] ?? '').toString().isNotEmpty ? ' • ${s['address']}' : ''}'),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Column(
                                        mainAxisAlignment: MainAxisAlignment.center,
                                        crossAxisAlignment: CrossAxisAlignment.end,
                                        children: [
                                          Text(Fmt.money(bal), style: TextStyle(fontWeight: FontWeight.w900, fontSize: 14.5, color: col)),
                                          Text((s['currency_code'] ?? '').toString(), style: const TextStyle(fontSize: 10, color: Colors.grey)),
                                        ],
                                      ),
                                      const SizedBox(width: 4),
                                      IconButton(
                                        tooltip: 'سند صرف للمورد',
                                        icon: const Icon(Icons.payments_outlined, color: AppTheme.primary, size: 21),
                                        onPressed: () => _openPaymentSheet(s),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _SupplierDetailSheet extends StatefulWidget {
  final Map<String, dynamic> supplier;
  final VoidCallback onEdit;
  final VoidCallback onPay;
  final VoidCallback onCall;
  final VoidCallback onWhatsApp;
  final VoidCallback onChanged;

  const _SupplierDetailSheet({
    required this.supplier,
    required this.onEdit,
    required this.onPay,
    required this.onCall,
    required this.onWhatsApp,
    required this.onChanged,
  });

  @override
  State<_SupplierDetailSheet> createState() => _SupplierDetailSheetState();
}

class _SupplierDetailSheetState extends State<_SupplierDetailSheet> with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;
  final _stockSearchCtrl = TextEditingController();
  bool _loading = true;
  List<Map<String, dynamic>> _statement = [];
  Map<String, dynamic>? _statementSummary;
  List<Map<String, dynamic>> _invoices = [];
  List<Map<String, dynamic>> _stock = [];
  double _stockTotalValue = 0;
  double _stockTotalQty = 0;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 3, vsync: this);
    _load();
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    _stockSearchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final id = Fmt.toInt(widget.supplier['id']);
    final api = ApiClient.instance;
    try {
      final res = await Future.wait([
        api.get('/suppliers/statement', query: {'supplier_id': id, 'period': 'all', 'limit': 200}).catchError((_) => {}),
        api.get('/suppliers/purchase-invoices', query: {'supplier_id': id, 'period': 'all', 'limit': 200}).catchError((_) => []),
        api.get('/suppliers/remaining-stock', query: {'supplier_id': id}).catchError((_) => {}),
      ]);
      if (!mounted) return;
      final stRaw = res[0];
      Map<String, dynamic>? sumMap;
      if (stRaw is Map && stRaw['summary'] is Map) {
        sumMap = Map<String, dynamic>.from(stRaw['summary']);
      }
      final stockRaw = res[2];
      final parsedStock = ApiClient.extractList(stockRaw, ['stock', 'products', 'items', 'data', 'rows']);
      double stVal = 0;
      double stQty = 0;
      for (final p in parsedStock) {
        final q = Fmt.toDouble(p['quantity'] ?? p['stock_quantity']);
        final price = Fmt.toDouble(p['last_purchase_price'] ?? p['cost_price'] ?? p['cost']);
        final rv = Fmt.toDouble(p['remaining_value']);
        stQty += q;
        stVal += rv > 0 ? rv : (q * price);
      }
      if (stockRaw is Map && stockRaw['summary'] is Map) {
        final srvTotal = Fmt.toDouble(stockRaw['summary']['total_value']);
        if (srvTotal > 0) stVal = srvTotal;
      }
      setState(() {
        _statement = ApiClient.extractList(stRaw, ['statement', 'entries', 'transactions', 'rows', 'data']);
        _statementSummary = sumMap;
        _invoices = ApiClient.extractList(res[1], ['invoices', 'purchases', 'data', 'rows']);
        _stock = parsedStock;
        _stockTotalValue = stVal;
        _stockTotalQty = stQty;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<Uint8List> _buildPurchaseInvoicePdfBytes(Map<String, dynamic> purchase) async {
    final invNo = (purchase['invoice_number'] ?? purchase['id'] ?? '').toString();
    final rawItems = ApiClient.extractList(purchase['items'], ['items', 'data']);
    final mappedItems = rawItems.map((it) {
      final qty = Fmt.toDouble(it['quantity'] ?? it['qty'], 1);
      final unitPrice = Fmt.toDouble(it['purchase_price'] ?? it['cost_price'] ?? it['unit_price'] ?? it['price']);
      final disc = Fmt.toDouble(it['discount'] ?? it['discount_amount']);
      final lineTotal = Fmt.toDouble(it['total'] ?? it['subtotal'] ?? it['line_total']);
      return <String, dynamic>{
        'product_name': (it['product_name'] ?? it['name'] ?? 'صنف').toString(),
        'variant_label': (it['variant_label'] ?? it['variant_db_label'] ?? '').toString(),
        'quantity': qty,
        'unit_price': unitPrice,
        'discount': disc,
        'line_total': lineTotal > 0 ? lineTotal : ((unitPrice - disc).clamp(0.0, double.infinity) * qty),
      };
    }).toList();
    final total = Fmt.toDouble(purchase['total_amount'] ?? purchase['net_total']);
    final paid = Fmt.toDouble(purchase['paid_amount']);
    final disc = Fmt.toDouble(purchase['discount'] ?? purchase['discount_amount']);
    return PdfInvoiceService.buildInvoicePdf(
      title: 'فاتورة شراء',
      refNumber: invNo.startsWith('#') ? invNo : '#$invNo',
      date: Fmt.dateShort(purchase['invoice_date'] ?? purchase['created_at']),
      customerName: (purchase['supplier_name'] ?? widget.supplier['name'] ?? '').toString(),
      customerPhone: (widget.supplier['phone'] ?? '').toString(),
      customerAddress: (purchase['warehouse_name'] ?? '').toString(),
      paymentMethod: (purchase['payment_method'] ?? '').toString(),
      status: (purchase['status'] ?? '').toString(),
      items: mappedItems,
      subtotal: total + disc,
      discount: disc,
      total: total,
      paid: paid > 0 ? paid : null,
      notes: (purchase['notes'] ?? purchase['note'] ?? '').toString(),
      currency: (purchase['currency_code'] ?? 'ريال').toString(),
    );
  }

  Future<void> _exportPurchaseInvoice(Map<String, dynamic> invSummary, {bool savePdf = true, bool asImage = false}) async {
    final key = (invSummary['id'] ?? invSummary['invoice_number'] ?? '').toString();
    if (key.isEmpty) return;
    try {
      final res = await ApiClient.instance.get('/purchases/$key');
      final purchase = (res is Map && res['purchase'] is Map)
          ? Map<String, dynamic>.from(res['purchase'])
          : (res is Map ? Map<String, dynamic>.from(res) : invSummary);
      final bytes = await _buildPurchaseInvoicePdfBytes(purchase);
      final safeKey = (purchase['invoice_number'] ?? purchase['id'] ?? key).toString().replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_');
      if (asImage) {
        await PdfInvoiceService.saveAndShareAsImage(bytes, 'purchase_$safeKey');
        if (mounted) QuickToast.show(context, 'تم حفظ فاتورة الشراء كصورة في المعرض');
      } else if (savePdf) {
        await PdfInvoiceService.savePdfToDevice(bytes, 'purchase_$safeKey');
        if (mounted) QuickToast.show(context, 'تم حفظ فاتورة الشراء كملف PDF في الملفات');
      } else {
        await PdfInvoiceService.printPdf(bytes, 'purchase_$safeKey');
      }
    } catch (e) {
      if (mounted) QuickToast.show(context, 'فشل تحميل فاتورة الشراء: $e', isError: true);
    }
  }

  Future<void> _openPurchaseInvoiceDetail(Map<String, dynamic> invSummary) async {
    final key = (invSummary['id'] ?? invSummary['invoice_number'] ?? '').toString();
    if (key.isEmpty) return;
    Map<String, dynamic>? purchase;
    bool loadingInv = true;
    String? errMsg;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          if (loadingInv && purchase == null && errMsg == null) {
            ApiClient.instance.get('/purchases/$key').then((res) {
              if (!ctx.mounted) return;
              setSheetState(() {
                purchase = (res is Map && res['purchase'] is Map)
                    ? Map<String, dynamic>.from(res['purchase'])
                    : (res is Map ? Map<String, dynamic>.from(res) : Map<String, dynamic>.from(invSummary));
                loadingInv = false;
              });
            }).catchError((e) {
              if (!ctx.mounted) return;
              setSheetState(() {
                errMsg = e.toString();
                loadingInv = false;
              });
            });
          }

          final p = purchase ?? invSummary;
          final invNo = (p['invoice_number'] ?? p['id'] ?? '').toString();
          final items = ApiClient.extractList(p['items'], ['items', 'data']);
          final total = Fmt.toDouble(p['total_amount'] ?? p['net_total']);
          final paid = Fmt.toDouble(p['paid_amount']);
          final rem = (total - paid).clamp(0.0, double.infinity);

          return SizedBox(
            height: MediaQuery.of(ctx).size.height * 0.82,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.receipt_long, color: AppTheme.primary),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('فاتورة شراء #$invNo', style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w900)),
                                Text(
                                  '${p['supplier_name'] ?? widget.supplier['name'] ?? ''} • ${Fmt.dateShort(p['invoice_date'] ?? p['created_at'])}',
                                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                                ),
                              ],
                            ),
                          ),
                          IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF0F3B7A),
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 9),
                              ),
                              onPressed: loadingInv
                                  ? null
                                  : () async {
                                      final bytes = await _buildPurchaseInvoicePdfBytes(p);
                                      final safeKey = invNo.replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_');
                                      await PdfInvoiceService.savePdfToDevice(bytes, 'purchase_$safeKey');
                                      if (mounted) QuickToast.show(context, 'تم حفظ فاتورة الشراء كملف PDF في الملفات');
                                    },
                              icon: const Icon(Icons.picture_as_pdf_rounded, size: 17),
                              label: const Text('حفظ PDF', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFFE07414),
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 9),
                              ),
                              onPressed: loadingInv
                                  ? null
                                  : () async {
                                      final bytes = await _buildPurchaseInvoicePdfBytes(p);
                                      final safeKey = invNo.replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_');
                                      await PdfInvoiceService.saveAndShareAsImage(bytes, 'purchase_$safeKey');
                                      if (mounted) QuickToast.show(context, 'تم حفظ فاتورة الشراء كصورة في المعرض');
                                    },
                              icon: const Icon(Icons.image_outlined, size: 17),
                              label: const Text('حفظ كصورة', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                            ),
                          ),
                          const SizedBox(width: 6),
                          OutlinedButton(
                            style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9)),
                            onPressed: loadingInv
                                ? null
                                : () async {
                                    final bytes = await _buildPurchaseInvoicePdfBytes(p);
                                    await PdfInvoiceService.printPdf(bytes, 'purchase_$invNo');
                                  },
                            child: const Icon(Icons.print_outlined, size: 18),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                Container(
                  margin: const EdgeInsets.symmetric(horizontal: 14),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: AppTheme.primary.withOpacity(0.06),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      Column(
                        children: [
                          const Text('الإجمالي', style: TextStyle(fontSize: 11, color: Colors.grey)),
                          Text(Fmt.money(total), style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.primary)),
                        ],
                      ),
                      Column(
                        children: [
                          const Text('المدفوع', style: TextStyle(fontSize: 11, color: Colors.grey)),
                          Text(Fmt.money(paid), style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.success)),
                        ],
                      ),
                      Column(
                        children: [
                          const Text('المتبقي', style: TextStyle(fontSize: 11, color: Colors.grey)),
                          Text(Fmt.money(rem), style: TextStyle(fontWeight: FontWeight.w900, color: rem > 0 ? AppTheme.danger : AppTheme.success)),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: loadingInv
                      ? const Center(child: CircularProgressIndicator())
                      : errMsg != null
                          ? Center(child: Padding(padding: const EdgeInsets.all(16), child: Text('تعذر تحميل تفاصيل الفاتورة: $errMsg')))
                          : items.isEmpty
                              ? const Center(child: Text('لا توجد أصناف مسجلة في هذه الفاتورة'))
                              : ListView.separated(
                                  padding: const EdgeInsets.fromLTRB(14, 4, 14, 18),
                                  itemCount: items.length,
                                  separatorBuilder: (_, __) => const Divider(height: 1),
                                  itemBuilder: (_, idx) {
                                    final it = items[idx];
                                    final qty = Fmt.toDouble(it['quantity'] ?? it['qty'], 1);
                                    final unitP = Fmt.toDouble(it['purchase_price'] ?? it['cost_price'] ?? it['unit_price'] ?? it['price']);
                                    final lineT = Fmt.toDouble(it['total'] ?? it['subtotal'] ?? it['line_total']);
                                    final retQty = Fmt.toDouble(it['returned_quantity']);
                                    return ListTile(
                                      dense: true,
                                      contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                                      leading: CircleAvatar(
                                        radius: 13,
                                        backgroundColor: AppTheme.primary.withOpacity(0.1),
                                        child: Text('${idx + 1}', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: AppTheme.primary)),
                                      ),
                                      title: Text(
                                        (it['product_name'] ?? it['name'] ?? 'صنف').toString(),
                                        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                                      ),
                                      subtitle: Text(
                                        'الكمية: ${Fmt.qty(qty)} × ${Fmt.money(unitP)}${retQty > 0 ? ' • مرتجع: ${Fmt.qty(retQty)}' : ''}',
                                        style: const TextStyle(fontSize: 11.5),
                                      ),
                                      trailing: Text(
                                        Fmt.money(lineT > 0 ? lineT : qty * unitP),
                                        style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13, color: AppTheme.primary),
                                      ),
                                    );
                                  },
                                ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _cancelSupplierPayment(int paymentId, String label, double amount) async {
    final reasonCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إلغاء سند المورد'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('هل تريد إلغاء "$label" بمبلغ ${Fmt.money(amount)} وعكس أثره المحاسبي على رصيد المورد والصندوق/المحفظة؟'),
            const SizedBox(height: 10),
            TextField(
              controller: reasonCtrl,
              decoration: const InputDecoration(labelText: 'سبب الإلغاء (اختياري)'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('تراجع')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('تأكيد إلغاء السند'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final reason = reasonCtrl.text.trim().isNotEmpty ? reasonCtrl.text.trim() : 'إلغاء سند من التطبيق';
      await ApiClient.instance.post('/suppliers/payments/$paymentId/cancel', {'reason': reason});
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم إلغاء السند وعكس الأثر المحاسبي بنجاح'), backgroundColor: AppTheme.success),
      );
      widget.onChanged();
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('فشل إلغاء السند: $e'), backgroundColor: AppTheme.danger),
      );
    }
  }

  Future<void> _exportPdf({bool savePdf = false, bool asImage = false}) async {
    if (_loading || _statement.isEmpty) {
      await _load();
    }
    final bytes = await PdfInvoiceService.buildSupplierStatementPdf(
      supplierName: (widget.supplier['name'] ?? '').toString(),
      supplierPhone: (widget.supplier['phone'] ?? '').toString(),
      currentBalance: Fmt.toDouble(widget.supplier['balance']),
      rows: _statement,
      summary: _statementSummary,
    );
    if (asImage) {
      await PdfInvoiceService.saveAndShareAsImage(bytes, 'supplier_${widget.supplier['id']}_statement');
      if (mounted) QuickToast.show(context, 'تم حفظ كشف الحساب كصورة في المعرض');
    } else if (savePdf) {
      await PdfInvoiceService.savePdfToDevice(bytes, 'supplier_${widget.supplier['id']}_statement');
      if (mounted) QuickToast.show(context, 'تم حفظ كشف الحساب كملف PDF في الملفات');
    } else {
      await PdfInvoiceService.printPdf(bytes, 'كشف حساب ${widget.supplier['name']}');
    }
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.82,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text((widget.supplier['name'] ?? '').toString(),
                              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
                          Text('الرصيد: ${Fmt.money(widget.supplier['balance'])}',
                              style: const TextStyle(color: AppTheme.primary, fontWeight: FontWeight.w800)),
                        ],
                      ),
                    ),
                    IconButton(tooltip: 'اتصال', icon: const Icon(Icons.call, color: AppTheme.primary), onPressed: widget.onCall),
                    IconButton(tooltip: 'واتساب', icon: const Icon(Icons.chat, color: AppTheme.success), onPressed: widget.onWhatsApp),
                    IconButton(tooltip: 'تعديل', icon: const Icon(Icons.edit_outlined), onPressed: widget.onEdit),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: widget.onPay,
                        icon: const Icon(Icons.payments, size: 18),
                        label: const Text('سداد / سلفة'),
                      ),
                    ),
                    const SizedBox(width: 6),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10)),
                      onPressed: () => _exportPdf(savePdf: true),
                      icon: const Icon(Icons.picture_as_pdf, size: 17),
                      label: const Text('حفظ PDF', style: TextStyle(fontSize: 12)),
                    ),
                    const SizedBox(width: 6),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10)),
                      onPressed: () => _exportPdf(asImage: true),
                      icon: const Icon(Icons.image_outlined, size: 17),
                      label: const Text('صورة', style: TextStyle(fontSize: 12)),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      tooltip: 'طباعة كشف الحساب',
                      icon: const Icon(Icons.print_outlined, size: 20),
                      onPressed: () => _exportPdf(),
                    ),
                  ],
                ),
              ],
            ),
          ),
          TabBar(
            controller: _tabCtrl,
            tabs: const [
              Tab(text: 'كشف الحساب'),
              Tab(text: 'فواتير الشراء'),
              Tab(text: 'المخزون المتبقي'),
            ],
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : TabBarView(
                    controller: _tabCtrl,
                    children: [
                      _statement.isEmpty
                          ? const Center(child: Text('لا توجد حركات في كشف الحساب'))
                          : ListView.builder(
                              padding: const EdgeInsets.all(12),
                              itemCount: _statement.length,
                              itemBuilder: (_, i) {
                                final r = _statement[i];
                                final rowId = Fmt.toInt(r['id']);
                                final rowType = (r['type'] ?? '').toString().toLowerCase().trim();
                                final amt = Fmt.toDouble(r['amount']);
                                double credit = Fmt.toDouble(r['credit']);
                                double debit = Fmt.toDouble(r['debit']);
                                if (credit == 0 && debit == 0 && amt > 0) {
                                  if (rowType == 'purchase' || rowType == 'receipt') {
                                    credit = amt;
                                  } else {
                                    debit = amt;
                                  }
                                }
                                final isVoucher = rowId > 0 && (rowType == 'payment' || rowType == 'receipt' || rowType == 'supplier_payment');
                                final inv = (r['invoice_number'] ?? '').toString().trim();
                                final note = (r['note'] ?? r['description'] ?? '').toString().trim();
                                final wallet = (r['wallet_name'] ?? '').toString().trim();
                                final pm = (r['payment_method'] ?? '').toString().trim();
                                String label;
                                if (rowType == 'purchase') {
                                  label = inv.isNotEmpty ? 'فاتورة شراء #$inv' : 'فاتورة شراء آجل';
                                } else if (rowType == 'payment' || rowType == 'supplier_payment') {
                                  label = 'سند صرف${wallet.isNotEmpty ? " ($wallet)" : (pm == "cash" ? " (نقداً)" : "")}';
                                } else if (rowType == 'receipt') {
                                  label = 'سند قبض / استرداد${wallet.isNotEmpty ? " ($wallet)" : ""}';
                                } else if (rowType == 'return') {
                                  label = 'مرتجع مشتريات';
                                } else {
                                  label = rowType.isNotEmpty ? rowType : 'حركة حساب';
                                }
                                final running = Fmt.toDouble(r['balance_after'] ?? r['balance'] ?? r['running_balance']);
                                return Card(
                                  child: ListTile(
                                    dense: true,
                                    title: Text(label, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                                    subtitle: Text(
                                      '${Fmt.dateShort(r['created_at'] ?? r['date'])}${note.isNotEmpty ? " • $note" : ""}',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Column(
                                          mainAxisAlignment: MainAxisAlignment.center,
                                          crossAxisAlignment: CrossAxisAlignment.end,
                                          children: [
                                            if (credit > 0)
                                              Text('+${Fmt.money(credit)}',
                                                  style: const TextStyle(color: AppTheme.danger, fontWeight: FontWeight.w800)),
                                            if (debit > 0)
                                              Text('-${Fmt.money(debit)}',
                                                  style: const TextStyle(color: AppTheme.success, fontWeight: FontWeight.w800)),
                                            Text('الرصيد: ${Fmt.money(running)}', style: const TextStyle(fontSize: 11)),
                                          ],
                                        ),
                                        if (isVoucher) ...[
                                          IconButton(
                                            tooltip: 'طباعة السند',
                                            visualDensity: VisualDensity.compact,
                                            icon: const Icon(Icons.print_outlined, size: 18, color: AppTheme.primary),
                                            onPressed: () async {
                                              final bytes = await PdfInvoiceService.buildVoucherPdf(
                                                title: rowType == 'receipt' ? 'سند قبض / استرداد من مورد' : 'سند صرف لمورد',
                                                partyLabel: 'المورد',
                                                partyName: (widget.supplier['name'] ?? '').toString(),
                                                partyPhone: (widget.supplier['phone'] ?? '').toString(),
                                                amount: amt > 0 ? amt : (debit > 0 ? debit : credit),
                                                currencyCode: (r['currency_code'] ?? '').toString(),
                                                paymentMethod: pm.isNotEmpty ? pm : 'cash',
                                                walletSummary: wallet,
                                                dateStr: Fmt.dateShort(r['created_at'] ?? r['date']),
                                                notes: note,
                                                balanceAfter: running,
                                              );
                                              await PdfInvoiceService.printPdf(bytes, 'supplier_voucher_$rowId');
                                            },
                                          ),
                                          IconButton(
                                            tooltip: 'إلغاء السند',
                                            visualDensity: VisualDensity.compact,
                                            icon: const Icon(Icons.cancel_outlined, size: 18, color: AppTheme.danger),
                                            onPressed: () => _cancelSupplierPayment(
                                              rowId,
                                              label,
                                              amt > 0 ? amt : (debit > 0 ? debit : credit),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                      _invoices.isEmpty
                          ? const Center(child: Text('لا توجد فواتير شراء'))
                          : Column(
                              children: [
                                Container(
                                  margin: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                  decoration: BoxDecoration(
                                    color: AppTheme.primary.withOpacity(0.07),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text('عدد الفواتير: ${_invoices.length}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5)),
                                      Text(
                                        'الإجمالي: ${Fmt.money(_invoices.fold<double>(0, (s, inv) => s + Fmt.toDouble(inv['total_amount'] ?? inv['net_total'])))}',
                                        style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13, color: AppTheme.primary),
                                      ),
                                    ],
                                  ),
                                ),
                                Expanded(
                                  child: ListView.builder(
                                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                                    itemCount: _invoices.length,
                                    itemBuilder: (_, i) {
                                      final inv = _invoices[i];
                                      final totalAmt = Fmt.toDouble(inv['total_amount'] ?? inv['net_total']);
                                      final paidAmt = Fmt.toDouble(inv['paid_amount']);
                                      final remAmt = (totalAmt - paidAmt).clamp(0.0, double.infinity);
                                      return Card(
                                        child: ListTile(
                                          dense: true,
                                          onTap: () => _openPurchaseInvoiceDetail(inv),
                                          title: Text('فاتورة شراء #${inv['invoice_number'] ?? inv['id']}',
                                              style: const TextStyle(fontWeight: FontWeight.w800)),
                                          subtitle: Text(
                                            '${inv['payment_method'] ?? ''} • ${Fmt.dateShort(inv['invoice_date'] ?? inv['created_at'])}${remAmt > 0 ? ' • متبقي: ${Fmt.money(remAmt)}' : ''}',
                                            style: const TextStyle(fontSize: 11.5),
                                          ),
                                          trailing: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(Fmt.money(totalAmt),
                                                  style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.primary)),
                                              IconButton(
                                                tooltip: 'حفظ PDF',
                                                visualDensity: VisualDensity.compact,
                                                icon: const Icon(Icons.picture_as_pdf_outlined, size: 19, color: Color(0xFF0F3B7A)),
                                                onPressed: () => _exportPurchaseInvoice(inv, savePdf: true),
                                              ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                              ],
                            ),
                      _stock.isEmpty
                          ? const Center(child: Text('لا توجد أصناف متبقية لهذا المورد'))
                          : Builder(
                              builder: (_) {
                                final q = _stockSearchCtrl.text.trim().toLowerCase();
                                final filteredStock = q.isEmpty
                                    ? _stock
                                    : _stock.where((p) {
                                        final n = (p['product_name'] ?? p['name'] ?? '').toString().toLowerCase();
                                        final sku = (p['supplier_sku'] ?? '').toString().toLowerCase();
                                        return n.contains(q) || sku.contains(q);
                                      }).toList();
                                return Column(
                                  children: [
                                    Container(
                                      margin: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                      decoration: BoxDecoration(
                                        color: AppTheme.success.withOpacity(0.08),
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(color: AppTheme.success.withOpacity(0.25)),
                                      ),
                                      child: Row(
                                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                        children: [
                                          Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text('الأصناف المتبقية: ${_stock.length} صنف',
                                                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5)),
                                              Text('إجمالي الكميات: ${Fmt.qty(_stockTotalQty)} قطعة',
                                                  style: const TextStyle(fontSize: 11.5, color: Colors.grey)),
                                            ],
                                          ),
                                          Column(
                                            crossAxisAlignment: CrossAxisAlignment.end,
                                            children: [
                                              const Text('إجمالي قيمة المخزون', style: TextStyle(fontSize: 11, color: Colors.grey)),
                                              Text(
                                                Fmt.money(_stockTotalValue),
                                                style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15, color: AppTheme.success),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (_stock.length > 6)
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                                        child: TextField(
                                          controller: _stockSearchCtrl,
                                          onChanged: (_) => setState(() {}),
                                          decoration: const InputDecoration(
                                            hintText: 'ابحث في المخزون المتبقي للمورد...',
                                            prefixIcon: Icon(Icons.search, size: 18),
                                            isDense: true,
                                          ),
                                        ),
                                      ),
                                    Expanded(
                                      child: ListView.builder(
                                        padding: const EdgeInsets.fromLTRB(12, 2, 12, 16),
                                        itemCount: filteredStock.length,
                                        itemBuilder: (_, i) {
                                          final p = filteredStock[i];
                                          final pName = (p['product_name'] ?? p['name'] ?? 'صنف').toString();
                                          final sku = (p['supplier_sku'] ?? '').toString().trim();
                                          final qty = Fmt.toDouble(p['quantity'] ?? p['stock_quantity']);
                                          final price = Fmt.toDouble(p['last_purchase_price'] ?? p['cost_price'] ?? p['cost']);
                                          final remVal = Fmt.toDouble(p['remaining_value']);
                                          final valShow = remVal > 0 ? remVal : (qty * price);
                                          return Card(
                                            child: ListTile(
                                              dense: true,
                                              title: Text(pName, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                                              subtitle: Text(
                                                '${sku.isNotEmpty ? 'كود: $sku • ' : ''}سعر الشراء: ${Fmt.money(price)} • القيمة: ${Fmt.money(valShow)}',
                                                style: const TextStyle(fontSize: 11.5),
                                              ),
                                              trailing: Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                                decoration: BoxDecoration(
                                                  color: AppTheme.success.withOpacity(0.12),
                                                  borderRadius: BorderRadius.circular(10),
                                                ),
                                                child: Text(
                                                  'المتبقي: ${Fmt.qty(qty)}',
                                                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12, color: AppTheme.success),
                                                ),
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                  ],
                                );
                              },
                            ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

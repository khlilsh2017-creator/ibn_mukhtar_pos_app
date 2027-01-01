import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../core/pdf_invoice_service.dart';
import '../widgets/notifications_sheet.dart';
import '../widgets/server_route_switcher.dart';

class DriversScreen extends StatefulWidget {
  const DriversScreen({super.key});

  @override
  State<DriversScreen> createState() => _DriversScreenState();
}

class _DriversScreenState extends State<DriversScreen> {
  final _searchCtrl = TextEditingController();
  bool _loading = true;
  bool _syncing = false;
  String _sortBy = 'balance_desc'; // balance_desc | unreceived_desc | name

  List<Map<String, dynamic>> _drivers = [];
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
    if (_drivers.isEmpty) {
      final cached = await api.loadCache('drivers_summary');
      final list = ApiClient.extractList(cached, ['drivers', 'data', 'items']);
      if (list.isNotEmpty && mounted) {
        setState(() {
          _drivers = list;
          _loading = false;
          _syncing = true;
        });
      }
    }
    if (mounted) {
      setState(() {
        if (_drivers.isEmpty) _loading = true;
        _syncing = true;
      });
    }
    try {
      final res = await Future.wait([
        api.get('/drivers/summary'),
        if (_wallets.isEmpty) api.get('/wallets').catchError((_) => []) else Future.value(_wallets),
        if (_currencies.isEmpty) api.get('/currencies').catchError((_) => []) else Future.value(_currencies),
      ]);
      final list = ApiClient.extractList(res[0], ['drivers', 'data', 'items']);
      final walls = _wallets.isEmpty ? ApiClient.extractList(res[1]) : _wallets;
      final currs = _currencies.isEmpty ? ApiClient.extractList(res[2]) : _currencies;
      if (list.isNotEmpty) api.saveCache('drivers_summary', list);

      if (!mounted) return;
      setState(() {
        _drivers = list;
        _wallets = walls;
        _currencies = currs;
        _loading = false;
        _syncing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _syncing = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('فشل تحميل المناديب: $e')));
    }
  }

  List<Map<String, dynamic>> get _visibleDrivers {
    final q = _searchCtrl.text.trim().toLowerCase();
    final list = _drivers.where((d) {
      if (q.isEmpty) return true;
      final name = (d['name'] ?? '').toString().toLowerCase();
      final phone = (d['phone'] ?? '').toString().toLowerCase();
      return name.contains(q) || phone.contains(q);
    }).toList();

    list.sort((a, b) {
      if (_sortBy == 'unreceived_desc') {
        return Fmt.toInt(b['unreceived_order_count']).compareTo(Fmt.toInt(a['unreceived_order_count']));
      }
      if (_sortBy == 'name') {
        return (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString());
      }
      return Fmt.toDouble(b['balance']).compareTo(Fmt.toDouble(a['balance']));
    });
    return list;
  }

  Future<void> _call(String phone) async {
    if (phone.isEmpty) return;
    await launchUrl(Uri.parse('tel:$phone'));
  }

  Future<void> _whatsapp(String phone) async {
    final clean = Fmt.normalizePhone(phone);
    if (clean.isEmpty) return;
    final full = clean.startsWith('967') ? clean : '967$clean';
    await launchUrl(Uri.parse('https://wa.me/$full'), mode: LaunchMode.externalApplication);
  }

  void _openAddEditDriver({Map<String, dynamic>? existing}) {
    final nameCtrl = TextEditingController(text: (existing?['name'] ?? '').toString());
    final phoneCtrl = TextEditingController(text: (existing?['phone'] ?? '').toString());
    bool saving = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(existing == null ? 'إضافة مندوب جديد' : 'تعديل بيانات المندوب',
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
              const SizedBox(height: 12),
              TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'اسم المندوب *')),
              const SizedBox(height: 10),
              TextField(controller: phoneCtrl, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'رقم الهاتف')),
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
                            };
                            if (existing == null) {
                              await ApiClient.instance.post('/drivers', body);
                            } else {
                              await ApiClient.instance.put('/drivers/${existing['id']}', body);
                            }
                            if (!ctx.mounted) return;
                            Navigator.pop(ctx);
                            _loadData();
                          } catch (e) {
                            setSheetState(() => saving = false);
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'), backgroundColor: AppTheme.danger));
                          }
                        },
                  icon: const Icon(Icons.save_outlined),
                  label: Text(saving ? 'جاري الحفظ...' : 'حفظ'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openSettlementSheet(Map<String, dynamic> driver) {
    final driverId = Fmt.toInt(driver['id']);
    final driverName = (driver['name'] ?? '').toString();
    final driverPhone = (driver['phone'] ?? '').toString();
    final currentBal = Fmt.toDouble(driver['balance']);

    final amountCtrl = TextEditingController(text: currentBal > 0 ? currentBal.toStringAsFixed(0) : '');
    final cashCtrl = TextEditingController();
    final walletCtrl = TextEditingController();
    final wallet2Ctrl = TextEditingController();
    final notesCtrl = TextEditingController();

    String paymentMethod = 'cash'; // cash | wallet | mixed
    int? walletId = _wallets.isNotEmpty ? Fmt.toInt(_wallets.first['id']) : null;
    int? wallet2Id;

    int? baseCurrId;
    for (final c in _currencies) {
      if (Fmt.toInt(c['is_base']) == 1 || Fmt.toDouble(c['rate_to_base']) == 1.0) {
        baseCurrId = Fmt.toInt(c['id']);
        break;
      }
    }
    baseCurrId ??= _currencies.isNotEmpty ? Fmt.toInt(_currencies.first['id']) : null;
    int? currencyId = baseCurrId;
    int? cashCurrencyId = baseCurrId;
    int? walletCurrencyId = baseCurrId;
    int? wallet2CurrencyId = baseCurrId;
    bool saving = false;

    String walletNameById(int? id) {
      if (id == null) return '';
      final m = _wallets.where((w) => Fmt.toInt(w['id']) == id);
      return m.isNotEmpty ? (m.first['name'] ?? '').toString() : '';
    }

    String currCodeById(int? id) {
      if (id == null) return '';
      final m = _currencies.where((c) => Fmt.toInt(c['id']) == id);
      return m.isNotEmpty ? (m.first['code'] ?? m.first['name'] ?? '').toString() : '';
    }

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
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text('تسوية حساب المندوب: $driverName',
                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
                      ),
                      if (currentBal != 0)
                        TextButton(
                          onPressed: () => setSheetState(() {
                            amountCtrl.text = currentBal.abs().toStringAsFixed(0);
                          }),
                          child: const Text('تعبئة كامل الرصيد'),
                        ),
                    ],
                  ),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: (currentBal > 0 ? AppTheme.danger : AppTheme.success).withOpacity(0.08),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      'الرصيد المستحق على المندوب: ${Fmt.money(currentBal)}',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        color: currentBal > 0 ? AppTheme.danger : AppTheme.success,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: amountCtrl,
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                          decoration: const InputDecoration(
                            labelText: 'مبلغ التسوية *',
                            helperText: 'موجب = تحصيل من المندوب | سالب = صرف للمندوب',
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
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
                            cashCurrencyId = v;
                            walletCurrencyId = v;
                            wallet2CurrencyId = v;
                          }),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: paymentMethod,
                    decoration: const InputDecoration(labelText: 'طريقة الاستلام / التسوية'),
                    items: const [
                      DropdownMenuItem(value: 'cash', child: Text('نقداً (الصندوق)')),
                      DropdownMenuItem(value: 'wallet', child: Text('محفظة إلكترونية')),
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
                          .map((w) => DropdownMenuItem<int?>(
                                value: Fmt.toInt(w['id']),
                                child: Text((w['name'] ?? '').toString()),
                              ))
                          .toList(),
                      onChanged: (v) => setSheetState(() => walletId = v),
                    ),
                  ],
                  if (paymentMethod == 'mixed') ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: TextField(
                            controller: cashCtrl,
                            textDirection: TextDirection.ltr,
                            textAlign: TextAlign.right,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'مبلغ الصندوق (نقد)'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: DropdownButtonFormField<int?>(
                            value: cashCurrencyId,
                            decoration: const InputDecoration(labelText: 'عملة النقد'),
                            items: _currencies
                                .map((c) => DropdownMenuItem<int?>(
                                      value: Fmt.toInt(c['id']),
                                      child: Text((c['code'] ?? c['name'] ?? '').toString()),
                                    ))
                                .toList(),
                            onChanged: (v) => setSheetState(() => cashCurrencyId = v),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: DropdownButtonFormField<int?>(
                            value: walletId,
                            decoration: const InputDecoration(labelText: 'المحفظة الأولى'),
                            items: _wallets
                                .map((w) => DropdownMenuItem<int?>(
                                      value: Fmt.toInt(w['id']),
                                      child: Text((w['name'] ?? '').toString()),
                                    ))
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
                            decoration: const InputDecoration(labelText: 'المبلغ'),
                          ),
                        ),
                      ],
                    ),
                    if (_wallets.length > 1) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            flex: 2,
                            child: DropdownButtonFormField<int?>(
                              value: wallet2Id,
                              decoration: const InputDecoration(labelText: 'المحفظة الثانية (اختياري)'),
                              items: [
                                const DropdownMenuItem<int?>(value: null, child: Text('بدون')),
                                ..._wallets.map((w) => DropdownMenuItem<int?>(
                                      value: Fmt.toInt(w['id']),
                                      child: Text((w['name'] ?? '').toString()),
                                    )),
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
                              decoration: const InputDecoration(labelText: 'المبلغ'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                  const SizedBox(height: 10),
                  TextField(controller: notesCtrl, maxLines: 2, decoration: const InputDecoration(labelText: 'ملاحظات التسوية')),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(backgroundColor: AppTheme.success),
                      onPressed: saving
                          ? null
                          : () async {
                              final cashAmt = Fmt.toDouble(cashCtrl.text);
                              final walAmt = Fmt.toDouble(walletCtrl.text);
                              final wal2Amt = Fmt.toDouble(wallet2Ctrl.text);
                              final amt = paymentMethod == 'mixed' && Fmt.toDouble(amountCtrl.text) == 0
                                  ? (cashAmt + walAmt + wal2Amt)
                                  : Fmt.toDouble(amountCtrl.text);
                              if (amt == 0) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('أدخل مبلغ التسوية')),
                                );
                                return;
                              }
                              setSheetState(() => saving = true);
                              try {
                                final body = <String, dynamic>{
                                  'driver_id': driverId,
                                  'amount': amt,
                                  'payment_method': paymentMethod,
                                  'notes': notesCtrl.text.trim(),
                                  if (currencyId != null) 'currency_id': currencyId,
                                  if (paymentMethod == 'wallet' || paymentMethod == 'mixed') 'wallet_id': walletId,
                                  if (paymentMethod == 'mixed') ...{
                                    'cash_amount': cashAmt,
                                    'wallet_amount': walAmt,
                                    if (wallet2Id != null && wal2Amt > 0) 'wallet2_id': wallet2Id,
                                    if (wallet2Id != null && wal2Amt > 0) 'wallet2_amount': wal2Amt,
                                    if (cashCurrencyId != null) 'cash_currency_id': cashCurrencyId,
                                    if (walletCurrencyId != null) 'wallet_currency_id': walletCurrencyId,
                                    if (wallet2CurrencyId != null) 'wallet2_currency_id': wallet2CurrencyId,
                                  },
                                };
                                await ApiClient.instance.post('/drivers/payment', body);
                                if (!ctx.mounted) return;
                                Navigator.pop(ctx);
                                final walSummary = paymentMethod == 'wallet'
                                    ? walletNameById(walletId)
                                    : (paymentMethod == 'mixed'
                                        ? 'نقد: ${Fmt.money(cashAmt)} | ${walletNameById(walletId)}: ${Fmt.money(walAmt)}${wal2Amt > 0 ? " | ${walletNameById(wallet2Id)}: ${Fmt.money(wal2Amt)}" : ""}'
                                        : 'الصندوق الرئيسي');
                                await showDialog(
                                  context: context,
                                  builder: (dCtx) => AlertDialog(
                                    title: const Row(
                                      children: [
                                        Icon(Icons.check_circle, color: AppTheme.success),
                                        SizedBox(width: 8),
                                        Text('تمت تسوية المندوب بنجاح'),
                                      ],
                                    ),
                                    content: Text('المبلغ: ${Fmt.money(amt)} ${currCodeById(currencyId)}'),
                                    actions: [
                                      OutlinedButton.icon(
                                        icon: const Icon(Icons.print),
                                        label: const Text('طباعة'),
                                        onPressed: () async {
                                          final bytes = await PdfInvoiceService.buildVoucherPdf(
                                            title: 'سند تسوية حساب مندوب',
                                            partyLabel: 'المندوب',
                                            partyName: driverName,
                                            partyPhone: driverPhone,
                                            amount: amt,
                                            currencyCode: currCodeById(currencyId),
                                            paymentMethod: paymentMethod,
                                            walletSummary: walSummary,
                                            dateStr: Fmt.todayIso(),
                                            notes: notesCtrl.text.trim(),
                                            balanceBefore: currentBal,
                                            balanceAfter: currentBal - amt,
                                          );
                                          await PdfInvoiceService.printPdf(bytes, 'driver_settlement_$driverId');
                                        },
                                      ),
                                      OutlinedButton.icon(
                                        icon: const Icon(Icons.share),
                                        label: const Text('PDF'),
                                        onPressed: () async {
                                          final bytes = await PdfInvoiceService.buildVoucherPdf(
                                            title: 'سند تسوية حساب مندوب',
                                            partyLabel: 'المندوب',
                                            partyName: driverName,
                                            partyPhone: driverPhone,
                                            amount: amt,
                                            currencyCode: currCodeById(currencyId),
                                            paymentMethod: paymentMethod,
                                            walletSummary: walSummary,
                                            dateStr: Fmt.todayIso(),
                                            notes: notesCtrl.text.trim(),
                                            balanceBefore: currentBal,
                                            balanceAfter: currentBal - amt,
                                          );
                                          await PdfInvoiceService.sharePdf(bytes, 'driver_settlement_$driverId.pdf');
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
                                  SnackBar(content: Text('فشل التسوية: $e'), backgroundColor: AppTheme.danger),
                                );
                              }
                            },
                      icon: const Icon(Icons.check_circle_outline),
                      label: Text(saving ? 'جاري التسوية...' : 'تأكيد التسوية'),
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

  void _openDriverDetails(Map<String, dynamic> driver) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (_) => _DriverDetailSheet(
        driver: driver,
        onSettle: () {
          Navigator.pop(context);
          _openSettlementSheet(driver);
        },
        onChanged: _loadData,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visibleDrivers;
    double totalBalance = 0;
    int totalUnreceived = 0;
    for (final d in visible) {
      final b = Fmt.toDouble(d['balance']);
      if (b > 0) totalBalance += b;
      totalUnreceived += Fmt.toInt(d['unreceived_order_count']);
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('المناديب وتسوية الحسابات'),
        actions: [
          ServerRouteChipButton(compact: true, onServerChanged: _loadData),
          IconButton(icon: const Icon(Icons.refresh), onPressed: _loadData),
          const NotificationBellButton(),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.person_add),
        label: const Text('مندوب جديد'),
        onPressed: () => _openAddEditDriver(),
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
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('عدد المناديب: ${visible.length}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
                    if (totalUnreceived > 0)
                      Text('طلبات غير مستلمة: $totalUnreceived',
                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 11.5, color: AppTheme.warning)),
                  ],
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    const Text('إجمالي عهدة المناديب', style: TextStyle(fontSize: 11, color: Colors.grey)),
                    Text(Fmt.money(totalBalance),
                        style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.danger, fontSize: 16)),
                  ],
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: 'ابحث باسم المندوب أو الهاتف...',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _searchCtrl.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() {});
                        },
                      )
                    : null,
              ),
            ),
          ),
          SizedBox(
            height: 36,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final opt in [
                  ('balance_desc', 'الأعلى رصيداً'),
                  ('unreceived_desc', 'الأكثر طلبات غير مستلمة'),
                  ('name', 'الاسم'),
                ])
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: ChoiceChip(
                      label: Text(opt.$2, style: const TextStyle(fontSize: 11.5)),
                      selected: _sortBy == opt.$1,
                      onSelected: (_) => setState(() => _sortBy = opt.$1),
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
                        ? const Center(child: Text('لا يوجد مناديب'))
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 84),
                            itemCount: visible.length,
                            itemBuilder: (_, i) {
                              final d = visible[i];
                              final bal = Fmt.toDouble(d['balance']);
                              final unrec = Fmt.toInt(d['unreceived_order_count']);
                              final failed = Fmt.toInt(d['failed_order_count']);
                              final phone = (d['phone'] ?? '').toString();
                              final col = bal > 0 ? AppTheme.danger : AppTheme.success;
                              return Card(
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(14),
                                  onTap: () => _openDriverDetails(d),
                                  child: Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            CircleAvatar(
                                              backgroundColor: AppTheme.primary.withOpacity(0.12),
                                              child: const Icon(Icons.delivery_dining, color: AppTheme.primary),
                                            ),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Text((d['name'] ?? '').toString(),
                                                      style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
                                                  Text(
                                                    'توصيلات: ${Fmt.toInt(d['total_deliveries'])} • محصّل: ${Fmt.money(d['total_collected'])}',
                                                    style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            Column(
                                              crossAxisAlignment: CrossAxisAlignment.end,
                                              children: [
                                                Text(Fmt.money(bal),
                                                    style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15.5, color: col)),
                                                Text(bal > 0 ? 'مستحق عليه' : 'مسوّى',
                                                    style: TextStyle(fontSize: 10, color: col)),
                                              ],
                                            ),
                                          ],
                                        ),
                                        if (unrec > 0 || failed > 0) ...[
                                          const SizedBox(height: 8),
                                          Wrap(
                                            spacing: 6,
                                            children: [
                                              if (unrec > 0)
                                                Chip(
                                                  visualDensity: VisualDensity.compact,
                                                  backgroundColor: AppTheme.warning.withOpacity(0.15),
                                                  label: Text('غير مستلمة: $unrec (${Fmt.money(d['unreceived_order_total'])})',
                                                      style: const TextStyle(fontSize: 11, color: AppTheme.warning, fontWeight: FontWeight.w700)),
                                                ),
                                              if (failed > 0)
                                                Chip(
                                                  visualDensity: VisualDensity.compact,
                                                  backgroundColor: AppTheme.danger.withOpacity(0.12),
                                                  label: Text('فاشلة: $failed',
                                                      style: const TextStyle(fontSize: 11, color: AppTheme.danger, fontWeight: FontWeight.w700)),
                                                ),
                                            ],
                                          ),
                                        ],
                                        const SizedBox(height: 8),
                                        Row(
                                          children: [
                                            Expanded(
                                              child: ElevatedButton.icon(
                                                style: ElevatedButton.styleFrom(
                                                  backgroundColor: AppTheme.success,
                                                  padding: const EdgeInsets.symmetric(vertical: 8),
                                                ),
                                                icon: const Icon(Icons.payments_outlined, size: 17),
                                                label: const Text('تسوية الحساب', style: TextStyle(fontSize: 12.5)),
                                                onPressed: () => _openSettlementSheet(d),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            OutlinedButton.icon(
                                              style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8)),
                                              icon: const Icon(Icons.inventory_2_outlined, size: 17),
                                              label: const Text('التفاصيل', style: TextStyle(fontSize: 12.5)),
                                              onPressed: () => _openDriverDetails(d),
                                            ),
                                            if (phone.isNotEmpty) ...[
                                              IconButton(
                                                icon: const Icon(Icons.call, size: 19, color: AppTheme.primary),
                                                onPressed: () => _call(phone),
                                              ),
                                              IconButton(
                                                icon: const Icon(Icons.chat, size: 19, color: AppTheme.success),
                                                onPressed: () => _whatsapp(phone),
                                              ),
                                            ],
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
    );
  }
}

class _DriverDetailSheet extends StatefulWidget {
  final Map<String, dynamic> driver;
  final VoidCallback onSettle;
  final VoidCallback onChanged;

  const _DriverDetailSheet({
    required this.driver,
    required this.onSettle,
    required this.onChanged,
  });

  @override
  State<_DriverDetailSheet> createState() => _DriverDetailSheetState();
}

class _DriverDetailSheetState extends State<_DriverDetailSheet> with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;
  bool _loading = true;
  bool _receiving = false;
  List<Map<String, dynamic>> _unreceived = [];
  List<Map<String, dynamic>> _transactions = [];
  final Set<int> _selectedOrderIds = {};

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 2, vsync: this);
    _load();
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final id = Fmt.toInt(widget.driver['id']);
    final api = ApiClient.instance;
    try {
      final res = await Future.wait([
        api.get('/drivers/unreceived-orders', query: {'driver_id': id}).catchError((_) => {}),
        api.get('/drivers/transactions', query: {'driver_id': id}).catchError((_) => {}),
      ]);
      if (!mounted) return;
      final unrec = ApiClient.extractList(res[0], ['orders', 'data', 'items']);
      final txs = ApiClient.extractList(res[1], ['transactions', 'data', 'items']);
      setState(() {
        _unreceived = unrec;
        _transactions = txs;
        _selectedOrderIds
          ..clear()
          ..addAll(unrec.map((o) => Fmt.toInt(o['id'])).where((x) => x > 0));
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _receiveSelectedOrders() async {
    if (_selectedOrderIds.isEmpty) return;
    setState(() => _receiving = true);
    try {
      await ApiClient.instance.post('/drivers/receive-orders', {
        'driver_id': Fmt.toInt(widget.driver['id']),
        'order_ids': _selectedOrderIds.toList(),
        'note': 'تم استلام الطلبات من التطبيق',
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('تم استلام ${_selectedOrderIds.length} طلب بنجاح'), backgroundColor: AppTheme.success),
      );
      widget.onChanged();
      _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'), backgroundColor: AppTheme.danger));
      }
    } finally {
      if (mounted) setState(() => _receiving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.driver;
    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.82,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text((d['name'] ?? '').toString(), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
                      Text('الرصيد: ${Fmt.money(d['balance'])} • رسوم التوصيل: ${Fmt.money(d['total_fees'])}',
                          style: const TextStyle(color: AppTheme.primary, fontWeight: FontWeight.w700, fontSize: 12.5)),
                    ],
                  ),
                ),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(backgroundColor: AppTheme.success),
                  icon: const Icon(Icons.payments_outlined, size: 17),
                  label: const Text('تسوية'),
                  onPressed: widget.onSettle,
                ),
              ],
            ),
          ),
          TabBar(
            controller: _tabCtrl,
            tabs: [
              Tab(text: 'استلام طلبات (${_unreceived.length})'),
              Tab(text: 'سجل الحركات (${_transactions.length})'),
            ],
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : TabBarView(
                    controller: _tabCtrl,
                    children: [
                      _unreceived.isEmpty
                          ? const Center(child: Text('لا توجد طلبات غير مستلمة من هذا المندوب'))
                          : Column(
                              children: [
                                Expanded(
                                  child: ListView.builder(
                                    padding: const EdgeInsets.all(10),
                                    itemCount: _unreceived.length,
                                    itemBuilder: (_, i) {
                                      final o = _unreceived[i];
                                      final oid = Fmt.toInt(o['id']);
                                      final failed = Fmt.toInt(o['is_failed']) == 1;
                                      return CheckboxListTile(
                                        value: _selectedOrderIds.contains(oid),
                                        onChanged: (v) {
                                          setState(() {
                                            if (v == true) {
                                              _selectedOrderIds.add(oid);
                                            } else {
                                              _selectedOrderIds.remove(oid);
                                            }
                                          });
                                        },
                                        title: Text('طلب #$oid — ${o['customer_name'] ?? ''}',
                                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                                        subtitle: Text('${o['status'] ?? ''} • ${Fmt.dateShort(o['created_at'])}',
                                            style: TextStyle(color: failed ? AppTheme.danger : Colors.grey.shade700, fontSize: 12)),
                                        secondary: Text(Fmt.money(o['total_amount']),
                                            style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.primary)),
                                      );
                                    },
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: SizedBox(
                                    width: double.infinity,
                                    child: ElevatedButton.icon(
                                      onPressed: (_receiving || _selectedOrderIds.isEmpty) ? null : _receiveSelectedOrders,
                                      icon: const Icon(Icons.check_circle_outline),
                                      label: Text(_receiving
                                          ? 'جاري الاستلام...'
                                          : 'تأكيد استلام (${_selectedOrderIds.length}) طلب'),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                      _transactions.isEmpty
                          ? const Center(child: Text('لا توجد حركات مسجلة'))
                          : ListView.builder(
                              padding: const EdgeInsets.all(10),
                              itemCount: _transactions.length,
                              itemBuilder: (_, i) {
                                final t = _transactions[i];
                                final amt = Fmt.toDouble(t['amount']);
                                final isPay = (t['type'] ?? '').toString().contains('pay');
                                return Card(
                                  child: ListTile(
                                    leading: CircleAvatar(
                                      backgroundColor: (isPay ? AppTheme.success : AppTheme.primary).withOpacity(0.12),
                                      child: Icon(isPay ? Icons.payments : Icons.local_shipping,
                                          color: isPay ? AppTheme.success : AppTheme.primary, size: 18),
                                    ),
                                    title: Text((t['description'] ?? t['type'] ?? '').toString(),
                                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                                    subtitle: Text(Fmt.dateShort(t['created_at']), style: const TextStyle(fontSize: 11.5)),
                                    trailing: Text(Fmt.money(amt),
                                        style: TextStyle(
                                            fontWeight: FontWeight.w900,
                                            color: isPay ? AppTheme.success : AppTheme.primary)),
                                  ),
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

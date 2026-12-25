import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../core/pdf_invoice_service.dart';
import '../widgets/notifications_sheet.dart';

class SuppliersScreen extends StatefulWidget {
  const SuppliersScreen({super.key});

  @override
  State<SuppliersScreen> createState() => _SuppliersScreenState();
}

class _SuppliersScreenState extends State<SuppliersScreen> {
  final _searchCtrl = TextEditingController();
  bool _loading = true;
  String _balanceFilter = 'all'; // all | positive | negative | zero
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
    setState(() => _loading = true);
    final api = ApiClient.instance;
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
        debt = Fmt.toDouble(debtRes['total_debt'] ?? debtRes['total'] ?? debtRes['debt']);
      }
      if (debt == 0) {
        for (final s in list) {
          final b = Fmt.toDouble(s['balance']);
          if (b > 0) debt += b;
        }
      }

      if (!mounted) return;
      setState(() {
        _suppliers = list;
        _totalDebt = debt;
        if (_wallets.isEmpty) _wallets = ApiClient.extractList(res[2]);
        if (_currencies.isEmpty) _currencies = ApiClient.extractList(res[3]);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('فشل تحميل الموردين: $e')));
    }
  }

  void _openAddEditSupplier({Map<String, dynamic>? existing}) {
    final nameCtrl = TextEditingController(text: (existing?['name'] ?? '').toString());
    final phoneCtrl = TextEditingController(text: (existing?['phone'] ?? '').toString());
    final addrCtrl = TextEditingController(text: (existing?['address'] ?? '').toString());
    final prefixCtrl = TextEditingController(text: (existing?['sku_prefix'] ?? '').toString());
    int? currencyId = existing?['currency_id'] != null
        ? Fmt.toInt(existing!['currency_id'])
        : (_currencies.isNotEmpty ? Fmt.toInt(_currencies.first['id']) : null);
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

  void _openPaymentSheet(Map<String, dynamic> supplier) {
    final amountCtrl = TextEditingController();
    final cashCtrl = TextEditingController();
    final walletCtrl = TextEditingController();
    final feeCtrl = TextEditingController(text: '0');
    final noteCtrl = TextEditingController();
    String paymentMethod = 'cash';
    String type = 'payment'; // payment | refund
    int? walletId = _wallets.isNotEmpty ? Fmt.toInt(_wallets.first['id']) : null;
    int? currencyId = supplier['currency_id'] != null
        ? Fmt.toInt(supplier['currency_id'])
        : (_currencies.isNotEmpty ? Fmt.toInt(_currencies.first['id']) : null);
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
                  Text('سند دفع / سداد: ${supplier['name']}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
                  Text('الرصيد الحالي: ${Fmt.money(supplier['balance'])}',
                      style: const TextStyle(color: AppTheme.primary, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 12),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'payment', label: Text('سداد للمورد')),
                      ButtonSegment(value: 'refund', label: Text('استرداد من المورد')),
                    ],
                    selected: {type},
                    onSelectionChanged: (s) => setSheetState(() => type = s.first),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(controller: amountCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'المبلغ *')),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<int?>(
                          value: currencyId,
                          decoration: const InputDecoration(labelText: 'العملة'),
                          items: _currencies
                              .map((c) => DropdownMenuItem<int?>(value: Fmt.toInt(c['id']), child: Text((c['code'] ?? c['name'] ?? '').toString())))
                              .toList(),
                          onChanged: (v) => setSheetState(() => currencyId = v),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: paymentMethod,
                    decoration: const InputDecoration(labelText: 'طريقة الدفع'),
                    items: const [
                      DropdownMenuItem(value: 'cash', child: Text('نقداً (الصندوق)')),
                      DropdownMenuItem(value: 'wallet', child: Text('محفظة')),
                      DropdownMenuItem(value: 'mixed', child: Text('مختلط (نقد + محفظة)')),
                    ],
                    onChanged: (v) => setSheetState(() => paymentMethod = v ?? 'cash'),
                  ),
                  if (paymentMethod == 'wallet' || paymentMethod == 'mixed') ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<int?>(
                      value: walletId,
                      decoration: const InputDecoration(labelText: 'المحفظة'),
                      items: _wallets.map((w) => DropdownMenuItem<int?>(value: Fmt.toInt(w['id']), child: Text((w['name'] ?? '').toString()))).toList(),
                      onChanged: (v) => setSheetState(() => walletId = v),
                    ),
                  ],
                  if (paymentMethod == 'mixed') ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(child: TextField(controller: cashCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'نقداً'))),
                        const SizedBox(width: 10),
                        Expanded(child: TextField(controller: walletCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'محفظة'))),
                      ],
                    ),
                  ],
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(child: TextField(controller: feeCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'رسوم التحويل'))),
                      const SizedBox(width: 10),
                      Expanded(child: TextField(controller: noteCtrl, decoration: const InputDecoration(labelText: 'ملاحظة'))),
                    ],
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: saving
                          ? null
                          : () async {
                              final amt = Fmt.toDouble(amountCtrl.text);
                              if (amt <= 0) return;
                              setSheetState(() => saving = true);
                              try {
                                await ApiClient.instance.post('/suppliers/payments', {
                                  'supplier_id': Fmt.toInt(supplier['id']),
                                  'amount': amt,
                                  'type': type,
                                  'payment_method': paymentMethod,
                                  'wallet_id': paymentMethod == 'cash' ? null : walletId,
                                  'currency_id': currencyId,
                                  if (paymentMethod == 'mixed') 'cash_amount': Fmt.toDouble(cashCtrl.text),
                                  if (paymentMethod == 'mixed') 'wallet_amount': Fmt.toDouble(walletCtrl.text),
                                  if (paymentMethod == 'mixed') 'cash_currency_id': currencyId,
                                  if (paymentMethod == 'mixed') 'wallet_currency_id': currencyId,
                                  'transfer_fee': Fmt.toDouble(feeCtrl.text),
                                  'note': noteCtrl.text.trim(),
                                });
                                if (!mounted) return;
                                Navigator.pop(ctx);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('تم تسجيل السند بنجاح ✓'), backgroundColor: AppTheme.success),
                                );
                                _loadData();
                              } catch (e) {
                                setSheetState(() => saving = false);
                                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'), backgroundColor: AppTheme.danger));
                              }
                            },
                      icon: const Icon(Icons.payments),
                      label: Text(saving ? 'جاري الحفظ...' : 'حفظ السند'),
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('الموردون'),
        actions: [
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
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            color: AppTheme.primary.withOpacity(0.08),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('عدد الموردين: ${_suppliers.length}', style: const TextStyle(fontWeight: FontWeight.w700)),
                Text('إجمالي الديون: ${Fmt.money(_totalDebt)}',
                    style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.danger, fontSize: 15)),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: TextField(
              controller: _searchCtrl,
              onSubmitted: (_) => _loadData(),
              decoration: InputDecoration(
                hintText: 'ابحث باسم المورد أو الهاتف...',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: IconButton(icon: const Icon(Icons.send), onPressed: _loadData),
              ),
            ),
          ),
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final f in [('all', 'الكل'), ('positive', 'لهم رصيد (دائن)'), ('negative', 'عليهم رصيد'), ('zero', 'متصفر')])
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: ChoiceChip(
                      label: Text(f.$2),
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
          const SizedBox(height: 6),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    onRefresh: _loadData,
                    child: _suppliers.isEmpty
                        ? const Center(child: Text('لا يوجد موردون'))
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 84),
                            itemCount: _suppliers.length,
                            itemBuilder: (_, i) {
                              final s = _suppliers[i];
                              final bal = Fmt.toDouble(s['balance']);
                              final col = bal > 0 ? AppTheme.danger : (bal < 0 ? AppTheme.success : Colors.grey);
                              return Card(
                                child: ListTile(
                                  onTap: () => _openSupplierDetails(s),
                                  leading: CircleAvatar(
                                    backgroundColor: AppTheme.primary.withOpacity(0.12),
                                    child: Text((s['sku_prefix'] ?? 'S').toString().substring(0, 1),
                                        style: const TextStyle(color: AppTheme.primary, fontWeight: FontWeight.w800)),
                                  ),
                                  title: Text((s['name'] ?? '').toString(), style: const TextStyle(fontWeight: FontWeight.w800)),
                                  subtitle: Text('${s['phone'] ?? 'بدون هاتف'}${(s['address'] ?? '').toString().isNotEmpty ? ' • ${s['address']}' : ''}'),
                                  trailing: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      Text(Fmt.money(bal), style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15, color: col)),
                                      Text((s['currency_code'] ?? '').toString(), style: const TextStyle(fontSize: 10, color: Colors.grey)),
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

  const _SupplierDetailSheet({
    required this.supplier,
    required this.onEdit,
    required this.onPay,
    required this.onCall,
    required this.onWhatsApp,
  });

  @override
  State<_SupplierDetailSheet> createState() => _SupplierDetailSheetState();
}

class _SupplierDetailSheetState extends State<_SupplierDetailSheet> with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;
  bool _loading = true;
  List<Map<String, dynamic>> _statement = [];
  List<Map<String, dynamic>> _invoices = [];
  List<Map<String, dynamic>> _stock = [];

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 3, vsync: this);
    _load();
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final id = Fmt.toInt(widget.supplier['id']);
    final api = ApiClient.instance;
    try {
      final res = await Future.wait([
        api.get('/suppliers/statement', query: {'supplier_id': id}).catchError((_) => []),
        api.get('/suppliers/purchase-invoices', query: {'supplier_id': id}).catchError((_) => []),
        api.get('/suppliers/remaining-stock', query: {'supplier_id': id}).catchError((_) => []),
      ]);
      if (!mounted) return;
      setState(() {
        _statement = ApiClient.extractList(res[0], ['statement', 'entries', 'transactions', 'rows', 'data']);
        _invoices = ApiClient.extractList(res[1], ['invoices', 'purchases', 'data', 'rows']);
        _stock = ApiClient.extractList(res[2], ['products', 'items', 'data', 'rows']);
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _exportPdf({bool share = false}) async {
    final bytes = await PdfInvoiceService.buildSupplierStatementPdf(
      supplierName: (widget.supplier['name'] ?? '').toString(),
      supplierPhone: (widget.supplier['phone'] ?? '').toString(),
      currentBalance: Fmt.toDouble(widget.supplier['balance']),
      rows: _statement,
    );
    if (share) {
      await PdfInvoiceService.sharePdf(bytes, 'supplier_${widget.supplier['id']}_statement.pdf');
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
                        label: const Text('تسجيل سداد'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: () => _exportPdf(share: false),
                      icon: const Icon(Icons.print, size: 18),
                      label: const Text('طباعة'),
                    ),
                    const SizedBox(width: 6),
                    OutlinedButton.icon(
                      onPressed: () => _exportPdf(share: true),
                      icon: const Icon(Icons.picture_as_pdf, size: 18),
                      label: const Text('PDF'),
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
                                final debit = Fmt.toDouble(r['debit']);
                                final credit = Fmt.toDouble(r['credit']);
                                return Card(
                                  child: ListTile(
                                    dense: true,
                                    title: Text((r['description'] ?? r['note'] ?? r['type'] ?? '').toString(),
                                        style: const TextStyle(fontWeight: FontWeight.w700)),
                                    subtitle: Text(Fmt.dateShort(r['date'] ?? r['created_at'])),
                                    trailing: Column(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      crossAxisAlignment: CrossAxisAlignment.end,
                                      children: [
                                        if (credit > 0) Text('+${Fmt.money(credit)}', style: const TextStyle(color: AppTheme.danger, fontWeight: FontWeight.w800)),
                                        if (debit > 0) Text('-${Fmt.money(debit)}', style: const TextStyle(color: AppTheme.success, fontWeight: FontWeight.w800)),
                                        Text('الرصيد: ${Fmt.money(r['balance'] ?? r['running_balance'])}', style: const TextStyle(fontSize: 11)),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                      _invoices.isEmpty
                          ? const Center(child: Text('لا توجد فواتير شراء'))
                          : ListView.builder(
                              padding: const EdgeInsets.all(12),
                              itemCount: _invoices.length,
                              itemBuilder: (_, i) {
                                final inv = _invoices[i];
                                return Card(
                                  child: ListTile(
                                    dense: true,
                                    title: Text('فاتورة شراء #${inv['invoice_number'] ?? inv['id']}', style: const TextStyle(fontWeight: FontWeight.w700)),
                                    subtitle: Text('${inv['payment_method'] ?? ''} • ${Fmt.dateShort(inv['created_at'])}'),
                                    trailing: Text(Fmt.money(inv['total_amount'] ?? inv['net_total']),
                                        style: const TextStyle(fontWeight: FontWeight.w800, color: AppTheme.primary)),
                                  ),
                                );
                              },
                            ),
                      _stock.isEmpty
                          ? const Center(child: Text('لا توجد أصناف متبقية'))
                          : ListView.builder(
                              padding: const EdgeInsets.all(12),
                              itemCount: _stock.length,
                              itemBuilder: (_, i) {
                                final p = _stock[i];
                                return Card(
                                  child: ListTile(
                                    dense: true,
                                    title: Text((p['name'] ?? '').toString(), style: const TextStyle(fontWeight: FontWeight.w700)),
                                    subtitle: Text('التكلفة: ${Fmt.money(p['cost_price'])} • البيع: ${Fmt.money(p['sale_price'])}'),
                                    trailing: Text('المتبقي: ${Fmt.money(p['stock_quantity'])}',
                                        style: const TextStyle(fontWeight: FontWeight.w800, color: AppTheme.success)),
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

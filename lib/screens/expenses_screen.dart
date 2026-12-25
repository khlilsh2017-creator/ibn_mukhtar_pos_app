import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../widgets/notifications_sheet.dart';

class ExpensesScreen extends StatefulWidget {
  const ExpensesScreen({super.key});

  @override
  State<ExpensesScreen> createState() => _ExpensesScreenState();
}

class _ExpensesScreenState extends State<ExpensesScreen> {
  final _searchCtrl = TextEditingController();
  bool _loading = true;
  String _statusFilter = 'active';
  String _typeFilter = ''; // '' | operating | ga
  String _datePreset = 'month'; // today | week | month | all

  List<Map<String, dynamic>> _expenses = [];
  List<Map<String, dynamic>> _wallets = [];
  List<Map<String, dynamic>> _currencies = [];
  List<String> _suggestions = [];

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

  Map<String, dynamic> _dateQuery() {
    if (_datePreset == 'today') return {'from': Fmt.todayIso(), 'to': Fmt.todayIso()};
    if (_datePreset == 'week') return {'from': Fmt.daysAgoIso(7), 'to': Fmt.todayIso()};
    if (_datePreset == 'month') return {'from': Fmt.daysAgoIso(30), 'to': Fmt.todayIso()};
    return {};
  }

  Future<void> _loadData() async {
    setState(() => _loading = true);
    final api = ApiClient.instance;
    try {
      final res = await Future.wait([
        api.get('/expenses', query: {
          'status': _statusFilter,
          if (_typeFilter.isNotEmpty) 'expense_type': _typeFilter,
          if (_searchCtrl.text.trim().isNotEmpty) 'search': _searchCtrl.text.trim(),
          ..._dateQuery(),
          'limit': 150,
        }),
        if (_wallets.isEmpty) api.get('/wallets').catchError((_) => []) else Future.value(_wallets),
        if (_currencies.isEmpty) api.get('/currencies').catchError((_) => []) else Future.value(_currencies),
        if (_suggestions.isEmpty) api.get('/expenses/suggestions').catchError((_) => []) else Future.value(_suggestions),
      ]);

      List<String> suggs = _suggestions;
      if (_suggestions.isEmpty) {
        final rawSugg = res[3];
        if (rawSugg is List) {
          suggs = rawSugg.map((e) => (e is Map ? (e['name'] ?? '') : e).toString()).where((s) => s.isNotEmpty).take(12).toList();
        } else if (rawSugg is Map && rawSugg['suggestions'] is List) {
          suggs = (rawSugg['suggestions'] as List)
              .map((e) => (e is Map ? (e['name'] ?? '') : e).toString())
              .where((s) => s.isNotEmpty)
              .take(12)
              .toList();
        }
      }

      if (!mounted) return;
      setState(() {
        _expenses = ApiClient.extractList(res[0]);
        if (_wallets.isEmpty) _wallets = ApiClient.extractList(res[1]);
        if (_currencies.isEmpty) _currencies = ApiClient.extractList(res[2]);
        _suggestions = suggs;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('فشل تحميل المصروفات: $e')));
    }
  }

  void _openAddExpenseSheet() {
    final nameCtrl = TextEditingController();
    final amountCtrl = TextEditingController();
    final cashCtrl = TextEditingController();
    final walletCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    String paymentMethod = 'cash';
    String expenseType = 'operating';
    int? walletId = _wallets.isNotEmpty ? Fmt.toInt(_wallets.first['id']) : null;
    int? currencyId;
    for (final c in _currencies) {
      if (Fmt.toInt(c['is_base']) == 1 || Fmt.toDouble(c['rate_to_base']) == 1.0) {
        currencyId = Fmt.toInt(c['id']);
        break;
      }
    }
    currencyId ??= _currencies.isNotEmpty ? Fmt.toInt(_currencies.first['id']) : null;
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
                  const Text('تسجيل مصروف جديد', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
                  if (_suggestions.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      height: 36,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: _suggestions
                            .map((s) => Padding(
                                  padding: const EdgeInsets.only(left: 6),
                                  child: ActionChip(
                                    label: Text(s, style: const TextStyle(fontSize: 12)),
                                    onPressed: () => setSheetState(() => nameCtrl.text = s),
                                  ),
                                ))
                            .toList(),
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'بيان / اسم المصروف *')),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: amountCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'المبلغ الإجمالي *'),
                        ),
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
                    value: expenseType,
                    decoration: const InputDecoration(labelText: 'تصنيف المصروف'),
                    items: const [
                      DropdownMenuItem(value: 'operating', child: Text('مصروف تشغيلي')),
                      DropdownMenuItem(value: 'ga', child: Text('مصروف إداري وعمومي')),
                    ],
                    onChanged: (v) => setSheetState(() => expenseType = v ?? 'operating'),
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
                      items: _wallets
                          .map((w) => DropdownMenuItem<int?>(value: Fmt.toInt(w['id']), child: Text((w['name'] ?? '').toString())))
                          .toList(),
                      onChanged: (v) => setSheetState(() => walletId = v),
                    ),
                  ],
                  if (paymentMethod == 'mixed') ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(controller: cashCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'الجزء النقدي')),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(controller: walletCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'جزء المحفظة')),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(controller: noteCtrl, decoration: const InputDecoration(labelText: 'ملاحظة (اختياري)')),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: saving
                          ? null
                          : () async {
                              final amt = Fmt.toDouble(amountCtrl.text);
                              if (nameCtrl.text.trim().isEmpty || amt <= 0) {
                                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('أدخل اسم المصروف ومبلغاً صحيحاً')));
                                return;
                              }
                              setSheetState(() => saving = true);
                              try {
                                await ApiClient.instance.post('/expenses', {
                                  'name': nameCtrl.text.trim(),
                                  'amount': amt,
                                  'currency_id': currencyId,
                                  'payment_method': paymentMethod,
                                  'wallet_id': paymentMethod == 'cash' ? null : walletId,
                                  if (paymentMethod == 'mixed') 'cash_amount': Fmt.toDouble(cashCtrl.text),
                                  if (paymentMethod == 'mixed') 'wallet_amount': Fmt.toDouble(walletCtrl.text),
                                  if (paymentMethod == 'mixed') 'cash_currency_id': currencyId,
                                  if (paymentMethod == 'mixed') 'wallet_currency_id': currencyId,
                                  'expense_type': expenseType,
                                  'note': noteCtrl.text.trim(),
                                });
                                if (!mounted) return;
                                Navigator.pop(ctx);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('تم تسجيل المصروف بنجاح ✓'), backgroundColor: AppTheme.success),
                                );
                                _loadData();
                              } catch (e) {
                                setSheetState(() => saving = false);
                                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'), backgroundColor: AppTheme.danger));
                              }
                            },
                      icon: const Icon(Icons.save),
                      label: Text(saving ? 'جاري الحفظ...' : 'حفظ المصروف'),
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

  Future<void> _cancelExpense(int id) async {
    final reasonCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('إلغاء المصروف'),
        content: TextField(controller: reasonCtrl, decoration: const InputDecoration(labelText: 'سبب الإلغاء (اختياري)')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('تراجع')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.danger),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('تأكيد الإلغاء'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ApiClient.instance.post('/expenses/$id/cancel', {'reason': reasonCtrl.text.trim()});
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تم إلغاء المصروف')));
      _loadData();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'), backgroundColor: AppTheme.danger));
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = _expenses.fold<double>(0, (s, e) => s + Fmt.toDouble(e['amount']));
    final opSum = _expenses.where((e) => (e['expense_type'] ?? 'operating') == 'operating').fold<double>(0, (s, e) => s + Fmt.toDouble(e['amount']));
    final gaSum = _expenses.where((e) => e['expense_type'] == 'ga').fold<double>(0, (s, e) => s + Fmt.toDouble(e['amount']));

    return Scaffold(
      appBar: AppBar(
        title: const Text('المصروفات'),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: _loadData),
          const NotificationBellButton(),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppTheme.danger,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text('مصروف جديد'),
        onPressed: _openAddExpenseSheet,
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
            child: Row(
              children: [
                _summaryChip('الإجمالي', Fmt.money(total), AppTheme.danger),
                const SizedBox(width: 8),
                _summaryChip('تشغيلي', Fmt.money(opSum), AppTheme.primary),
                const SizedBox(width: 8),
                _summaryChip('إداري', Fmt.money(gaSum), AppTheme.purple),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
            child: TextField(
              controller: _searchCtrl,
              onSubmitted: (_) => _loadData(),
              decoration: InputDecoration(
                hintText: 'بحث في المصروفات أو الملاحظات...',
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
                for (final d in [('today', 'اليوم'), ('week', 'أسبوع'), ('month', 'شهر'), ('all', 'الكل')])
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: ChoiceChip(
                      label: Text(d.$2),
                      selected: _datePreset == d.$1,
                      onSelected: (_) {
                        setState(() => _datePreset = d.$1);
                        _loadData();
                      },
                    ),
                  ),
                const VerticalDivider(),
                for (final t in [('', 'الكل'), ('operating', 'تشغيلي'), ('ga', 'إداري')])
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: FilterChip(
                      label: Text(t.$2),
                      selected: _typeFilter == t.$1,
                      onSelected: (_) {
                        setState(() => _typeFilter = t.$1);
                        _loadData();
                      },
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: FilterChip(
                    label: const Text('الملغية'),
                    selected: _statusFilter == 'cancelled',
                    onSelected: (v) {
                      setState(() => _statusFilter = v ? 'cancelled' : 'active');
                      _loadData();
                    },
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    onRefresh: _loadData,
                    child: _expenses.isEmpty
                        ? const Center(child: Text('لا توجد مصروفات مطابقة'))
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(12, 2, 12, 84),
                            itemCount: _expenses.length,
                            itemBuilder: (_, i) {
                              final e = _expenses[i];
                              final id = Fmt.toInt(e['id']);
                              final isCancelled = (e['status'] ?? 'active').toString() == 'cancelled';
                              final isGa = e['expense_type'] == 'ga';
                              return Card(
                                child: ListTile(
                                  leading: CircleAvatar(
                                    backgroundColor: (isGa ? AppTheme.purple : AppTheme.danger).withOpacity(0.12),
                                    child: Icon(isGa ? Icons.business_center_outlined : Icons.receipt_long,
                                        color: isGa ? AppTheme.purple : AppTheme.danger, size: 19),
                                  ),
                                  title: Text(
                                    (e['name'] ?? '').toString(),
                                    style: TextStyle(
                                      fontWeight: FontWeight.w800,
                                      decoration: isCancelled ? TextDecoration.lineThrough : null,
                                    ),
                                  ),
                                  subtitle: Text(
                                    '${isGa ? 'إداري' : 'تشغيلي'} • ${e['payment_method'] == 'wallet' ? 'محفظة' : (e['payment_method'] == 'mixed' ? 'مختلط' : 'نقداً')} • ${Fmt.dateShort(e['created_at'])}',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(Fmt.money(e['amount']),
                                          style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.danger)),
                                      if (!isCancelled)
                                        IconButton(
                                          tooltip: 'إلغاء',
                                          icon: const Icon(Icons.cancel_outlined, size: 20, color: Colors.grey),
                                          onPressed: () => _cancelExpense(id),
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

  Widget _summaryChip(String label, String val, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: color.withOpacity(0.1),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withOpacity(0.25)),
        ),
        child: Column(
          children: [
            Text(label, style: TextStyle(fontSize: 11, color: color, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(val, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, color: color, fontWeight: FontWeight.w900)),
          ],
        ),
      ),
    );
  }
}

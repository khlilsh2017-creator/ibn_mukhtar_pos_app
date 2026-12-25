import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';

class ExpensesScreen extends StatefulWidget {
  const ExpensesScreen({super.key});

  @override
  State<ExpensesScreen> createState() => _ExpensesScreenState();
}

class _ExpensesScreenState extends State<ExpensesScreen> {
  bool _loading = true;
  String _statusFilter = 'active';
  List<Map<String, dynamic>> _expenses = [];
  List<Map<String, dynamic>> _wallets = [];
  List<Map<String, dynamic>> _currencies = [];

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() => _loading = true);
    final api = ApiClient.instance;
    try {
      final res = await Future.wait([
        api.get('/expenses', query: {'status': _statusFilter, 'limit': 100}),
        if (_wallets.isEmpty) api.get('/wallets').catchError((_) => []) else Future.value(_wallets),
        if (_currencies.isEmpty) api.get('/currencies').catchError((_) => []) else Future.value(_currencies),
      ]);
      if (!mounted) return;
      setState(() {
        _expenses = ApiClient.extractList(res[0]);
        if (_wallets.isEmpty) _wallets = ApiClient.extractList(res[1]);
        if (_currencies.isEmpty) _currencies = ApiClient.extractList(res[2]);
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
                  const Text('إضافة مصروف جديد', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 12),
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(labelText: 'بيان / اسم المصروف *'),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: amountCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'المبلغ *'),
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
                    ],
                    onChanged: (v) => setSheetState(() => paymentMethod = v ?? 'cash'),
                  ),
                  if (paymentMethod == 'wallet') ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<int?>(
                      value: walletId,
                      decoration: const InputDecoration(labelText: 'المحفظة'),
                      items: _wallets
                          .map((w) => DropdownMenuItem<int?>(
                                value: Fmt.toInt(w['id']),
                                child: Text((w['name'] ?? '').toString()),
                              ))
                          .toList(),
                      onChanged: (v) => setSheetState(() => walletId = v),
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(labelText: 'ملاحظة (اختياري)'),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: saving
                          ? null
                          : () async {
                              final amt = Fmt.toDouble(amountCtrl.text);
                              if (nameCtrl.text.trim().isEmpty || amt <= 0) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('أدخل اسم المصروف ومبلغاً صحيحاً')),
                                );
                                return;
                              }
                              setSheetState(() => saving = true);
                              try {
                                await ApiClient.instance.post('/expenses', {
                                  'name': nameCtrl.text.trim(),
                                  'amount': amt,
                                  'currency_id': currencyId,
                                  'payment_method': paymentMethod,
                                  'wallet_id': paymentMethod == 'wallet' ? walletId : null,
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
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('فشل الحفظ: $e'), backgroundColor: AppTheme.danger),
                                );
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
        content: TextField(
          controller: reasonCtrl,
          decoration: const InputDecoration(labelText: 'سبب الإلغاء (اختياري)'),
        ),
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
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('فشل الإلغاء: $e'), backgroundColor: AppTheme.danger));
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = _expenses.fold<double>(0, (s, e) => s + Fmt.toDouble(e['amount']));
    return Scaffold(
      appBar: AppBar(
        title: const Text('المصروفات'),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: _loadData),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text('مصروف جديد'),
        onPressed: _openAddExpenseSheet,
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                ChoiceChip(
                  label: const Text('النشطة'),
                  selected: _statusFilter == 'active',
                  onSelected: (_) {
                    setState(() => _statusFilter = 'active');
                    _loadData();
                  },
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: const Text('الملغية'),
                  selected: _statusFilter == 'cancelled',
                  onSelected: (_) {
                    setState(() => _statusFilter = 'cancelled');
                    _loadData();
                  },
                ),
                const Spacer(),
                Text(
                  'الإجمالي: ${Fmt.money(total)}',
                  style: const TextStyle(fontWeight: FontWeight.w800, color: AppTheme.danger),
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    onRefresh: _loadData,
                    child: _expenses.isEmpty
                        ? const Center(child: Text('لا توجد مصروفات'))
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 80),
                            itemCount: _expenses.length,
                            itemBuilder: (_, i) {
                              final e = _expenses[i];
                              final id = Fmt.toInt(e['id']);
                              final isCancelled = (e['status'] ?? 'active').toString() == 'cancelled';
                              return Card(
                                child: ListTile(
                                  title: Text(
                                    (e['name'] ?? '').toString(),
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      decoration: isCancelled ? TextDecoration.lineThrough : null,
                                    ),
                                  ),
                                  subtitle: Text(
                                    '${e['payment_method'] == 'wallet' ? 'محفظة' : 'نقداً'} • ${Fmt.dateShort(e['created_at'])}${(e['note'] ?? '').toString().isNotEmpty ? ' • ${e['note']}' : ''}',
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        Fmt.money(e['amount']),
                                        style: const TextStyle(fontWeight: FontWeight.w800, color: AppTheme.danger),
                                      ),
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
}

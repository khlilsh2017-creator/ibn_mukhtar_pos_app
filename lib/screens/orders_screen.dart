import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import 'add_order_screen.dart';

class OrdersScreen extends StatefulWidget {
  const OrdersScreen({super.key});

  @override
  State<OrdersScreen> createState() => _OrdersScreenState();
}

class _OrdersScreenState extends State<OrdersScreen> {
  final _searchCtrl = TextEditingController();
  bool _loading = true;
  String _statusFilter = '';
  List<Map<String, dynamic>> _orders = [];
  List<Map<String, dynamic>> _drivers = [];

  static const _statusOptions = [
    ('', 'الكل'),
    ('جديد', 'جديد'),
    ('مُسند لمندوب', 'مُسند لمندوب'),
    ('قيد التوصيل', 'قيد التوصيل'),
    ('تم التوصيل', 'تم التوصيل'),
    ('ملغي', 'ملغي'),
  ];

  @override
  void initState() {
    super.initState();
    _loadOrders();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadOrders() async {
    setState(() => _loading = true);
    final api = ApiClient.instance;
    try {
      final res = await Future.wait([
        api.get('/online-orders', query: {
          'page': 1,
          'limit': 60,
          if (_statusFilter.isNotEmpty) 'status': _statusFilter,
          if (_searchCtrl.text.trim().isNotEmpty) 'search': _searchCtrl.text.trim(),
        }),
        if (_drivers.isEmpty) api.get('/drivers').catchError((_) => []) else Future.value(_drivers),
      ]);
      if (!mounted) return;
      setState(() {
        _orders = ApiClient.extractList(res[0]);
        if (_drivers.isEmpty) _drivers = ApiClient.extractList(res[1]);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('فشل تحميل الطلبات: $e')));
    }
  }

  Color _statusColor(String st) {
    switch (st) {
      case 'جديد':
        return Colors.blue;
      case 'مُسند لمندوب':
        return Colors.indigo;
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

  Future<void> _runOrderAction(Future<dynamic> Function() action, String okMsg) async {
    try {
      await action();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(okMsg), backgroundColor: AppTheme.success),
      );
      _loadOrders();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString()), backgroundColor: AppTheme.danger),
      );
    }
  }

  void _openOrderSheet(Map<String, dynamic> order) {
    final id = Fmt.toInt(order['id']);
    final status = (order['status'] ?? '').toString().trim();
    int? selectedDriver = order['assigned_driver_id'] != null ? Fmt.toInt(order['assigned_driver_id']) : null;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final isOperational = ['جديد', 'مُسند لمندوب', 'قيد التوصيل'].contains(status);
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
                      Text('طلب #$id', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                      Chip(
                        label: Text(status, style: const TextStyle(color: Colors.white, fontSize: 12)),
                        backgroundColor: _statusColor(status),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text('العميل: ${order['customer_name'] ?? ''}'),
                  Text('الهاتف: ${order['customer_phone'] ?? ''}'),
                  if ((order['customer_address'] ?? '').toString().isNotEmpty)
                    Text('العنوان: ${order['customer_address']}'),
                  Text('طريقة الدفع: ${order['payment_method'] ?? ''}'),
                  Text(
                    'الإجمالي: ${Fmt.money(order['total_amount'])}',
                    style: const TextStyle(fontWeight: FontWeight.w800, color: AppTheme.primary),
                  ),
                  if ((order['notes'] ?? '').toString().isNotEmpty)
                    Text('ملاحظات: ${order['notes']}'),
                  const Divider(height: 22),
                  if (isOperational) ...[
                    const Text('إسناد لمندوب:', style: TextStyle(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<int?>(
                            value: _drivers.any((d) => Fmt.toInt(d['id']) == selectedDriver) ? selectedDriver : null,
                            decoration: const InputDecoration(labelText: 'اختر المندوب'),
                            items: _drivers
                                .map((d) => DropdownMenuItem<int?>(
                                      value: Fmt.toInt(d['id']),
                                      child: Text((d['name'] ?? '').toString()),
                                    ))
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('إدارة طلبات الإنترنت'),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: _loadOrders),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppTheme.accent,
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
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
            child: TextField(
              controller: _searchCtrl,
              onSubmitted: (_) => _loadOrders(),
              decoration: InputDecoration(
                hintText: 'بحث باسم العميل أو الهاتف أو رقم الطلب...',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: IconButton(icon: const Icon(Icons.send), onPressed: _loadOrders),
              ),
            ),
          ),
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: _statusOptions.map((opt) {
                final selected = _statusFilter == opt.$1;
                return Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: FilterChip(
                    label: Text(opt.$2),
                    selected: selected,
                    onSelected: (_) {
                      setState(() => _statusFilter = opt.$1);
                      _loadOrders();
                    },
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 4),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    onRefresh: _loadOrders,
                    child: _orders.isEmpty
                        ? const Center(child: Text('لا توجد طلبات مطابقة'))
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(12, 4, 12, 80),
                            itemCount: _orders.length,
                            itemBuilder: (_, i) {
                              final o = _orders[i];
                              final st = (o['status'] ?? '').toString().trim();
                              return Card(
                                child: ListTile(
                                  onTap: () => _openOrderSheet(o),
                                  title: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          '#${o['id']} — ${o['customer_name'] ?? ''}',
                                          style: const TextStyle(fontWeight: FontWeight.w700),
                                        ),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: _statusColor(st).withOpacity(0.14),
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: Text(
                                          st,
                                          style: TextStyle(color: _statusColor(st), fontSize: 11, fontWeight: FontWeight.w700),
                                        ),
                                      ),
                                    ],
                                  ),
                                  subtitle: Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Text(
                                      '${o['customer_phone'] ?? ''} • ${o['driver_name'] ?? 'بدون مندوب'} • ${Fmt.money(o['total_amount'])}',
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

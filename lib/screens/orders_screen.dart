import 'dart:async';
import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/local_store.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../widgets/quick_toast.dart';
import '../widgets/notifications_sheet.dart';
import '../widgets/store_inbox_view.dart';
import '../widgets/server_route_switcher.dart';
import '../widgets/order_details_sheet.dart';
import 'add_order_screen.dart';

class OrdersScreen extends StatefulWidget {
  final int initialTabIndex;
  const OrdersScreen({super.key, this.initialTabIndex = 0});

  @override
  State<OrdersScreen> createState() => _OrdersScreenState();
}

class _OrdersScreenState extends State<OrdersScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;
  int _lastInboxTick = 0;
  final _searchCtrl = TextEditingController();
  Timer? _searchDebounce;
  bool _loading = true;
  String _statusFilter = '';
  int? _driverFilter;
  List<Map<String, dynamic>> _orders = [];
  List<Map<String, dynamic>> _drivers = [];
  List<Map<String, dynamic>> _wallets = [];

  static const _statusOptions = [
    ('', 'الكل'),
    ('جديد', 'جديد'),
    ('pending', 'قيد الانتظار'),
    ('مُسند لمندوب', 'مُسند'),
    ('قيد التوصيل', 'قيد التوصيل'),
    ('تم التوصيل', 'تم التوصيل'),
    ('ملغي', 'ملغي'),
  ];

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 2, vsync: this, initialIndex: widget.initialTabIndex.clamp(0, 1));
    _lastInboxTick = StoreInboxController.instance.openInboxTick;
    StoreInboxController.instance.addListener(_onStoreInboxSignal);
    _loadOrders();
    unawaited(StoreInboxController.instance.refreshPendingCount());
  }

  void _onStoreInboxSignal() {
    final tick = StoreInboxController.instance.openInboxTick;
    if (tick != _lastInboxTick) {
      _lastInboxTick = tick;
      if (mounted && _tabCtrl.index != 1) {
        _tabCtrl.animateTo(1);
      }
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    StoreInboxController.instance.removeListener(_onStoreInboxSignal);
    _tabCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  static String _normSearch(String s) {
    const arDigits = '٠١٢٣٤٥٦٧٨٩';
    const faDigits = '۰۱۲۳۴۵۶۷۸۹';
    final buf = StringBuffer();
    for (final ch in s.trim().toLowerCase().replaceAll('#', '').split('')) {
      final ai = arDigits.indexOf(ch);
      if (ai >= 0) {
        buf.write(ai);
      } else {
        final fi = faDigits.indexOf(ch);
        if (fi >= 0) {
          buf.write(fi);
        } else if (ch == 'أ' || ch == 'إ' || ch == 'آ') {
          buf.write('ا');
        } else if (ch == 'ة') {
          buf.write('ه');
        } else if (ch == 'ى') {
          buf.write('ي');
        } else {
          buf.write(ch);
        }
      }
    }
    return buf.toString();
  }

  List<Map<String, dynamic>> _filterLocalOrders(List<Map<String, dynamic>> src) {
    final q = _normSearch(_searchCtrl.text);
    return src.where((o) {
      if (_statusFilter.isNotEmpty && (o['status'] ?? '').toString() != _statusFilter) return false;
      if (_driverFilter != null && Fmt.toInt(o['driver_id']) != _driverFilter) return false;
      if (q.isNotEmpty) {
        final hay = _normSearch(
          '${o['id'] ?? ''} ${o['order_number'] ?? ''} ${o['customer_name'] ?? ''} '
          '${o['customer_phone'] ?? ''} ${o['phone'] ?? ''} ${o['customer_address'] ?? ''} '
          '${o['address'] ?? ''} ${o['driver_name'] ?? ''} ${o['notes'] ?? ''}',
        );
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList();
  }

  Future<void> _loadOrders() async {
    final api = ApiClient.instance;
    final store = LocalDataStore.instance;
    final hasCached = !api.isCloudPosActive && store.recentOrders.isNotEmpty;
    if (hasCached && mounted) {
      setState(() {
        _orders = _filterLocalOrders(store.recentOrders);
        if (_drivers.isEmpty && store.drivers.isNotEmpty) {
          _drivers = List<Map<String, dynamic>>.from(store.drivers);
        }
        _loading = false;
      });
    } else if (mounted) {
      setState(() => _loading = true);
    }

    final isUnfiltered = _statusFilter.isEmpty && _driverFilter == null && _searchCtrl.text.trim().isEmpty;
    try {
      final rawQ = _searchCtrl.text.trim();
      final res = await Future.wait([
        api.get(
          '/online-orders',
          query: {
            'page': 1,
            'limit': rawQ.isNotEmpty ? 150 : 80,
            if (_statusFilter.isNotEmpty) 'status': _statusFilter,
            if (_driverFilter != null) 'driver_id': _driverFilter,
            if (rawQ.isNotEmpty) 'search': rawQ,
            if (rawQ.isNotEmpty) 'q': rawQ,
          },
          bypassCircuit: true,
        ),
        if (_drivers.isEmpty) api.get('/drivers').catchError((_) => []) else Future.value(_drivers),
        if (_wallets.isEmpty) api.get('/wallets').catchError((_) => []) else Future.value(_wallets),
      ]);
      final freshOrders = ApiClient.extractList(res[0]);
      final freshDrivers = _drivers.isEmpty ? ApiClient.extractList(res[1]) : _drivers;
      final freshWallets = _wallets.isEmpty ? ApiClient.extractList(res[2]) : _wallets;
      if (!api.isCloudPosActive && isUnfiltered && freshOrders.isNotEmpty) {
        unawaited(store.saveRecentOrders(freshOrders));
      }
      if (freshDrivers.isNotEmpty) {
        unawaited(store.saveDrivers(freshDrivers));
      }
      if (!mounted) return;
      setState(() {
        _orders = isUnfiltered ? freshOrders : _filterLocalOrders(freshOrders);
        _drivers = freshDrivers;
        _wallets = freshWallets;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        if (hasCached) _orders = _filterLocalOrders(store.recentOrders);
        _loading = false;
      });
      if (!hasCached) {
        QuickToast.show(context, 'تعذر تحميل الطلبات: الخادم غير متصل', isError: true);
      }
    }
  }

  Color _statusColor(String st) {
    switch (st) {
      case 'جديد':
      case 'pending':
      case 'قيد الانتظار':
      case 'معلق':
        return AppTheme.primary;
      case 'مُسند لمندوب':
        return AppTheme.purple;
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
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(okMsg), backgroundColor: AppTheme.success));
      _loadOrders();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString()), backgroundColor: AppTheme.danger));
    }
  }

  Future<void> _openOrderSheet(Map<String, dynamic> order, {List<int> duplicateOfIds = const []}) async {
    final id = Fmt.toInt(order['id']);
    await showProfessionalOrderDetailsSheet(
      context,
      order: order,
      wallets: _wallets,
      drivers: _drivers,
      duplicateOfIds: duplicateOfIds,
      showOperationalControls: true,
      onRunOrderAction: _runOrderAction,
      onEditOrder: () async {
        final updated = await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (_) => AddOrderScreen(initialEditOrderId: id),
          ),
        );
        if (updated == true && mounted) _loadOrders();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final totalSum = _orders.fold<double>(0, (s, o) => s + Fmt.toDouble(o['total_amount']));
    final dupMap = OrderUiHelpers.findDuplicateOrderIds(_orders);
    final dupCount = dupMap.length;
    final deliveredCount = _orders.where((o) => OrderUiHelpers.isDeliveredStatus((o['status'] ?? '').toString())).length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('إدارة طلبات الإنترنت'),
        actions: [
          ServerRouteChipButton(
            compact: true,
            onServerChanged: () {
              _wallets = [];
              _drivers = [];
              _loadOrders();
              StoreInboxController.instance.refreshPendingCount();
            },
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: () {
              _loadOrders();
              StoreInboxController.instance.refreshPendingCount();
            },
          ),
          const NotificationBellButton(),
        ],
        bottom: TabBar(
          controller: _tabCtrl,
          indicatorColor: Colors.white,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white70,
          tabs: [
            Tab(text: 'الطلبات (${_orders.length})'),
            Tab(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('🛍️ وارد المتجر', style: TextStyle(fontWeight: FontWeight.w800)),
                  if (StoreInboxController.instance.pendingCount > 0) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEA580C),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: Colors.white, width: 1),
                      ),
                      child: Text(
                        '${StoreInboxController.instance.pendingCount}',
                        style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w900),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppTheme.primary,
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
      body: TabBarView(
        controller: _tabCtrl,
        children: [
          Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: (_) {
                      final cached = LocalDataStore.instance.recentOrders;
                      if (cached.isNotEmpty) {
                        setState(() => _orders = _filterLocalOrders(cached));
                      } else {
                        setState(() {});
                      }
                      _searchDebounce?.cancel();
                      _searchDebounce = Timer(const Duration(milliseconds: 350), _loadOrders);
                    },
                    onSubmitted: (_) {
                      _searchDebounce?.cancel();
                      _loadOrders();
                    },
                    decoration: InputDecoration(
                      hintText: 'بحث باسم العميل أو الهاتف أو رقم الطلب...',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_searchCtrl.text.isNotEmpty)
                            IconButton(
                              tooltip: 'مسح البحث',
                              icon: const Icon(Icons.close, size: 18),
                              onPressed: () {
                                _searchCtrl.clear();
                                _searchDebounce?.cancel();
                                _loadOrders();
                              },
                            ),
                          IconButton(
                            tooltip: 'بحث',
                            icon: const Icon(Icons.send),
                            onPressed: () {
                              _searchDebounce?.cancel();
                              _loadOrders();
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                PopupMenuButton<int?>(
                  tooltip: 'فلتر المندوب',
                  icon: Icon(Icons.delivery_dining, color: _driverFilter != null ? AppTheme.primary : null),
                  onSelected: (v) {
                    setState(() => _driverFilter = v == -1 ? null : v);
                    _loadOrders();
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem<int?>(value: -1, child: Text('كل المناديب')),
                    ..._drivers.map((d) => PopupMenuItem<int?>(value: Fmt.toInt(d['id']), child: Text((d['name'] ?? '').toString()))),
                  ],
                ),
              ],
            ),
          ),
          SizedBox(
            height: 42,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: _statusOptions.map((opt) {
                return Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: FilterChip(
                    label: Text(opt.$2),
                    selected: _statusFilter == opt.$1,
                    onSelected: (_) {
                      setState(() => _statusFilter = opt.$1);
                      _loadOrders();
                    },
                  ),
                );
              }).toList(),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            child: Row(
              children: [
                Text('العدد: ${_orders.length}', style: TextStyle(fontSize: 12, color: Colors.grey.shade600, fontWeight: FontWeight.w700)),
                if (deliveredCount > 0) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                    decoration: BoxDecoration(
                      color: AppTheme.success.withOpacity(0.14),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text('✓ موصّل: $deliveredCount', style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: AppTheme.success)),
                  ),
                ],
                if (dupCount > 0) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                    decoration: BoxDecoration(
                      color: AppTheme.danger.withOpacity(0.14),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text('⚠ مكرر: $dupCount', style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: AppTheme.danger)),
                  ),
                ],
                const Spacer(),
                Text('الإجمالي: ${Fmt.money(totalSum)}', style: const TextStyle(fontSize: 12.5, color: AppTheme.primary, fontWeight: FontWeight.w800)),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    onRefresh: _loadOrders,
                    child: _orders.isEmpty
                        ? const Center(child: Text('لا توجد طلبات مطابقة'))
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(12, 2, 12, 84),
                            itemCount: _orders.length,
                            itemBuilder: (_, i) {
                              final o = _orders[i];
                              final oid = Fmt.toInt(o['id']);
                              final st = (o['status'] ?? '').toString().trim();
                              final stCol = _statusColor(st);
                              final isDelivered = OrderUiHelpers.isDeliveredStatus(st);
                              final dupIds = dupMap[oid] ?? const <int>[];
                              final isDup = dupIds.isNotEmpty;
                              final pay = OrderUiHelpers.resolvePaymentDetails(o, _wallets);
                              final isDark = Theme.of(context).brightness == Brightness.dark;

                              return Card(
                                color: isDelivered
                                    ? (isDark ? AppTheme.success.withOpacity(0.14) : const Color(0xFFF0FDF4))
                                    : (isDup ? (isDark ? AppTheme.danger.withOpacity(0.1) : const Color(0xFFFFF7ED)) : null),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  side: BorderSide(
                                    color: isDelivered
                                        ? AppTheme.success.withOpacity(0.55)
                                        : (isDup ? AppTheme.danger.withOpacity(0.55) : Colors.grey.withOpacity(0.16)),
                                    width: (isDelivered || isDup) ? 1.4 : 1,
                                  ),
                                ),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(16),
                                  onTap: () => _openOrderSheet(o, duplicateOfIds: dupIds),
                                  child: Padding(
                                    padding: const EdgeInsets.all(13),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Text(
                                              '#$oid',
                                              style: TextStyle(
                                                fontWeight: FontWeight.w900,
                                                color: isDelivered ? AppTheme.success : AppTheme.primary,
                                              ),
                                            ),
                                            if (isDup) ...[
                                              const SizedBox(width: 5),
                                              Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                                decoration: BoxDecoration(
                                                  color: AppTheme.danger,
                                                  borderRadius: BorderRadius.circular(6),
                                                ),
                                                child: const Row(
                                                  mainAxisSize: MainAxisSize.min,
                                                  children: [
                                                    Icon(Icons.warning_amber_rounded, color: Colors.white, size: 11),
                                                    SizedBox(width: 2),
                                                    Text(
                                                      'مكرر',
                                                      style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w900),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ],
                                            if ((o['order_source'] ?? '').toString().toLowerCase() == 'store' ||
                                                o['external_store_order_id'] != null) ...[
                                              const SizedBox(width: 5),
                                              Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                                                decoration: BoxDecoration(
                                                  color: const Color(0xFFEA580C).withOpacity(0.14),
                                                  borderRadius: BorderRadius.circular(6),
                                                ),
                                                child: Text(
                                                  '🛍️ متجر #${o['external_store_order_id'] ?? ''}',
                                                  style: const TextStyle(
                                                    color: Color(0xFFEA580C),
                                                    fontSize: 10,
                                                    fontWeight: FontWeight.w900,
                                                  ),
                                                ),
                                              ),
                                            ],
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text((o['customer_name'] ?? '').toString(),
                                                  maxLines: 1, overflow: TextOverflow.ellipsis,
                                                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                                            ),
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                                              decoration: BoxDecoration(
                                                color: isDelivered ? AppTheme.success : stCol.withOpacity(0.14),
                                                borderRadius: BorderRadius.circular(999),
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  if (isDelivered) ...[
                                                    const Icon(Icons.check_circle, color: Colors.white, size: 12),
                                                    const SizedBox(width: 3),
                                                  ],
                                                  Text(
                                                    st,
                                                    style: TextStyle(
                                                      color: isDelivered ? Colors.white : stCol,
                                                      fontSize: 11,
                                                      fontWeight: FontWeight.w800,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          '${o['customer_phone'] ?? ''} • ${o['governorate'] ?? ''} ${o['customer_address'] ?? ''}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(fontSize: 12.5, color: Colors.grey.shade600),
                                        ),
                                        const SizedBox(height: 6),
                                        Row(
                                          children: [
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                              decoration: BoxDecoration(
                                                color: (pay.isPrepaid || pay.isMixed ? AppTheme.purple : Colors.blueGrey).withOpacity(0.12),
                                                borderRadius: BorderRadius.circular(6),
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Icon(
                                                    pay.isPrepaid || pay.isMixed
                                                        ? Icons.account_balance_wallet_outlined
                                                        : Icons.payments_outlined,
                                                    size: 12,
                                                    color: pay.isPrepaid || pay.isMixed ? AppTheme.purple : Colors.blueGrey,
                                                  ),
                                                  const SizedBox(width: 4),
                                                  Text(
                                                    pay.shortBadgeText,
                                                    style: TextStyle(
                                                      fontSize: 10.5,
                                                      fontWeight: FontWeight.w800,
                                                      color: pay.isPrepaid || pay.isMixed ? AppTheme.purple : Colors.blueGrey,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                'المندوب: ${o['driver_name'] ?? 'غير مسند'}',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                                              ),
                                            ),
                                            Text(
                                              pay.remaining > 0 && pay.paid > 0
                                                  ? '${Fmt.money(pay.total)} (متبقي ${Fmt.money(pay.remaining)})'
                                                  : Fmt.money(pay.total),
                                              style: TextStyle(
                                                fontWeight: FontWeight.w900,
                                                fontSize: 13,
                                                color: isDelivered ? AppTheme.success : AppTheme.primary,
                                              ),
                                            ),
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
          StoreInboxView(
            onOrderApproved: _loadOrders,
            onEditInAddOrder: (storeOrderId) async {
              final saved = await Navigator.of(context).push<bool>(
                MaterialPageRoute(builder: (_) => AddOrderScreen(initialStoreOrderId: storeOrderId)),
              );
              if (saved == true) {
                _loadOrders();
                StoreInboxController.instance.refreshPendingCount();
              }
            },
          ),
        ],
      ),
    );
  }
}

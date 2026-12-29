import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../core/local_store.dart';
import '../widgets/product_type_badge.dart';
import '../widgets/quick_toast.dart';

/// Shared helper to send one or multiple products to the online store inbox
/// via `POST /api/products/send-to-store`.
class StoreProductSender {
  static bool canManageOrViewProducts() {
    final u = ApiClient.instance.currentUser;
    if (u == null) return true;
    final role = (u['role'] ?? u['user_role'] ?? '').toString().trim().toLowerCase();
    if (role == 'admin' || role == 'owner' || role == 'superadmin' || role == 'manager') {
      return true;
    }
    final perms = u['permissions'];
    if (perms is Map) {
      if (perms['products'] == false || perms['view_products'] == false) return false;
      if (perms.containsKey('manage_products') && perms['manage_products'] == false && perms['view_products'] != true) {
        return false;
      }
    } else if (perms is List && perms.isNotEmpty) {
      final set = perms.map((e) => e.toString().toLowerCase()).toSet();
      if (set.contains('all') || set.contains('*')) return true;
      final hasProdPerm = set.any((p) =>
          p.contains('product') || p.contains('inventory') || p.contains('catalog') || p.contains('store'));
      if (!hasProdPerm) return false;
    }
    return true;
  }

  static Future<Map<String, dynamic>> sendToStore(
    BuildContext context, {
    int? productId,
    List<int>? productIds,
  }) async {
    final body = <String, dynamic>{
      if (productIds != null && productIds.isNotEmpty)
        'product_ids': productIds
      else if (productId != null)
        'product_id': productId,
    };

    try {
      final res = await ApiClient.instance.post(
        '/api/products/send-to-store',
        body,
        bypassCircuit: true,
      );

      final items = (res is Map && res['items'] is List)
          ? (res['items'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
          : <Map<String, dynamic>>[];

      if (!context.mounted) return {'ok': true, 'items': items};

      if (items.length == 1) {
        final it = items.first;
        final st = (it['status'] ?? '').toString().trim().toLowerCase();
        if (st == 'queued') {
          QuickToast.show(context, '✅ تم إرسال المنتج إلى شاشة وارد المتجر الإلكتروني');
        } else if (st == 'updated_pending') {
          QuickToast.show(context, '✅ تم تحديث بيانات المنتج في شاشة وارد المتجر');
        } else if (st == 'already_in_store') {
          final storePid = (it['store_product_id'] ?? '').toString();
          QuickToast.show(context, 'ℹ️ المنتج منشور مسبقاً في المتجر (#$storePid)');
        } else if (st == 'error' || st == 'failed') {
          final errMsg = (it['error'] ?? it['message'] ?? 'تعذر إرسال المنتج').toString();
          QuickToast.show(context, errMsg, isError: true);
        } else {
          final msg = (res is Map ? (res['message'] ?? '') : '').toString().trim();
          QuickToast.show(context, msg.isNotEmpty ? msg : '✅ تمت معالجة إرسال المنتج للمتجر');
        }
      } else if (items.length > 1) {
        int queued = 0;
        int updated = 0;
        int already = 0;
        int failed = 0;
        for (final it in items) {
          final st = (it['status'] ?? '').toString().trim().toLowerCase();
          if (st == 'queued') {
            queued++;
          } else if (st == 'updated_pending') {
            updated++;
          } else if (st == 'already_in_store') {
            already++;
          } else {
            failed++;
          }
        }
        final parts = <String>[
          if (queued > 0) 'أُرسل $queued',
          if (updated > 0) 'حُدّث $updated',
          if (already > 0) 'منشور مسبقاً $already',
          if (failed > 0) 'فشل $failed',
        ];
        QuickToast.show(
          context,
          '✅ نتيجة الإرسال للمتجر: ${parts.join(' • ')}',
          isError: failed > 0 && queued == 0 && updated == 0,
        );
      } else {
        QuickToast.show(context, '✅ تم إرسال الطلب إلى المتجر الإلكتروني');
      }

      return {'ok': true, 'items': items};
    } catch (e) {
      String errMsg = 'تعذر إرسال المنتج للمتجر';
      if (e is ApiException) {
        if (e.body is Map && (e.body['error'] ?? e.body['message']) != null) {
          errMsg = (e.body['error'] ?? e.body['message']).toString();
        } else if (e.message.isNotEmpty) {
          errMsg = e.message;
        }
      } else {
        errMsg = e.toString().replaceFirst('Exception: ', '');
      }
      if (context.mounted) {
        QuickToast.show(context, errMsg, isError: true);
      }
      return {'ok': false, 'error': errMsg};
    }
  }
}

class ProductsScreen extends StatefulWidget {
  const ProductsScreen({super.key});

  @override
  State<ProductsScreen> createState() => _ProductsScreenState();
}

class _ProductsScreenState extends State<ProductsScreen> {
  final _searchCtrl = TextEditingController();
  List<Map<String, dynamic>> _products = [];
  bool _loading = true;
  bool _showCost = true;
  String _filter = 'all'; // all | in_stock | out_of_stock | variants | bundles

  bool _selectionMode = false;
  final Set<int> _selectedIds = {};
  final Set<int> _sendingIds = {};
  bool _batchSending = false;

  bool get _canAccessProducts => StoreProductSender.canManageOrViewProducts();

  @override
  void initState() {
    super.initState();
    _loadProducts();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  static String _normAr(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[\u064B-\u065F\u0670]'), '')
      .replaceAll(RegExp(r'[إأآا]'), 'ا')
      .replaceAll('ة', 'ه')
      .replaceAll('ى', 'ي')
      .trim();

  static Uint8List? _decodeDataUri(String raw) {
    final comma = raw.indexOf(',');
    if (comma < 0 || comma >= raw.length - 1) return null;
    try {
      return base64Decode(raw.substring(comma + 1).trim());
    } catch (_) {
      return null;
    }
  }

  static Widget _buildThumb(String? rawUrl, {double size = 48}) {
    final s = (rawUrl ?? '').trim();
    if (s.isEmpty) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: AppTheme.primary.withOpacity(0.08),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(Icons.inventory_2_outlined, size: size * 0.48, color: AppTheme.primary),
      );
    }
    if (s.startsWith('data:image')) {
      final bytes = _decodeDataUri(s);
      if (bytes != null) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Image.memory(bytes, width: size, height: size, fit: BoxFit.cover),
        );
      }
    }
    final resolved = (s.startsWith('http://') || s.startsWith('https://'))
        ? s
        : '${ApiClient.instance.activeBaseUrl}${s.startsWith('/') ? s : '/$s'}';
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Image.network(
        resolved,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => Container(
          width: size,
          height: size,
          color: AppTheme.primary.withOpacity(0.08),
          child: Icon(Icons.image_outlined, size: size * 0.48, color: AppTheme.primary),
        ),
      ),
    );
  }

  Future<void> _loadProducts({bool forceRemote = false}) async {
    await LocalDataStore.instance.init();
    if (LocalDataStore.instance.products.isNotEmpty && mounted) {
      setState(() {
        _products = List<Map<String, dynamic>>.from(LocalDataStore.instance.products);
        _loading = false;
      });
    }
    try {
      final res = await ApiClient.instance.get(
        '/products',
        query: {'limit': 2000},
        bypassCircuit: forceRemote,
      );
      final list = ApiClient.extractList(res, ['products', 'data', 'items']);
      if (list.isNotEmpty) {
        await LocalDataStore.instance.replaceProducts(list);
        if (mounted) {
          setState(() {
            _products = List<Map<String, dynamic>>.from(LocalDataStore.instance.products);
            _loading = false;
          });
        }
      } else if (mounted) {
        setState(() => _loading = false);
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<Map<String, dynamic>> get _filteredProducts {
    final q = _searchCtrl.text.trim();
    final normQ = _normAr(q);
    final rawQ = q.toLowerCase();

    return _products.where((p) {
      if (_filter == 'in_stock' && effectiveProductStock(p) <= 0) return false;
      if (_filter == 'out_of_stock' && effectiveProductStock(p) > 0) return false;
      if (_filter == 'variants' && !isTruthyFlag(p['is_set'])) return false;
      if (_filter == 'bundles' && !isBundleProduct(p)) return false;

      if (q.isEmpty) return true;
      final name = _normAr((p['name'] ?? '').toString());
      final bc = (p['barcode'] ?? '').toString().toLowerCase();
      final code = (p['product_code'] ?? p['sku'] ?? p['code'] ?? '').toString().toLowerCase();
      return name.contains(normQ) || bc.contains(rawQ) || code.contains(rawQ);
    }).toList();
  }

  Future<void> _sendSingleProduct(int productId) async {
    if (_sendingIds.contains(productId)) return;
    setState(() => _sendingIds.add(productId));
    try {
      await StoreProductSender.sendToStore(context, productId: productId);
    } finally {
      if (mounted) setState(() => _sendingIds.remove(productId));
    }
  }

  Future<void> _sendSelectedBatch() async {
    if (_batchSending || _selectedIds.isEmpty) return;
    setState(() => _batchSending = true);
    try {
      final ids = _selectedIds.toList();
      final res = await StoreProductSender.sendToStore(context, productIds: ids);
      if (res['ok'] == true && mounted) {
        setState(() {
          _selectedIds.clear();
          _selectionMode = false;
        });
      }
    } finally {
      if (mounted) setState(() => _batchSending = false);
    }
  }

  void _openProductDetails(Map<String, dynamic> p) {
    final pid = Fmt.toInt(p['id']);
    final name = (p['name'] ?? 'منتج #$pid').toString();
    final price = Fmt.toDouble(p['sale_price'] ?? p['sell_price'] ?? p['price']);
    final cost = Fmt.toDouble(p['cost_price'] ?? p['cost'] ?? p['purchase_price']);
    final stock = effectiveProductStock(p);
    final code = (p['product_code'] ?? p['sku'] ?? '').toString().trim();
    final barcode = (p['barcode'] ?? '').toString().trim();
    final desc = (p['description'] ?? p['notes'] ?? '').toString().trim();
    final imgUrl = (p['image_url'] ?? p['image'] ?? '').toString();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final isSending = _sendingIds.contains(pid);
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildThumb(imgUrl, size: 68),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
                              const SizedBox(height: 4),
                              ProductTypeBadge(product: p),
                              if (code.isNotEmpty || barcode.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Text(
                                    [
                                      if (code.isNotEmpty) 'الكود: $code',
                                      if (barcode.isNotEmpty) 'الباركود: $barcode',
                                    ].join(' • '),
                                    style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Theme.of(ctx).colorScheme.surfaceContainerHighest.withOpacity(0.35),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceAround,
                        children: [
                          _statCol('سعر البيع', Fmt.money(price), AppTheme.primary),
                          if (_showCost) _statCol('سعر الشراء', Fmt.money(cost), AppTheme.warning),
                          _statCol('الرصيد المتاح', Fmt.qty(stock), stock > 0 ? AppTheme.success : AppTheme.danger),
                        ],
                      ),
                    ),
                    if (desc.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(desc, style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700)),
                    ],
                    const SizedBox(height: 16),
                    if (_canAccessProducts)
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF16A34A),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          onPressed: isSending
                              ? null
                              : () async {
                                  setSheet(() => _sendingIds.add(pid));
                                  if (mounted) setState(() {});
                                  try {
                                    await StoreProductSender.sendToStore(context, productId: pid);
                                  } finally {
                                    _sendingIds.remove(pid);
                                    if (ctx.mounted) setSheet(() {});
                                    if (mounted) setState(() {});
                                  }
                                },
                          icon: isSending
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white),
                                )
                              : const Icon(Icons.storefront_rounded, size: 20),
                          label: Text(
                            isSending ? 'جاري الإرسال للمتجر...' : 'إرسال للمتجر الإلكتروني',
                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _statCol(String label, String value, Color color) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
        const SizedBox(height: 3),
        Text(value, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: color)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_canAccessProducts) {
      return Scaffold(
        appBar: AppBar(title: const Text('إدارة المنتجات')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.lock_outline, size: 54, color: Colors.grey),
                SizedBox(height: 10),
                Text('ليس لديك صلاحية عرض أو إدارة المنتجات', style: TextStyle(fontWeight: FontWeight.w800)),
              ],
            ),
          ),
        ),
      );
    }

    final list = _filteredProducts;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          _selectionMode ? 'تحديد متعدد (${_selectedIds.length})' : 'قائمة المنتجات (${list.length})',
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
        ),
        actions: [
          IconButton(
            tooltip: _selectionMode ? 'إلغاء التحديد المتعدد' : 'تحديد عدة منتجات للإرسال',
            icon: Icon(_selectionMode ? Icons.close : Icons.checklist_rounded),
            onPressed: () {
              setState(() {
                _selectionMode = !_selectionMode;
                if (!_selectionMode) _selectedIds.clear();
              });
            },
          ),
          IconButton(
            tooltip: _showCost ? 'إخفاء سعر الشراء' : 'إظهار سعر الشراء',
            icon: Icon(_showCost ? Icons.visibility : Icons.visibility_off_outlined),
            onPressed: () => setState(() => _showCost = !_showCost),
          ),
          IconButton(
            tooltip: 'تحديث المنتجات',
            icon: const Icon(Icons.refresh),
            onPressed: () => _loadProducts(forceRemote: true),
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
            color: Theme.of(context).cardColor,
            child: Column(
              children: [
                TextField(
                  controller: _searchCtrl,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: 'ابحث بالاسم أو الكود أو الباركود...',
                    prefixIcon: const Icon(Icons.search, size: 20),
                    isDense: true,
                    suffixIcon: _searchCtrl.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear, size: 18),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() {});
                            },
                          )
                        : null,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final opt in const <(String, String)>[
                        ('all', 'الكل'),
                        ('in_stock', 'متوفر'),
                        ('out_of_stock', 'نافد'),
                        ('variants', 'أطقم / أشكال'),
                        ('bundles', 'عروض'),
                      ])
                        Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(opt.$2, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                            selected: _filter == opt.$1,
                            onSelected: (_) => setState(() => _filter = opt.$1),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : list.isEmpty
                    ? const Center(child: Text('لا توجد منتجات مطابقة', style: TextStyle(color: Colors.grey)))
                    : RefreshIndicator(
                        onRefresh: () => _loadProducts(forceRemote: true),
                        child: ListView.separated(
                          padding: const EdgeInsets.fromLTRB(12, 10, 12, 80),
                          itemCount: list.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 8),
                          itemBuilder: (_, i) {
                            final p = list[i];
                            final pid = Fmt.toInt(p['id']);
                            final name = (p['name'] ?? 'منتج #$pid').toString();
                            final price = Fmt.toDouble(p['sale_price'] ?? p['sell_price'] ?? p['price']);
                            final cost = Fmt.toDouble(p['cost_price'] ?? p['cost'] ?? p['purchase_price']);
                            final stock = effectiveProductStock(p);
                            final imgUrl = (p['image_url'] ?? p['image'] ?? '').toString();
                            final isSending = _sendingIds.contains(pid);
                            final isSelected = _selectedIds.contains(pid);

                            return Card(
                              margin: EdgeInsets.zero,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                                side: BorderSide(
                                  color: isSelected ? const Color(0xFF16A34A) : Colors.grey.withOpacity(0.18),
                                  width: isSelected ? 1.5 : 1,
                                ),
                              ),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(14),
                                onLongPress: () {
                                  setState(() {
                                    _selectionMode = true;
                                    _selectedIds.add(pid);
                                  });
                                },
                                onTap: () {
                                  if (_selectionMode) {
                                    setState(() {
                                      if (isSelected) {
                                        _selectedIds.remove(pid);
                                      } else {
                                        _selectedIds.add(pid);
                                      }
                                    });
                                  } else {
                                    _openProductDetails(p);
                                  }
                                },
                                child: Padding(
                                  padding: const EdgeInsets.all(10),
                                  child: Row(
                                    children: [
                                      if (_selectionMode)
                                        Checkbox(
                                          visualDensity: VisualDensity.compact,
                                          activeColor: const Color(0xFF16A34A),
                                          value: isSelected,
                                          onChanged: (v) {
                                            setState(() {
                                              if (v == true) {
                                                _selectedIds.add(pid);
                                              } else {
                                                _selectedIds.remove(pid);
                                              }
                                            });
                                          },
                                        ),
                                      _buildThumb(imgUrl, size: 48),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              children: [
                                                Flexible(
                                                  child: Text(
                                                    name,
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                                                  ),
                                                ),
                                                if (isTruthyFlag(p['is_set']) || isBundleProduct(p)) ...[
                                                  const SizedBox(width: 5),
                                                  ProductTypeBadge(product: p, compact: true),
                                                ],
                                              ],
                                            ),
                                            const SizedBox(height: 3),
                                            Wrap(
                                              spacing: 8,
                                              runSpacing: 2,
                                              children: [
                                                Text(
                                                  Fmt.money(price),
                                                  style: const TextStyle(
                                                    fontWeight: FontWeight.w900,
                                                    fontSize: 12.5,
                                                    color: AppTheme.primary,
                                                  ),
                                                ),
                                                if (_showCost && cost > 0)
                                                  Text(
                                                    'شراء: ${Fmt.money(cost)}',
                                                    style: const TextStyle(
                                                      fontSize: 11,
                                                      fontWeight: FontWeight.w700,
                                                      color: AppTheme.warning,
                                                    ),
                                                  ),
                                                Text(
                                                  'متاح: ${Fmt.qty(stock)}',
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w800,
                                                    color: stock > 0 ? AppTheme.success : AppTheme.danger,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      FilledButton.tonalIcon(
                                        style: FilledButton.styleFrom(
                                          backgroundColor: const Color(0xFF16A34A).withOpacity(0.14),
                                          foregroundColor: const Color(0xFF15803D),
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                          visualDensity: VisualDensity.compact,
                                        ),
                                        onPressed: isSending ? null : () => _sendSingleProduct(pid),
                                        icon: isSending
                                            ? const SizedBox(
                                                width: 14,
                                                height: 14,
                                                child: CircularProgressIndicator(
                                                  strokeWidth: 2,
                                                  color: Color(0xFF15803D),
                                                ),
                                              )
                                            : const Icon(Icons.storefront_rounded, size: 16),
                                        label: const Text(
                                          'إرسال للمتجر',
                                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
                                        ),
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
      bottomNavigationBar: _selectionMode && _selectedIds.isNotEmpty
          ? SafeArea(
              child: Container(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                decoration: BoxDecoration(
                  color: Theme.of(context).cardColor,
                  boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.08), blurRadius: 8, offset: const Offset(0, -2))],
                ),
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF16A34A),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: _batchSending ? null : _sendSelectedBatch,
                  icon: _batchSending
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white),
                        )
                      : const Icon(Icons.cloud_upload_outlined, size: 20),
                  label: Text(
                    _batchSending
                        ? 'جاري إرسال ${_selectedIds.length} منتج...'
                        : 'إرسال المحدد للمتجر (${_selectedIds.length})',
                    style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14),
                  ),
                ),
              ),
            )
          : null,
    );
  }
}

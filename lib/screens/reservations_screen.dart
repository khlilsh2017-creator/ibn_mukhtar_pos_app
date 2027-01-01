import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../core/local_store.dart';
import '../core/pdf_invoice_service.dart';
import '../widgets/image_annotator_dialog.dart';
import '../widgets/product_type_badge.dart';
import '../widgets/quick_toast.dart';

class _RsvCartLine {
  final int productId;
  final String name;
  double quantity;
  double unitPrice;
  double cost;
  double discount;
  String note;
  final int? variantId;
  final String? variantLabel;
  final String? saleMode;
  final String imageUrl;
  final double availableStock;
  final bool isInventoried;
  final bool isBarcodeVerified;
  final bool isArchived;

  _RsvCartLine({
    required this.productId,
    required this.name,
    required this.unitPrice,
    this.cost = 0,
    this.quantity = 1,
    this.discount = 0,
    this.note = '',
    this.variantId,
    this.variantLabel,
    this.saleMode,
    this.imageUrl = '',
    this.availableStock = 0,
    this.isInventoried = false,
    this.isBarcodeVerified = false,
    this.isArchived = false,
  });

  double get netUnit => (unitPrice - discount).clamp(0.0, double.infinity);
  double get lineTotal => netUnit * quantity;
}

class ReservationsScreen extends StatefulWidget {
  final int initialTab;

  const ReservationsScreen({super.key, this.initialTab = 0});

  @override
  State<ReservationsScreen> createState() => _ReservationsScreenState();
}

class _ReservationsScreenState extends State<ReservationsScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final Random _rng = Random();

  // ---- Shared Catalog & Wallets ----
  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _customers = [];
  List<Map<String, dynamic>> _wallets = [];

  // ---- Tab 0: Create / Edit Reservation State ----
  int? _editingReservationId;
  String? _editingReservationNumber;
  int? _selectedCustomerId;
  final _custNameCtrl = TextEditingController();
  final _custPhoneCtrl = TextEditingController();
  final _custAddrCtrl = TextEditingController();
  final _custSearchCtrl = TextEditingController();
  bool _showCustDropdown = false;

  final _prodSearchCtrl = TextEditingController();
  bool _showProdDropdown = false;
  final List<_RsvCartLine> _cart = [];

  // Inline live barcode scanner
  bool _scannerOpen = false;
  bool _scannerPaused = false;
  bool _scannerTorch = false;
  MobileScannerController? _scannerCtrl;
  String? _lastScanCode;
  DateTime? _lastScanAt;

  // Reservation options & deposit
  int? _expiryHours = 48; // null = مفتوح بدون انتهاء
  bool _confirmNow = true;
  bool _appendToOpen = false;
  final _depositCtrl = TextEditingController();
  String _depositMethod = 'cash'; // cash | wallet
  int? _depositWalletId;
  final _depositRefCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  final List<String> _reservationImages = [];
  bool _showCost = true;
  bool _submitting = false;

  // ---- Tab 1: Manage Reservations State ----
  bool _loadingList = false;
  String? _listError;
  String _statusFilter = 'open'; // open | all | pending_reserve | confirmed | partial_converted | converted | cancelled | expired
  final _listSearchCtrl = TextEditingController();
  Timer? _searchDebounce;
  List<Map<String, dynamic>> _reservations = [];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 2,
      vsync: this,
      initialIndex: widget.initialTab.clamp(0, 1),
    );
    _tabController.addListener(() {
      if (!_tabController.indexIsChanging && _tabController.index == 1) {
        _loadReservations(silent: _reservations.isNotEmpty);
      }
      if (_tabController.index != 0 && _scannerOpen) {
        _closeScanner();
      }
      if (mounted) setState(() {});
    });
    _bootstrapData();
  }

  @override
  void dispose() {
    _closeScanner();
    _searchDebounce?.cancel();
    _tabController.dispose();
    _custNameCtrl.dispose();
    _custPhoneCtrl.dispose();
    _custAddrCtrl.dispose();
    _custSearchCtrl.dispose();
    _prodSearchCtrl.dispose();
    _depositCtrl.dispose();
    _depositRefCtrl.dispose();
    _notesCtrl.dispose();
    _listSearchCtrl.dispose();
    super.dispose();
  }

  Future<void> _bootstrapData() async {
    await LocalDataStore.instance.init();
    if (mounted) {
      setState(() {
        _products = LocalDataStore.instance.products;
        _customers = LocalDataStore.instance.customers;
        _wallets = LocalDataStore.instance.wallets;
      });
    }
    unawaited(ApiClient.instance.fetchProductsProgressive(
      onUpdate: (items, _, __) {
        if (!mounted) return;
        setState(() => _products = items);
      },
    ));
    unawaited(_loadWalletsAndCustomers());
    unawaited(_loadReservations(silent: false));
  }

  Future<void> _loadWalletsAndCustomers() async {
    try {
      final results = await Future.wait([
        ApiClient.instance.get('/wallets').catchError((_) => null),
        ApiClient.instance.get('/online-customers', query: {'limit': 200}).catchError((_) => null),
      ]);
      if (!mounted) return;
      final wList = ApiClient.extractList(results[0], ['wallets', 'data', 'rows']);
      final cList = ApiClient.extractList(results[1], ['customers', 'data', 'rows']);
      setState(() {
        if (wList.isNotEmpty) _wallets = wList;
        if (cList.isNotEmpty) _customers = cList;
      });
    } catch (_) {}
  }

  Future<void> _loadReservations({bool silent = false}) async {
    if (!silent && mounted) {
      setState(() {
        _loadingList = true;
        _listError = null;
      });
    }
    try {
      final q = <String, dynamic>{'status': _statusFilter};
      final srch = _listSearchCtrl.text.trim();
      if (srch.isNotEmpty) q['search'] = srch;
      final res = await ApiClient.instance.get('/online-reservations', query: q);
      final list = ApiClient.extractList(res, ['reservations', 'data', 'rows']);
      if (!mounted) return;
      setState(() {
        _reservations = list;
        _loadingList = false;
        _listError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingList = false;
        _listError = e.toString();
      });
    }
  }

  // ---- Inline Barcode Scanner ----
  void _toggleScanner() {
    if (_scannerOpen) {
      _closeScanner();
    } else {
      _scannerCtrl = MobileScannerController(
        detectionSpeed: DetectionSpeed.normal,
        facing: CameraFacing.back,
      );
      setState(() {
        _scannerOpen = true;
        _scannerPaused = false;
        _scannerTorch = false;
      });
    }
  }

  void _closeScanner() {
    _scannerCtrl?.dispose();
    _scannerCtrl = null;
    if (mounted && _scannerOpen) {
      setState(() {
        _scannerOpen = false;
        _scannerPaused = false;
        _scannerTorch = false;
      });
    }
  }

  void _onBarcodeDetect(BarcodeCapture capture) {
    if (_scannerPaused) return;
    final raw = capture.barcodes
        .map((b) => (b.rawValue ?? '').trim())
        .firstWhere((v) => v.isNotEmpty, orElse: () => '');
    if (raw.isEmpty) return;
    final now = DateTime.now();
    if (_lastScanCode == raw &&
        _lastScanAt != null &&
        now.difference(_lastScanAt!).inMilliseconds < 1800) {
      return;
    }
    _lastScanCode = raw;
    _lastScanAt = now;

    final lower = raw.toLowerCase();
    final match = _products.cast<Map<String, dynamic>?>().firstWhere(
          (p) {
            if (p == null) return false;
            final bc = (p['barcode'] ?? '').toString().trim().toLowerCase();
            final code = (p['product_code'] ?? p['code'] ?? '').toString().trim().toLowerCase();
            return bc == lower || code == lower;
          },
          orElse: () => null,
        );
    if (match != null) {
      _addProductToCart(match);
      QuickToast.show(context, 'تمت إضافة: ${match['name'] ?? raw}');
    } else {
      QuickToast.show(context, 'لم يُعثر على منتج بالباركود: $raw', isError: true);
    }
  }

  // ---- Cart Helpers ----
  double get _cartTotal => _cart.fold(0.0, (s, l) => s + l.lineTotal);
  double get _cartCostTotal => _cart.fold(0.0, (s, l) => s + (l.cost * l.quantity));
  double get _cartExpectedProfit => _cartTotal - _cartCostTotal;
  double get _depositAmount => Fmt.toDouble(_depositCtrl.text);
  double get _remainingAfterDeposit => (_cartTotal - _depositAmount).clamp(0.0, double.infinity);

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

  static Widget _buildThumb(String? rawUrl, {double size = 44}) {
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

  static Widget _miniStatusChip(String label, Color color, IconData icon) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: color.withOpacity(0.35), width: 0.7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 10, color: color),
          const SizedBox(width: 2.5),
          Text(label, style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800, color: color)),
        ],
      ),
    );
  }

  static List<String> _parseImagesField(dynamic raw) {
    if (raw == null) return [];
    if (raw is List) {
      return raw.map((e) => e.toString().trim()).where((s) => s.isNotEmpty).toList();
    }
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          return decoded.map((e) => e.toString().trim()).where((s) => s.isNotEmpty).toList();
        }
      } catch (_) {}
    }
    return [];
  }

  static Future<void> _saveLocalRsvImages(int rid, List<String> images) async {
    if (rid <= 0) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = 'rsv_attached_images_v1_$rid';
      if (images.isEmpty) {
        await prefs.remove(key);
      } else {
        await prefs.setString(key, jsonEncode(images));
      }
    } catch (_) {}
  }

  static Future<List<String>> _loadLocalRsvImages(int rid) async {
    if (rid <= 0) return [];
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('rsv_attached_images_v1_$rid');
      return _parseImagesField(raw);
    } catch (_) {
      return [];
    }
  }

  Future<void> _pickReservationImages(ImageSource source) async {
    try {
      final picker = ImagePicker();
      if (source == ImageSource.gallery) {
        final pickedList = await picker.pickMultiImage(
          maxWidth: 1000,
          maxHeight: 1000,
          imageQuality: 76,
        );
        if (pickedList.isEmpty) return;
        final added = <String>[];
        for (final xf in pickedList) {
          if (_reservationImages.length + added.length >= 10) break;
          final bytes = await xf.readAsBytes();
          if (bytes.isNotEmpty) {
            added.add('data:image/jpeg;base64,${base64Encode(bytes)}');
          }
        }
        if (added.isNotEmpty && mounted) {
          setState(() => _reservationImages.addAll(added));
        }
      } else {
        final picked = await picker.pickImage(
          source: ImageSource.camera,
          maxWidth: 1000,
          maxHeight: 1000,
          imageQuality: 76,
        );
        if (picked == null) return;
        final bytes = await picked.readAsBytes();
        if (bytes.isNotEmpty && mounted) {
          if (_reservationImages.length >= 10) {
            QuickToast.show(context, 'الحد الأقصى 10 صور للحجز', isError: true);
            return;
          }
          setState(() => _reservationImages.add('data:image/jpeg;base64,${base64Encode(bytes)}'));
        }
      }
    } catch (e) {
      if (mounted) QuickToast.show(context, 'تعذر اختيار الصورة: $e', isError: true);
    }
  }

  Future<void> _openImagePreview(String img, {int? editIndex}) async {
    await showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                if (editIndex != null)
                  TextButton.icon(
                    onPressed: () async {
                      Navigator.pop(ctx);
                      final annotated = await ImageAnnotatorDialog.open(context, img);
                      if (annotated != null && annotated.isNotEmpty && mounted && editIndex < _reservationImages.length) {
                        setState(() => _reservationImages[editIndex] = annotated);
                      }
                    },
                    icon: const Icon(Icons.edit, color: Colors.amber, size: 18),
                    label: const Text('رسم / تعديل', style: TextStyle(color: Colors.amber, fontWeight: FontWeight.w700)),
                  )
                else
                  const SizedBox(width: 8),
                IconButton(
                  icon: const Icon(Icons.close, color: Colors.white),
                  onPressed: () => Navigator.pop(ctx),
                ),
              ],
            ),
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.72),
              child: InteractiveViewer(
                child: img.startsWith('data:image')
                    ? (() {
                        final b = _decodeDataUri(img);
                        return b != null
                            ? Image.memory(b, fit: BoxFit.contain)
                            : const Padding(
                                padding: EdgeInsets.all(24),
                                child: Text('تعذر عرض الصورة', style: TextStyle(color: Colors.white)),
                              );
                      })()
                    : Image.network(
                        (img.startsWith('http://') || img.startsWith('https://'))
                            ? img
                            : '${ApiClient.instance.activeBaseUrl}${img.startsWith('/') ? img : '/$img'}',
                        fit: BoxFit.contain,
                      ),
              ),
            ),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

  Future<void> _addProductToCart(Map<String, dynamic> p) async {
    final pid = Fmt.toInt(p['id']);
    if (pid <= 0) return;
    final name = (p['name'] ?? 'صنف #$pid').toString();
    final img = (p['image_url'] ?? p['image'] ?? '').toString();
    final isInv = isTruthyFlag(p['inventory_verified'] ?? p['is_stock_checked']);
    final isBar = isTruthyFlag(p['barcode_verified']);
    final isArch = isTruthyFlag(p['is_archived']);

    if (isTruthyFlag(p['is_set']) || isTruthyFlag(p['has_variants'])) {
      String effectiveMode = isIndependentVariants(p) ? 'variants' : 'set';
      try {
        final vRes = await ApiClient.instance.get('/products/$pid/variants');
        final variants = ApiClient.extractList(vRes, ['variants', 'data', 'items']);
        if (vRes is Map && vRes['variant_mode'] != null) {
          final rm = vRes['variant_mode'].toString().trim().toLowerCase();
          if (rm == 'variants' || rm == 'set') effectiveMode = rm;
        }
        final defPrice = (vRes is Map && vRes['default_price'] != null)
            ? Fmt.toDouble(vRes['default_price'])
            : null;
        if (variants.isNotEmpty && mounted) {
          final picked = await showProductVariantPicker(
            context,
            p,
            variants: variants,
            variantMode: effectiveMode,
            defaultPrice: defPrice,
          );
          if (picked == null) return;
          final sMode = (picked['sale_mode'] ?? 'size').toString();
          final int? vid = picked['variant_id'] != null ? Fmt.toInt(picked['variant_id']) : null;
          final vLabel = (picked['variant_label'] ?? '').toString();
          setState(() {
            final idx = _cart.indexWhere(
              (e) => e.productId == pid && e.variantId == vid && (e.saleMode ?? '') == sMode,
            );
            if (idx >= 0) {
              _cart[idx].quantity += 1;
            } else {
              _cart.add(_RsvCartLine(
                productId: pid,
                name: name,
                unitPrice: Fmt.toDouble(picked['unit_price']),
                cost: Fmt.toDouble(picked['cost']),
                quantity: 1,
                variantId: vid,
                variantLabel: vLabel,
                saleMode: sMode,
                imageUrl: img,
                availableStock: Fmt.toDouble(picked['stock']),
                isInventoried: isInv,
                isBarcodeVerified: isBar,
                isArchived: isArch,
              ));
            }
            _prodSearchCtrl.clear();
            _showProdDropdown = false;
          });
          return;
        }
        if (effectiveMode == 'variants') {
          if (mounted) {
            QuickToast.show(context, 'لا توجد أشكال متاحة لهذا الصنف — يتطلب اختيار شكل محدد', isError: true);
          }
          return;
        }
      } catch (_) {
        if (effectiveMode == 'variants') {
          if (mounted) {
            QuickToast.show(context, 'تعذر جلب أشكال هذا الصنف — يتطلب اختيار شكل محدد', isError: true);
          }
          return;
        }
      }
    }

    final price = Fmt.toDouble(p['sale_price'] ?? p['price'] ?? p['sell_price']);
    final cost = Fmt.toDouble(p['cost_price'] ?? p['cost'] ?? p['purchase_price']);
    final stock = effectiveProductStock(p);
    final reserved = Fmt.toDouble(p['reserved_quantity']);
    final avail = (stock - reserved).clamp(0.0, double.infinity);

    setState(() {
      final idx = _cart.indexWhere((e) => e.productId == pid && e.variantId == null && e.saleMode == null);
      if (idx >= 0) {
        _cart[idx].quantity += 1;
      } else {
        _cart.add(_RsvCartLine(
          productId: pid,
          name: name,
          unitPrice: price,
          cost: cost,
          quantity: 1,
          imageUrl: img,
          availableStock: avail,
          isInventoried: isInv,
          isBarcodeVerified: isBar,
          isArchived: isArch,
        ));
      }
      _prodSearchCtrl.clear();
      _showProdDropdown = false;
    });
  }

  void _editCartLineDialog(int index, {bool focusNote = false}) {
    final line = _cart[index];
    final qtyCtrl = TextEditingController(text: Fmt.qty(line.quantity));
    final priceCtrl = TextEditingController(text: line.unitPrice.toStringAsFixed(0));
    final discCtrl = TextEditingController(text: line.discount > 0 ? line.discount.toStringAsFixed(0) : '');
    final noteCtrl = TextEditingController(text: line.note);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final curPrice = Fmt.toDouble(priceCtrl.text, line.unitPrice);
          final curDisc = Fmt.toDouble(discCtrl.text, 0);
          final curQty = Fmt.toDouble(qtyCtrl.text, line.quantity);
          final netUnit = (curPrice - curDisc).clamp(0.0, double.infinity);
          final lineTotal = netUnit * curQty;
          final belowCost = line.cost > 0 && netUnit < line.cost;

          return Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 18),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      _buildThumb(line.imageUrl, size: 46),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(line.name, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900)),
                            VariantChipBadge(variantLabel: line.variantLabel, saleMode: line.saleMode),
                            if (_showCost && line.cost > 0)
                              Padding(
                                padding: const EdgeInsets.only(top: 3),
                                child: Text(
                                  'سعر الشراء (التكلفة): ${Fmt.money(line.cost)} • المتاح: ${Fmt.qty(line.availableStock)}',
                                  style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: AppTheme.warning),
                                ),
                              ),
                          ],
                        ),
                      ),
                      IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: qtyCtrl,
                          onChanged: (_) => setSheet(() {}),
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: InputDecoration(
                            labelText: 'الكمية',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: priceCtrl,
                          onChanged: (_) => setSheet(() {}),
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: InputDecoration(
                            labelText: 'سعر البيع',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: discCtrl,
                          onChanged: (_) => setSheet(() {}),
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: InputDecoration(
                            labelText: 'خصم للوحدة',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteCtrl,
                    autofocus: focusNote,
                    maxLines: 2,
                    decoration: InputDecoration(
                      labelText: 'ملاحظة خاصة بهذا المنتج (لون، مقاس، تغليف...)',
                      prefixIcon: const Icon(Icons.sticky_note_2_outlined, size: 20),
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                  if (belowCost) ...[
                    const SizedBox(height: 8),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: AppTheme.danger.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: AppTheme.danger.withOpacity(0.4)),
                      ),
                      child: Text(
                        '⚠ تنبيه: صافي سعر البيع (${Fmt.money(netUnit)}) أقل من سعر الشراء (${Fmt.money(line.cost)})',
                        style: const TextStyle(fontSize: 11.5, color: AppTheme.danger, fontWeight: FontWeight.w800),
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'إجمالي الصنف: ${Fmt.money(lineTotal)}',
                          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: AppTheme.primary),
                        ),
                      ),
                      FilledButton.icon(
                        onPressed: () {
                          final q = Fmt.toDouble(qtyCtrl.text, 1);
                          final pr = Fmt.toDouble(priceCtrl.text, line.unitPrice);
                          final dc = Fmt.toDouble(discCtrl.text, 0);
                          if (q <= 0) return;
                          setState(() {
                            line.quantity = q;
                            line.unitPrice = pr;
                            line.discount = dc.clamp(0.0, pr);
                            line.note = noteCtrl.text.trim();
                          });
                          Navigator.pop(ctx);
                        },
                        icon: const Icon(Icons.check, size: 18),
                        label: const Text('حفظ التعديلات'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _resetCreateForm() {
    setState(() {
      _editingReservationId = null;
      _editingReservationNumber = null;
      _selectedCustomerId = null;
      _custNameCtrl.clear();
      _custPhoneCtrl.clear();
      _custAddrCtrl.clear();
      _custSearchCtrl.clear();
      _showCustDropdown = false;
      _prodSearchCtrl.clear();
      _showProdDropdown = false;
      _cart.clear();
      _expiryHours = 48;
      _confirmNow = true;
      _appendToOpen = false;
      _depositCtrl.clear();
      _depositMethod = 'cash';
      _depositWalletId = null;
      _depositRefCtrl.clear();
      _notesCtrl.clear();
      _reservationImages.clear();
    });
  }

  Future<void> _loadReservationIntoEditForm(Map<String, dynamic> rsv) async {
    final rid = Fmt.toInt(rsv['id']);
    if (rid <= 0) return;
    Map<String, dynamic> full = rsv;
    try {
      final res = await ApiClient.instance.get('/online-reservations/$rid', bypassCircuit: true);
      if (res is Map && res['reservation'] is Map) {
        full = Map<String, dynamic>.from(res['reservation']);
      }
    } catch (_) {}

    final rawItems = (full['items'] is List) ? (full['items'] as List) : const [];
    final activeLines = <_RsvCartLine>[];
    for (final it in rawItems) {
      if (it is! Map) continue;
      if ((it['status'] ?? 'active').toString() != 'active') continue;
      final pid = Fmt.toInt(it['product_id']);
      final matchProd = _products.where((p) => Fmt.toInt(p['id']) == pid).toList();
      final mp = matchProd.isNotEmpty ? matchProd.first : null;
      activeLines.add(_RsvCartLine(
        productId: pid,
        name: (it['product_name'] ?? 'صنف').toString(),
        quantity: Fmt.toDouble(it['quantity'], 1),
        unitPrice: Fmt.toDouble(it['unit_price']),
        cost: mp != null ? Fmt.toDouble(mp['cost_price'] ?? mp['cost']) : Fmt.toDouble(it['cost_price'] ?? it['cost']),
        discount: Fmt.toDouble(it['discount']),
        note: (it['note'] ?? it['notes'] ?? '').toString(),
        variantId: it['variant_id'] != null ? Fmt.toInt(it['variant_id']) : null,
        variantLabel: (it['variant_label'] ?? it['variant_name'])?.toString(),
        saleMode: it['sale_mode']?.toString(),
        imageUrl: mp != null ? (mp['image_url'] ?? mp['image'] ?? '').toString() : '',
        availableStock: mp != null ? effectiveProductStock(mp) : 0,
        isInventoried: mp != null && isTruthyFlag(mp['inventory_verified'] ?? mp['is_stock_checked']),
        isBarcodeVerified: mp != null && isTruthyFlag(mp['barcode_verified']),
        isArchived: mp != null && isTruthyFlag(mp['is_archived']),
      ));
    }

    final srvImgs = _parseImagesField(full['images'] ?? full['order_images']);
    final locImgs = srvImgs.isNotEmpty ? srvImgs : await _loadLocalRsvImages(rid);

    if (!mounted) return;
    setState(() {
      _editingReservationId = rid;
      _editingReservationNumber = (full['reservation_number'] ?? '#$rid').toString();
      _selectedCustomerId = full['online_customer_id'] != null ? Fmt.toInt(full['online_customer_id']) : null;
      _custNameCtrl.text = (full['customer_name'] ?? '').toString();
      _custPhoneCtrl.text = (full['customer_phone'] ?? '').toString();
      _custAddrCtrl.text = (full['customer_address'] ?? '').toString();
      _notesCtrl.text = (full['notes'] ?? '').toString();
      _expiryHours = null;
      _cart
        ..clear()
        ..addAll(activeLines);
      _reservationImages
        ..clear()
        ..addAll(locImgs);
    });
    _tabController.animateTo(0);
    QuickToast.show(context, 'تم فتح الحجز ${_editingReservationNumber ?? ''} للتعديل');
  }

  Future<void> _submitReservation({bool forceOverride = false}) async {
    if (_submitting) return;
    final name = _custNameCtrl.text.trim();
    final phone = _custPhoneCtrl.text.trim();
    if (name.isEmpty && phone.isEmpty) {
      QuickToast.show(context, 'أدخل اسم العميل أو رقم الجوال أولاً', isError: true);
      return;
    }
    if (_cart.isEmpty) {
      QuickToast.show(context, 'أضف منتجاً واحداً على الأقل للحجز', isError: true);
      return;
    }

    final isEdit = _editingReservationId != null;
    final depAmt = isEdit ? 0.0 : _depositAmount;
    if (!isEdit && depAmt > 0 && _depositMethod == 'wallet' && (_depositWalletId == null || _depositWalletId! <= 0)) {
      QuickToast.show(context, 'اختر المحفظة الإلكترونية لاستلام العربون', isError: true);
      return;
    }

    setState(() => _submitting = true);
    final opId = 'rsv_${DateTime.now().millisecondsSinceEpoch}_${_rng.nextInt(900000) + 100000}';

    final itemsPayload = _cart.map((l) => <String, dynamic>{
          'product_id': l.productId,
          'product_name': l.name,
          'quantity': l.quantity,
          'unit_price': l.unitPrice,
          'original_price': l.unitPrice,
          'discount': l.discount,
          'item_discount': l.discount,
          if (l.note.isNotEmpty) 'note': l.note,
          if (l.note.isNotEmpty) 'notes': l.note,
          if (l.variantId != null) 'variant_id': l.variantId,
          if (l.variantLabel != null && l.variantLabel!.isNotEmpty) 'variant_label': l.variantLabel,
          if (l.saleMode != null && l.saleMode!.isNotEmpty) 'sale_mode': l.saleMode,
        }).toList();

    try {
      dynamic res;
      if (isEdit) {
        final body = <String, dynamic>{
          'customer_name': name.isNotEmpty ? name : phone,
          'customer_phone': phone,
          'customer_address': _custAddrCtrl.text.trim(),
          'notes': _notesCtrl.text.trim(),
          if (_expiryHours != null && _expiryHours! > 0) 'expires_hours': _expiryHours,
          if (_reservationImages.isNotEmpty) 'images': List<String>.from(_reservationImages),
          if (_reservationImages.isNotEmpty) 'order_images': List<String>.from(_reservationImages),
          'items': itemsPayload,
        };
        res = await ApiClient.instance.put(
          '/online-reservations/$_editingReservationId',
          body,
          operationId: opId,
          bypassCircuit: true,
        );
      } else {
        final body = <String, dynamic>{
          if (_selectedCustomerId != null && _selectedCustomerId! > 0) 'online_customer_id': _selectedCustomerId,
          'customer_name': name.isNotEmpty ? name : phone,
          'customer_phone': phone,
          'customer_address': _custAddrCtrl.text.trim(),
          'notes': _notesCtrl.text.trim(),
          'confirm_now': _confirmNow,
          'append_to_open': _appendToOpen,
          'idempotency_key': opId,
          if (forceOverride) 'force_override': true,
          if (_expiryHours != null && _expiryHours! > 0) 'expires_hours': _expiryHours,
          if (depAmt > 0) ...{
            'deposit_amount': depAmt,
            'deposit_payment_method': _depositMethod,
            if (_depositMethod == 'wallet') 'deposit_wallet_id': _depositWalletId,
            if (_depositMethod == 'wallet' && _depositRefCtrl.text.trim().isNotEmpty)
              'deposit_reference_no': _depositRefCtrl.text.trim(),
          },
          if (_reservationImages.isNotEmpty) 'images': List<String>.from(_reservationImages),
          if (_reservationImages.isNotEmpty) 'order_images': List<String>.from(_reservationImages),
          'items': itemsPayload,
        };
        res = await ApiClient.instance.post(
          '/online-reservations',
          body,
          operationId: opId,
          bypassCircuit: true,
        );
      }

      if (!mounted) return;
      final savedRsv = (res is Map && res['reservation'] is Map)
          ? Map<String, dynamic>.from(res['reservation'])
          : <String, dynamic>{
              'id': _editingReservationId ?? (res is Map ? res['id'] : null),
              'reservation_number': _editingReservationNumber ?? (res is Map ? res['reservation_number'] : null) ?? 'حجز جديد',
              'customer_name': name.isNotEmpty ? name : phone,
              'customer_phone': phone,
              'customer_address': _custAddrCtrl.text.trim(),
              'total_amount': _cartTotal,
              'deposit_amount': depAmt,
              'deposit_paid_method': depAmt > 0 ? _depositMethod : null,
              'status': _confirmNow ? 'confirmed' : 'pending_reserve',
              'notes': _notesCtrl.text.trim(),
            };
      if (savedRsv['items'] is! List || (savedRsv['items'] as List).isEmpty) {
        savedRsv['items'] = itemsPayload
            .map((it) => {
                  ...it,
                  'status': 'active',
                  'line_total': ((Fmt.toDouble(it['unit_price']) - Fmt.toDouble(it['discount'])).clamp(0.0, double.infinity)) *
                      Fmt.toDouble(it['quantity'], 1),
                })
            .toList();
      }
      if (Fmt.toDouble(savedRsv['total_amount']) <= 0) {
        savedRsv['total_amount'] = _cartTotal;
      }

      final savedId = Fmt.toInt(savedRsv['id']);
      if (savedId > 0) {
        await _saveLocalRsvImages(savedId, List<String>.from(_reservationImages));
      }
      _resetCreateForm();
      unawaited(_loadReservations(silent: true));
      _showPostSaveDialog(savedRsv, wasEdit: isEdit);
    } catch (e) {
      if (e is ApiException && e.body is Map && e.body['limit_exceeded'] == true && !forceOverride && mounted) {
        setState(() => _submitting = false);
        final overrideOk = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('تجاوز حد الحجز المسموح'),
            content: Text('${e.message}\n\nهل تريد تجاوز الحد وحفظ الحجز رغم ذلك؟'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: AppTheme.warning, foregroundColor: Colors.white),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('تجاوز وحفظ'),
              ),
            ],
          ),
        );
        if (overrideOk == true && mounted) {
          await _submitReservation(forceOverride: true);
        }
        return;
      }
      if (mounted) QuickToast.show(context, 'تعذر حفظ الحجز: $e', isError: true);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _exportReservationReceipt(Map<String, dynamic> rsvInput, {required String mode}) async {
    try {
      Map<String, dynamic> rsv = Map<String, dynamic>.from(rsvInput);
      final rid = Fmt.toInt(rsv['id']);
      if ((rsv['items'] is! List || (rsv['items'] as List).isEmpty) && rid > 0) {
        try {
          final fetched = await ApiClient.instance.get('/online-reservations/$rid', bypassCircuit: true);
          if (fetched is Map && fetched['reservation'] is Map) {
            rsv = Map<String, dynamic>.from(fetched['reservation']);
          }
        } catch (_) {}
      }
      final rawItems = (rsv['items'] is List) ? (rsv['items'] as List) : const [];
      final pdfItems = rawItems
          .whereType<Map>()
          .where((it) => (it['status'] ?? 'active').toString() == 'active')
          .map((it) {
            final qty = Fmt.toDouble(it['quantity'], 1);
            final up = Fmt.toDouble(it['unit_price']);
            final disc = Fmt.toDouble(it['discount']);
            final lt = Fmt.toDouble(it['line_total'], ((up - disc).clamp(0.0, double.infinity)) * qty);
            return <String, dynamic>{
              'name': (it['product_name'] ?? it['name'] ?? 'صنف').toString(),
              if ((it['variant_label'] ?? it['variant_name'] ?? '').toString().isNotEmpty)
                'variant_label': (it['variant_label'] ?? it['variant_name']).toString(),
              if ((it['sale_mode'] ?? '').toString().isNotEmpty) 'sale_mode': it['sale_mode'].toString(),
              if ((it['note'] ?? it['notes'] ?? '').toString().isNotEmpty)
                'note': (it['note'] ?? it['notes']).toString(),
              'quantity': qty,
              'unit_price': up,
              'discount': disc,
              'line_total': lt,
            };
          })
          .toList();

      final total = Fmt.toDouble(rsv['total_amount']);
      final dep = Fmt.toDouble(rsv['deposit_amount']);
      final rsvNo = (rsv['reservation_number'] ?? '#${rsv['id'] ?? ''}').toString();
      final bytes = await PdfInvoiceService.buildInvoicePdf(
        title: 'إيصال طلب حجز',
        refNumber: rsvNo,
        date: Fmt.dateShort(rsv['created_at'] ?? Fmt.todayIso()),
        customerName: (rsv['customer_name'] ?? '').toString(),
        customerPhone: (rsv['customer_phone'] ?? '').toString(),
        customerAddress: (rsv['customer_address'] ?? '').toString(),
        paymentMethod: dep > 0 ? ((rsv['deposit_paid_method'] ?? '').toString() == 'wallet' ? 'عربون (محفظة)' : 'عربون (نقداً)') : 'بدون عربون',
        statusText: _statusLabel((rsv['status'] ?? 'confirmed').toString()),
        items: pdfItems,
        total: total,
        paid: dep,
        notes: (rsv['notes'] ?? '').toString(),
        currency: 'ريال',
      );

      final safeName = 'reservation_${rsv['id'] ?? DateTime.now().millisecondsSinceEpoch}';
      if (mode == 'pdf') {
        final saved = await PdfInvoiceService.savePdfToDevice(bytes, safeName);
        if (mounted) {
          QuickToast.show(context, saved != null ? 'تم حفظ إيصال الحجز PDF في التنزيلات ✓' : 'تعذر حفظ ملف PDF', isError: saved == null);
        }
      } else if (mode == 'image') {
        final saved = await PdfInvoiceService.saveAndShareAsImage(bytes, safeName, share: false);
        if (mounted) {
          QuickToast.show(context, saved != null ? 'تم حفظ إيصال الحجز كصورة في المعرض ✓' : 'تعذر حفظ الصورة', isError: saved == null);
        }
      } else {
        await PdfInvoiceService.printPdf(bytes, 'إيصال حجز $rsvNo');
      }
    } catch (e) {
      if (mounted) QuickToast.show(context, 'خطأ في توليد الإيصال: $e', isError: true);
    }
  }

  void _showPostSaveDialog(Map<String, dynamic> rsv, {required bool wasEdit}) {
    final rsvNo = (rsv['reservation_number'] ?? '#${rsv['id'] ?? ''}').toString();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Row(
          children: [
            const Icon(Icons.check_circle, color: AppTheme.success, size: 26),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                wasEdit ? 'تم تحديث الحجز $rsvNo' : 'تم حفظ الحجز $rsvNo بنجاح',
                style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'الإجمالي: ${Fmt.money(Fmt.toDouble(rsv['total_amount']))} • العربون: ${Fmt.money(Fmt.toDouble(rsv['deposit_amount']))}',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _exportReservationReceipt(rsv, mode: 'pdf');
                    },
                    icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                    label: const Text('حفظ PDF'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _exportReservationReceipt(rsv, mode: 'image');
                    },
                    icon: const Icon(Icons.image_outlined, size: 18),
                    label: const Text('حفظ صورة'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _tabController.animateTo(1);
                      _loadReservations(silent: false);
                    },
                    icon: const Icon(Icons.list_alt, size: 18),
                    label: const Text('إدارة الحجوزات'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('حجز جديد'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ---- Status Helpers ----
  static String _statusLabel(String st) {
    switch (st) {
      case 'pending_reserve':
        return 'معلّق';
      case 'confirmed':
        return 'مؤكّد (محجوز)';
      case 'partial_converted':
        return 'محوّل جزئياً';
      case 'converted':
        return 'مكتمل / محوّل';
      case 'cancelled':
        return 'ملغى';
      case 'expired':
        return 'منتهي';
      default:
        return st;
    }
  }

  static Color _statusColor(String st) {
    switch (st) {
      case 'pending_reserve':
        return AppTheme.warning;
      case 'confirmed':
        return AppTheme.primary;
      case 'partial_converted':
        return AppTheme.purple;
      case 'converted':
        return AppTheme.success;
      case 'cancelled':
        return AppTheme.danger;
      case 'expired':
        return Colors.blueGrey;
      default:
        return Colors.grey;
    }
  }

  static bool _isOpenStatus(String st) =>
      st == 'pending_reserve' || st == 'confirmed' || st == 'partial_converted';

  // ---- Reservation Management Actions ----
  Future<void> _openReservationDetails(int rid) async {
    Map<String, dynamic>? rsv;
    try {
      final res = await ApiClient.instance.get('/online-reservations/$rid', bypassCircuit: true);
      if (res is Map && res['reservation'] is Map) {
        rsv = Map<String, dynamic>.from(res['reservation']);
      }
    } catch (e) {
      if (mounted) QuickToast.show(context, 'تعذر تحميل تفاصيل الحجز: $e', isError: true);
      return;
    }
    if (rsv == null || !mounted) return;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => _ReservationDetailSheet(
        initialReservation: rsv!,
        wallets: _wallets,
        products: _products,
        statusLabel: _statusLabel,
        statusColor: _statusColor,
        onExportReceipt: (data, mode) => _exportReservationReceipt(data, mode: mode),
        onEditRequested: (data) {
          Navigator.pop(ctx);
          _loadReservationIntoEditForm(data);
        },
        onChanged: () => _loadReservations(silent: true),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final openCount = _reservations.where((r) => _isOpenStatus((r['status'] ?? '').toString())).length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('طلبات الحجز وإدارتها', style: TextStyle(fontWeight: FontWeight.w800)),
        actions: [
          if (_tabController.index == 0)
            IconButton(
              tooltip: _showCost ? 'إخفاء سعر الشراء' : 'إظهار سعر الشراء',
              icon: Icon(_showCost ? Icons.visibility : Icons.visibility_off_outlined),
              onPressed: () => setState(() => _showCost = !_showCost),
            ),
          if (_tabController.index == 1)
            IconButton(
              tooltip: 'تحديث الحجوزات',
              icon: const Icon(Icons.refresh),
              onPressed: () => _loadReservations(silent: false),
            ),
        ],
        bottom: TabBar(
          controller: _tabController,
          indicatorWeight: 3,
          labelStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
          tabs: [
            Tab(
              icon: Icon(_editingReservationId != null ? Icons.edit_note : Icons.bookmark_add_outlined, size: 20),
              text: _editingReservationId != null ? 'تعديل حجز' : 'إنشاء حجز',
            ),
            Tab(
              icon: const Icon(Icons.bookmarks_outlined, size: 20),
              text: openCount > 0 ? 'إدارة الحجوزات ($openCount)' : 'إدارة الحجوزات',
            ),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _buildCreateTab(),
          _buildManageTab(),
        ],
      ),
    );
  }

  // =========================================================================
  // TAB 0: CREATE / EDIT RESERVATION
  // =========================================================================
  Widget _buildCreateTab() {
    final custQuery = _custSearchCtrl.text.trim().toLowerCase();
    final filteredCusts = custQuery.isEmpty
        ? _customers.take(8).toList()
        : _customers
            .where((c) {
              final n = (c['name'] ?? '').toString().toLowerCase();
              final ph = (c['phone'] ?? c['mainPhone'] ?? '').toString().toLowerCase();
              return n.contains(custQuery) || ph.contains(custQuery);
            })
            .take(10)
            .toList();

    final prodQuery = _prodSearchCtrl.text.trim();
    final normProdQ = _normAr(prodQuery);
    final rawProdQ = prodQuery.toLowerCase();
    final filteredProds = prodQuery.isEmpty
        ? const <Map<String, dynamic>>[]
        : _products
            .where((p) {
              final n = _normAr((p['name'] ?? '').toString());
              final bc = (p['barcode'] ?? '').toString().toLowerCase();
              final code = (p['product_code'] ?? p['code'] ?? p['sku'] ?? '').toString().toLowerCase();
              return n.contains(normProdQ) || bc.contains(rawProdQ) || code.contains(rawProdQ);
            })
            .take(25)
            .toList();

    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 20),
            children: [
              if (_editingReservationId != null)
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: AppTheme.warning.withOpacity(0.14),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.warning),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.edit_note, color: AppTheme.warning),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'تعديل الحجز ${_editingReservationNumber ?? '#$_editingReservationId'}',
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                      ),
                      TextButton(
                        onPressed: _resetCreateForm,
                        child: const Text('إلغاء التعديل'),
                      ),
                    ],
                  ),
                ),

              // 1. Customer Card
              Card(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.person_outline, color: AppTheme.primary, size: 20),
                          const SizedBox(width: 6),
                          const Text('بيانات العميل / المسوّق', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                          const Spacer(),
                          if (_selectedCustomerId != null)
                            TextButton.icon(
                              onPressed: () => setState(() {
                                _selectedCustomerId = null;
                                _custNameCtrl.clear();
                                _custPhoneCtrl.clear();
                                _custAddrCtrl.clear();
                              }),
                              icon: const Icon(Icons.close, size: 16),
                              label: const Text('مسح'),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _custSearchCtrl,
                        onTap: () => setState(() => _showCustDropdown = true),
                        onChanged: (_) => setState(() => _showCustDropdown = true),
                        decoration: InputDecoration(
                          hintText: 'بحث عن عميل محفوظ بالاسم أو الرقم...',
                          prefixIcon: const Icon(Icons.search, size: 20),
                          suffixIcon: _showCustDropdown
                              ? IconButton(
                                  icon: const Icon(Icons.close, size: 18),
                                  onPressed: () => setState(() => _showCustDropdown = false),
                                )
                              : null,
                          isDense: true,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                      ),
                      if (_showCustDropdown && filteredCusts.isNotEmpty)
                        Container(
                          margin: const EdgeInsets.only(top: 6),
                          constraints: const BoxConstraints(maxHeight: 180),
                          decoration: BoxDecoration(
                            border: Border.all(color: Colors.grey.shade300),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: ListView.separated(
                            shrinkWrap: true,
                            itemCount: filteredCusts.length,
                            separatorBuilder: (_, __) => const Divider(height: 1),
                            itemBuilder: (_, i) {
                              final c = filteredCusts[i];
                              final dep = Fmt.toDouble(c['deposit_balance_cache']);
                              return ListTile(
                                dense: true,
                                title: Text((c['name'] ?? 'عميل').toString(), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                                subtitle: Text('${c['phone'] ?? ''}${dep > 0 ? ' • رصيد عربون: ${Fmt.money(dep)}' : ''}', style: const TextStyle(fontSize: 11.5)),
                                onTap: () {
                                  setState(() {
                                    _selectedCustomerId = Fmt.toInt(c['id']);
                                    _custNameCtrl.text = (c['name'] ?? '').toString();
                                    _custPhoneCtrl.text = (c['phone'] ?? '').toString();
                                    _custAddrCtrl.text = (c['address'] ?? '').toString();
                                    _custSearchCtrl.clear();
                                    _showCustDropdown = false;
                                  });
                                },
                              );
                            },
                          ),
                        ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _custNameCtrl,
                              decoration: InputDecoration(
                                labelText: 'اسم العميل',
                                isDense: true,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: _custPhoneCtrl,
                              keyboardType: TextInputType.phone,
                              decoration: InputDecoration(
                                labelText: 'رقم الجوال',
                                isDense: true,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _custAddrCtrl,
                        decoration: InputDecoration(
                          labelText: 'العنوان (اختياري)',
                          isDense: true,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),

              // 2. Inline Barcode Camera + Product Search
              if (_scannerOpen && _scannerCtrl != null)
                Container(
                  height: 185,
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppTheme.primary, width: 2),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        MobileScanner(
                          controller: _scannerCtrl!,
                          onDetect: _onBarcodeDetect,
                          errorBuilder: (context, error) => Center(
                            child: Text(
                              'تعذر تشغيل الكاميرا: ${error.errorDetails?.message ?? error.errorCode.name}',
                              style: const TextStyle(color: Colors.white),
                            ),
                          ),
                        ),
                        Positioned(
                          top: 8,
                          left: 8,
                          right: 8,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Row(
                                children: [
                                  _camBtn(
                                    icon: _scannerTorch ? Icons.flash_on : Icons.flash_off,
                                    onTap: () {
                                      _scannerCtrl?.toggleTorch();
                                      setState(() => _scannerTorch = !_scannerTorch);
                                    },
                                  ),
                                  const SizedBox(width: 6),
                                  _camBtn(
                                    icon: _scannerPaused ? Icons.play_arrow : Icons.pause,
                                    onTap: () => setState(() => _scannerPaused = !_scannerPaused),
                                  ),
                                  const SizedBox(width: 6),
                                  _camBtn(
                                    icon: Icons.cameraswitch,
                                    onTap: () => _scannerCtrl?.switchCamera(),
                                  ),
                                ],
                              ),
                              _camBtn(icon: Icons.close, onTap: _closeScanner, bg: Colors.red.withOpacity(0.75)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              Card(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _prodSearchCtrl,
                              onChanged: (v) => setState(() => _showProdDropdown = v.trim().isNotEmpty),
                              decoration: InputDecoration(
                                hintText: 'ابحث عن صنف بالاسم أو الكود أو الباركود...',
                                prefixIcon: const Icon(Icons.inventory_2_outlined, size: 20),
                                suffixIcon: _prodSearchCtrl.text.isNotEmpty
                                    ? IconButton(
                                        icon: const Icon(Icons.clear, size: 18),
                                        onPressed: () => setState(() {
                                          _prodSearchCtrl.clear();
                                          _showProdDropdown = false;
                                        }),
                                      )
                                    : null,
                                isDense: true,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton.filled(
                            style: IconButton.styleFrom(
                              backgroundColor: _scannerOpen ? AppTheme.danger : AppTheme.primary,
                              foregroundColor: Colors.white,
                            ),
                            tooltip: 'مسح باركود',
                            onPressed: _toggleScanner,
                            icon: Icon(_scannerOpen ? Icons.videocam_off : Icons.qr_code_scanner),
                          ),
                        ],
                      ),
                      if (_showProdDropdown && filteredProds.isNotEmpty)
                        Container(
                          margin: const EdgeInsets.only(top: 8),
                          constraints: const BoxConstraints(maxHeight: 270),
                          decoration: BoxDecoration(
                            color: Theme.of(context).cardColor,
                            border: Border.all(color: AppTheme.primary.withOpacity(0.35), width: 1.2),
                            borderRadius: BorderRadius.circular(12),
                            boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.08), blurRadius: 8, offset: const Offset(0, 3))],
                          ),
                          child: ListView.separated(
                            shrinkWrap: true,
                            itemCount: filteredProds.length,
                            separatorBuilder: (_, __) => const Divider(height: 1),
                            itemBuilder: (_, i) {
                              final p = filteredProds[i];
                              final price = Fmt.toDouble(p['sale_price'] ?? p['price'] ?? p['sell_price']);
                              final cost = Fmt.toDouble(p['cost_price'] ?? p['cost'] ?? p['purchase_price']);
                              final stock = effectiveProductStock(p);
                              final reserved = Fmt.toDouble(p['reserved_quantity']);
                              final avail = (stock - reserved).clamp(0.0, double.infinity);
                              final isInv = isTruthyFlag(p['inventory_verified'] ?? p['is_stock_checked']);
                              final isBar = isTruthyFlag(p['barcode_verified']);
                              final isArch = isTruthyFlag(p['is_archived']);
                              final pImg = (p['image_url'] ?? p['image'] ?? '').toString();
                              return InkWell(
                                onTap: () => _addProductToCart(p),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                  child: Row(
                                    children: [
                                      InkWell(
                                        borderRadius: BorderRadius.circular(10),
                                        onTap: pImg.isNotEmpty ? () => _openImagePreview(pImg) : null,
                                        child: _buildThumb(pImg, size: 44),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              children: [
                                                Flexible(
                                                  child: Text(
                                                    (p['name'] ?? '').toString(),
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
                                              spacing: 6,
                                              runSpacing: 3,
                                              crossAxisAlignment: WrapCrossAlignment.center,
                                              children: [
                                                Text(
                                                  'متاح: ${Fmt.qty(avail)}${reserved > 0 ? ' (محجوز ${Fmt.qty(reserved)})' : ''}',
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w800,
                                                    color: avail > 0 ? AppTheme.success : AppTheme.danger,
                                                  ),
                                                ),
                                                if (_showCost && cost > 0)
                                                  Container(
                                                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                                    decoration: BoxDecoration(
                                                      color: AppTheme.warning.withOpacity(0.14),
                                                      borderRadius: BorderRadius.circular(5),
                                                    ),
                                                    child: Text(
                                                      'شراء: ${Fmt.money(cost)}',
                                                      style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: AppTheme.warning),
                                                    ),
                                                  ),
                                                if (isInv) _miniStatusChip('مجرود', AppTheme.success, Icons.fact_check),
                                                if (isBar) _miniStatusChip('موثق', AppTheme.primary, Icons.verified),
                                                if (isArch) _miniStatusChip('مؤرشف', Colors.deepOrange, Icons.archive),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Column(
                                        crossAxisAlignment: CrossAxisAlignment.end,
                                        children: [
                                          Text(
                                            Fmt.money(price),
                                            style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.primary, fontSize: 13.5),
                                          ),
                                          const SizedBox(height: 2),
                                          const Icon(Icons.add_circle, color: AppTheme.primary, size: 20),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          const Icon(Icons.shopping_bag_outlined, color: AppTheme.primary, size: 19),
                          const SizedBox(width: 6),
                          Text(
                            'سلة الحجز (${_cart.length} صنف)',
                            style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14),
                          ),
                          const Spacer(),
                          if (_cart.isNotEmpty)
                            Text(
                              Fmt.money(_cartTotal),
                              style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.primary, fontSize: 14.5),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (_cart.isEmpty)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(vertical: 22),
                          decoration: BoxDecoration(
                            color: Colors.grey.withOpacity(0.08),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Center(
                            child: Text('ابحث عن الأصناف أو امسح الباركود لإضافتها للحجز', style: TextStyle(color: Colors.grey, fontSize: 12.5)),
                          ),
                        )
                      else
                        ListView.separated(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: _cart.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 8),
                          itemBuilder: (_, idx) {
                            final l = _cart[idx];
                            final belowCost = l.cost > 0 && l.netUnit < l.cost;
                            return InkWell(
                              onTap: () => _editCartLineDialog(idx),
                              borderRadius: BorderRadius.circular(12),
                              child: Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: Theme.of(context).colorScheme.surfaceContainerHighest.withOpacity(0.32),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: belowCost ? AppTheme.danger.withOpacity(0.55) : Colors.grey.withOpacity(0.22),
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        _buildThumb(l.imageUrl, size: 42),
                                        const SizedBox(width: 9),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(l.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                                              VariantChipBadge(variantLabel: l.variantLabel, saleMode: l.saleMode),
                                              if (_showCost && l.cost > 0 || l.isInventoried || l.isBarcodeVerified || l.isArchived) ...[
                                                const SizedBox(height: 3),
                                                Wrap(
                                                  spacing: 5,
                                                  runSpacing: 3,
                                                  children: [
                                                    if (_showCost && l.cost > 0)
                                                      Container(
                                                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                                        decoration: BoxDecoration(
                                                          color: (belowCost ? AppTheme.danger : AppTheme.warning).withOpacity(0.14),
                                                          borderRadius: BorderRadius.circular(5),
                                                        ),
                                                        child: Text(
                                                          belowCost ? '⚠ أقل من الشراء (${Fmt.money(l.cost)})' : 'شراء: ${Fmt.money(l.cost)}',
                                                          style: TextStyle(
                                                            fontSize: 10.5,
                                                            fontWeight: FontWeight.w800,
                                                            color: belowCost ? AppTheme.danger : AppTheme.warning,
                                                          ),
                                                        ),
                                                      ),
                                                    if (l.isInventoried) _miniStatusChip('مجرود', AppTheme.success, Icons.fact_check),
                                                    if (l.isBarcodeVerified) _miniStatusChip('موثق', AppTheme.primary, Icons.verified),
                                                    if (l.isArchived) _miniStatusChip('مؤرشف', Colors.deepOrange, Icons.archive),
                                                  ],
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                        InkWell(
                                          borderRadius: BorderRadius.circular(20),
                                          onTap: () => setState(() => _cart.removeAt(idx)),
                                          child: Container(
                                            padding: const EdgeInsets.all(4),
                                            decoration: BoxDecoration(
                                              color: AppTheme.danger.withOpacity(0.12),
                                              shape: BoxShape.circle,
                                            ),
                                            child: const Icon(Icons.close, size: 16, color: AppTheme.danger),
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (l.note.isNotEmpty) ...[
                                      const SizedBox(height: 6),
                                      Container(
                                        width: double.infinity,
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                        decoration: BoxDecoration(
                                          color: AppTheme.primary.withOpacity(0.08),
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: Text(
                                          '📝 ${l.note}',
                                          style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppTheme.primary),
                                        ),
                                      ),
                                    ],
                                    const SizedBox(height: 8),
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                '${Fmt.money(l.unitPrice)}${l.discount > 0 ? ' (خصم ${Fmt.money(l.discount)})' : ''}',
                                                style: TextStyle(fontSize: 11.5, color: Colors.grey.shade700, fontWeight: FontWeight.w600),
                                              ),
                                              Text(
                                                Fmt.money(l.lineTotal),
                                                style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13.5, color: AppTheme.primary),
                                              ),
                                            ],
                                          ),
                                        ),
                                        OutlinedButton.icon(
                                          style: OutlinedButton.styleFrom(
                                            visualDensity: VisualDensity.compact,
                                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                          ),
                                          onPressed: () => _editCartLineDialog(idx, focusNote: true),
                                          icon: const Icon(Icons.sticky_note_2_outlined, size: 14),
                                          label: Text(l.note.isEmpty ? 'ملاحظة' : 'تعديل', style: const TextStyle(fontSize: 11)),
                                        ),
                                        const SizedBox(width: 6),
                                        IconButton.filledTonal(
                                          visualDensity: VisualDensity.compact,
                                          icon: const Icon(Icons.remove, size: 16),
                                          onPressed: () {
                                            setState(() {
                                              if (l.quantity > 1) {
                                                l.quantity -= 1;
                                              } else {
                                                _cart.removeAt(idx);
                                              }
                                            });
                                          },
                                        ),
                                        Padding(
                                          padding: const EdgeInsets.symmetric(horizontal: 8),
                                          child: Text(Fmt.qty(l.quantity), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
                                        ),
                                        IconButton.filledTonal(
                                          visualDensity: VisualDensity.compact,
                                          icon: const Icon(Icons.add, size: 16),
                                          onPressed: () => setState(() => l.quantity += 1),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),

              // 3. Expiry, Options & Deposit Card
              Card(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(Icons.schedule, color: AppTheme.primary, size: 19),
                          SizedBox(width: 6),
                          Text('مدة الحجز والعربون', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final opt in const <(int?, String)>[
                            (24, '24 ساعة'),
                            (48, '48 ساعة'),
                            (72, '3 أيام'),
                            (168, 'أسبوع'),
                            (null, 'بدون انتهاء'),
                          ])
                            ChoiceChip(
                              label: Text(opt.$2, style: const TextStyle(fontSize: 12)),
                              selected: _expiryHours == opt.$1,
                              onSelected: (_) => setState(() => _expiryHours = opt.$1),
                            ),
                        ],
                      ),
                      if (_editingReservationId == null) ...[
                        const SizedBox(height: 6),
                        SwitchListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: const Text('تأكيد الحجز وحجز المخزون فوراً', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                          value: _confirmNow,
                          onChanged: (v) => setState(() => _confirmNow = v),
                        ),
                        SwitchListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: const Text('دمج مع حجز مفتوح لنفس العميل إن وُجد', style: TextStyle(fontSize: 13)),
                          value: _appendToOpen,
                          onChanged: (v) => setState(() => _appendToOpen = v),
                        ),
                        const Divider(height: 16),
                        TextField(
                          controller: _depositCtrl,
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            labelText: 'مبلغ العربون (ريال) — اختياري',
                            prefixIcon: const Icon(Icons.payments_outlined, size: 20),
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          children: [
                            ActionChip(
                              label: const Text('بدون عربون', style: TextStyle(fontSize: 11.5)),
                              onPressed: () => setState(() => _depositCtrl.clear()),
                            ),
                            ActionChip(
                              label: const Text('50% عربون', style: TextStyle(fontSize: 11.5)),
                              onPressed: () => setState(() => _depositCtrl.text = (_cartTotal / 2).round().toString()),
                            ),
                            ActionChip(
                              label: const Text('كامل المبلغ', style: TextStyle(fontSize: 11.5)),
                              onPressed: () => setState(() => _depositCtrl.text = _cartTotal.round().toString()),
                            ),
                          ],
                        ),
                        if (_depositAmount > 0) ...[
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: ChoiceChip(
                                  label: const Center(child: Text('نقداً (الصندوق)')),
                                  selected: _depositMethod == 'cash',
                                  onSelected: (_) => setState(() => _depositMethod = 'cash'),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: ChoiceChip(
                                  label: const Center(child: Text('محفظة إلكترونية')),
                                  selected: _depositMethod == 'wallet',
                                  onSelected: (_) => setState(() => _depositMethod = 'wallet'),
                                ),
                              ),
                            ],
                          ),
                          if (_depositMethod == 'wallet') ...[
                            const SizedBox(height: 8),
                            DropdownButtonFormField<int>(
                              value: _wallets.any((w) => Fmt.toInt(w['id']) == _depositWalletId) ? _depositWalletId : null,
                              decoration: InputDecoration(
                                labelText: 'اختر المحفظة',
                                isDense: true,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                              items: _wallets
                                  .map((w) => DropdownMenuItem<int>(
                                        value: Fmt.toInt(w['id']),
                                        child: Text((w['name'] ?? 'محفظة').toString()),
                                      ))
                                  .toList(),
                              onChanged: (v) => setState(() => _depositWalletId = v),
                            ),
                            const SizedBox(height: 8),
                            TextField(
                              controller: _depositRefCtrl,
                              decoration: InputDecoration(
                                labelText: 'رقم المرجع / الحوالة (اختياري)',
                                isDense: true,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ],
                        ],
                      ],
                      const SizedBox(height: 10),
                      TextField(
                        controller: _notesCtrl,
                        maxLines: 2,
                        decoration: InputDecoration(
                          labelText: 'ملاحظات الحجز العامة (اختياري)',
                          isDense: true,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: AppTheme.primary.withOpacity(0.05),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: AppTheme.primary.withOpacity(0.22)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Icon(Icons.photo_camera_back_outlined, size: 18, color: AppTheme.primary),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    'صور الحجز والمرفقات (${_reservationImages.length})',
                                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
                                  ),
                                ),
                                OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  icon: const Icon(Icons.camera_alt_outlined, size: 15),
                                  label: const Text('كاميرا', style: TextStyle(fontSize: 11.5)),
                                  onPressed: () => _pickReservationImages(ImageSource.camera),
                                ),
                                const SizedBox(width: 6),
                                OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  icon: const Icon(Icons.photo_library_outlined, size: 15),
                                  label: const Text('المعرض', style: TextStyle(fontSize: 11.5)),
                                  onPressed: () => _pickReservationImages(ImageSource.gallery),
                                ),
                              ],
                            ),
                            if (_reservationImages.isEmpty)
                              const Padding(
                                padding: EdgeInsets.only(top: 5),
                                child: Text(
                                  'أرفق صور الألوان أو الموديلات أو إيصال العربون لتظهر في تفاصيل الحجز.',
                                  style: TextStyle(fontSize: 11, color: Colors.grey),
                                ),
                              )
                            else ...[
                              const SizedBox(height: 8),
                              SizedBox(
                                height: 76,
                                child: ListView.separated(
                                  scrollDirection: Axis.horizontal,
                                  itemCount: _reservationImages.length,
                                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                                  itemBuilder: (_, idx) {
                                    final img = _reservationImages[idx];
                                    return Stack(
                                      clipBehavior: Clip.none,
                                      children: [
                                        InkWell(
                                          borderRadius: BorderRadius.circular(10),
                                          onTap: () => _openImagePreview(img, editIndex: idx),
                                          child: _buildThumb(img, size: 70),
                                        ),
                                        Positioned(
                                          top: -4,
                                          left: -4,
                                          child: InkWell(
                                            onTap: () => setState(() => _reservationImages.removeAt(idx)),
                                            child: Container(
                                              padding: const EdgeInsets.all(2),
                                              decoration: const BoxDecoration(
                                                color: AppTheme.danger,
                                                shape: BoxShape.circle,
                                              ),
                                              child: const Icon(Icons.close, size: 14, color: Colors.white),
                                            ),
                                          ),
                                        ),
                                      ],
                                    );
                                  },
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),

        // Bottom Submit Bar
        Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
          decoration: BoxDecoration(
            color: Theme.of(context).cardColor,
            boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.08), blurRadius: 8, offset: const Offset(0, -2))],
          ),
          child: SafeArea(
            top: false,
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('الإجمالي: ${Fmt.money(_cartTotal)}', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
                      if (_editingReservationId == null)
                        Text(
                          'العربون: ${Fmt.money(_depositAmount)} • المتبقي: ${Fmt.money(_remainingAfterDeposit)}',
                          style: const TextStyle(fontSize: 11.5, color: Colors.grey),
                        ),
                      if (_cart.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                _cartExpectedProfit >= 0 ? Icons.trending_up_rounded : Icons.trending_down_rounded,
                                size: 14,
                                color: _cartExpectedProfit >= 0 ? AppTheme.success : AppTheme.danger,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                'الربح المتوقع: ${Fmt.money(_cartExpectedProfit)}',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w900,
                                  color: _cartExpectedProfit >= 0 ? AppTheme.success : AppTheme.danger,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.primary,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: _submitting ? null : _submitReservation,
                  icon: _submitting
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.bookmark_added),
                  label: Text(
                    _editingReservationId != null ? 'حفظ التعديلات' : 'حفظ الحجز',
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _camBtn({required IconData icon, required VoidCallback onTap, Color? bg}) {
    return Material(
      color: bg ?? Colors.black54,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(7),
          child: Icon(icon, color: Colors.white, size: 18),
        ),
      ),
    );
  }

  // =========================================================================
  // TAB 1: MANAGE RESERVATIONS
  // =========================================================================
  Widget _buildManageTab() {
    final openRsvs = _reservations.where((r) => _isOpenStatus((r['status'] ?? '').toString())).toList();
    final totalReservedVal = openRsvs.fold<double>(0.0, (s, r) => s + Fmt.toDouble(r['total_amount']));
    final totalDepositsVal = openRsvs.fold<double>(0.0, (s, r) => s + Fmt.toDouble(r['deposit_amount']));

    const filters = [
      ('open', 'المفتوحة'),
      ('all', 'الكل'),
      ('pending_reserve', 'معلّق'),
      ('confirmed', 'مؤكّد'),
      ('partial_converted', 'جزئي'),
      ('converted', 'مكتمل'),
      ('cancelled', 'ملغى'),
      ('expired', 'منتهي'),
    ];

    return Column(
      children: [
        // KPI Strip
        Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: Row(
            children: [
              _miniKpi('الحجوزات المعروضة', '${_reservations.length}', AppTheme.primary),
              const SizedBox(width: 8),
              _miniKpi('قيمة المفتوحة', Fmt.money(totalReservedVal), AppTheme.purple),
              const SizedBox(width: 8),
              _miniKpi('إجمالي العربون', Fmt.money(totalDepositsVal), AppTheme.success),
            ],
          ),
        ),
        // Search
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: TextField(
            controller: _listSearchCtrl,
            onChanged: (_) {
              _searchDebounce?.cancel();
              _searchDebounce = Timer(const Duration(milliseconds: 350), () => _loadReservations(silent: false));
            },
            decoration: InputDecoration(
              hintText: 'بحث برقم الحجز أو اسم العميل أو رقم الجوال...',
              prefixIcon: const Icon(Icons.search, size: 20),
              suffixIcon: _listSearchCtrl.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear, size: 18),
                      onPressed: () {
                        _listSearchCtrl.clear();
                        _loadReservations(silent: false);
                      },
                    )
                  : null,
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ),
        const SizedBox(height: 8),
        // Filter Chips
        SizedBox(
          height: 38,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            itemCount: filters.length,
            separatorBuilder: (_, __) => const SizedBox(width: 6),
            itemBuilder: (_, i) {
              final f = filters[i];
              return ChoiceChip(
                label: Text(f.$2, style: const TextStyle(fontSize: 12)),
                selected: _statusFilter == f.$1,
                onSelected: (_) {
                  setState(() => _statusFilter = f.$1);
                  _loadReservations(silent: false);
                },
              );
            },
          ),
        ),
        const SizedBox(height: 6),

        // Reservations List
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => _loadReservations(silent: false),
            child: _loadingList
                ? const Center(child: CircularProgressIndicator())
                : _listError != null
                    ? ListView(
                        padding: const EdgeInsets.all(24),
                        children: [
                          Center(child: Text(_listError!, style: const TextStyle(color: AppTheme.danger))),
                          const SizedBox(height: 12),
                          Center(
                            child: ElevatedButton.icon(
                              onPressed: () => _loadReservations(silent: false),
                              icon: const Icon(Icons.refresh),
                              label: const Text('إعادة المحاولة'),
                            ),
                          ),
                        ],
                      )
                    : _reservations.isEmpty
                        ? ListView(
                            padding: const EdgeInsets.all(32),
                            children: const [
                              Icon(Icons.bookmarks_outlined, size: 54, color: Colors.grey),
                              SizedBox(height: 10),
                              Center(
                                child: Text('لا توجد حجوزات مطابقة للفلتر الحالي', style: TextStyle(color: Colors.grey)),
                              ),
                            ],
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                            itemCount: _reservations.length,
                            separatorBuilder: (_, __) => const SizedBox(height: 8),
                            itemBuilder: (_, i) {
                              final r = _reservations[i];
                              final rid = Fmt.toInt(r['id']);
                              final rsvNo = (r['reservation_number'] ?? '#$rid').toString();
                              final st = (r['status'] ?? 'pending_reserve').toString();
                              final stColor = _statusColor(st);
                              final total = Fmt.toDouble(r['total_amount']);
                              final dep = Fmt.toDouble(r['deposit_amount']);
                              final rem = (total - dep).clamp(0.0, double.infinity);
                              final itemsList = (r['items'] is List) ? (r['items'] as List) : const [];
                              final activeItemsCount = itemsList.whereType<Map>().where((x) => (x['status'] ?? 'active') == 'active').length;
                              final isFullyPaid = r['is_fully_paid'] == true || (total > 0 && dep + 0.01 >= total);

                              return Card(
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(14),
                                  onTap: () => _openReservationDetails(rid),
                                  child: Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Text(rsvNo, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14.5)),
                                            const SizedBox(width: 8),
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                              decoration: BoxDecoration(
                                                color: stColor.withOpacity(0.14),
                                                borderRadius: BorderRadius.circular(20),
                                              ),
                                              child: Text(
                                                _statusLabel(st),
                                                style: TextStyle(color: stColor, fontSize: 11, fontWeight: FontWeight.w800),
                                              ),
                                            ),
                                            const Spacer(),
                                            if (isFullyPaid)
                                              Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                                decoration: BoxDecoration(
                                                  color: AppTheme.success.withOpacity(0.14),
                                                  borderRadius: BorderRadius.circular(12),
                                                ),
                                                child: const Text('مدفوع بالكامل ✓', style: TextStyle(color: AppTheme.success, fontSize: 10.5, fontWeight: FontWeight.w800)),
                                              ),
                                          ],
                                        ),
                                        const SizedBox(height: 6),
                                        Row(
                                          children: [
                                            const Icon(Icons.person_outline, size: 16, color: Colors.grey),
                                            const SizedBox(width: 4),
                                            Expanded(
                                              child: Text(
                                                '${r['customer_name'] ?? 'عميل'}${(r['customer_phone'] ?? '').toString().isNotEmpty ? ' • ${r['customer_phone']}' : ''}',
                                                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 8),
                                        Row(
                                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                          children: [
                                            Text('الإجمالي: ${Fmt.money(total)}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5)),
                                            Text('العربون: ${Fmt.money(dep)}', style: const TextStyle(color: AppTheme.success, fontWeight: FontWeight.w700, fontSize: 12.5)),
                                            Text('المتبقي: ${Fmt.money(rem)}', style: TextStyle(color: rem > 0 ? AppTheme.danger : Colors.grey, fontWeight: FontWeight.w800, fontSize: 12.5)),
                                          ],
                                        ),
                                        const SizedBox(height: 6),
                                        Row(
                                          children: [
                                            Text('$activeItemsCount صنف نشط', style: const TextStyle(fontSize: 11.5, color: Colors.grey)),
                                            if (r['expires_at'] != null && r['expires_at'].toString().isNotEmpty) ...[
                                              const Text(' • ', style: TextStyle(color: Colors.grey)),
                                              Text('ينتهي: ${Fmt.dateShort(r['expires_at'])}', style: const TextStyle(fontSize: 11.5, color: Colors.grey)),
                                            ],
                                            const Spacer(),
                                            const Icon(Icons.chevron_left, size: 18, color: Colors.grey),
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
    );
  }

  Widget _miniKpi(String label, String value, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        decoration: BoxDecoration(
          color: color.withOpacity(0.1),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withOpacity(0.25)),
        ),
        child: Column(
          children: [
            Text(label, style: TextStyle(fontSize: 10.5, color: color, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 3),
            Text(value, style: TextStyle(fontSize: 12.5, color: color, fontWeight: FontWeight.w900), maxLines: 1, overflow: TextOverflow.ellipsis),
          ],
        ),
      ),
    );
  }
}

// =============================================================================
// RESERVATION DETAIL & FULL MANAGEMENT SHEET
// =============================================================================
class _ReservationDetailSheet extends StatefulWidget {
  final Map<String, dynamic> initialReservation;
  final List<Map<String, dynamic>> wallets;
  final List<Map<String, dynamic>> products;
  final String Function(String) statusLabel;
  final Color Function(String) statusColor;
  final Future<void> Function(Map<String, dynamic> rsv, String mode) onExportReceipt;
  final void Function(Map<String, dynamic> rsv) onEditRequested;
  final VoidCallback onChanged;

  const _ReservationDetailSheet({
    required this.initialReservation,
    required this.wallets,
    required this.products,
    required this.statusLabel,
    required this.statusColor,
    required this.onExportReceipt,
    required this.onEditRequested,
    required this.onChanged,
  });

  @override
  State<_ReservationDetailSheet> createState() => _ReservationDetailSheetState();
}

class _ReservationDetailSheetState extends State<_ReservationDetailSheet> {
  late Map<String, dynamic> _rsv;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _rsv = Map<String, dynamic>.from(widget.initialReservation);
  }

  int get _rid => Fmt.toInt(_rsv['id']);
  String get _status => (_rsv['status'] ?? 'pending_reserve').toString();
  bool get _isOpen => _status == 'pending_reserve' || _status == 'confirmed' || _status == 'partial_converted';

  Future<void> _reloadDetail() async {
    try {
      final res = await ApiClient.instance.get('/online-reservations/$_rid', bypassCircuit: true);
      if (res is Map && res['reservation'] is Map && mounted) {
        setState(() => _rsv = Map<String, dynamic>.from(res['reservation']));
      }
      widget.onChanged();
    } catch (_) {}
  }

  Future<void> _confirmReservation() async {
    setState(() => _busy = true);
    try {
      await ApiClient.instance.post('/online-reservations/$_rid/confirm', {}, bypassCircuit: true);
      if (mounted) QuickToast.show(context, 'تم تأكيد الحجز وحجز المخزون بنجاح ✓');
      await _reloadDetail();
    } catch (e) {
      if (mounted) QuickToast.show(context, 'فشل التأكيد: $e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addDepositDialog() async {
    final custId = Fmt.toInt(_rsv['online_customer_id']);
    if (custId <= 0) {
      QuickToast.show(context, 'لا يوجد معرّف عميل مرتبط لتسجيل سند العربون', isError: true);
      return;
    }
    final amtCtrl = TextEditingController();
    final refCtrl = TextEditingController();
    final noteCtrl = TextEditingController(text: 'عربون للحجز ${_rsv['reservation_number'] ?? '#$_rid'}');
    String method = 'cash';
    int? walletId;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('تسجيل عربون / دفعة إضافية', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: amtCtrl,
                  textDirection: TextDirection.ltr,
                  textAlign: TextAlign.right,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'المبلغ (ريال)', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: ChoiceChip(
                        label: const Center(child: Text('نقداً')),
                        selected: method == 'cash',
                        onSelected: (_) => setDlg(() => method = 'cash'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ChoiceChip(
                        label: const Center(child: Text('محفظة')),
                        selected: method == 'wallet',
                        onSelected: (_) => setDlg(() => method = 'wallet'),
                      ),
                    ),
                  ],
                ),
                if (method == 'wallet') ...[
                  const SizedBox(height: 10),
                  DropdownButtonFormField<int>(
                    value: walletId,
                    decoration: const InputDecoration(labelText: 'اختر المحفظة', border: OutlineInputBorder()),
                    items: widget.wallets
                        .map((w) => DropdownMenuItem<int>(
                              value: Fmt.toInt(w['id']),
                              child: Text((w['name'] ?? 'محفظة').toString()),
                            ))
                        .toList(),
                    onChanged: (v) => setDlg(() => walletId = v),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: refCtrl,
                    decoration: const InputDecoration(labelText: 'رقم المرجع (اختياري)', border: OutlineInputBorder()),
                  ),
                ],
                const SizedBox(height: 10),
                TextField(
                  controller: noteCtrl,
                  decoration: const InputDecoration(labelText: 'ملاحظة السند', border: OutlineInputBorder()),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('تسجيل السند')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final amount = Fmt.toDouble(amtCtrl.text);
    if (amount <= 0) {
      if (mounted) QuickToast.show(context, 'أدخل مبلغ عربون صحيح', isError: true);
      return;
    }
    if (method == 'wallet' && (walletId == null || walletId! <= 0)) {
      if (mounted) QuickToast.show(context, 'اختر المحفظة الإلكترونية أولاً', isError: true);
      return;
    }

    setState(() => _busy = true);
    try {
      await ApiClient.instance.post(
        '/online-customers/$custId/vouchers',
        {
          'voucher_type': 'receipt_deposit',
          'reservation_id': _rid,
          'amount': amount,
          'payment_method': method,
          if (method == 'wallet') 'wallet_id': walletId,
          if (method == 'wallet' && refCtrl.text.trim().isNotEmpty) 'reference_no': refCtrl.text.trim(),
          'note': noteCtrl.text.trim(),
          'idempotency_key': 'rsv_dep_${_rid}_${DateTime.now().millisecondsSinceEpoch}',
        },
        operationId: 'rsv_dep_${_rid}_${DateTime.now().millisecondsSinceEpoch}',
        bypassCircuit: true,
      );
      if (mounted) QuickToast.show(context, 'تم تسجيل سند العربون بنجاح ✓');
      await _reloadDetail();
    } catch (e) {
      if (mounted) QuickToast.show(context, 'فشل تسجيل السند: $e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deliverReservationDialog() async {
    final activeItems = (_rsv['items'] is List ? _rsv['items'] as List : const [])
        .whereType<Map>()
        .where((it) => (it['status'] ?? 'active').toString() == 'active')
        .map((it) => Map<String, dynamic>.from(it))
        .toList();
    if (activeItems.isEmpty) {
      QuickToast.show(context, 'لا توجد أصناف نشطة للتسليم', isError: true);
      return;
    }

    final selectedIds = activeItems.map((e) => Fmt.toInt(e['id'])).toSet();
    final availDeposit = Fmt.toDouble(_rsv['deposit_amount']);
    bool useDeposit = availDeposit > 0;
    String payMethod = 'cash';
    int? walletId;
    final refCtrl = TextEditingController();
    final recNameCtrl = TextEditingController(text: (_rsv['customer_name'] ?? '').toString());
    final recPhoneCtrl = TextEditingController(text: (_rsv['customer_phone'] ?? '').toString());
    final noteCtrl = TextEditingController();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final selTotal = activeItems
              .where((e) => selectedIds.contains(Fmt.toInt(e['id'])))
              .fold<double>(0.0, (s, e) => s + Fmt.toDouble(e['line_total'], Fmt.toDouble(e['quantity']) * Fmt.toDouble(e['unit_price'])));
          final appliedDep = useDeposit ? (availDeposit < selTotal ? availDeposit : selTotal) : 0.0;
          final remDue = (selTotal - appliedDep).clamp(0.0, double.infinity);

          return AlertDialog(
            title: const Text('تسليم الحجز (كامل / جزئي)', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800)),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('اختر الأصناف المراد تسليمها:', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
                  ...activeItems.map((it) {
                    final iid = Fmt.toInt(it['id']);
                    return CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: selectedIds.contains(iid),
                      title: Text('${it['product_name'] ?? 'صنف'} (${Fmt.qty(Fmt.toDouble(it['quantity']))})', style: const TextStyle(fontSize: 12.5)),
                      subtitle: Text(Fmt.money(Fmt.toDouble(it['line_total'])), style: const TextStyle(fontSize: 11.5)),
                      onChanged: (v) {
                        setDlg(() {
                          if (v == true) {
                            selectedIds.add(iid);
                          } else {
                            selectedIds.remove(iid);
                          }
                        });
                      },
                    );
                  }),
                  const Divider(),
                  if (availDeposit > 0)
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text('خصم من العربون المتاح (${Fmt.money(availDeposit)})', style: const TextStyle(fontSize: 12.5)),
                      value: useDeposit,
                      onChanged: (v) => setDlg(() => useDeposit = v),
                    ),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppTheme.primary.withOpacity(0.08),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      'المحدد: ${Fmt.money(selTotal)} • عربون مخصوم: ${Fmt.money(appliedDep)}\nالمتبقي للتحصيل الآن: ${Fmt.money(remDue)}',
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
                    ),
                  ),
                  if (remDue > 0) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: ChoiceChip(
                            label: const Center(child: Text('نقداً')),
                            selected: payMethod == 'cash',
                            onSelected: (_) => setDlg(() => payMethod = 'cash'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: ChoiceChip(
                            label: const Center(child: Text('محفظة')),
                            selected: payMethod == 'wallet',
                            onSelected: (_) => setDlg(() => payMethod = 'wallet'),
                          ),
                        ),
                      ],
                    ),
                    if (payMethod == 'wallet') ...[
                      const SizedBox(height: 8),
                      DropdownButtonFormField<int>(
                        value: walletId,
                        decoration: const InputDecoration(labelText: 'المحفظة', border: OutlineInputBorder()),
                        items: widget.wallets
                            .map((w) => DropdownMenuItem<int>(
                                  value: Fmt.toInt(w['id']),
                                  child: Text((w['name'] ?? 'محفظة').toString()),
                                ))
                            .toList(),
                        onChanged: (v) => setDlg(() => walletId = v),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: refCtrl,
                        decoration: const InputDecoration(labelText: 'رقم المرجع (اختياري)', border: OutlineInputBorder()),
                      ),
                    ],
                  ],
                  const SizedBox(height: 8),
                  TextField(
                    controller: recNameCtrl,
                    decoration: const InputDecoration(labelText: 'اسم المستلم', border: OutlineInputBorder(), isDense: true),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: recPhoneCtrl,
                    decoration: const InputDecoration(labelText: 'جوال المستلم', border: OutlineInputBorder(), isDense: true),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(labelText: 'ملاحظة التسليم (اختياري)', border: OutlineInputBorder(), isDense: true),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
              ElevatedButton(
                onPressed: selectedIds.isEmpty ? null : () => Navigator.pop(ctx, true),
                child: const Text('تأكيد التسليم'),
              ),
            ],
          );
        },
      ),
    );
    if (ok != true || selectedIds.isEmpty) return;
    final selTotalCheck = activeItems
        .where((e) => selectedIds.contains(Fmt.toInt(e['id'])))
        .fold<double>(0.0, (s, e) => s + Fmt.toDouble(e['line_total'], Fmt.toDouble(e['quantity']) * Fmt.toDouble(e['unit_price'])));
    final appliedDepCheck = useDeposit ? (availDeposit < selTotalCheck ? availDeposit : selTotalCheck) : 0.0;
    final remDueCheck = (selTotalCheck - appliedDepCheck).clamp(0.0, double.infinity);
    if (remDueCheck > 0 && payMethod == 'wallet' && (walletId == null || walletId! <= 0)) {
      if (mounted) QuickToast.show(context, 'اختر المحفظة الإلكترونية لتحصيل المبلغ المتبقي', isError: true);
      return;
    }

    setState(() => _busy = true);
    try {
      final delivRes = await ApiClient.instance.post(
        '/online-reservations/$_rid/deliver',
        {
          'item_ids': selectedIds.toList(),
          'use_deposit': useDeposit,
          'payment_method': payMethod,
          if (payMethod == 'wallet' && walletId != null) 'wallet_id': walletId,
          if (payMethod == 'wallet' && refCtrl.text.trim().isNotEmpty) 'reference_no': refCtrl.text.trim(),
          'recipient_name': recNameCtrl.text.trim(),
          'recipient_phone': recPhoneCtrl.text.trim(),
          'note': noteCtrl.text.trim(),
        },
        operationId: 'rsv_deliv_${_rid}_${DateTime.now().millisecondsSinceEpoch}',
        bypassCircuit: true,
      );
      await _reloadDetail();
      if (mounted) {
        final ordId = delivRes is Map ? Fmt.toInt(delivRes['order_id']) : 0;
        final delivTot = delivRes is Map ? Fmt.toDouble(delivRes['delivery_total'], selTotalCheck) : selTotalCheck;
        final depApp = delivRes is Map ? Fmt.toDouble(delivRes['deposit_applied'], appliedDepCheck) : appliedDepCheck;
        final remCol = delivRes is Map ? Fmt.toDouble(delivRes['remaining_collected'], remDueCheck) : remDueCheck;
        QuickToast.show(context, ordId > 0 ? 'تم التسليم بنجاح (فاتورة/طلب #$ordId) ✓' : 'تم تسليم الحجز بنجاح ✓');
        if (ordId > 0) {
          final deliveredItems = activeItems.where((e) => selectedIds.contains(Fmt.toInt(e['id']))).toList();
          await _showDeliveryReceiptDialog(
            orderId: ordId,
            deliveredItems: deliveredItems,
            deliveryTotal: delivTot,
            depositApplied: depApp,
            remainingCollected: remCol,
            payMethod: payMethod,
            recipientName: recNameCtrl.text.trim(),
            recipientPhone: recPhoneCtrl.text.trim(),
          );
        }
      }
    } catch (e) {
      if (mounted) QuickToast.show(context, 'فشل التسليم: $e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showDeliveryReceiptDialog({
    required int orderId,
    required List<Map<String, dynamic>> deliveredItems,
    required double deliveryTotal,
    required double depositApplied,
    required double remainingCollected,
    required String payMethod,
    required String recipientName,
    required String recipientPhone,
  }) async {
    Future<void> exportDelivery(String mode) async {
      try {
        final pdfItems = deliveredItems.map((it) {
          final qty = Fmt.toDouble(it['quantity'], 1);
          final up = Fmt.toDouble(it['unit_price']);
          final disc = Fmt.toDouble(it['discount']);
          final lt = Fmt.toDouble(it['line_total'], ((up - disc).clamp(0.0, double.infinity)) * qty);
          return <String, dynamic>{
            'name': (it['product_name'] ?? 'صنف').toString(),
            if ((it['variant_label'] ?? it['variant_name'] ?? '').toString().isNotEmpty)
              'variant_label': (it['variant_label'] ?? it['variant_name']).toString(),
            if ((it['sale_mode'] ?? '').toString().isNotEmpty) 'sale_mode': it['sale_mode'].toString(),
            if ((it['note'] ?? it['notes'] ?? '').toString().isNotEmpty)
              'note': (it['note'] ?? it['notes']).toString(),
            'quantity': qty,
            'unit_price': up,
            'discount': disc,
            'line_total': lt,
          };
        }).toList();
        final bytes = await PdfInvoiceService.buildInvoicePdf(
          title: 'فاتورة تسليم حجز',
          refNumber: '#$orderId',
          date: Fmt.todayIso(),
          customerName: recipientName.isNotEmpty ? recipientName : (_rsv['customer_name'] ?? '').toString(),
          customerPhone: recipientPhone.isNotEmpty ? recipientPhone : (_rsv['customer_phone'] ?? '').toString(),
          customerAddress: (_rsv['customer_address'] ?? '').toString(),
          paymentMethod: remainingCollected <= 0.01
              ? 'مسدّد من العربون'
              : (payMethod == 'wallet' ? 'محفظة + عربون' : 'نقداً + عربون'),
          statusText: 'تم التسليم',
          items: pdfItems,
          total: deliveryTotal,
          paid: deliveryTotal,
          notes: 'تسليم من الحجز ${_rsv['reservation_number'] ?? '#$_rid'} — عربون مخصوم: ${Fmt.money(depositApplied)}',
          currency: 'ريال',
        );
        final safeName = 'reservation_delivery_$orderId';
        if (mode == 'pdf') {
          final saved = await PdfInvoiceService.savePdfToDevice(bytes, safeName);
          if (mounted) QuickToast.show(context, saved != null ? 'تم حفظ فاتورة التسليم PDF ✓' : 'تعذر حفظ PDF', isError: saved == null);
        } else if (mode == 'image') {
          final saved = await PdfInvoiceService.saveAndShareAsImage(bytes, safeName, share: false);
          if (mounted) QuickToast.show(context, saved != null ? 'تم حفظ فاتورة التسليم كصورة ✓' : 'تعذر حفظ الصورة', isError: saved == null);
        } else {
          await PdfInvoiceService.printPdf(bytes, 'فاتورة تسليم حجز #$orderId');
        }
      } catch (e) {
        if (mounted) QuickToast.show(context, 'تعذر توليد فاتورة التسليم: $e', isError: true);
      }
    }

    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Row(
          children: [
            const Icon(Icons.check_circle, color: AppTheme.success),
            const SizedBox(width: 8),
            Expanded(child: Text('تم التسليم — فاتورة #$orderId', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800))),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('إجمالي المسلّم: ${Fmt.money(deliveryTotal)}', style: const TextStyle(fontWeight: FontWeight.w700)),
            Text('المخصوم من العربون: ${Fmt.money(depositApplied)}', style: const TextStyle(color: AppTheme.success)),
            Text('المحصّل عند التسليم: ${Fmt.money(remainingCollected)}', style: const TextStyle(color: AppTheme.primary, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      exportDelivery('pdf');
                    },
                    icon: const Icon(Icons.picture_as_pdf_outlined, size: 17),
                    label: const Text('فاتورة PDF'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      exportDelivery('image');
                    },
                    icon: const Icon(Icons.image_outlined, size: 17),
                    label: const Text('حفظ صورة'),
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إغلاق')),
        ],
      ),
    );
  }

  Future<void> _addItemToReservationDialog() async {
    final searchCtrl = TextEditingController();
    Map<String, dynamic>? picked;
    final qtyCtrl = TextEditingController(text: '1');
    final priceCtrl = TextEditingController();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final q = searchCtrl.text.trim().toLowerCase();
          final matches = q.isEmpty
              ? const <Map<String, dynamic>>[]
              : widget.products
                  .where((p) => (p['name'] ?? '').toString().toLowerCase().contains(q) || (p['barcode'] ?? '').toString().toLowerCase().contains(q))
                  .take(6)
                  .toList();
          return AlertDialog(
            title: const Text('إضافة صنف للحجز', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800)),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: searchCtrl,
                    onChanged: (_) => setDlg(() {}),
                    decoration: const InputDecoration(labelText: 'ابحث عن منتج...', border: OutlineInputBorder(), isDense: true),
                  ),
                  if (matches.isNotEmpty)
                    Container(
                      margin: const EdgeInsets.only(top: 6),
                      constraints: const BoxConstraints(maxHeight: 150),
                      decoration: BoxDecoration(border: Border.all(color: Colors.grey.shade300), borderRadius: BorderRadius.circular(8)),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: matches.length,
                        itemBuilder: (_, i) {
                          final p = matches[i];
                          final pr = Fmt.toDouble(p['sale_price'] ?? p['price']);
                          return ListTile(
                            dense: true,
                            title: Text((p['name'] ?? '').toString(), style: const TextStyle(fontSize: 12.5)),
                            trailing: Text(Fmt.money(pr), style: const TextStyle(fontSize: 11.5)),
                            onTap: () {
                              setDlg(() {
                                picked = p;
                                searchCtrl.text = (p['name'] ?? '').toString();
                                priceCtrl.text = pr.toStringAsFixed(0);
                              });
                            },
                          );
                        },
                      ),
                    ),
                  if (picked != null) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: qtyCtrl,
                            textDirection: TextDirection.ltr,
                            textAlign: TextAlign.right,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            decoration: const InputDecoration(labelText: 'الكمية', border: OutlineInputBorder(), isDense: true),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: priceCtrl,
                            textDirection: TextDirection.ltr,
                            textAlign: TextAlign.right,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            decoration: const InputDecoration(labelText: 'السعر', border: OutlineInputBorder(), isDense: true),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
              ElevatedButton(
                onPressed: picked == null ? null : () => Navigator.pop(ctx, true),
                child: const Text('إضافة'),
              ),
            ],
          );
        },
      ),
    );
    if (ok != true || picked == null) return;

    setState(() => _busy = true);
    try {
      await ApiClient.instance.post(
        '/online-reservations/$_rid/items',
        {
          'product_id': Fmt.toInt(picked!['id']),
          'product_name': (picked!['name'] ?? 'صنف').toString(),
          'quantity': Fmt.toDouble(qtyCtrl.text, 1),
          'unit_price': Fmt.toDouble(priceCtrl.text),
        },
        bypassCircuit: true,
      );
      if (mounted) QuickToast.show(context, 'تمت إضافة الصنف للحجز ✓');
      await _reloadDetail();
    } catch (e) {
      if (mounted) QuickToast.show(context, 'فشل إضافة الصنف: $e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancelSingleItem(int itemId, String itemName) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إلغاء صنف من الحجز'),
        content: Text('هل تريد إلغاء الصنف "$itemName" وتحرير كميته المحجوزة؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('تراجع')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.danger, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('إلغاء الصنف'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await ApiClient.instance.post('/online-reservations/$_rid/items/$itemId/cancel', {}, bypassCircuit: true);
      if (mounted) QuickToast.show(context, 'تم إلغاء الصنف وتحرير المخزون ✓');
      await _reloadDetail();
    } catch (e) {
      if (mounted) QuickToast.show(context, 'فشل إلغاء الصنف: $e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancelReservationDialog() async {
    final reasonCtrl = TextEditingController(text: 'إلغاء الحجز بناءً على طلب العميل');
    final depAmt = Fmt.toDouble(_rsv['deposit_amount']);
    String depAction = 'keep_credit'; // keep_credit | refund
    String refundMethod = 'cash';
    int? refundWalletId;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('إلغاء الحجز', style: TextStyle(fontWeight: FontWeight.w800, color: AppTheme.danger)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: reasonCtrl,
                  decoration: const InputDecoration(labelText: 'سبب الإلغاء', border: OutlineInputBorder()),
                ),
                if (depAmt > 0) ...[
                  const SizedBox(height: 12),
                  Text('العربون المتاح (${Fmt.money(depAmt)}):', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                  RadioListTile<String>(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: 'keep_credit',
                    groupValue: depAction,
                    title: const Text('إبقاء العربون كرصيد للعميل', style: TextStyle(fontSize: 12.5)),
                    onChanged: (v) => setDlg(() => depAction = v ?? 'keep_credit'),
                  ),
                  RadioListTile<String>(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: 'refund',
                    groupValue: depAction,
                    title: const Text('رد العربون للعميل الآن', style: TextStyle(fontSize: 12.5)),
                    onChanged: (v) => setDlg(() => depAction = v ?? 'refund'),
                  ),
                  if (depAction == 'refund') ...[
                    Row(
                      children: [
                        Expanded(
                          child: ChoiceChip(
                            label: const Center(child: Text('رد نقداً')),
                            selected: refundMethod == 'cash',
                            onSelected: (_) => setDlg(() => refundMethod = 'cash'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: ChoiceChip(
                            label: const Center(child: Text('رد محفظة')),
                            selected: refundMethod == 'wallet',
                            onSelected: (_) => setDlg(() => refundMethod = 'wallet'),
                          ),
                        ),
                      ],
                    ),
                    if (refundMethod == 'wallet') ...[
                      const SizedBox(height: 8),
                      DropdownButtonFormField<int>(
                        value: refundWalletId,
                        decoration: const InputDecoration(labelText: 'المحفظة', border: OutlineInputBorder()),
                        items: widget.wallets
                            .map((w) => DropdownMenuItem<int>(
                                  value: Fmt.toInt(w['id']),
                                  child: Text((w['name'] ?? 'محفظة').toString()),
                                ))
                            .toList(),
                        onChanged: (v) => setDlg(() => refundWalletId = v),
                      ),
                    ],
                  ],
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('تراجع')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: AppTheme.danger, foregroundColor: Colors.white),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('تأكيد الإلغاء'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;

    setState(() => _busy = true);
    try {
      await ApiClient.instance.post(
        '/online-reservations/$_rid/cancel',
        {
          'reason': reasonCtrl.text.trim(),
          'deposit_action': depAction,
          if (depAction == 'refund') 'refund_payment_method': refundMethod,
          if (depAction == 'refund' && refundMethod == 'wallet' && refundWalletId != null)
            'refund_wallet_id': refundWalletId,
        },
        bypassCircuit: true,
      );
      if (mounted) QuickToast.show(context, 'تم إلغاء الحجز وتحرير المخزون ✓');
      await _reloadDetail();
    } catch (e) {
      if (mounted) QuickToast.show(context, 'فشل الإلغاء: $e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteReservation() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('حذف الحجز نهائياً'),
        content: const Text('هل تريد حذف سجل هذا الحجز نهائياً؟ (مسموح فقط للحجز المعلّق بدون عربون أو الملغى/المنتهي).'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('تراجع')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.danger, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('حذف نهائي'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    setState(() => _busy = true);
    try {
      await ApiClient.instance.delete('/online-reservations/$_rid', bypassCircuit: true);
      widget.onChanged();
      if (mounted) {
        Navigator.pop(context);
        QuickToast.show(context, 'تم حذف الحجز نهائياً ✓');
      }
    } catch (e) {
      if (mounted) QuickToast.show(context, '$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rsvNo = (_rsv['reservation_number'] ?? '#$_rid').toString();
    final stColor = widget.statusColor(_status);
    final total = Fmt.toDouble(_rsv['total_amount']);
    final dep = Fmt.toDouble(_rsv['deposit_amount']);
    final rem = (total - dep).clamp(0.0, double.infinity);
    final items = (_rsv['items'] is List) ? (_rsv['items'] as List).whereType<Map>().toList() : const <Map>[];
    final vouchers = (_rsv['vouchers'] is List) ? (_rsv['vouchers'] as List).whereType<Map>().toList() : const <Map>[];
    final canDelete = (_status == 'pending_reserve' && dep <= 0) || _status == 'cancelled' || _status == 'expired';

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      maxChildSize: 0.95,
      minChildSize: 0.5,
      builder: (_, ctrl) => Column(
        children: [
          Container(
            margin: const EdgeInsets.only(top: 10, bottom: 6),
            width: 44,
            height: 4,
            decoration: BoxDecoration(color: Colors.grey.shade400, borderRadius: BorderRadius.circular(4)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(rsvNo, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(color: stColor.withOpacity(0.14), borderRadius: BorderRadius.circular(16)),
                            child: Text(widget.statusLabel(_status), style: TextStyle(color: stColor, fontSize: 11.5, fontWeight: FontWeight.w800)),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${_rsv['customer_name'] ?? 'عميل'}${(_rsv['customer_phone'] ?? '').toString().isNotEmpty ? ' • ${_rsv['customer_phone']}' : ''}',
                        style: const TextStyle(fontSize: 13, color: Colors.grey),
                      ),
                    ],
                  ),
                ),
                if (_busy) const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              controller: ctrl,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              children: [
                // Financial Summary
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTheme.primary.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      _statCol('الإجمالي', Fmt.money(total), AppTheme.primary),
                      _statCol('العربون المتاح', Fmt.money(dep), AppTheme.success),
                      _statCol('المتبقي', Fmt.money(rem), rem > 0 ? AppTheme.danger : AppTheme.success),
                    ],
                  ),
                ),
                if ((_rsv['notes'] ?? '').toString().trim().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text('ملاحظات: ${_rsv['notes']}', style: const TextStyle(fontSize: 12.5, color: Colors.grey)),
                ],
                const SizedBox(height: 12),

                // Quick Receipt Buttons
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => widget.onExportReceipt(_rsv, 'pdf'),
                        icon: const Icon(Icons.picture_as_pdf_outlined, size: 17),
                        label: const Text('إيصال PDF'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => widget.onExportReceipt(_rsv, 'image'),
                        icon: const Icon(Icons.image_outlined, size: 17),
                        label: const Text('إيصال صورة'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.outlined(
                      tooltip: 'طباعة',
                      onPressed: () => widget.onExportReceipt(_rsv, 'print'),
                      icon: const Icon(Icons.print_outlined, size: 19),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // Management Actions
                if (_isOpen) ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (_status == 'pending_reserve')
                        ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(backgroundColor: AppTheme.primary, foregroundColor: Colors.white),
                          onPressed: _busy ? null : _confirmReservation,
                          icon: const Icon(Icons.verified_outlined, size: 18),
                          label: const Text('تأكيد وحجز المخزون'),
                        ),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(backgroundColor: AppTheme.success, foregroundColor: Colors.white),
                        onPressed: _busy ? null : _deliverReservationDialog,
                        icon: const Icon(Icons.local_shipping_outlined, size: 18),
                        label: const Text('تسليم الحجز'),
                      ),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(backgroundColor: AppTheme.purple, foregroundColor: Colors.white),
                        onPressed: _busy ? null : _addDepositDialog,
                        icon: const Icon(Icons.payments_outlined, size: 18),
                        label: const Text('تسجيل عربون'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : () => widget.onEditRequested(_rsv),
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        label: const Text('تعديل الحجز'),
                      ),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(foregroundColor: AppTheme.danger, side: const BorderSide(color: AppTheme.danger)),
                        onPressed: _busy ? null : _cancelReservationDialog,
                        icon: const Icon(Icons.cancel_outlined, size: 18),
                        label: const Text('إلغاء الحجز'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                ],

                // Items Section
                Row(
                  children: [
                    Text('الأصناف (${items.length})', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5)),
                    const Spacer(),
                    if (_isOpen)
                      TextButton.icon(
                        onPressed: _busy ? null : _addItemToReservationDialog,
                        icon: const Icon(Icons.add, size: 18),
                        label: const Text('إضافة صنف'),
                      ),
                  ],
                ),
                ...items.map((it) {
                  final iid = Fmt.toInt(it['id']);
                  final active = (it['status'] ?? 'active').toString() == 'active';
                  final name = (it['product_name'] ?? 'صنف').toString();
                  final qty = Fmt.toDouble(it['quantity'], 1);
                  final up = Fmt.toDouble(it['unit_price']);
                  final lt = Fmt.toDouble(it['line_total'], qty * up);
                  final vLabel = (it['variant_label'] ?? it['variant_name'] ?? '').toString().trim();
                  final sMode = (it['sale_mode'] ?? '').toString().trim();
                  final itemNote = (it['note'] ?? it['notes'] ?? '').toString().trim();
                  return Card(
                    margin: const EdgeInsets.only(bottom: 6),
                    child: ListTile(
                      dense: true,
                      title: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            name,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              decoration: active ? null : TextDecoration.lineThrough,
                              color: active ? null : Colors.grey,
                            ),
                          ),
                          if (vLabel.isNotEmpty || sMode == 'full_set')
                            VariantChipBadge(variantLabel: vLabel, saleMode: sMode),
                        ],
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${Fmt.qty(qty)} × ${Fmt.money(up)} = ${Fmt.money(lt)}${active ? '' : ' (ملغى)'}'),
                          if (itemNote.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                '📝 $itemNote',
                                style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppTheme.primary),
                              ),
                            ),
                        ],
                      ),
                      trailing: (active && _isOpen)
                          ? IconButton(
                              tooltip: 'إلغاء الصنف',
                              icon: const Icon(Icons.remove_circle_outline, color: AppTheme.danger, size: 20),
                              onPressed: _busy ? null : () => _cancelSingleItem(iid, name),
                            )
                          : null,
                    ),
                  );
                }),

                // Attached Reservation Images (from server or local cache)
                FutureBuilder<List<String>>(
                  future: () async {
                    final srv = _ReservationsScreenState._parseImagesField(_rsv['images'] ?? _rsv['order_images']);
                    if (srv.isNotEmpty) return srv;
                    return _ReservationsScreenState._loadLocalRsvImages(Fmt.toInt(_rsv['id']));
                  }(),
                  builder: (context, snap) {
                    final imgs = snap.data ?? const <String>[];
                    if (imgs.isEmpty) return const SizedBox.shrink();
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 12),
                        Text('صور الحجز المرفقة (${imgs.length})', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                        const SizedBox(height: 6),
                        SizedBox(
                          height: 76,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: imgs.length,
                            separatorBuilder: (_, __) => const SizedBox(width: 8),
                            itemBuilder: (_, idx) {
                              final img = imgs[idx];
                              return InkWell(
                                borderRadius: BorderRadius.circular(10),
                                onTap: () => showDialog(
                                  context: context,
                                  builder: (dctx) => Dialog(
                                    backgroundColor: Colors.black,
                                    insetPadding: const EdgeInsets.all(12),
                                    child: Stack(
                                      children: [
                                        InteractiveViewer(
                                          child: img.startsWith('data:image')
                                              ? (() {
                                                  final b = _ReservationsScreenState._decodeDataUri(img);
                                                  return b != null
                                                      ? Image.memory(b, fit: BoxFit.contain)
                                                      : const SizedBox.shrink();
                                                })()
                                              : Image.network(
                                                  (img.startsWith('http://') || img.startsWith('https://'))
                                                      ? img
                                                      : '${ApiClient.instance.activeBaseUrl}${img.startsWith('/') ? img : '/$img'}',
                                                  fit: BoxFit.contain,
                                                ),
                                        ),
                                        Positioned(
                                          top: 6,
                                          left: 6,
                                          child: IconButton(
                                            icon: const Icon(Icons.close, color: Colors.white),
                                            onPressed: () => Navigator.pop(dctx),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                child: _ReservationsScreenState._buildThumb(img, size: 72),
                              );
                            },
                          ),
                        ),
                      ],
                    );
                  },
                ),

                // Vouchers History (with standalone voucher image/PDF export)
                if (vouchers.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text('سندات العربون والحركة المالية (${vouchers.length})', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5)),
                  const SizedBox(height: 6),
                  ...vouchers.map((v) {
                    final vType = (v['voucher_type'] ?? '').toString();
                    final isReceipt = vType == 'receipt_deposit';
                    final typeLabel = isReceipt
                        ? 'سند قبض عربون'
                        : (vType == 'apply_to_order' ? 'سند تخصيص عربون' : 'سند رد عربون');
                    final vNo = (v['voucher_number'] ?? '#${v['id'] ?? ''}').toString();
                    final vAmt = Fmt.toDouble(v['amount']);
                    final isWal = (v['payment_method'] ?? '').toString() == 'wallet';
                    final walName = (v['wallet_name'] ?? 'محفظة').toString();
                    final refNo = (v['reference_no'] ?? '').toString().trim();
                    final vDate = Fmt.dateShort(v['created_at']);
                    final vNote = (v['notes'] ?? v['note'] ?? '').toString().trim();

                    Future<void> exportVoucher(String mode) async {
                      try {
                        final rsvNo = (_rsv['reservation_number'] ?? '#$_rid').toString();
                        final noteParts = <String>[
                          'رقم الحجز: $rsvNo',
                          if (vNote.isNotEmpty) vNote,
                        ];
                        final bytes = await PdfInvoiceService.buildVoucherPdf(
                          title: typeLabel,
                          refNumber: vNo,
                          partyLabel: 'اسم العميل',
                          partyName: (_rsv['customer_name'] ?? 'عميل').toString(),
                          partyPhone: (_rsv['customer_phone'] ?? '').toString(),
                          amount: vAmt,
                          currency: 'ريال',
                          paymentMethod: isWal ? 'محفظة إلكترونية' : 'نقداً (الصندوق)',
                          walletSummary: isWal ? '$walName${refNo.isNotEmpty ? ' • مرجع: $refNo' : ''}' : null,
                          date: vDate,
                          notes: noteParts.join(' — '),
                        );
                        final safeName = 'deposit_voucher_${v['id'] ?? DateTime.now().millisecondsSinceEpoch}';
                        if (mode == 'image') {
                          final saved = await PdfInvoiceService.saveAndShareAsImage(bytes, safeName, share: false);
                          if (mounted) {
                            QuickToast.show(
                              context,
                              saved != null ? 'تم حفظ صورة سند العربون في المعرض ✓' : 'تعذر حفظ صورة السند',
                              isError: saved == null,
                            );
                          }
                        } else if (mode == 'share_image') {
                          await PdfInvoiceService.saveAndShareAsImage(bytes, safeName, share: true);
                        } else {
                          final saved = await PdfInvoiceService.savePdfToDevice(bytes, safeName);
                          if (mounted) {
                            QuickToast.show(
                              context,
                              saved != null ? 'تم حفظ سند العربون PDF ✓' : 'تعذر حفظ PDF',
                              isError: saved == null,
                            );
                          }
                        }
                      } catch (e) {
                        if (mounted) QuickToast.show(context, 'خطأ في تصدير السند: $e', isError: true);
                      }
                    }

                    return Card(
                      margin: const EdgeInsets.only(bottom: 6),
                      child: ListTile(
                        dense: true,
                        leading: CircleAvatar(
                          radius: 16,
                          backgroundColor: (isReceipt ? AppTheme.success : AppTheme.warning).withOpacity(0.15),
                          child: Icon(
                            isReceipt ? Icons.arrow_downward : Icons.arrow_upward,
                            size: 16,
                            color: isReceipt ? AppTheme.success : AppTheme.warning,
                          ),
                        ),
                        title: Text('$typeLabel • ${Fmt.money(vAmt)}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                        subtitle: Text(
                          '$vNo • ${isWal ? walName : 'نقداً'} • $vDate',
                          style: const TextStyle(fontSize: 11.5),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              tooltip: 'حفظ السند كصورة',
                              icon: const Icon(Icons.image_outlined, color: AppTheme.primary, size: 20),
                              onPressed: () => exportVoucher('image'),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              tooltip: 'مشاركة السند كصورة',
                              icon: const Icon(Icons.share_outlined, color: AppTheme.success, size: 19),
                              onPressed: () => exportVoucher('share_image'),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              tooltip: 'حفظ السند PDF',
                              icon: const Icon(Icons.picture_as_pdf_outlined, color: AppTheme.danger, size: 19),
                              onPressed: () => exportVoucher('pdf'),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                ],

                if (canDelete) ...[
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(foregroundColor: AppTheme.danger, side: const BorderSide(color: AppTheme.danger)),
                      onPressed: _busy ? null : _deleteReservation,
                      icon: const Icon(Icons.delete_forever_outlined),
                      label: const Text('حذف سجل الحجز نهائياً'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statCol(String label, String value, Color color) {
    return Column(
      children: [
        Text(label, style: const TextStyle(fontSize: 11, color: Colors.grey)),
        const SizedBox(height: 3),
        Text(value, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w900, color: color)),
      ],
    );
  }
}

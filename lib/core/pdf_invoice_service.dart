import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'formatters.dart';

class PdfInvoiceService {
  static pw.Font? _regular;
  static pw.Font? _bold;
  static pw.MemoryImage? _logo;

  static Future<void> _ensureAssets() async {
    _regular ??= pw.Font.ttf(await rootBundle.load('assets/fonts/NotoSansArabic-Regular.ttf'));
    _bold ??= pw.Font.ttf(await rootBundle.load('assets/fonts/NotoSansArabic-Bold.ttf'));
    if (_logo == null) {
      try {
        final bytes = await rootBundle.load('assets/icon.png');
        _logo = pw.MemoryImage(bytes.buffer.asUint8List());
      } catch (_) {}
    }
  }

  static String _arPayment(String pm) {
    final s = pm.trim().toLowerCase();
    if (s == 'cash' || s == 'نقداً' || s == 'نقدي') return 'نقداً (الصندوق)';
    if (s == 'wallet' || s == 'محفظة') return 'محفظة إلكترونية';
    if (s == 'mixed' || s == 'مختلط') return 'مختلط (نقد + محفظة)';
    if (s == 'credit' || s == 'آجل') return 'آجل';
    if (s == 'cod' || s == 'عند الاستلام') return 'الدفع عند الاستلام';
    if (s == 'prepaid' || s == 'مسبق') return 'مدفوع مسبقاً';
    return pm;
  }

  static Future<Uint8List> buildInvoicePdf({
    required String title,
    required String invoiceNumber,
    required String dateStr,
    required String customerName,
    String customerPhone = '',
    String customerAddress = '',
    String paymentMethod = '',
    String driverName = '',
    String statusText = '',
    required List<Map<String, dynamic>> items,
    required double subTotal,
    double discount = 0,
    double deliveryFee = 0,
    required double grandTotal,
    double paidAmount = 0,
    String notes = '',
    List<Map<String, dynamic>> statusLog = const [],
  }) async {
    await _ensureAssets();
    final doc = pw.Document();
    final theme = pw.ThemeData.withFont(base: _regular!, bold: _bold!);

    double computedGross = 0;
    double itemsDiscountSum = 0;
    final List<List<String>> tableData = [];

    for (final it in items) {
      final qty = Fmt.toDouble(it['quantity'], 1);
      final price = Fmt.toDouble(it['unit_price'] ?? it['price'] ?? it['sale_price']);
      final itemDisc = Fmt.toDouble(it['discount']);
      final lineGross = price * qty;
      final lineDiscTotal = itemDisc * qty;
      final lineNet = Fmt.toDouble(it['total_price'] ?? it['line_total']) > 0
          ? Fmt.toDouble(it['total_price'] ?? it['line_total'])
          : (lineGross - lineDiscTotal).clamp(0, double.infinity);

      computedGross += lineGross;
      itemsDiscountSum += lineDiscTotal;

      final baseName = (it['product_name'] ?? it['name'] ?? 'صنف').toString().trim();
      final variant = (it['variant_label'] ?? it['variant_name'] ?? '').toString().trim();
      final fullName = variant.isNotEmpty ? '$baseName ($variant)' : baseName;

      tableData.add([
        Fmt.money(lineNet),
        itemDisc > 0 ? '-${Fmt.money(lineDiscTotal)}' : '0',
        Fmt.money(price),
        Fmt.money(qty),
        fullName,
      ]);
    }

    if (tableData.isEmpty) {
      tableData.add(['-', '-', '-', '-', 'لا توجد أصناف مسجلة']);
    }

    final displaySubTotal = computedGross > 0 ? computedGross : (subTotal > 0 ? subTotal : grandTotal + discount);
    final remaining = (grandTotal - paidAmount).clamp(0, double.infinity);

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        theme: theme,
        textDirection: pw.TextDirection.rtl,
        margin: const pw.EdgeInsets.all(24),
        build: (context) => [
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            children: [
              pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text('إدارة لمسات منزلية — ابن المختار',
                      style: pw.TextStyle(fontSize: 17, fontWeight: pw.FontWeight.bold, color: PdfColors.blue900)),
                  pw.SizedBox(height: 3),
                  pw.Text(title, style: pw.TextStyle(fontSize: 13.5, fontWeight: pw.FontWeight.bold)),
                  pw.Text('رقم المستند: $invoiceNumber  |  التاريخ: $dateStr',
                      style: const pw.TextStyle(fontSize: 9.5, color: PdfColors.grey700)),
                  if (statusText.isNotEmpty)
                    pw.Text('الحالة: $statusText', style: pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold, color: PdfColors.blue800)),
                ],
              ),
              if (_logo != null) pw.Image(_logo!, width: 56, height: 56),
            ],
          ),
          pw.Divider(color: PdfColors.blue700, thickness: 1.5),
          pw.SizedBox(height: 6),
          pw.Container(
            padding: const pw.EdgeInsets.all(10),
            decoration: pw.BoxDecoration(
              color: PdfColors.grey100,
              borderRadius: pw.BorderRadius.circular(8),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text('العميل: $customerName', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11)),
                if (customerPhone.isNotEmpty) pw.Text('الهاتف: $customerPhone', style: const pw.TextStyle(fontSize: 10)),
                if (customerAddress.trim().isNotEmpty && customerAddress.trim() != '-')
                  pw.Text('العنوان: $customerAddress', style: const pw.TextStyle(fontSize: 10)),
                if (paymentMethod.isNotEmpty)
                  pw.Text('طريقة الدفع: ${_arPayment(paymentMethod)}', style: const pw.TextStyle(fontSize: 10)),
                if (driverName.isNotEmpty) pw.Text('المندوب: $driverName', style: const pw.TextStyle(fontSize: 10)),
              ],
            ),
          ),
          pw.SizedBox(height: 12),
          pw.TableHelper.fromTextArray(
            headers: ['الإجمالي', 'الخصم', 'السعر', 'الكمية', 'الصنف'],
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, color: PdfColors.white, fontSize: 9.5),
            headerDecoration: const pw.BoxDecoration(color: PdfColors.blue800),
            cellStyle: const pw.TextStyle(fontSize: 9.5),
            cellPadding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            cellAlignments: {
              0: pw.Alignment.centerLeft,
              1: pw.Alignment.center,
              2: pw.Alignment.center,
              3: pw.Alignment.center,
              4: pw.Alignment.centerRight,
            },
            data: tableData,
          ),
          pw.SizedBox(height: 14),
          pw.Align(
            alignment: pw.Alignment.centerLeft,
            child: pw.Container(
              width: 250,
              padding: const pw.EdgeInsets.all(10),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(color: PdfColors.grey400),
                borderRadius: pw.BorderRadius.circular(8),
              ),
              child: pw.Column(
                children: [
                  _pdfRow('المجموع قبل الخصم', Fmt.money(displaySubTotal)),
                  if (itemsDiscountSum > 0) _pdfRow('خصم الأصناف', '-${Fmt.money(itemsDiscountSum)}'),
                  if (discount > 0) _pdfRow('الخصم الإجمالي', '-${Fmt.money(discount)}'),
                  if (deliveryFee > 0) _pdfRow('رسوم التوصيل', Fmt.money(deliveryFee)),
                  pw.Divider(),
                  _pdfRow('الإجمالي النهائي', Fmt.money(grandTotal), bold: true),
                  if (paidAmount > 0) _pdfRow('المدفوع', Fmt.money(paidAmount)),
                  if (paidAmount > 0 && remaining > 0) _pdfRow('المتبقي', Fmt.money(remaining), bold: true),
                ],
              ),
            ),
          ),
          if (notes.trim().isNotEmpty) ...[
            pw.SizedBox(height: 12),
            pw.Container(
              width: double.infinity,
              padding: const pw.EdgeInsets.all(10),
              decoration: pw.BoxDecoration(
                color: PdfColors.amber50,
                border: pw.Border.all(color: PdfColors.amber300),
                borderRadius: pw.BorderRadius.circular(8),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text('ملاحظات:', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold, color: PdfColors.amber900)),
                  pw.SizedBox(height: 2),
                  pw.Text(notes.trim(), style: const pw.TextStyle(fontSize: 9.5, color: PdfColors.grey900)),
                ],
              ),
            ),
          ],
          if (statusLog.isNotEmpty) ...[
            pw.SizedBox(height: 12),
            pw.Text('سجل النشاط والحالات:', style: pw.TextStyle(fontSize: 10.5, fontWeight: pw.FontWeight.bold, color: PdfColors.blue900)),
            pw.SizedBox(height: 4),
            ...statusLog.take(8).map((log) {
              final st = (log['new_status'] ?? log['status'] ?? '').toString();
              final dt = Fmt.dateShort(log['change_date'] ?? log['created_at']);
              final nt = (log['notes'] ?? log['note'] ?? '').toString().trim();
              return pw.Padding(
                padding: const pw.EdgeInsets.symmetric(vertical: 2),
                child: pw.Text('• $dt — $st${nt.isNotEmpty ? " ($nt)" : ""}',
                    style: const pw.TextStyle(fontSize: 8.8, color: PdfColors.grey800)),
              );
            }),
          ],
        ],
      ),
    );
    return doc.save();
  }

  static Future<Uint8List> buildSupplierStatementPdf({
    required String supplierName,
    String supplierPhone = '',
    required double currentBalance,
    required List<Map<String, dynamic>> rows,
    Map<String, dynamic>? summary,
  }) async {
    await _ensureAssets();
    final doc = pw.Document();
    final theme = pw.ThemeData.withFont(base: _regular!, bold: _bold!);

    double calcCredit = 0;
    double calcDebit = 0;
    final List<List<String>> tableRows = [];

    for (final r in rows) {
      final type = (r['type'] ?? '').toString().toLowerCase().trim();
      final amt = Fmt.toDouble(r['amount']);
      final explicitCredit = Fmt.toDouble(r['credit']);
      final explicitDebit = Fmt.toDouble(r['debit']);

      double credit = explicitCredit;
      double debit = explicitDebit;
      if (credit == 0 && debit == 0 && amt > 0) {
        if (type == 'purchase' || type == 'receipt') {
          credit = amt;
        } else {
          debit = amt;
        }
      }
      calcCredit += credit;
      calcDebit += debit;

      final inv = (r['invoice_number'] ?? '').toString().trim();
      final note = (r['note'] ?? r['description'] ?? '').toString().trim();
      final wallet = (r['wallet_name'] ?? '').toString().trim();
      final pm = (r['payment_method'] ?? '').toString().trim();

      String label;
      if (type == 'purchase') {
        label = inv.isNotEmpty ? 'فاتورة شراء #$inv' : 'فاتورة شراء آجل';
      } else if (type == 'payment' || type == 'supplier_payment') {
        final via = wallet.isNotEmpty ? 'محفظة $wallet' : _arPayment(pm.isEmpty ? 'cash' : pm);
        label = 'سند صرف ($via)';
      } else if (type == 'receipt') {
        final via = wallet.isNotEmpty ? 'محفظة $wallet' : _arPayment(pm.isEmpty ? 'cash' : pm);
        label = 'سند قبض / استرداد ($via)';
      } else if (type == 'return') {
        label = 'مرتجع مشتريات';
      } else {
        label = type.isNotEmpty ? type : 'حركة حساب';
      }
      if (note.isNotEmpty) label = '$label — $note';

      final running = Fmt.toDouble(r['balance_after'] ?? r['balance'] ?? r['running_balance']);
      tableRows.add([
        Fmt.money(running),
        credit > 0 ? Fmt.money(credit) : '-',
        debit > 0 ? Fmt.money(debit) : '-',
        label,
        Fmt.dateShort(r['created_at'] ?? r['date']),
      ]);
    }

    if (tableRows.isEmpty) {
      tableRows.add(['-', '-', '-', 'لا توجد حركات مسجلة لهذا المورد', '-']);
    }

    final opening = Fmt.toDouble(summary?['opening_balance'] ?? summary?['previous_balance']);
    final totalCredit = Fmt.toDouble(summary?['total_credit']) > 0 ? Fmt.toDouble(summary?['total_credit']) : calcCredit;
    final totalDebit = Fmt.toDouble(summary?['total_debit']) > 0 ? Fmt.toDouble(summary?['total_debit']) : calcDebit;
    final closing = summary != null && summary['final_balance'] != null
        ? Fmt.toDouble(summary['final_balance'])
        : currentBalance;

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        theme: theme,
        textDirection: pw.TextDirection.rtl,
        margin: const pw.EdgeInsets.all(24),
        build: (context) => [
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text('إدارة لمسات منزلية — كشف حساب مورد',
                      style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold, color: PdfColors.blue900)),
                  pw.Text('المورد: $supplierName${supplierPhone.isNotEmpty ? "  |  $supplierPhone" : ""}',
                      style: const pw.TextStyle(fontSize: 11)),
                  pw.Text('تاريخ الطباعة: ${Fmt.todayIso()}  |  عدد الحركات: ${rows.length}',
                      style: const pw.TextStyle(fontSize: 9.5, color: PdfColors.grey700)),
                ],
              ),
              if (_logo != null) pw.Image(_logo!, width: 52, height: 52),
            ],
          ),
          pw.Divider(color: PdfColors.blue700),
          pw.SizedBox(height: 6),
          pw.Row(
            children: [
              _summaryBox('الرصيد الافتتاحي', Fmt.money(opening), PdfColors.grey700),
              pw.SizedBox(width: 6),
              _summaryBox('إجمالي له (دائن)', Fmt.money(totalCredit), PdfColors.red800),
              pw.SizedBox(width: 6),
              _summaryBox('إجمالي عليه (مدين)', Fmt.money(totalDebit), PdfColors.green800),
              pw.SizedBox(width: 6),
              _summaryBox('الرصيد الختامي', Fmt.money(closing), PdfColors.blue900),
            ],
          ),
          pw.SizedBox(height: 12),
          pw.TableHelper.fromTextArray(
            headers: ['الرصيد', 'دائن (له)', 'مدين (عليه)', 'البيان والملاحظات', 'التاريخ'],
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, color: PdfColors.white, fontSize: 9),
            headerDecoration: const pw.BoxDecoration(color: PdfColors.blue800),
            cellStyle: const pw.TextStyle(fontSize: 8.8),
            cellPadding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 5),
            cellAlignments: {
              0: pw.Alignment.centerLeft,
              1: pw.Alignment.center,
              2: pw.Alignment.center,
              3: pw.Alignment.centerRight,
              4: pw.Alignment.center,
            },
            data: tableRows,
          ),
        ],
      ),
    );
    return doc.save();
  }

  static Future<Uint8List> buildVoucherPdf({
    required String title,
    required String partyLabel,
    required String partyName,
    String partyPhone = '',
    required double amount,
    String currencyCode = '',
    required String paymentMethod,
    String walletSummary = '',
    double transferFee = 0,
    bool feeDeducted = false,
    required String dateStr,
    String notes = '',
    double? balanceBefore,
    double? balanceAfter,
  }) async {
    await _ensureAssets();
    final doc = pw.Document();
    final theme = pw.ThemeData.withFont(base: _regular!, bold: _bold!);

    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        theme: theme,
        textDirection: pw.TextDirection.rtl,
        margin: const pw.EdgeInsets.all(28),
        build: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text('إدارة لمسات منزلية — ابن المختار',
                        style: pw.TextStyle(fontSize: 17, fontWeight: pw.FontWeight.bold, color: PdfColors.blue900)),
                    pw.SizedBox(height: 4),
                    pw.Text(title, style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
                    pw.Text('التاريخ: $dateStr', style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700)),
                  ],
                ),
                if (_logo != null) pw.Image(_logo!, width: 58, height: 58),
              ],
            ),
            pw.Divider(color: PdfColors.blue700, thickness: 1.5),
            pw.SizedBox(height: 14),
            pw.Container(
              width: double.infinity,
              padding: const pw.EdgeInsets.all(14),
              decoration: pw.BoxDecoration(
                color: PdfColors.grey100,
                borderRadius: pw.BorderRadius.circular(10),
                border: pw.Border.all(color: PdfColors.grey300),
              ),
              child: pw.Column(
                children: [
                  _pdfRow(partyLabel, partyName, bold: true),
                  if (partyPhone.isNotEmpty) _pdfRow('رقم الهاتف', partyPhone),
                  pw.Divider(),
                  _pdfRow('المبلغ', '${Fmt.money(amount)} $currencyCode', bold: true),
                  _pdfRow('طريقة الدفع', _arPayment(paymentMethod)),
                  if (walletSummary.isNotEmpty) _pdfRow('تفاصيل الصندوق/المحافظ', walletSummary),
                  if (transferFee > 0) ...[
                    _pdfRow('رسوم التحويل', Fmt.money(transferFee)),
                    _pdfRow('احتساب الرسوم', feeDeducted ? 'مخصومة من المبلغ' : 'مضافة فوق المبلغ'),
                  ],
                  if (balanceBefore != null) _pdfRow('الرصيد قبل السند', Fmt.money(balanceBefore)),
                  if (balanceAfter != null) _pdfRow('الرصيد بعد السند', Fmt.money(balanceAfter), bold: true),
                ],
              ),
            ),
            if (notes.trim().isNotEmpty) ...[
              pw.SizedBox(height: 14),
              pw.Container(
                width: double.infinity,
                padding: const pw.EdgeInsets.all(10),
                decoration: pw.BoxDecoration(
                  color: PdfColors.amber50,
                  border: pw.Border.all(color: PdfColors.amber300),
                  borderRadius: pw.BorderRadius.circular(8),
                ),
                child: pw.Text('ملاحظات: ${notes.trim()}', style: const pw.TextStyle(fontSize: 10)),
              ),
            ],
            pw.Spacer(),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
              children: [
                pw.Text('توقيع المستلم: ___________________', style: const pw.TextStyle(fontSize: 10)),
                pw.Text('توقيع المحاسب: ___________________', style: const pw.TextStyle(fontSize: 10)),
              ],
            ),
          ],
        ),
      ),
    );
    return doc.save();
  }

  static pw.Widget _summaryBox(String label, String val, PdfColor col) {
    return pw.Expanded(
      child: pw.Container(
        padding: const pw.EdgeInsets.all(7),
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: col),
          borderRadius: pw.BorderRadius.circular(6),
        ),
        child: pw.Column(
          children: [
            pw.Text(label, style: pw.TextStyle(fontSize: 8.5, color: col, fontWeight: pw.FontWeight.bold)),
            pw.SizedBox(height: 2),
            pw.Text(val, style: pw.TextStyle(fontSize: 10.5, color: col, fontWeight: pw.FontWeight.bold)),
          ],
        ),
      ),
    );
  }

  static pw.Widget _pdfRow(String label, String val, {bool bold = false}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 3),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(val, style: pw.TextStyle(fontSize: bold ? 12 : 10, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal)),
          pw.Text(label, style: pw.TextStyle(fontSize: bold ? 11 : 10, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal)),
        ],
      ),
    );
  }

  static Future<void> printPdf(Uint8List bytes, String name) async {
    await Printing.layoutPdf(onLayout: (_) async => bytes, name: name);
  }

  static Future<void> sharePdf(Uint8List bytes, String filename) async {
    await Printing.sharePdf(bytes: bytes, filename: filename);
  }
}

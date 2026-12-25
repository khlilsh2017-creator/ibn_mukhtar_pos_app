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

  static Future<Uint8List> buildInvoicePdf({
    required String title,
    required String invoiceNumber,
    required String dateStr,
    required String customerName,
    String customerPhone = '',
    String customerAddress = '',
    String paymentMethod = '',
    required List<Map<String, dynamic>> items,
    required double subTotal,
    double discount = 0,
    double deliveryFee = 0,
    required double grandTotal,
    double paidAmount = 0,
    String notes = '',
  }) async {
    await _ensureAssets();
    final doc = pw.Document();
    final theme = pw.ThemeData.withFont(base: _regular!, bold: _bold!);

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
                      style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold, color: PdfColors.blue900)),
                  pw.SizedBox(height: 4),
                  pw.Text(title, style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
                  pw.Text('رقم المستند: $invoiceNumber  |  التاريخ: $dateStr',
                      style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700)),
                ],
              ),
              if (_logo != null) pw.Image(_logo!, width: 58, height: 58),
            ],
          ),
          pw.Divider(color: PdfColors.blue700, thickness: 1.5),
          pw.SizedBox(height: 8),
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
                if (customerAddress.isNotEmpty) pw.Text('العنوان: $customerAddress', style: const pw.TextStyle(fontSize: 10)),
                if (paymentMethod.isNotEmpty) pw.Text('طريقة الدفع: $paymentMethod', style: const pw.TextStyle(fontSize: 10)),
              ],
            ),
          ),
          pw.SizedBox(height: 12),
          pw.TableHelper.fromTextArray(
            headers: ['الإجمالي', 'السعر', 'الكمية', 'الصنف'],
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, color: PdfColors.white, fontSize: 10),
            headerDecoration: const pw.BoxDecoration(color: PdfColors.blue800),
            cellStyle: const pw.TextStyle(fontSize: 10),
            cellPadding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            cellAlignments: {
              0: pw.Alignment.centerLeft,
              1: pw.Alignment.center,
              2: pw.Alignment.center,
              3: pw.Alignment.centerRight,
            },
            data: items.map((it) {
              final qty = Fmt.toDouble(it['quantity'], 1);
              final price = Fmt.toDouble(it['unit_price'] ?? it['price']);
              final disc = Fmt.toDouble(it['discount']);
              final line = ((price - disc) * qty).clamp(0, double.infinity);
              return [
                Fmt.money(line),
                Fmt.money(price),
                Fmt.money(qty),
                (it['product_name'] ?? it['name'] ?? '').toString(),
              ];
            }).toList(),
          ),
          pw.SizedBox(height: 14),
          pw.Align(
            alignment: pw.Alignment.centerLeft,
            child: pw.Container(
              width: 230,
              padding: const pw.EdgeInsets.all(10),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(color: PdfColors.grey400),
                borderRadius: pw.BorderRadius.circular(8),
              ),
              child: pw.Column(
                children: [
                  _pdfRow('المجموع الفرعي', Fmt.money(subTotal)),
                  if (discount > 0) _pdfRow('الخصم', '-${Fmt.money(discount)}'),
                  if (deliveryFee > 0) _pdfRow('رسوم التوصيل', Fmt.money(deliveryFee)),
                  pw.Divider(),
                  _pdfRow('الإجمالي النهائي', Fmt.money(grandTotal), bold: true),
                  if (paidAmount > 0 && paidAmount < grandTotal) ...[
                    _pdfRow('المدفوع', Fmt.money(paidAmount)),
                    _pdfRow('المتبقي', Fmt.money(grandTotal - paidAmount), bold: true),
                  ],
                ],
              ),
            ),
          ),
          if (notes.isNotEmpty) ...[
            pw.SizedBox(height: 12),
            pw.Text('ملاحظات: $notes', style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey800)),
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
  }) async {
    await _ensureAssets();
    final doc = pw.Document();
    final theme = pw.ThemeData.withFont(base: _regular!, bold: _bold!);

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
                  pw.Text('المورد: $supplierName  ${supplierPhone.isNotEmpty ? "| $supplierPhone" : ""}',
                      style: const pw.TextStyle(fontSize: 11)),
                  pw.Text('الرصيد الحالي: ${Fmt.money(currentBalance)}  |  تاريخ الطباعة: ${Fmt.todayIso()}',
                      style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
                ],
              ),
              if (_logo != null) pw.Image(_logo!, width: 52, height: 52),
            ],
          ),
          pw.Divider(color: PdfColors.blue700),
          pw.SizedBox(height: 10),
          pw.TableHelper.fromTextArray(
            headers: ['الرصيد', 'دائن (له)', 'مدين (عليه)', 'البيان', 'التاريخ'],
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, color: PdfColors.white, fontSize: 9.5),
            headerDecoration: const pw.BoxDecoration(color: PdfColors.blue800),
            cellStyle: const pw.TextStyle(fontSize: 9),
            cellPadding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 5),
            data: rows.map((r) {
              return [
                Fmt.money(r['balance'] ?? r['running_balance'] ?? 0),
                Fmt.money(r['credit'] ?? 0),
                Fmt.money(r['debit'] ?? 0),
                (r['description'] ?? r['note'] ?? r['type'] ?? '').toString(),
                Fmt.dateShort(r['date'] ?? r['created_at']),
              ];
            }).toList(),
          ),
        ],
      ),
    );
    return doc.save();
  }

  static pw.Widget _pdfRow(String label, String val, {bool bold = false}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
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

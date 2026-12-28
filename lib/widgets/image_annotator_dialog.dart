import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import '../core/api_client.dart';
import '../core/app_theme.dart';

enum _AnnotTool { pen, circle }

class _Stroke {
  final _AnnotTool tool;
  final Color color;
  final double widthRatio; // relative to image min(width, height)
  final List<Offset> points; // normalized 0..1 in image coordinates

  _Stroke({
    required this.tool,
    required this.color,
    required this.widthRatio,
    required this.points,
  });
}

/// Full-screen lightweight image annotator (pure Flutter, zero extra packages).
/// Supports freehand pen + circle/oval highlight, colors, thickness, undo & clear.
/// Returns a `data:image/png;base64,...` string on save, or `null` if cancelled.
class ImageAnnotatorDialog extends StatefulWidget {
  final String rawImage;

  const ImageAnnotatorDialog({super.key, required this.rawImage});

  static Future<String?> open(BuildContext context, String rawImage) {
    return Navigator.of(context).push<String>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => ImageAnnotatorDialog(rawImage: rawImage),
      ),
    );
  }

  @override
  State<ImageAnnotatorDialog> createState() => _ImageAnnotatorDialogState();
}

class _ImageAnnotatorDialogState extends State<ImageAnnotatorDialog> {
  ui.Image? _image;
  bool _loading = true;
  bool _saving = false;
  String? _error;

  final List<_Stroke> _strokes = [];
  _Stroke? _activeStroke;

  _AnnotTool _tool = _AnnotTool.pen;
  Color _color = const Color(0xFFEF4444); // Red default
  double _widthRatio = 0.012; // Medium

  static const List<Color> _palette = [
    Color(0xFFEF4444), // Red
    Color(0xFFFACC15), // Yellow
    Color(0xFF22C55E), // Green
    Color(0xFF3B82F6), // Blue
    Colors.white,
    Colors.black,
  ];

  @override
  void initState() {
    super.initState();
    _loadImage();
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  Future<void> _loadImage() async {
    try {
      final raw = widget.rawImage.trim();
      Uint8List? bytes;
      if (raw.startsWith('data:image')) {
        final idx = raw.indexOf(',');
        if (idx > 0) {
          bytes = base64Decode(raw.substring(idx + 1).trim());
        }
      } else if (raw.isNotEmpty) {
        final url = (raw.startsWith('http://') || raw.startsWith('https://'))
            ? raw
            : '${ApiClient.instance.activeBaseUrl}${raw.startsWith('/') ? raw : '/$raw'}';
        final resp = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 15));
        if (resp.statusCode == 200 && resp.bodyBytes.isNotEmpty) {
          bytes = resp.bodyBytes;
        }
      }

      if (bytes == null || bytes.isEmpty) {
        if (mounted) setState(() { _error = 'تعذر تحميل الصورة للرسم'; _loading = false; });
        return;
      }

      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      setState(() {
        _image = frame.image;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'تعذر فتح الصورة: $e';
          _loading = false;
        });
      }
    }
  }

  Rect _computeImageRect(Size boxSize, ui.Image img) {
    final imgW = img.width.toDouble();
    final imgH = img.height.toDouble();
    final scale = (boxSize.width / imgW).clamp(0.0, double.infinity);
    final scaleH = (boxSize.height / imgH).clamp(0.0, double.infinity);
    final fit = scale < scaleH ? scale : scaleH;
    final drawW = imgW * fit;
    final drawH = imgH * fit;
    final left = (boxSize.width - drawW) / 2.0;
    final top = (boxSize.height - drawH) / 2.0;
    return Rect.fromLTWH(left, top, drawW, drawH);
  }

  Offset? _toNormalized(Offset localPos, Rect imgRect) {
    if (imgRect.width <= 0 || imgRect.height <= 0) return null;
    final nx = ((localPos.dx - imgRect.left) / imgRect.width).clamp(0.0, 1.0);
    final ny = ((localPos.dy - imgRect.top) / imgRect.height).clamp(0.0, 1.0);
    return Offset(nx, ny);
  }

  Future<void> _saveAnnotated() async {
    final img = _image;
    if (img == null || _saving) return;
    if (_strokes.isEmpty) {
      Navigator.of(context).pop(null);
      return;
    }

    setState(() => _saving = true);
    try {
      // Cap export dimension at 800px to keep payload fast & compact
      final origW = img.width.toDouble();
      final origH = img.height.toDouble();
      final maxSide = origW > origH ? origW : origH;
      final scale = maxSide > 800.0 ? (800.0 / maxSide) : 1.0;
      final outW = (origW * scale).round().clamp(1, 800);
      final outH = (origH * scale).round().clamp(1, 800);

      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()));
      final dstRect = Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble());
      final srcRect = Rect.fromLTWH(0, 0, origW, origH);

      canvas.drawImageRect(img, srcRect, dstRect, Paint()..filterQuality = FilterQuality.high);
      _paintStrokes(canvas, dstRect, _strokes);

      final picture = recorder.endRecording();
      final outImage = await picture.toImage(outW, outH);
      final byteData = await outImage.toByteData(format: ui.ImageByteFormat.png);
      outImage.dispose();

      if (byteData == null) {
        throw Exception('فشل تصدير الصورة');
      }
      final bytes = byteData.buffer.asUint8List();
      final dataUri = 'data:image/png;base64,${base64Encode(bytes)}';
      if (mounted) {
        Navigator.of(context).pop(dataUri);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذر حفظ التعديل: $e'), backgroundColor: AppTheme.danger),
        );
      }
    }
  }

  static void _paintStrokes(Canvas canvas, Rect rect, List<_Stroke> strokes) {
    final minDim = rect.width < rect.height ? rect.width : rect.height;
    for (final s in strokes) {
      if (s.points.isEmpty) continue;
      final paint = Paint()
        ..color = s.color
        ..strokeWidth = (s.widthRatio * minDim).clamp(2.0, 28.0)
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true;

      if (s.tool == _AnnotTool.circle && s.points.length >= 2) {
        final p1 = Offset(rect.left + s.points.first.dx * rect.width, rect.top + s.points.first.dy * rect.height);
        final p2 = Offset(rect.left + s.points.last.dx * rect.width, rect.top + s.points.last.dy * rect.height);
        canvas.drawOval(Rect.fromPoints(p1, p2), paint);
      } else {
        if (s.points.length == 1) {
          final p = Offset(rect.left + s.points.first.dx * rect.width, rect.top + s.points.first.dy * rect.height);
          canvas.drawCircle(p, paint.strokeWidth / 2, paint..style = PaintingStyle.fill);
        } else {
          final path = Path();
          final first = Offset(rect.left + s.points.first.dx * rect.width, rect.top + s.points.first.dy * rect.height);
          path.moveTo(first.dx, first.dy);
          for (int i = 1; i < s.points.length; i++) {
            final p = Offset(rect.left + s.points[i].dx * rect.width, rect.top + s.points[i].dy * rect.height);
            path.lineTo(p.dx, p.dy);
          }
          canvas.drawPath(path, paint);
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          title: const Text('تحديد ورسم على الصورة', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          actions: [
            IconButton(
              tooltip: 'تراجع',
              onPressed: _strokes.isEmpty ? null : () => setState(() => _strokes.removeLast()),
              icon: const Icon(Icons.undo),
            ),
            IconButton(
              tooltip: 'مسح الكل',
              onPressed: _strokes.isEmpty ? null : () => setState(() => _strokes.clear()),
              icon: const Icon(Icons.delete_sweep_outlined),
            ),
            const SizedBox(width: 4),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.success,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                onPressed: _saving || _image == null ? null : _saveAnnotated,
                icon: _saving
                    ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.check, size: 18),
                label: const Text('حفظ', style: TextStyle(fontWeight: FontWeight.w700)),
              ),
            ),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator(color: Colors.white))
            : (_error != null || _image == null)
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(_error ?? 'تعذر تحميل الصورة', style: const TextStyle(color: Colors.white70)),
                    ),
                  )
                : Column(
                    children: [
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final boxSize = Size(constraints.maxWidth, constraints.maxHeight);
                            final imgRect = _computeImageRect(boxSize, _image!);
                            return GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onPanStart: (details) {
                                final norm = _toNormalized(details.localPosition, imgRect);
                                if (norm == null) return;
                                final stroke = _Stroke(
                                  tool: _tool,
                                  color: _color,
                                  widthRatio: _widthRatio,
                                  points: [norm],
                                );
                                setState(() {
                                  _activeStroke = stroke;
                                  _strokes.add(stroke);
                                });
                              },
                              onPanUpdate: (details) {
                                if (_activeStroke == null) return;
                                final norm = _toNormalized(details.localPosition, imgRect);
                                if (norm == null) return;
                                setState(() {
                                  if (_activeStroke!.tool == _AnnotTool.circle) {
                                    if (_activeStroke!.points.length == 1) {
                                      _activeStroke!.points.add(norm);
                                    } else {
                                      _activeStroke!.points[_activeStroke!.points.length - 1] = norm;
                                    }
                                  } else {
                                    _activeStroke!.points.add(norm);
                                  }
                                });
                              },
                              onPanEnd: (_) => _activeStroke = null,
                              child: CustomPaint(
                                size: boxSize,
                                painter: _AnnotatorPainter(
                                  image: _image!,
                                  imageRect: imgRect,
                                  strokes: _strokes,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      // Bottom Controls: Tool + Colors + Thickness
                      SafeArea(
                        top: false,
                        child: Container(
                          color: const Color(0xFF141414),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                children: [
                                  // Tool switcher: Pen vs Circle
                                  ChoiceChip(
                                    label: const Text('قلم', style: TextStyle(fontSize: 12)),
                                    avatar: const Icon(Icons.edit, size: 15),
                                    selected: _tool == _AnnotTool.pen,
                                    onSelected: (_) => setState(() => _tool = _AnnotTool.pen),
                                  ),
                                  const SizedBox(width: 6),
                                  ChoiceChip(
                                    label: const Text('دائرة', style: TextStyle(fontSize: 12)),
                                    avatar: const Icon(Icons.circle_outlined, size: 15),
                                    selected: _tool == _AnnotTool.circle,
                                    onSelected: (_) => setState(() => _tool = _AnnotTool.circle),
                                  ),
                                  const Spacer(),
                                  // Stroke thickness
                                  _thicknessBtn('رفيع', 0.007),
                                  const SizedBox(width: 4),
                                  _thicknessBtn('متوسط', 0.012),
                                  const SizedBox(width: 4),
                                  _thicknessBtn('سميك', 0.022),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                                children: _palette.map((c) {
                                  final selected = _color.value == c.value;
                                  return GestureDetector(
                                    onTap: () => setState(() => _color = c),
                                    child: Container(
                                      width: 30,
                                      height: 30,
                                      decoration: BoxDecoration(
                                        color: c,
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: selected ? Colors.amberAccent : Colors.white38,
                                          width: selected ? 3 : 1.5,
                                        ),
                                      ),
                                    ),
                                  );
                                }).toList(),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
      ),
    );
  }

  Widget _thicknessBtn(String label, double ratio) {
    final active = (_widthRatio - ratio).abs() < 0.001;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => setState(() => _widthRatio = ratio),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: active ? AppTheme.primary : Colors.white12,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? Colors.white : Colors.white70,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _AnnotatorPainter extends CustomPainter {
  final ui.Image image;
  final Rect imageRect;
  final List<_Stroke> strokes;

  _AnnotatorPainter({
    required this.image,
    required this.imageRect,
    required this.strokes,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final src = Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());
    canvas.drawImageRect(image, src, imageRect, Paint()..filterQuality = FilterQuality.medium);
    canvas.save();
    canvas.clipRect(imageRect);
    _ImageAnnotatorDialogState._paintStrokes(canvas, imageRect, strokes);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _AnnotatorPainter oldDelegate) => true;
}

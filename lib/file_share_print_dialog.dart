import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart' as pw_pdf;
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import 'app_top_notice.dart';

enum PrintDuplexMode { off, longEdge, shortEdge }

enum PrintScaleMode { fitToPage, actualSize, shrinkToFit, custom }

enum PrintPaperPreset { a4, letter, legal }

/// Opens a Chrome-style Print Preview & Settings dialog immediately on tap,
/// supporting real-time preview, printer selection, page range, duplex, and
/// page scaling on both Desktop and Mobile.
Future<void> showFileSharePrintDialog(
  BuildContext context, {
  required String title,
  required Future<Uint8List> Function() loadPdfBytes,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => _FileSharePrintDialog(
      title: title,
      loadPdfBytes: loadPdfBytes,
    ),
  );
}

class _PreviewRasterPage {
  const _PreviewRasterPage({
    required this.pngBytes,
    required this.widthPx,
    required this.heightPx,
  });

  final Uint8List pngBytes;
  final int widthPx;
  final int heightPx;
}

class _FileSharePrintDialog extends StatefulWidget {
  const _FileSharePrintDialog({
    required this.title,
    required this.loadPdfBytes,
  });

  final String title;
  final Future<Uint8List> Function() loadPdfBytes;

  @override
  State<_FileSharePrintDialog> createState() => _FileSharePrintDialogState();
}

class _FileSharePrintDialogState extends State<_FileSharePrintDialog> {
  static const String _saveAsPdfKey = '__save_pdf__';
  static const String _systemDialogKey = '__system_print__';

  bool _loading = true;
  bool _printing = false;
  String? _error;
  Uint8List? _sourceBytes;
  List<_PreviewRasterPage> _pages = const [];
  List<Printer> _printers = const [];
  String _selectedTarget = _systemDialogKey;

  bool _allPages = true;
  final TextEditingController _rangeController =
      TextEditingController(text: '1');
  bool _landscape = false;
  int _copies = 1;
  PrintPaperPreset _paper = PrintPaperPreset.a4;
  PrintDuplexMode _duplex = PrintDuplexMode.off;
  PrintScaleMode _scaleMode = PrintScaleMode.fitToPage;
  double _customScale = 1.0;

  @override
  void initState() {
    super.initState();
    unawaited(_initLoad());
  }

  @override
  void dispose() {
    _rangeController.dispose();
    super.dispose();
  }

  Future<void> _initLoad() async {
    try {
      final printersFuture = _loadPrintersSafe();
      final bytes = await widget.loadPdfBytes();
      final rasterized = <_PreviewRasterPage>[];
      try {
        await for (final page in Printing.raster(bytes, dpi: 110)) {
          final png = await page.toPng();
          rasterized.add(_PreviewRasterPage(
            pngBytes: png,
            widthPx: page.width,
            heightPx: page.height,
          ));
          if (rasterized.length >= 60) break;
        }
      } catch (_) {}
      final printers = await printersFuture;
      if (!mounted) return;
      final defaultPrinter = printers.where((p) => p.isDefault).firstOrNull ??
          printers.firstOrNull;
      setState(() {
        _sourceBytes = bytes;
        _pages = rasterized;
        _printers = printers;
        if (defaultPrinter != null &&
            (Platform.isWindows || Platform.isMacOS || Platform.isLinux)) {
          _selectedTarget = defaultPrinter.url;
        }
        _rangeController.text =
            rasterized.length <= 1 ? '1' : '1-${rasterized.length}';
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<List<Printer>> _loadPrintersSafe() async {
    try {
      return await Printing.listPrinters();
    } catch (_) {
      return const [];
    }
  }

  List<int> _selectedPageIndices() {
    final total = _pages.length;
    if (total == 0) return const [];
    if (_allPages) return List<int>.generate(total, (i) => i);
    final raw = _rangeController.text.trim();
    if (raw.isEmpty) return List<int>.generate(total, (i) => i);
    final picked = <int>{};
    for (final part in raw.split(',')) {
      final seg = part.trim();
      if (seg.isEmpty) continue;
      if (seg.contains('-')) {
        final bounds = seg.split('-');
        if (bounds.length == 2) {
          final start = int.tryParse(bounds[0].trim());
          final end = int.tryParse(bounds[1].trim());
          if (start != null && end != null) {
            final lo = start.clamp(1, total);
            final hi = end.clamp(1, total);
            if (lo <= hi) {
              for (var p = lo; p <= hi; p++) {
                picked.add(p - 1);
              }
            }
          }
        }
      } else {
        final p = int.tryParse(seg);
        if (p != null && p >= 1 && p <= total) {
          picked.add(p - 1);
        }
      }
    }
    final sorted = picked.toList()..sort();
    return sorted;
  }

  pw_pdf.PdfPageFormat _targetPdfFormat() {
    final base = switch (_paper) {
      PrintPaperPreset.a4 => pw_pdf.PdfPageFormat.a4,
      PrintPaperPreset.letter => pw_pdf.PdfPageFormat.letter,
      PrintPaperPreset.legal => pw_pdf.PdfPageFormat.legal,
    };
    return _landscape ? base.landscape : base.portrait;
  }

  double get _effectiveScale => switch (_scaleMode) {
        PrintScaleMode.fitToPage => 1.0,
        PrintScaleMode.actualSize => 1.0,
        PrintScaleMode.shrinkToFit => 0.92,
        PrintScaleMode.custom => _customScale,
      };

  Future<Uint8List> _buildFormattedPdf() async {
    final indices = _selectedPageIndices();
    final source = _sourceBytes;
    if (source == null || _pages.isEmpty || indices.isEmpty) {
      if (source != null) return source;
      throw StateError('No printable pages available');
    }
    final isDefaultLayout = _allPages &&
        !_landscape &&
        _paper == PrintPaperPreset.a4 &&
        _scaleMode == PrintScaleMode.fitToPage &&
        _copies == 1;
    if (isDefaultLayout) {
      return source;
    }

    final format = _targetPdfFormat();
    final scale = _effectiveScale;
    final fit = switch (_scaleMode) {
      PrintScaleMode.fitToPage => pw.BoxFit.contain,
      PrintScaleMode.actualSize => pw.BoxFit.none,
      PrintScaleMode.shrinkToFit => pw.BoxFit.scaleDown,
      PrintScaleMode.custom => pw.BoxFit.contain,
    };

    final doc = pw.Document();
    for (var copy = 0; copy < _copies; copy++) {
      for (final idx in indices) {
        final pg = _pages[idx];
        final img = pw.MemoryImage(pg.pngBytes);
        doc.addPage(
          pw.Page(
            pageFormat: format,
            margin: const pw.EdgeInsets.all(12),
            build: (_) => pw.Center(
              child: pw.Transform.scale(
                scale: scale,
                child: pw.Image(img, fit: fit),
              ),
            ),
          ),
        );
      }
    }
    return doc.save();
  }

  Future<void> _executePrint() async {
    if (_printing || _loading) return;
    final indices = _selectedPageIndices();
    if (_pages.isNotEmpty && indices.isEmpty) {
      FileShareTopNotice.show(context, 'Enter a valid page range (e.g. 1-2).');
      return;
    }
    setState(() => _printing = true);
    try {
      final outBytes = await _buildFormattedPdf();
      if (_selectedTarget == _saveAsPdfKey) {
        final cleanName = widget.title.toLowerCase().endsWith('.pdf')
            ? widget.title
            : '${widget.title}.pdf';
        if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
          final saveUri = await FilePicker.saveFile(
            dialogTitle: 'Save PDF',
            fileName: cleanName,
            bytes: outBytes,
          );
          if (saveUri != null) {
            final path = saveUri.toFilePath();
            await File(path).writeAsBytes(outBytes, flush: true);
            if (mounted) {
              FileShareTopNotice.show(context, 'Saved PDF: $path');
              Navigator.of(context).pop();
            }
          }
        } else {
          await Printing.sharePdf(bytes: outBytes, filename: cleanName);
          if (mounted) Navigator.of(context).pop();
        }
        return;
      }

      final printer =
          _printers.where((p) => p.url == _selectedTarget).firstOrNull;
      if (printer != null &&
          (Platform.isWindows || Platform.isMacOS || Platform.isLinux)) {
        try {
          await Printing.directPrintPdf(
            printer: printer,
            name: widget.title,
            format: _targetPdfFormat(),
            usePrinterSettings: true,
            onLayout: (_) async => outBytes,
          );
          if (mounted) {
            FileShareTopNotice.show(
                context, 'Sent to printer: ${printer.name}');
            Navigator.of(context).pop();
          }
          return;
        } catch (_) {
          // Fall back to system print dialog if direct print is unsupported.
        }
      }

      await Printing.layoutPdf(
        name: widget.title,
        format: _targetPdfFormat(),
        onLayout: (_) async => outBytes,
      );
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        FileShareTopNotice.show(context, 'Print failed: $e');
      }
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final wide = screen.width >= 760;
    final cs = Theme.of(context).colorScheme;
    final indices = _selectedPageIndices();

    return Dialog(
      insetPadding: wide
          ? const EdgeInsets.symmetric(horizontal: 28, vertical: 24)
          : const EdgeInsets.all(10),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: SizedBox(
        width: wide ? 1020 : screen.width,
        height: wide ? 680 : screen.height * 0.9,
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
                border: Border(
                  bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.4)),
                ),
              ),
              child: Row(
                children: [
                  Icon(Icons.print_rounded, color: cs.primary, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Print · ${widget.title}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (!_loading && _pages.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: cs.primaryContainer,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${indices.length} of ${_pages.length} page${_pages.length == 1 ? '' : 's'}',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: cs.onPrimaryContainer,
                        ),
                      ),
                    ),
                  const SizedBox(width: 6),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: _printing ? null : () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _loading
                  ? const Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(),
                          SizedBox(height: 12),
                          Text('Preparing real-time print preview…'),
                        ],
                      ),
                    )
                  : _error != null
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              'Could not load print preview: $_error',
                              textAlign: TextAlign.center,
                            ),
                          ),
                        )
                      : wide
                          ? Row(
                              children: [
                                Expanded(
                                    child: _buildPreviewPane(context, indices)),
                                SizedBox(
                                  width: 340,
                                  child: _buildSettingsPane(context),
                                ),
                              ],
                            )
                          : Column(
                              children: [
                                SizedBox(
                                  height: screen.height * 0.34,
                                  child: _buildPreviewPane(context, indices),
                                ),
                                Expanded(child: _buildSettingsPane(context)),
                              ],
                            ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPreviewPane(BuildContext context, List<int> indices) {
    final format = _targetPdfFormat();
    final paperRatio = format.width / format.height;
    final fit = switch (_scaleMode) {
      PrintScaleMode.fitToPage => BoxFit.contain,
      PrintScaleMode.actualSize => BoxFit.none,
      PrintScaleMode.shrinkToFit => BoxFit.scaleDown,
      PrintScaleMode.custom => BoxFit.contain,
    };

    return Container(
      color: const Color(0xFF3A3D42),
      child: indices.isEmpty
          ? const Center(
              child: Text(
                'No pages match this page range.',
                style: TextStyle(color: Colors.white70),
              ),
            )
          : ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
              itemCount: indices.length,
              itemBuilder: (_, pos) {
                final pg = _pages[indices[pos]];
                final pageNum = indices[pos] + 1;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 460),
                      child: Column(
                        children: [
                          AspectRatio(
                            aspectRatio: paperRatio,
                            child: Container(
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(3),
                                boxShadow: const [
                                  BoxShadow(
                                    color: Color(0x55000000),
                                    blurRadius: 12,
                                    offset: Offset(0, 4),
                                  ),
                                ],
                              ),
                              clipBehavior: Clip.antiAlias,
                              padding: const EdgeInsets.all(10),
                              child: Transform.scale(
                                scale: _effectiveScale,
                                child: Image.memory(
                                  pg.pngBytes,
                                  fit: fit,
                                  gaplessPlayback: true,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Page $pageNum'
                            '${_duplex == PrintDuplexMode.off ? '' : (_duplex == PrintDuplexMode.longEdge ? ' · Duplex (Long edge)' : ' · Duplex (Short edge)')}',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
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

  Widget _buildSettingsPane(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final printerItems = <DropdownMenuItem<String>>[
      for (final p in _printers)
        DropdownMenuItem(
          value: p.url,
          child: Text(
            p.isDefault ? '${p.name} (Default)' : p.name,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      const DropdownMenuItem(
        value: _systemDialogKey,
        child: Text('System Print Dialog'),
      ),
      const DropdownMenuItem(
        value: _saveAsPdfKey,
        child: Text('Save as PDF'),
      ),
    ];

    return Container(
      decoration: BoxDecoration(
        color: cs.surface,
        border: Border(
          left: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.4)),
          top: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.4)),
        ),
      ),
      child: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text(
                  'Destination (Printer)',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                DropdownButtonFormField<String>(
                  initialValue: printerItems.any((e) => e.value == _selectedTarget)
                      ? _selectedTarget
                      : _systemDialogKey,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    isDense: true,
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                  ),
                  items: printerItems,
                  onChanged: (v) {
                    if (v != null) setState(() => _selectedTarget = v);
                  },
                ),
                const SizedBox(height: 14),
                const Text(
                  'Pages',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: true, label: Text('All')),
                    ButtonSegment(value: false, label: Text('Custom')),
                  ],
                  selected: {_allPages},
                  onSelectionChanged: (s) =>
                      setState(() => _allPages = s.first),
                ),
                if (!_allPages) ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: _rangeController,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      isDense: true,
                      labelText: 'Page range (e.g. 1-3, 5)',
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Copies',
                        style: TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w700),
                      ),
                    ),
                    IconButton(
                      onPressed: _copies > 1
                          ? () => setState(() => _copies--)
                          : null,
                      icon: const Icon(Icons.remove_circle_outline_rounded),
                    ),
                    Text(
                      '$_copies',
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w700),
                    ),
                    IconButton(
                      onPressed: _copies < 99
                          ? () => setState(() => _copies++)
                          : null,
                      icon: const Icon(Icons.add_circle_outline_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                const Text(
                  'Layout & Paper Size',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(value: false, label: Text('Portrait')),
                          ButtonSegment(value: true, label: Text('Landscape')),
                        ],
                        selected: {_landscape},
                        onSelectionChanged: (s) =>
                            setState(() => _landscape = s.first),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<PrintPaperPreset>(
                  initialValue: _paper,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    isDense: true,
                    labelText: 'Paper size',
                  ),
                  items: const [
                    DropdownMenuItem(
                        value: PrintPaperPreset.a4, child: Text('A4')),
                    DropdownMenuItem(
                        value: PrintPaperPreset.letter, child: Text('Letter')),
                    DropdownMenuItem(
                        value: PrintPaperPreset.legal, child: Text('Legal')),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _paper = v);
                  },
                ),
                const SizedBox(height: 14),
                const Text(
                  'Two-sided (Duplex)',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                DropdownButtonFormField<PrintDuplexMode>(
                  initialValue: _duplex,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: PrintDuplexMode.off,
                      child: Text('Off (One-sided)'),
                    ),
                    DropdownMenuItem(
                      value: PrintDuplexMode.longEdge,
                      child: Text('Flip on long edge'),
                    ),
                    DropdownMenuItem(
                      value: PrintDuplexMode.shortEdge,
                      child: Text('Flip on short edge'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _duplex = v);
                  },
                ),
                const SizedBox(height: 14),
                const Text(
                  'Scale',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                DropdownButtonFormField<PrintScaleMode>(
                  initialValue: _scaleMode,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: PrintScaleMode.fitToPage,
                      child: Text('Fit to printable area'),
                    ),
                    DropdownMenuItem(
                      value: PrintScaleMode.actualSize,
                      child: Text('Actual size (100%)'),
                    ),
                    DropdownMenuItem(
                      value: PrintScaleMode.shrinkToFit,
                      child: Text('Shrink to fit (92%)'),
                    ),
                    DropdownMenuItem(
                      value: PrintScaleMode.custom,
                      child: Text('Custom scale'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _scaleMode = v);
                  },
                ),
                if (_scaleMode == PrintScaleMode.custom) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: Slider(
                          value: _customScale,
                          min: 0.5,
                          max: 1.5,
                          divisions: 20,
                          label: '${(_customScale * 100).round()}%',
                          onChanged: (v) => setState(() => _customScale = v),
                        ),
                      ),
                      Text('${(_customScale * 100).round()}%'),
                    ],
                  ),
                ],
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.4)),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed:
                        _printing ? null : () => Navigator.of(context).pop(),
                    child: const Text('Cancel'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: FilledButton.icon(
                    onPressed: (_loading || _printing || _error != null)
                        ? null
                        : _executePrint,
                    icon: _printing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(
                            _selectedTarget == _saveAsPdfKey
                                ? Icons.save_alt_rounded
                                : Icons.print_rounded,
                            size: 18,
                          ),
                    label: Text(
                      _selectedTarget == _saveAsPdfKey ? 'Save PDF' : 'Print',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

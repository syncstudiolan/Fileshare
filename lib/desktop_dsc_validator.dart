import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart' as pw_pdf;
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_top_notice.dart';
import 'editor_transfer_session.dart' show returnToFileShareCart;
import 'file_share_print_dialog.dart';
import 'image_editing_storage.dart';

typedef _VerifyNativeC = ffi.Pointer<ffi.Char> Function(
  ffi.Pointer<ffi.Uint8> bytesPtr,
  ffi.Size bytesLen,
  ffi.Pointer<ffi.Char> passwordPtr,
  ffi.Pointer<ffi.Pointer<ffi.Uint8>> rootsPtr,
  ffi.Pointer<ffi.Size> rootsLensPtr,
  ffi.Size rootsCount,
);
typedef _VerifyNativeDart = ffi.Pointer<ffi.Char> Function(
  ffi.Pointer<ffi.Uint8> bytesPtr,
  int bytesLen,
  ffi.Pointer<ffi.Char> passwordPtr,
  ffi.Pointer<ffi.Pointer<ffi.Uint8>> rootsPtr,
  ffi.Pointer<ffi.Size> rootsLensPtr,
  int rootsCount,
);
typedef _FreeStringC = ffi.Void Function(ffi.Pointer<ffi.Char> ptr);
typedef _FreeStringDart = void Function(ffi.Pointer<ffi.Char> ptr);

/// Simple FFI allocator backed by Dart's `calloc` without requiring `package:ffi`.
class _NativeArena {
  final List<ffi.Pointer<ffi.Void>> _allocs = [];

  ffi.Pointer<ffi.Uint8> allocBytes(Uint8List data) {
    final ptr = _calloc(data.length, 1).cast<ffi.Uint8>();
    _allocs.add(ptr.cast());
    ptr.asTypedList(data.length).setAll(0, data);
    return ptr;
  }

  ffi.Pointer<ffi.Char> allocUtf8(String value) {
    final units = utf8.encode(value);
    final ptr = _calloc(units.length + 1, 1).cast<ffi.Uint8>();
    _allocs.add(ptr.cast());
    final view = ptr.asTypedList(units.length + 1);
    view.setAll(0, units);
    view[units.length] = 0;
    return ptr.cast();
  }

  ffi.Pointer<ffi.Pointer<ffi.Uint8>> allocPointerArray(
      List<ffi.Pointer<ffi.Uint8>> ptrs) {
    final ptrSize = ffi.sizeOf<ffi.Pointer<ffi.Uint8>>();
    final arr = _calloc(ptrs.length, ptrSize).cast<ffi.Pointer<ffi.Uint8>>();
    _allocs.add(arr.cast());
    for (var i = 0; i < ptrs.length; i++) {
      arr[i] = ptrs[i];
    }
    return arr;
  }

  ffi.Pointer<ffi.Size> allocSizeArray(List<int> sizes) {
    final sSize = ffi.sizeOf<ffi.Size>();
    final arr = _calloc(sizes.length, sSize).cast<ffi.Size>();
    _allocs.add(arr.cast());
    for (var i = 0; i < sizes.length; i++) {
      arr[i] = sizes[i];
    }
    return arr;
  }

  void dispose() {
    for (final p in _allocs) {
      _free(p);
    }
    _allocs.clear();
  }

  static final ffi.DynamicLibrary _stdlib = Platform.isWindows
      ? ffi.DynamicLibrary.open('ucrtbase.dll')
      : ffi.DynamicLibrary.process();

  static final ffi.Pointer<ffi.Void> Function(int, int) _calloc = _stdlib
      .lookupFunction<ffi.Pointer<ffi.Void> Function(ffi.Size, ffi.Size),
          ffi.Pointer<ffi.Void> Function(int, int)>('calloc');

  static final void Function(ffi.Pointer<ffi.Void>) _free = _stdlib
      .lookupFunction<ffi.Void Function(ffi.Pointer<ffi.Void>),
          void Function(ffi.Pointer<ffi.Void>)>('free');
}

String _readCString(ffi.Pointer<ffi.Char> ptr) {
  if (ptr.address == 0) return '';
  final u8 = ptr.cast<ffi.Uint8>();
  var len = 0;
  while (u8[len] != 0) {
    len++;
  }
  return utf8.decode(u8.asTypedList(len), allowMalformed: true);
}

class DesktopDscSignature {
  const DesktopDscSignature({
    required this.field,
    required this.signer,
    required this.date,
    required this.page,
    required this.rect,
    required this.visible,
    required this.reason,
    required this.location,
    required this.algorithm,
    required this.digest,
    required this.timestamp,
    required this.revision,
    required this.signedLen,
    required this.fingerprint,
    required this.status,
    required this.modification,
    required this.changes,
    required this.details,
    required this.integrityChecked,
    this.personallyTrusted = false,
  });

  final String field;
  final String? signer;
  final String? date;
  final int? page;
  final List<double>? rect;
  final bool visible;
  final String? reason;
  final String? location;
  final String? algorithm;
  final String? digest;
  final bool timestamp;
  final int revision;
  final int signedLen;
  final String? fingerprint;
  final String status; // 'valid' | 'unknown' | 'invalid'
  final String modification; // 'none' | 'allowed' | 'disallowed'
  final List<String> changes;
  final List<String> details;
  final bool integrityChecked;
  final bool personallyTrusted;

  bool get isVerifiedOrValid =>
      status == 'valid' ||
      (integrityChecked && modification != 'disallowed') ||
      personallyTrusted;

  bool get isLegacySha1 =>
      (digest ?? '').toUpperCase().contains('SHA1') ||
      (digest ?? '').toUpperCase().contains('SHA-1');

  String get displaySigner {
    final raw = (signer != null && signer!.trim().isNotEmpty)
        ? signer!.trim()
        : field;
    final cnMatch =
        RegExp(r'(?:^|[,;/\s])CN\s*=\s*([^,;/]+)', caseSensitive: false)
            .firstMatch(raw);
    if (cnMatch != null) {
      final cn = cnMatch.group(1)?.trim() ?? '';
      if (cn.isNotEmpty) return cn;
    }
    return raw;
  }

  String get verdictTitle {
    if (status == 'invalid' || modification == 'disallowed') {
      return '✕ Signature invalid';
    }
    if (status == 'valid') return '✓ Signature valid';
    if (integrityChecked) {
      return isLegacySha1
          ? '✓* Signature integrity verified — legacy SHA-1'
          : '✓* Signature integrity verified — CA trust not in store';
    }
    if (personallyTrusted) {
      return '? Signer personally trusted; CA validity not established';
    }
    return '? Validity unknown';
  }

  DesktopDscSignature copyWith({bool? personallyTrusted}) => DesktopDscSignature(
        field: field,
        signer: signer,
        date: date,
        page: page,
        rect: rect,
        visible: visible,
        reason: reason,
        location: location,
        algorithm: algorithm,
        digest: digest,
        timestamp: timestamp,
        revision: revision,
        signedLen: signedLen,
        fingerprint: fingerprint,
        status: status,
        modification: modification,
        changes: changes,
        details: details,
        integrityChecked: integrityChecked,
        personallyTrusted: personallyTrusted ?? this.personallyTrusted,
      );
}

class DesktopDscResult {
  const DesktopDscResult({required this.signatures, this.error});
  final List<DesktopDscSignature> signatures;
  final String? error;
}

class DesktopDscNativeBridge {
  DesktopDscNativeBridge._();
  static final DesktopDscNativeBridge instance = DesktopDscNativeBridge._();

  _VerifyNativeDart? _verify;
  _FreeStringDart? _freeStr;
  bool _triedLoad = false;

  bool get available {
    _ensureLoaded();
    return _verify != null && _freeStr != null;
  }

  void _ensureLoaded() {
    if (_triedLoad) return;
    _triedLoad = true;
    final candidates = <String>[];
    if (Platform.isWindows) {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      candidates.add('$exeDir\\fileshare_dsc.dll');
      candidates.add(
          '${Directory.current.path}\\android\\dsc-rust\\target\\release\\fileshare_dsc.dll');
      candidates.add('fileshare_dsc.dll');
    } else if (Platform.isMacOS) {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      candidates.add('$exeDir/../Frameworks/libfileshare_dsc.dylib');
      candidates.add('$exeDir/libfileshare_dsc.dylib');
      candidates.add(
          '${Directory.current.path}/android/dsc-rust/target/release/libfileshare_dsc.dylib');
      candidates.add('libfileshare_dsc.dylib');
    }
    for (final path in candidates) {
      try {
        if (path.contains('\\') || path.contains('/')) {
          if (!File(path).existsSync()) continue;
        }
        final lib = ffi.DynamicLibrary.open(path);
        final verifyFn = lib.lookupFunction<_VerifyNativeC, _VerifyNativeDart>(
            'fileshare_dsc_verify_ffi');
        final freeFn = lib.lookupFunction<_FreeStringC, _FreeStringDart>(
            'fileshare_dsc_free_string');
        _verify = verifyFn;
        _freeStr = freeFn;
        return;
      } catch (_) {}
    }
  }

  DesktopDscResult verify(
    Uint8List pdfBytes, {
    String password = '',
    List<Uint8List> trustedRoots = const [],
    Set<String> personalFingerprints = const {},
  }) {
    _ensureLoaded();
    if (_verify == null || _freeStr == null) {
      return const DesktopDscResult(
        signatures: [],
        error: 'Native DSC verifier library (fileshare_dsc) not found.',
      );
    }
    if (pdfBytes.isEmpty) {
      return const DesktopDscResult(signatures: [], error: 'Empty PDF file.');
    }
    final arena = _NativeArena();
    try {
      final pdfPtr = arena.allocBytes(pdfBytes);
      final passPtr = arena.allocUtf8(password);
      ffi.Pointer<ffi.Pointer<ffi.Uint8>> rootsPtr = ffi.nullptr;
      ffi.Pointer<ffi.Size> lensPtr = ffi.nullptr;
      if (trustedRoots.isNotEmpty) {
        final ptrs = <ffi.Pointer<ffi.Uint8>>[];
        final lens = <int>[];
        for (final root in trustedRoots) {
          if (root.isEmpty) continue;
          ptrs.add(arena.allocBytes(root));
          lens.add(root.length);
        }
        if (ptrs.isNotEmpty) {
          rootsPtr = arena.allocPointerArray(ptrs);
          lensPtr = arena.allocSizeArray(lens);
        }
      }
      final outPtr = _verify!(
        pdfPtr,
        pdfBytes.length,
        passPtr,
        rootsPtr,
        lensPtr,
        trustedRoots.length,
      );
      if (outPtr.address == 0) {
        return const DesktopDscResult(
          signatures: [],
          error: 'Native verifier returned null.',
        );
      }
      try {
        final jsonStr = _readCString(outPtr);
        final decoded = jsonDecode(jsonStr);
        if (decoded is! Map<String, dynamic>) {
          return const DesktopDscResult(
            signatures: [],
            error: 'Unexpected verifier output.',
          );
        }
        if (decoded['error'] != null) {
          return DesktopDscResult(
            signatures: const [],
            error: decoded['error'].toString(),
          );
        }
        final rawList = (decoded['signatures'] as List<dynamic>?) ?? const [];
        final sigs = <DesktopDscSignature>[];
        for (final item in rawList) {
          if (item is! Map<String, dynamic>) continue;
          final fp = item['fingerprint']?.toString();
          final rectRaw = item['rect'];
          List<double>? rect;
          if (rectRaw is List && rectRaw.length == 4) {
            rect = rectRaw.map((e) => (e as num).toDouble()).toList();
          }
          sigs.add(DesktopDscSignature(
            field: item['field']?.toString() ?? 'Signature',
            signer: item['signer']?.toString(),
            date: item['date']?.toString(),
            page: (item['page'] as num?)?.toInt(),
            rect: rect,
            visible: item['visible'] == true,
            reason: item['reason']?.toString(),
            location: item['location']?.toString(),
            algorithm: item['algorithm']?.toString(),
            digest: item['digest']?.toString(),
            timestamp: item['timestamp'] == true,
            revision: (item['revision'] as num?)?.toInt() ?? 1,
            signedLen: (item['signed_len'] as num?)?.toInt() ?? 0,
            fingerprint: fp,
            status: item['status']?.toString() ?? 'unknown',
            modification: item['modification']?.toString() ?? 'none',
            changes: ((item['changes'] as List<dynamic>?) ?? const [])
                .map((e) => e.toString())
                .toList(),
            details: ((item['details'] as List<dynamic>?) ?? const [])
                .map((e) => e.toString())
                .toList(),
            integrityChecked: item['integrity_checked'] == true,
            personallyTrusted: fp != null && personalFingerprints.contains(fp),
          ));
        }
        return DesktopDscResult(signatures: sigs);
      } finally {
        _freeStr!(outPtr);
      }
    } catch (e) {
      return DesktopDscResult(signatures: const [], error: e.toString());
    } finally {
      arena.dispose();
    }
  }
}

class _RasterizedPage {
  const _RasterizedPage({
    required this.pngBytes,
    required this.widthPx,
    required this.heightPx,
    required this.widthPt,
    required this.heightPt,
  });
  final Uint8List pngBytes;
  final int widthPx;
  final int heightPx;
  final double widthPt;
  final double heightPt;
}

class DesktopPdfDscPage extends StatefulWidget {
  const DesktopPdfDscPage({
    super.key,
    this.sourcePath,
    this.sourceName,
  });

  final String? sourcePath;
  final String? sourceName;

  @override
  State<DesktopPdfDscPage> createState() => _DesktopPdfDscPageState();
}

class _DesktopPdfDscPageState extends State<DesktopPdfDscPage> {
  static const _prefPersonalTrust = 'dsc_personal_trust_fingerprints';
  static const _prefImportedRoots = 'dsc_imported_root_certs_b64';

  String? _path;
  String? _name;
  Uint8List? _pdfBytes;
  String _password = '';
  bool _needsPassword = false;
  bool _busy = false;
  bool _exporting = false;
  bool _showOriginal = false;
  String? _error;
  List<DesktopDscSignature> _signatures = const [];
  List<_RasterizedPage> _pages = const [];
  Map<DesktopDscSignature, Color> _sigBgColors = {};
  Set<String> _personalTrust = {};
  List<Uint8List> _bundledRoots = [];
  List<Uint8List> _importedRoots = [];
  final TransformationController _zoomController = TransformationController();
  double _zoom = 1.0;

  @override
  void dispose() {
    _zoomController.dispose();
    super.dispose();
  }

  void _setZoom(double next) {
    final clamped = next.clamp(0.5, 4.0).toDouble();
    setState(() {
      _zoom = clamped;
      _zoomController.value = Matrix4.identity()..scaleByDouble(clamped, clamped, 1.0, 1.0);
    });
  }

  List<Uint8List> get _allTrustedRoots => [
        ..._bundledRoots,
        ..._importedRoots,
      ];

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    await _loadTrustStore();
    if (widget.sourcePath != null && await File(widget.sourcePath!).exists()) {
      await _loadPdf(
        widget.sourcePath!,
        widget.sourceName ??
            widget.sourcePath!.split(Platform.pathSeparator).last,
      );
    }
  }

  Future<void> _loadTrustStore() async {
    final bundled = <Uint8List>[];
    try {
      final pem = await rootBundle.loadString('assets/dsc/CCAIndia2022.pem');
      bundled.addAll(_extractDerCertificates(Uint8List.fromList(utf8.encode(pem))));
    } catch (_) {}
    final prefs = await SharedPreferences.getInstance();
    final fps = prefs.getStringList(_prefPersonalTrust) ?? const [];
    final certsB64 = prefs.getStringList(_prefImportedRoots) ?? const [];
    final roots = <Uint8List>[];
    for (final b64 in certsB64) {
      try {
        roots.add(base64Decode(b64));
      } catch (_) {}
    }
    if (mounted) {
      setState(() {
        _bundledRoots = bundled;
        _personalTrust = fps.toSet();
        _importedRoots = roots;
      });
    }
  }

  Future<void> _pickPdf() async {
    String? path;
    String? name;
    if (Platform.isWindows) {
      final rawPaths = await const MethodChannel('file_share.drag_out')
          .invokeMethod<List<dynamic>>('pickFiles', {
        'multiple': false,
        'pdfOnly': true,
      });
      if (rawPaths == null || rawPaths.isEmpty) return;
      final p = rawPaths.first?.toString();
      if (p != null && p.isNotEmpty) {
        path = p;
        name = p.split(Platform.pathSeparator).last;
      }
    } else {
      final picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['pdf'],
      );
      if (picked.isEmpty) return;
      path = picked.first.path;
      name = picked.first.name;
    }
    if (path == null || !await File(path).exists()) {
      if (mounted) {
        FileShareTopNotice.show(context, 'Selected PDF file is unavailable.');
      }
      return;
    }
    await _loadPdf(path, name ?? path.split(Platform.pathSeparator).last);
  }

  bool _isPasswordError(String? err) {
    if (err == null || err.isEmpty) return false;
    final lower = err.toLowerCase();
    return lower.contains('password') ||
        lower.contains('encrypt') ||
        lower.contains('decrypt') ||
        lower.contains('wrong') ||
        lower.contains('auth');
  }

  Future<String?> _promptPassword({bool retry = false}) async {
    final controller = TextEditingController();
    var obscure = true;
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialog) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Password-Protected PDF'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                retry
                    ? 'Incorrect password. Enter the PDF password to validate its digital signature:'
                    : 'This PDF is password-protected. Enter the password to inspect and validate its signature:',
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                obscureText: obscure,
                autofocus: true,
                onSubmitted: (v) => Navigator.pop(dialog, v),
                decoration: InputDecoration(
                  labelText: 'PDF password',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: Icon(
                      obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    onPressed: () => setDialogState(() => obscure = !obscure),
                  ),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, controller.text),
              child: const Text('Unlock & Validate'),
            ),
          ],
        ),
      ),
    );
  }

  Future<List<_RasterizedPage>> _rasterizePdf(
    Uint8List bytes,
    String path,
    String password,
  ) async {
    final rasterized = <_RasterizedPage>[];
    if (Platform.isWindows) {
      try {
        final rawPages = await const MethodChannel('file_share.drag_out')
            .invokeMethod<List<dynamic>>('renderPdfPages', {
          'path': path,
          'password': password,
          'maxPages': 50,
        });
        if (rawPages != null) {
          for (final item in rawPages) {
            if (item is Map) {
              final png = item['png'];
              final w = (item['width'] as num?)?.toInt() ?? 800;
              final h = (item['height'] as num?)?.toInt() ?? 1000;
              final wPt = (item['widthPt'] as num?)?.toDouble() ?? (w / 1.6);
              final hPt = (item['heightPt'] as num?)?.toDouble() ?? (h / 1.6);
              if (png is Uint8List && png.isNotEmpty) {
                rasterized.add(_RasterizedPage(
                  pngBytes: png,
                  widthPx: w,
                  heightPx: h,
                  widthPt: wPt,
                  heightPt: hPt,
                ));
              }
            }
          }
        }
      } catch (_) {}
    }
    if (rasterized.isEmpty && password.isEmpty) {
      try {
        var count = 0;
        await for (final page in Printing.raster(bytes, dpi: 150)) {
          final png = await page.toPng();
          rasterized.add(_RasterizedPage(
            pngBytes: png,
            widthPx: page.width,
            heightPx: page.height,
            widthPt: page.width * 72.0 / 150.0,
            heightPt: page.height * 72.0 / 150.0,
          ));
          count++;
          if (count >= 50) break;
        }
      } catch (_) {}
    }
    return rasterized;
  }

  Future<void> _loadPdf(String path, String name, {String password = ''}) async {
    setState(() {
      _busy = true;
      _error = null;
      _needsPassword = false;
      _path = path;
      _name = name;
      _password = password;
      _signatures = const [];
      _pages = const [];
    });
    try {
      final bytes = await File(path).readAsBytes();
      var dsc = DesktopDscNativeBridge.instance.verify(
        bytes,
        password: _password,
        trustedRoots: _allTrustedRoots,
        personalFingerprints: _personalTrust,
      );
      if (_isPasswordError(dsc.error) && mounted) {
        final entered = await _promptPassword(retry: _password.isNotEmpty);
        if (entered != null && entered.isNotEmpty) {
          _password = entered;
          dsc = DesktopDscNativeBridge.instance.verify(
            bytes,
            password: _password,
            trustedRoots: _allTrustedRoots,
            personalFingerprints: _personalTrust,
          );
        }
      }
      final rasterized = await _rasterizePdf(bytes, path, _password);
      final sampledBg = await _sampleSignatureBgColors(rasterized, dsc.signatures);
      if (!mounted) return;
      setState(() {
        _pdfBytes = bytes;
        _signatures = dsc.signatures;
        _sigBgColors = sampledBg;
        _error = dsc.error;
        _needsPassword = _isPasswordError(dsc.error);
        _pages = rasterized;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.toString();
      });
    }
  }

  Future<Map<DesktopDscSignature, Color>> _sampleSignatureBgColors(
    List<_RasterizedPage> pages,
    List<DesktopDscSignature> sigs,
  ) async {
    final result = <DesktopDscSignature, Color>{};
    if (pages.isEmpty || sigs.isEmpty) return result;
    final pageCache = <int, ({ByteData rgba, int w, int h})>{};
    for (final s in sigs) {
      final pageIdx = s.page ?? 0;
      if (pageIdx < 0 || pageIdx >= pages.length) continue;
      final pg = pages[pageIdx];
      final r = s.rect;
      if (r == null || r.length != 4 || pg.widthPt <= 0 || pg.heightPt <= 0) {
        continue;
      }
      var decoded = pageCache[pageIdx];
      if (decoded == null) {
        try {
          final codec = await ui.instantiateImageCodec(pg.pngBytes);
          final frame = await codec.getNextFrame();
          final byteData =
              await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
          final w = frame.image.width;
          final h = frame.image.height;
          frame.image.dispose();
          codec.dispose();
          if (byteData != null && w > 0 && h > 0) {
            decoded = (rgba: byteData, w: w, h: h);
            pageCache[pageIdx] = decoded;
          }
        } catch (_) {}
      }
      if (decoded == null) continue;
      final xMin = r[0] < r[2] ? r[0] : r[2];
      final xMax = r[0] > r[2] ? r[0] : r[2];
      final yMin = r[1] < r[3] ? r[1] : r[3];
      final yMax = r[1] > r[3] ? r[1] : r[3];
      final sx = decoded.w / pg.widthPt;
      final sy = decoded.h / pg.heightPt;
      final left = (xMin * sx).round();
      final right = (xMax * sx).round();
      final top = ((pg.heightPt - yMax) * sy).round();
      final bottom = ((pg.heightPt - yMin) * sy).round();
      final samples = <({int r, int g, int b, double lum})>[];
      void sampleAt(int px, int py) {
        final cx = px.clamp(0, decoded!.w - 1);
        final cy = py.clamp(0, decoded.h - 1);
        final offset = (cy * decoded.w + cx) * 4;
        if (offset + 2 >= decoded.rgba.lengthInBytes) return;
        final r8 = decoded.rgba.getUint8(offset);
        final g8 = decoded.rgba.getUint8(offset + 1);
        final b8 = decoded.rgba.getUint8(offset + 2);
        final lum = 0.299 * r8 + 0.587 * g8 + 0.114 * b8;
        samples.add((r: r8, g: g8, b: b8, lum: lum));
      }
      // Sample further outside the box edges so a dark border line around the
      // signature box never turns the sampled background black.
      for (final pad in const [8, 14]) {
        for (var k = 1; k <= 5; k++) {
          final t = k / 6.0;
          final x = (left + (right - left) * t).round();
          final y = (top + (bottom - top) * t).round();
          sampleAt(x, top - pad);
          sampleAt(x, bottom + pad);
          sampleAt(left - pad, y);
          sampleAt(right + pad, y);
        }
      }
      if (samples.isNotEmpty) {
        final light = samples.where((p) => p.lum >= 140).toList();
        final pool = light.isNotEmpty ? light : samples;
        final rs = pool.map((p) => p.r).toList()..sort();
        final gs = pool.map((p) => p.g).toList()..sort();
        final bs = pool.map((p) => p.b).toList()..sort();
        final mid = pool.length ~/ 2;
        result[s] = Color.fromARGB(255, rs[mid], gs[mid], bs[mid]);
      }
    }
    return result;
  }

  Future<void> _revalidate() async {
    final bytes = _pdfBytes;
    final path = _path;
    if (bytes == null || path == null) return;
    setState(() => _busy = true);
    var dsc = DesktopDscNativeBridge.instance.verify(
      bytes,
      password: _password,
      trustedRoots: _allTrustedRoots,
      personalFingerprints: _personalTrust,
    );
    if (_isPasswordError(dsc.error) && mounted) {
      final entered = await _promptPassword(retry: _password.isNotEmpty);
      if (entered != null && entered.isNotEmpty) {
        _password = entered;
        dsc = DesktopDscNativeBridge.instance.verify(
          bytes,
          password: _password,
          trustedRoots: _allTrustedRoots,
          personalFingerprints: _personalTrust,
        );
      }
    }
    var rasterized = _pages;
    if (rasterized.isEmpty && !_isPasswordError(dsc.error)) {
      rasterized = await _rasterizePdf(bytes, path, _password);
    }
    if (!mounted) return;
    setState(() {
      _signatures = dsc.signatures;
      _error = dsc.error;
      _needsPassword = _isPasswordError(dsc.error);
      _pages = rasterized;
      _busy = false;
    });
  }

  Future<void> _importCertificate() async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['cer', 'crt', 'pem', 'der'],
    );
    if (picked.isEmpty || picked.first.path == null) return;
    final raw = await File(picked.first.path!).readAsBytes();
    final extracted = _extractDerCertificates(raw);
    if (extracted.isEmpty) {
      if (mounted) {
        FileShareTopNotice.show(
            context, 'No valid X.509 certificate found in file.');
      }
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    final updated = [..._importedRoots, ...extracted];
    await prefs.setStringList(
      _prefImportedRoots,
      updated.map(base64Encode).toList(),
    );
    setState(() => _importedRoots = updated);
    await _revalidate();
    if (mounted) {
      FileShareTopNotice.show(
          context, '${extracted.length} certificate(s) imported & revalidated.');
    }
  }

  List<Uint8List> _extractDerCertificates(Uint8List raw) {
    final text = utf8.decode(raw, allowMalformed: true);
    if (text.contains('-----BEGIN CERTIFICATE-----')) {
      final matches = RegExp(
        r'-----BEGIN CERTIFICATE-----([\s\S]*?)-----END CERTIFICATE-----',
      ).allMatches(text);
      final list = <Uint8List>[];
      for (final m in matches) {
        final body = (m.group(1) ?? '').replaceAll(RegExp(r'\s+'), '');
        try {
          list.add(base64Decode(body));
        } catch (_) {}
      }
      return list;
    }
    return [raw];
  }

  Future<void> _trustSigner(String fingerprint) async {
    final prefs = await SharedPreferences.getInstance();
    final next = {..._personalTrust, fingerprint};
    await prefs.setStringList(_prefPersonalTrust, next.toList());
    setState(() => _personalTrust = next);
    await _revalidate();
  }

  Future<Uint8List> _buildValidatedCopyOrOriginal() async {
    final bytes = _pdfBytes!;
    final verified = _signatures.where((s) => s.isVerifiedOrValid).toList();
    if (verified.isEmpty || _showOriginal || _pages.isEmpty) {
      return bytes;
    }
    final doc = pw.Document();
    for (var i = 0; i < _pages.length; i++) {
      final pg = _pages[i];
      final img = pw.MemoryImage(pg.pngBytes);
      final pageSigs = verified
          .where((s) => s.page == null ? i == 0 : s.page == i)
          .toList();
      doc.addPage(
        pw.Page(
          pageFormat: pw_pdf.PdfPageFormat(
            pg.widthPx.toDouble(),
            pg.heightPx.toDouble(),
            marginAll: 0,
          ),
          build: (ctx) => pw.Stack(
            children: [
              pw.Positioned.fill(child: pw.Image(img, fit: pw.BoxFit.contain)),
              for (final s in pageSigs)
                if (s.rect != null &&
                    s.rect!.length == 4 &&
                    pg.widthPt > 0 &&
                    pg.heightPt > 0)
                  () {
                    final r = s.rect!;
                    final xMin = r[0] < r[2] ? r[0] : r[2];
                    final xMax = r[0] > r[2] ? r[0] : r[2];
                    final yMin = r[1] < r[3] ? r[1] : r[3];
                    final yMax = r[1] > r[3] ? r[1] : r[3];
                    final sx = pg.widthPx / pg.widthPt;
                    final sy = pg.heightPx / pg.heightPt;
                    final left = (xMin * sx).clamp(0.0, pg.widthPx - 60.0);
                    final top =
                        ((pg.heightPt - yMax) * sy).clamp(0.0, pg.heightPx - 40.0);
                    final boxW = ((xMax - xMin) * sx).clamp(110.0, pg.widthPx.toDouble());
                    final boxH = ((yMax - yMin) * sy).clamp(44.0, pg.heightPx.toDouble());
                    return pw.Positioned(
                      left: left,
                      top: top,
                      child: _pwSignatureStamp(s, boxW, boxH),
                    );
                  }()
                else
                  pw.Positioned(
                    right: 24,
                    bottom: 24,
                    child: _pwSignatureStamp(s, 220, 82),
                  ),
            ],
          ),
        ),
      );
    }
    return doc.save();
  }

  pw.Widget _pwSignatureStamp(DesktopDscSignature s, double width, double height) {
    final bg = _sigBgColors[s] ?? Colors.white;
    final lum = 0.299 * (bg.r * 255.0) +
        0.587 * (bg.g * 255.0) +
        0.114 * (bg.b * 255.0);
    final textHex = lum < 115 ? 0xFFF5F5F5 : 0xFF171717;
    return pw.Container(
        width: width,
        height: height,
        padding: const pw.EdgeInsets.all(4),
        decoration: pw.BoxDecoration(
          color: pw_pdf.PdfColor.fromInt(bg.toARGB32()),
          borderRadius: pw.BorderRadius.circular(3),
        ),
        child: pw.Stack(
          children: [
            pw.Positioned.fill(
              child: pw.CustomPaint(
                painter: (canvas, size) {
                  final sc = math.min(size.x / 240.0, size.y / 200.0);
                  final dx = (size.x - 240.0 * sc) / 2.0;
                  final dy = (size.y - 200.0 * sc) / 2.0;
                  void drawTick(double ox, double oy) {
                    // PDF y-axis is bottom-up (200 - y).
                    double px(double x) => dx + (x + ox) * sc;
                    double py(double y) => dy + (200.0 - (y + oy)) * sc;
                    canvas
                      ..moveTo(px(88), py(78))
                      ..lineTo(px(109), py(99))
                      ..lineTo(px(151), py(38))
                      ..lineTo(px(166), py(49))
                      ..lineTo(px(112), py(127))
                      ..lineTo(px(74), py(94))
                      ..closePath();
                  }

                  canvas
                    ..saveContext()
                    ..setFillColor(pw_pdf.PdfColor.fromInt(0xFF111111));
                  drawTick(3, 4);
                  canvas
                    ..fillPath()
                    ..restoreContext()
                    ..saveContext()
                    ..setFillColor(pw_pdf.PdfColor.fromInt(0xE600A33D))
                    ..setStrokeColor(pw_pdf.PdfColor.fromInt(0xFF183B23))
                    ..setLineWidth(1.5 * sc);
                  drawTick(0, 0);
                  canvas
                    ..fillAndStrokePath()
                    ..restoreContext();
                },
              ),
            ),
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              mainAxisSize: pw.MainAxisSize.min,
              children: [
                pw.Text(
                  'Signature Validated',
                  style: pw.TextStyle(
                    fontSize: 10.5,
                    fontWeight: pw.FontWeight.bold,
                    color: pw_pdf.PdfColor.fromInt(textHex),
                  ),
                ),
                pw.Text('Digitally Signed.',
                    style: pw.TextStyle(
                        fontSize: 7.5,
                        color: pw_pdf.PdfColor.fromInt(textHex))),
                pw.Text(
                  'Name: ${s.displaySigner}',
                  maxLines: 2,
                  style: pw.TextStyle(
                      fontSize: 8.0,
                      fontWeight: pw.FontWeight.bold,
                      color: pw_pdf.PdfColor.fromInt(textHex)),
                ),
                if (s.date != null && s.date!.trim().isNotEmpty)
                  pw.Text('Date: ${s.date}',
                      style: pw.TextStyle(
                          fontSize: 7,
                          color: pw_pdf.PdfColor.fromInt(textHex))),
                if (s.reason != null && s.reason!.trim().isNotEmpty)
                  pw.Text('Reason: ${s.reason}',
                      style: pw.TextStyle(
                          fontSize: 7,
                          color: pw_pdf.PdfColor.fromInt(textHex))),
                if (s.location != null && s.location!.trim().isNotEmpty)
                  pw.Text('Location: ${s.location}',
                      style: pw.TextStyle(
                          fontSize: 7,
                          color: pw_pdf.PdfColor.fromInt(textHex))),
              ],
            ),
          ],
        ),
      );
  }

  Future<void> _saveValidatedPdf() async {
    if (_pdfBytes == null || _exporting) return;
    setState(() => _exporting = true);
    try {
      final outBytes = await _buildValidatedCopyOrOriginal();
      final base = (_name ?? 'document.pdf')
          .replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');
      final hasValidated =
          _signatures.any((s) => s.isVerifiedOrValid) && !_showOriginal;
      final outName =
          hasValidated ? '${base}_UNSIGNED_VISUAL_COPY.pdf' : '$base.pdf';
      if (Platform.isWindows) {
        final savePath = await const MethodChannel('file_share.drag_out')
            .invokeMethod<String>('saveFile', {'fileName': outName});
        if (savePath != null && savePath.isNotEmpty) {
          await File(savePath).writeAsBytes(outBytes, flush: true);
          if (mounted) {
            FileShareTopNotice.show(context, 'Saved: $savePath');
          }
        }
      } else {
        await FilePicker.saveFile(
          fileName: outName,
          bytes: outBytes,
          mimeType: 'application/pdf',
        );
        if (mounted) {
          FileShareTopNotice.show(context, 'Saved $outName');
        }
      }
    } catch (e) {
      if (mounted) {
        FileShareTopNotice.show(context, 'Save failed: $e');
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _printValidatedPdf() async {
    if (_pdfBytes == null || _exporting) return;
    await showFileSharePrintDialog(
      context,
      title: _name ?? 'document.pdf',
      loadPdfBytes: _buildValidatedCopyOrOriginal,
    );
  }

  Future<void> _sendToCart() async {
    if (_pdfBytes == null || _exporting) return;
    setState(() => _exporting = true);
    try {
      final outBytes = await _buildValidatedCopyOrOriginal();
      final base = (_name ?? 'document.pdf').replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');
      final hasValidated =
          _signatures.any((s) => s.isVerifiedOrValid) && !_showOriginal;
      final outName = hasValidated
          ? '${base}_UNSIGNED_VISUAL_COPY.pdf'
          : '$base.pdf';
      await ImageEditingCart.instance.addEditedBytes(outBytes, outName);
      if (!mounted) return;
      FileShareTopNotice.show(context, '$outName added to Cart.');
      returnToFileShareCart(context);
    } catch (e) {
      if (mounted) {
        FileShareTopNotice.show(context, 'Could not add to Cart: $e');
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _shareExternally() async {
    if (_pdfBytes == null || _exporting) return;
    setState(() => _exporting = true);
    try {
      final outBytes = await _buildValidatedCopyOrOriginal();
      final dir = await getTemporaryDirectory();
      final base = (_name ?? 'document.pdf').replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');
      final hasValidated =
          _signatures.any((s) => s.isVerifiedOrValid) && !_showOriginal;
      final outName = hasValidated
          ? '${base}_UNSIGNED_VISUAL_COPY.pdf'
          : '$base.pdf';
      final file = File('${dir.path}${Platform.pathSeparator}$outName');
      await file.writeAsBytes(outBytes, flush: true);
      await SharePlus.instance.share(
        ShareParams(files: [XFile(file.path, mimeType: 'application/pdf')]),
      );
    } catch (e) {
      if (mounted) {
        FileShareTopNotice.show(context, 'Share failed: $e');
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final wide = MediaQuery.sizeOf(context).width >= 860;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _name ?? 'PDF & Signature Validation',
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            tooltip: 'Insert PDF',
            icon: const Icon(Icons.add_rounded),
            onPressed: _busy ? null : _pickPdf,
          ),
          if (_pdfBytes != null) ...[
            IconButton(
              tooltip: _showOriginal
                  ? 'Show validated appearance'
                  : 'Show original appearance',
              icon: Icon(_showOriginal
                  ? Icons.verified_outlined
                  : Icons.visibility_outlined),
              onPressed: () => setState(() => _showOriginal = !_showOriginal),
            ),
            IconButton(
              tooltip: 'Save PDF',
              icon: const Icon(Icons.save_alt_rounded),
              onPressed: _exporting ? null : _saveValidatedPdf,
            ),
            IconButton(
              tooltip: 'Print PDF',
              icon: const Icon(Icons.print_rounded),
              onPressed: _exporting ? null : _printValidatedPdf,
            ),
            IconButton(
              tooltip: 'Share PDF',
              icon: const Icon(Icons.ios_share_rounded),
              onPressed: _exporting ? null : _shareExternally,
            ),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilledButton.icon(
                onPressed: _exporting ? null : _sendToCart,
                icon: const Icon(Icons.add_shopping_cart_rounded, size: 18),
                label: const Text('Add to Cart'),
              ),
            ),
          ],
        ],
      ),
      body: _pdfBytes == null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.verified_user_rounded,
                      size: 64,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'PDF Signature Validation (DSC)',
                      style:
                          TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      DesktopDscNativeBridge.instance.available
                          ? 'PDF Craft Rust DSC verifier is active on this device.'
                          : 'Native DSC verifier DLL not loaded yet.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: dark ? Colors.white70 : Colors.black54,
                      ),
                    ),
                    const SizedBox(height: 18),
                    FilledButton.icon(
                      onPressed: _pickPdf,
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('Insert PDF to Validate'),
                    ),
                  ],
                ),
              ),
            )
          : wide
              ? Row(
                  children: [
                    Expanded(flex: 3, child: _buildPagesPane()),
                    SizedBox(width: 360, child: _buildValidationPane(dark)),
                  ],
                )
              : Column(
                  children: [
                    Expanded(flex: 3, child: _buildPagesPane()),
                    Expanded(flex: 2, child: _buildValidationPane(dark)),
                  ],
                ),
    );
  }

  Widget _buildPagesPane() {
    if (_busy && _pages.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_pages.isEmpty) {
      return Center(
        child: Text(_error ?? 'No pages rendered.'),
      );
    }
    final verified = _signatures.where((s) => s.isVerifiedOrValid).toList();
    return Stack(
      children: [
        Listener(
          onPointerSignal: (event) {
            if (event is PointerScrollEvent &&
                HardwareKeyboard.instance.isControlPressed) {
              final factor = event.scrollDelta.dy < 0 ? 1.12 : 0.89;
              _setZoom(_zoom * factor);
            }
          },
          child: InteractiveViewer(
            transformationController: _zoomController,
            minScale: 0.5,
            maxScale: 4.0,
            trackpadScrollCausesScale: true,
            boundaryMargin: const EdgeInsets.all(80),
            onInteractionUpdate: (_) {
              final s = _zoomController.value.getMaxScaleOnAxis();
              if ((s - _zoom).abs() > 0.02) {
                setState(() => _zoom = s.clamp(0.5, 4.0));
              }
            },
            child: ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: _pages.length,
              itemBuilder: (context, index) {
                final pg = _pages[index];
                final pageSigs = (!_showOriginal && verified.isNotEmpty)
                    ? verified
                        .where((s) => s.page == null ? index == 0 : s.page == index)
                        .toList()
                    : const <DesktopDscSignature>[];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 720),
                      child: Card(
                        clipBehavior: Clip.antiAlias,
                        elevation: 3,
                        child: AspectRatio(
                          aspectRatio: pg.widthPx / pg.heightPx,
                          child: LayoutBuilder(
                            builder: (context, pageBox) => Stack(
                              fit: StackFit.expand,
                              children: [
                                Image.memory(pg.pngBytes, fit: BoxFit.contain),
                                Positioned(
                                  top: 8,
                                  left: 8,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: Colors.black54,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Text(
                                      'Page ${index + 1} / ${_pages.length}',
                                      style: const TextStyle(
                                          color: Colors.white, fontSize: 11),
                                    ),
                                  ),
                                ),
                                for (final sig in pageSigs)
                                  _buildViewerSignatureOverlay(
                                      sig, pg, pageBox.maxWidth, pageBox.maxHeight),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        Positioned(
          right: 16,
          bottom: 16,
          child: Material(
            elevation: 4,
            borderRadius: BorderRadius.circular(24),
            color: Colors.black.withValues(alpha: 0.72),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Zoom out',
                  icon: const Icon(Icons.remove_rounded,
                      color: Colors.white, size: 18),
                  onPressed: () => _setZoom(_zoom - 0.25),
                ),
                InkWell(
                  onTap: () => _setZoom(1.0),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      '${(_zoom * 100).round()}%',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Zoom in',
                  icon: const Icon(Icons.add_rounded,
                      color: Colors.white, size: 18),
                  onPressed: () => _setZoom(_zoom + 0.25),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildViewerSignatureOverlay(
    DesktopDscSignature sig,
    _RasterizedPage pg,
    double viewW,
    double viewH,
  ) {
    final bg = _sigBgColors[sig] ?? Colors.white;
    final lum = 0.299 * (bg.r * 255.0) +
        0.587 * (bg.g * 255.0) +
        0.114 * (bg.b * 255.0);
    final inkColor = lum < 115 ? const Color(0xFFF5F5F5) : const Color(0xFF171717);
    final badge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
      ),
      child: CustomPaint(
        painter: _AndroidDscTickPainter(),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.topLeft,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Signature Validated',
                style: TextStyle(
                  color: inkColor,
                  fontWeight: FontWeight.w800,
                  fontSize: 12.5,
                ),
              ),
              Text(
                'Digitally Signed.',
                style: TextStyle(color: inkColor, fontSize: 9.5),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 195),
                child: Text(
                  'Name: ${sig.displaySigner}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: inkColor,
                    fontWeight: FontWeight.w700,
                    fontSize: 10.0,
                  ),
                ),
              ),
              if (sig.date != null && sig.date!.trim().isNotEmpty)
                Text(
                  'Date: ${sig.date}',
                  style: TextStyle(color: inkColor, fontSize: 9),
                ),
              if (sig.reason != null && sig.reason!.trim().isNotEmpty)
                Text(
                  'Reason: ${sig.reason}',
                  style: TextStyle(color: inkColor, fontSize: 9),
                ),
              if (sig.location != null && sig.location!.trim().isNotEmpty)
                Text(
                  'Location: ${sig.location}',
                  style: TextStyle(color: inkColor, fontSize: 9),
                ),
            ],
          ),
        ),
      ),
    );

    final r = sig.rect;
    if (r != null && r.length == 4 && pg.widthPt > 0 && pg.heightPt > 0) {
      final xMin = r[0] < r[2] ? r[0] : r[2];
      final xMax = r[0] > r[2] ? r[0] : r[2];
      final yMin = r[1] < r[3] ? r[1] : r[3];
      final yMax = r[1] > r[3] ? r[1] : r[3];
      final left = (xMin / pg.widthPt) * viewW;
      final top = ((pg.heightPt - yMax) / pg.heightPt) * viewH;
      final w = ((xMax - xMin) / pg.widthPt) * viewW;
      final h = ((yMax - yMin) / pg.heightPt) * viewH;
      if (w > 12 && h > 12) {
        return Positioned(
          left: left.clamp(0.0, viewW - 60.0),
          top: top.clamp(0.0, viewH - 40.0),
          width: w.clamp(110.0, viewW),
          height: h.clamp(50.0, viewH),
          child: badge,
        );
      }
    }
    return Positioned(
      right: 14,
      bottom: 14,
      width: 210,
      child: badge,
    );
  }

  Widget _buildValidationPane(bool dark) {
    return Container(
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF13222A) : const Color(0xFFF6FAFC),
        border: Border(
          left: BorderSide(
              color: dark ? Colors.white12 : Colors.black12),
        ),
      ),
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Signature validation',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 4),
          Text(
            DesktopDscNativeBridge.instance.available
                ? 'PDF Craft native verifier active'
                : 'Native verifier unavailable',
            style: TextStyle(
              fontSize: 12,
              color: dark ? Colors.white70 : Colors.black54,
            ),
          ),
          if (_busy) ...[
            const SizedBox(height: 10),
            const LinearProgressIndicator(),
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!,
                style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
          ],
          if (_needsPassword) ...[
            const SizedBox(height: 10),
            FilledButton.tonalIcon(
              onPressed: _busy ? null : _revalidate,
              icon: const Icon(Icons.lock_open_rounded, size: 18),
              label: const Text('Enter PDF Password'),
            ),
          ],
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _busy ? null : _revalidate,
            icon: const Icon(Icons.verified_user_outlined, size: 18),
            label: Text(_busy ? 'Validating…' : 'Validate signature'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _busy ? null : _importCertificate,
            icon: const Icon(Icons.badge_outlined, size: 18),
            label: const Text('Import certificate (.cer / .pem)'),
          ),
          const SizedBox(height: 16),
          if (_signatures.isEmpty && !_busy)
            Text(
              'No digital signatures found in this PDF.',
              style: TextStyle(
                color: dark ? Colors.white70 : Colors.black54,
                fontSize: 13,
              ),
            ),
          for (final sig in _signatures) _signatureCard(sig, dark),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _exporting ? null : _sendToCart,
                  icon: const Icon(Icons.add_shopping_cart_rounded, size: 16),
                  label: const Text('Add to Cart'),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _exporting ? null : _saveValidatedPdf,
                  icon: const Icon(Icons.save_alt_rounded, size: 16),
                  label: const Text('Save'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _exporting ? null : _printValidatedPdf,
                  icon: const Icon(Icons.print_rounded, size: 16),
                  label: const Text('Print'),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _exporting ? null : _shareExternally,
                  icon: const Icon(Icons.ios_share_rounded, size: 16),
                  label: const Text('Share'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _signatureCard(DesktopDscSignature sig, bool dark) {
    final Color statusColor;
    if (sig.status == 'invalid' || sig.modification == 'disallowed') {
      statusColor = const Color(0xFFC33232);
    } else if (sig.status == 'valid') {
      statusColor = const Color(0xFF18834B);
    } else {
      statusColor = const Color(0xFFB57B13);
    }
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: statusColor.withValues(alpha: 0.7)),
        color: statusColor.withValues(alpha: dark ? 0.12 : 0.06),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            sig.verdictTitle,
            style: TextStyle(
              color: statusColor,
              fontWeight: FontWeight.w800,
              fontSize: 13.5,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            sig.displaySigner,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
          ),
          if (sig.date != null)
            Text('Date: ${sig.date}',
                style: TextStyle(
                    fontSize: 11.5,
                    color: dark ? Colors.white70 : Colors.black54)),
          if (sig.digest != null)
            Text('Digest: ${sig.digest} · Revision ${sig.revision}',
                style: TextStyle(
                    fontSize: 11.5,
                    color: dark ? Colors.white70 : Colors.black54)),
          Text('Modifications: ${sig.modification}',
              style: TextStyle(
                  fontSize: 11.5,
                  color: dark ? Colors.white70 : Colors.black54)),
          if (sig.details.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                sig.details.join(' · '),
                style: TextStyle(
                    fontSize: 11,
                    color: dark ? Colors.white60 : Colors.black54),
              ),
            ),
          if (sig.status != 'valid' &&
              sig.fingerprint != null &&
              !sig.personallyTrusted) ...[
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => _trustSigner(sig.fingerprint!),
              child: const Text('Personally trust this signer'),
            ),
          ],
        ],
      ),
    );
  }
}

/// Paints Android's signature green checkmark behind/across the signer block.
class _AndroidDscTickPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = math.min(size.width / 240.0, size.height / 200.0);
    final dx = (size.width - 240.0 * s) / 2.0;
    final dy = (size.height - 200.0 * s) / 2.0;
    canvas.save();
    canvas.translate(dx, dy);
    canvas.scale(s, s);
    final tick = Path()
      ..moveTo(88, 78)
      ..lineTo(109, 99)
      ..lineTo(151, 38)
      ..lineTo(166, 49)
      ..lineTo(112, 127)
      ..lineTo(74, 94)
      ..close();
    final shadow = Paint()
      ..style = PaintingStyle.fill
      ..color = const Color(0xFF111111);
    canvas.save();
    canvas.translate(3, 4);
    canvas.drawPath(tick, shadow);
    canvas.restore();
    canvas.drawPath(
      tick,
      Paint()
        ..style = PaintingStyle.fill
        ..color = const Color(0xE600A33D),
    );
    canvas.drawPath(
      tick,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.miter
        ..color = const Color(0xFF183B23),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _AndroidDscTickPainter oldDelegate) => false;
}

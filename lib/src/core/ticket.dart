import 'dart:convert';
import 'dart:typed_data' show Uint8List;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart' show TextStyle;
import 'package:image/image.dart' as img;

import '../utils/text_image_renderer.dart';
import 'barcode.dart';
import 'capability_profile.dart';
import 'enums.dart';
import 'generator.dart';
import 'print_column.dart';
import 'print_raster_column.dart';
import 'print_text_styles.dart';
import 'qrcode.dart';

/// High-level ESC/POS ticket builder.
///
/// Wraps [Generator] and accumulates all byte output into a single buffer.
/// Call [bytes] when done to get the complete byte sequence to send to the
/// printer.
///
/// ```dart
/// final profile = await CapabilityProfile.load();
/// final ticket = Ticket(PaperSize.mm80, profile);
/// ticket.text('Hello!', style: PrintTextStyle(bold: true), align: PrintAlign.center);
/// await ticket.textRaster('欢迎光临！');
/// await ticket.textRaster('مرحبا!', textDirection: ui.TextDirection.rtl);
/// ticket.hr();
/// ticket.cut();
/// await manager.printTicket(ticket);
/// ```
class Ticket {
  Ticket(
    PaperSize paperSize,
    CapabilityProfile profile, {
    Codec codec = latin1,
  }) : _gen = Generator(paperSize, profile, codec: codec);

  /// Create a [Ticket] with the bundled default [CapabilityProfile] loaded
  /// automatically — no need to call [CapabilityProfile.load] yourself.
  ///
  /// Optionally pass [additionalProfile] to augment the internal default with
  /// extra code pages. The additional profile's entries are **merged on top**
  /// of the default — they extend it rather than replace it. Entries from
  /// [additionalProfile] take precedence when both define the same code page ID.
  ///
  /// ```dart
  /// // Simplest usage — default profile loaded internally:
  /// final ticket = await Ticket.create(PaperSize.mm80);
  ///
  /// // With an extra profile that adds vendor-specific code pages:
  /// final extra = await CapabilityProfile.load(name: 'myPrinter');
  /// final ticket = await Ticket.create(PaperSize.mm80, additionalProfile: extra);
  /// ```
  static Future<Ticket> create(
    PaperSize paperSize, {
    CapabilityProfile? additionalProfile,
    Codec codec = latin1,
  }) async {
    final defaultProfile = await CapabilityProfile.load();
    final profile = additionalProfile != null
        ? defaultProfile.merge(additionalProfile)
        : defaultProfile;

    return Ticket(paperSize, profile, codec: codec);
  }

  final Generator _gen;
  final List<int> _bytes = [];

  /// All accumulated bytes. The returned list is unmodifiable.
  List<int> get bytes => List.unmodifiable(_bytes);

  /// Clear the accumulated bytes (start a fresh ticket).
  void clear() {
    _bytes.clear();
    // The discarded bytes may have selected a code table; forget it as well.
    _gen.reset();
  }

  /// Reset printer and clear style state.
  void reset() => _bytes.addAll(_gen.reset());

  /// Set a global code table that persists even after [reset].
  void setGlobalCodeTable(String? codeTable) {
    return _bytes.addAll(_gen.setGlobalCodeTable(codeTable));
  }

  /// Set a global font.
  void setGlobalFont(FontType? font) => _bytes.addAll(_gen.setGlobalFont(font));

  /// Print [text] using the printer's native character set.
  ///
  /// Text is encoded with the code table selected through
  /// [PrintTextStyle.codeTable] or [setGlobalCodeTable], and as Latin-1 when
  /// none is selected. Characters missing from the code table print as `?`.
  /// A custom `codec` passed to the constructor takes precedence.
  ///
  /// Use this for scripts the printer can encode natively (ASCII, Latin, etc.).
  /// For multi-script text — Chinese, Japanese, Korean, Arabic, Devanagari,
  /// Thai, Cyrillic, etc. — use [textRaster] instead.
  ///
  /// - [style] — bold, underline, font, and other ESC/POS style.
  /// - [align] — horizontal alignment of the text.
  /// - [linesAfter] — blank lines emitted after the text.
  /// - [maxCharsPerLine] — wraps text at this column count.
  ///
  /// Example:
  /// ```dart
  /// ticket.text('Hello!', style: PrintTextStyle(bold: true));
  /// ticket.text('Total: \$9.99', align: PrintAlign.right);
  /// ```
  void text(
    String text, {
    PrintTextStyle style = const PrintTextStyle(),
    PrintAlign align = PrintAlign.left,
    int linesAfter = 0,
    int? maxCharsPerLine,
  }) {
    _bytes.addAll(
      _gen.text(
        text,
        style: style,
        align: align,
        linesAfter: linesAfter,
        maxCharsPerLine: maxCharsPerLine,
      ),
    );
  }

  /// Print [text] as a raster bitmap rendered by Flutter's text engine.
  ///
  /// Use this for scripts that thermal printers cannot encode natively —
  /// Chinese, Japanese, Korean, Arabic, Devanagari, Thai, Cyrillic, etc.
  /// The text is rendered line-by-line, keeping each `GS v 0` block small
  /// enough for the printer's receive buffer.
  ///
  /// - [style] — [TextStyle] controlling font size, weight, decoration,
  ///   etc. When omitted or when [TextStyle.fontSize] is `null`, the font
  ///   size defaults to **24 pt**.
  /// - [textDirection] — pass [ui.TextDirection.rtl] for Arabic, Hebrew, etc.
  /// - [align] — horizontal alignment of the bitmap image on the receipt.
  /// - [linesAfter] — blank lines fed after the rendered text.
  ///
  /// Example:
  /// ```dart
  /// await ticket.textRaster('欢迎光临！');
  /// await ticket.textRaster(
  ///   'مرحبا بكم!',
  ///   style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
  ///   textDirection: ui.TextDirection.rtl,
  ///   align: PrintAlign.right,
  /// );
  /// ```
  Future<void> textRaster(
    String text, {
    TextStyle? style,
    ui.TextDirection textDirection = ui.TextDirection.ltr,
    PrintAlign align = PrintAlign.left,
    int linesAfter = 0,
  }) async {
    final lines = await renderTextLinesAsImages(
      text,
      style: style,
      maxWidth: _gen.paperSize.widthPixels.toDouble(),
      textDirection: textDirection,
    );

    for (final line in lines) {
      imageRaster(line, align: align);
    }

    if (linesAfter > 0) _bytes.addAll(_gen.feed(linesAfter));
  }

  /// Print pre-encoded bytes as text.
  void textEncoded(
    Uint8List textBytes, {
    PrintTextStyle style = const PrintTextStyle(),
    PrintAlign align = PrintAlign.left,
    int linesAfter = 0,
    int? maxCharsPerLine,
  }) {
    return _bytes.addAll(
      _gen.textEncoded(
        textBytes,
        style: style,
        align: align,
        linesAfter: linesAfter,
        maxCharsPerLine: maxCharsPerLine,
      ),
    );
  }

  /// Send arbitrary raw ESC/POS bytes.
  void rawBytes(List<int> cmd) => _bytes.addAll(_gen.rawBytes(cmd));

  /// Print a horizontal separator line.
  void separator({String char = '-', int? length, int linesAfter = 0}) {
    return _bytes.addAll(
      _gen.separator(
        char: char,
        length: length,
        linesAfter: linesAfter,
      ),
    );
  }

  /// Print a table row.
  ///
  /// Per-column [PrintColumn.style] is emitted; bold is reinforced with a CR
  /// overstrike so mid-line emphasis still shows on clone printers (#23).
  void row(
    List<PrintColumn> cols, {
    bool multiLine = true,
    int columnGap = 1,
  }) {
    return _bytes.addAll(
      _gen.row(
        cols,
        multiLine: multiLine,
        columnGap: columnGap,
      ),
    );
  }

  /// Print a table row using Flutter-rendered raster text.
  ///
  /// Each column's text is rendered as an image using Flutter's text engine,
  /// then all columns are composited side-by-side into a single raster image.
  /// This supports any font, script, or [TextStyle] that Flutter can render.
  ///
  /// ```dart
  /// await ticket.rowRaster([
  ///   PrintRasterColumn(text: '商品', flex: 2),
  ///   PrintRasterColumn(text: '价格', flex: 1, align: PrintAlign.right),
  /// ]);
  /// ```
  Future<void> rowRaster(
    List<PrintRasterColumn> cols, {
    int columnGap = 2,
    int linesAfter = 0,
  }) async {
    final int paperPx = _gen.paperSize.widthPixels;
    final int totalFlex = cols.fold(0, (sum, c) => sum + c.flex);
    final int totalGapPx = columnGap * (cols.length - 1);
    final int usablePx = paperPx - totalGapPx;

    // Render each column's text as a list of line images.
    final List<List<img.Image>> columnImages = [];
    for (final col in cols) {
      final int colWidth = (usablePx * col.flex / totalFlex).round();
      final lines = await renderTextLinesAsImages(
        col.text,
        style: col.style,
        maxWidth: colWidth.toDouble(),
        textDirection: col.textDirection,
      );
      columnImages.add(lines);
    }

    // Determine the tallest column to set the row height.
    int rowHeight = 0;
    for (final lines in columnImages) {
      int colHeight = 0;
      for (final line in lines) {
        colHeight += line.height;
      }
      if (colHeight > rowHeight) rowHeight = colHeight;
    }
    if (rowHeight == 0) return;

    // Composite all columns into a single row image.
    final img.Image rowImage = img.Image(
      width: paperPx,
      height: rowHeight,
    );
    // Fill with white.
    img.fill(rowImage, color: img.ColorUint8.rgb(255, 255, 255));

    int xOffset = 0;
    for (int i = 0; i < cols.length; i++) {
      final int colWidth = (usablePx * cols[i].flex / totalFlex).round();
      final lines = columnImages[i];

      int yPos = 0;
      for (final line in lines) {
        int xPos;
        switch (cols[i].align) {
          case PrintAlign.center:
            xPos = xOffset + ((colWidth - line.width) / 2).round();
            break;
          case PrintAlign.right:
            xPos = xOffset + colWidth - line.width;
            break;
          case PrintAlign.left:
            xPos = xOffset;
            break;
        }
        img.compositeImage(rowImage, line, dstX: xPos, dstY: yPos);
        yPos += line.height;
      }

      xOffset += colWidth + columnGap;
    }

    imageRaster(rowImage, align: PrintAlign.left);
    if (linesAfter > 0) _bytes.addAll(_gen.feed(linesAfter));
  }

  /// Emit empty newline using ESC d [n] lines (0–255).
  void feed([int n = 1]) => _bytes.addAll(_gen.feed(n));

  /// Emit [n] empty newlines.
  void emptyLines([int n = 1]) => _bytes.addAll(_gen.emptyLines(n));

  /// Reverse feed [n] lines (if supported by the printer).
  void reverseFeed([int n = 1]) => _bytes.addAll(_gen.reverseFeed(n));

  /// Print a barcode.
  void barcode(
    String data, {
    BarcodeType type = BarcodeType.code128,
    int? width,
    int? height,
    BarcodeTextFont? textFont,
    BarcodeTextPosition textPosition = BarcodeTextPosition.below,
    PrintAlign align = PrintAlign.center,
  }) {
    return _bytes.addAll(
      _gen.barcode(
        data,
        type: type,
        width: width,
        height: height,
        textFont: textFont,
        textPosition: textPosition,
        align: align,
      ),
    );
  }

  /// Print a QR code using native printer encoding.
  void qrcode(
    String text, {
    PrintAlign align = PrintAlign.center,
    QRSize size = QRSize.size4,
    QRCorrection cor = QRCorrection.L,
  }) {
    return _bytes.addAll(
      _gen.qrcode(
        text,
        align: align,
        size: size,
        cor: cor,
      ),
    );
  }

  /// Print image using ESC * (column format).
  void image(
    img.Image image, {
    PrintAlign align = PrintAlign.center,
    bool isDoubleDensity = true,
    int? maxWidth,
    int? maxHeight,
  }) {
    return _bytes.addAll(
      _gen.printImage(
        image,
        align: align,
        isDoubleDensity: isDoubleDensity,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
      ),
    );
  }

  /// Print image using GS v 0 or GS ( L (raster format).
  void imageRaster(
    img.Image image, {
    PrintAlign align = PrintAlign.center,
    bool highDensityHorizontal = true,
    bool highDensityVertical = true,
    PrintImageMode imageFn = PrintImageMode.bitImageRaster,
    int? maxWidth,
    int? maxHeight,
  }) {
    return _bytes.addAll(
      _gen.imageRaster(
        image,
        align: align,
        highDensityHorizontal: highDensityHorizontal,
        highDensityVertical: highDensityVertical,
        imageMode: imageFn,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
      ),
    );
  }

  /// Cut the paper (full or partial).
  void cut({PrintCutMode mode = PrintCutMode.full, int linesBefore = 0}) {
    return _bytes.addAll(_gen.cut(mode: mode, linesBefore: linesBefore));
  }

  /// Beep the printer speaker [n] times.
  void beep({
    int n = 3,
    BeepDuration duration = BeepDuration.beep450ms,
  }) {
    return _bytes.addAll(
      _gen.beep(
        n: n,
        duration: duration,
      ),
    );
  }

  /// Open cash drawer on [pin] (default: pin 2).
  void openCashDrawer({CashDrawer pin = CashDrawer.pin2}) {
    return _bytes.addAll(_gen.drawer(pin: pin));
  }

  /// Print the full character code table (for debugging).
  void printCodeTable({String? codeTable}) {
    return _bytes.addAll(_gen.printCodeTable(codeTable: codeTable));
  }

  /// Set print density / speech level (printer-model specific).
  void printSpeech(int level) => _bytes.addAll(_gen.printSpeech(level));
}

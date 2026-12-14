import 'dart:convert';
import 'dart:io' show ZLibEncoder;
import 'dart:typed_data';

/// The three standard PDF fonts used, built into every PDF reader.
enum PdfFont {
  regular('Helvetica'),
  bold('Helvetica-Bold'),
  mono('Courier');

  final String baseName;

  const PdfFont(this.baseName);

  /// Width of [code] (a WinAnsi byte) in thousandths of the font size.
  int widthOf(int code) {
    if (this == mono) return 600;
    if (code >= 32 && code <= 126) {
      return (this == bold ? _boldWidths : _regularWidths)[code - 32];
    }
    return _otherWidths[code] ?? (code >= 0xC0 && code <= 0xDE ? 750 : 580);
  }

  double measure(Iterable<int> codes, double size) =>
      codes.fold(0, (sum, c) => sum + widthOf(c)) * size / 1000;

  // Adobe font metrics for ASCII 32–126.
  static const _regularWidths = [
    278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, //
    278, 278, 556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 278, 278, //
    584, 584, 584, 556, 1015, 667, 667, 722, 722, 667, 611, 778, 722, 278, //
    500, 667, 556, 833, 722, 778, 667, 778, 722, 667, 611, 722, 667, 944, //
    667, 667, 611, 278, 278, 278, 469, 556, 333, 556, 556, 500, 556, 556, //
    278, 556, 556, 222, 222, 500, 222, 833, 556, 556, 556, 556, 333, 500, //
    278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584, //
  ];
  static const _boldWidths = [
    278, 333, 474, 556, 556, 889, 722, 238, 333, 333, 389, 584, 278, 333, //
    278, 278, 556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 333, 333, //
    584, 584, 584, 611, 975, 722, 722, 722, 722, 667, 611, 778, 722, 278, //
    556, 722, 611, 833, 722, 778, 667, 778, 722, 667, 611, 722, 667, 944, //
    667, 667, 611, 333, 278, 333, 584, 556, 333, 556, 611, 556, 611, 556, //
    333, 611, 611, 278, 278, 556, 278, 889, 611, 611, 611, 611, 389, 556, //
    333, 611, 556, 778, 556, 556, 500, 389, 280, 389, 584, //
  ];
  static const _otherWidths = {
    0x85: 1000, 0x91: 278, 0x92: 278, 0x93: 500, 0x94: 500, 0x95: 350, //
    0x97: 1000, 0x99: 1000, 0xA0: 278, 0xB7: 278, 0xC6: 1000, //
  };
}

/// A picture placed in a PDF: 8-bit RGBA, not premultiplied.
typedef PdfPicture = ({Uint8List rgba, int width, int height});

/// Writes simple PDF files: text in the standard fonts, filled rectangles,
/// pictures, links inside the document and bookmarks. Internal; has no
/// dependencies and is isolate-safe.
///
/// Coordinates are in points from the top-left corner of the page.
class PdfWriter {
  static const double pageWidth = 595;
  static const double pageHeight = 842;

  final List<_Page> _pages = [];
  final List<PdfPicture> _pictures = [];
  final Map<Uint8List, int> _pictureIds = Map.identity();
  final Map<String, (int, double)> _anchors = {};
  final List<(String, int, double)> _bookmarks = [];

  int get pageCount => _pages.length;

  void addPage() => _pages.add(_Page());

  /// [value] as WinAnsi bytes, the encoding of the standard fonts, or
  /// `null` if it has characters they lack (Hindi, emoji, …).
  static List<int>? encode(String value) {
    final out = <int>[];
    for (final c in value.codeUnits) {
      if (c >= 32 && c <= 126 || c >= 0xA0 && c <= 0xFF) {
        out.add(c);
      } else if (c == 0x2192) {
        out.addAll(const [0x2D, 0x3E]); // → as ->
      } else if (_winAnsi[c] case final int code) {
        out.add(code);
      } else if (c == 9) {
        out.addAll(const [32, 32]);
      } else if (c < 32 || c >= 127 && c < 0xA0) {
        out.add(0x20);
      } else {
        return null;
      }
    }
    return out;
  }

  static const _winAnsi = {
    0x20AC: 0x80, 0x2026: 0x85, 0x2018: 0x91, 0x2019: 0x92, 0x201C: 0x93, //
    0x201D: 0x94, 0x2022: 0x95, 0x2013: 0x96, 0x2014: 0x97, 0x2122: 0x99, //
  };

  /// Draws [codes] (from [encode]) with its baseline at [y].
  void text(List<int> codes, double x, double y,
      {required PdfFont font, required double size, int color = 0}) {
    if (codes.isEmpty) return;
    _textOn(_pages.last, codes, x, y, font, size, color);
  }

  void _textOn(_Page page, List<int> codes, double x, double y, PdfFont font,
      double size, int color) {
    final out = page.content
      ..write('${_rgb(color)} rg BT /F${font.index} $size Tf '
          '${_n(x)} ${_n(pageHeight - y)} Td (');
    for (final c in codes) {
      if (c == 0x28 || c == 0x29 || c == 0x5C) out.write(r'\');
      out.writeCharCode(c);
    }
    out.write(') Tj ET\n');
  }

  void rect(double x, double y, double width, double height, int color) =>
      _pages.last.content.write('${_rgb(color)} rg ${_n(x)} '
          '${_n(pageHeight - y - height)} ${_n(width)} ${_n(height)} re f\n');

  void picture(
      PdfPicture picture, double x, double y, double width, double height) {
    final id = _pictureIds.putIfAbsent(picture.rgba, () {
      _pictures.add(picture);
      return _pictures.length - 1;
    });
    _pages.last.content.write('q ${_n(width)} 0 0 ${_n(height)} ${_n(x)} '
        '${_n(pageHeight - y - height)} cm /I$id Do Q\n');
  }

  /// Makes a rectangle jump to [anchor] when tapped.
  void link(double x, double y, double width, double height, String anchor) =>
      _pages.last.links.add((x, y, width, height, anchor));

  /// Marks [y] on the current page as the target of links to [name].
  void anchor(String name, double y) => _anchors[name] = (_pages.length - 1, y);

  void bookmark(String title, double y) =>
      _bookmarks.add((title, _pages.length - 1, y));

  /// The finished file, with "Page n of m" and [footer] on every page.
  Uint8List save({required String title, String footer = ''}) {
    final out = BytesBuilder(copy: false);
    final offsets = <int, int>{};
    void write(String s) => out.add(latin1.encode(s));
    void object(int id, String dict, [List<int>? stream]) {
      offsets[id] = out.length;
      write('$id 0 obj\n');
      if (stream == null) {
        write('$dict\nendobj\n');
        return;
      }
      var data = stream;
      var filter = '';
      try {
        data = ZLibEncoder().convert(stream);
        filter = '/Filter /FlateDecode ';
      } on UnsupportedError {
        // No zlib on the web: stored as it is.
      }
      write('<< $dict $filter/Length ${data.length} >>\nstream\n');
      out.add(data);
      write('\nendstream\nendobj\n');
    }

    const catalog = 1, pageTree = 2, resources = 3, info = 4, outlines = 5;
    const firstPicture = 6;
    final firstPage = firstPicture + _pictures.length * 2;
    final firstBookmark = firstPage + _pages.length * 2;
    final count = firstBookmark + _bookmarks.length;
    int pageId(int index) => firstPage + index * 2;
    String destination(int page, double y) =>
        '[${pageId(page)} 0 R /XYZ 0 ${_n(pageHeight - y)} null]';

    write('%PDF-1.4\n%\xE2\xE3\xCF\xD3\n');
    object(
        catalog,
        '<< /Type /Catalog /Pages $pageTree 0 R'
        '${_bookmarks.isEmpty ? '' : ' /Outlines $outlines 0 R'} >>');
    object(
        pageTree,
        '<< /Type /Pages /Count ${_pages.length} /Kids '
        '[${[
          for (var i = 0; i < _pages.length; i++) '${pageId(i)} 0 R'
        ].join(' ')}] >>');
    final fonts = [
      for (final f in PdfFont.values)
        '/F${f.index} << /Type /Font /Subtype /Type1 '
            '/BaseFont /${f.baseName} /Encoding /WinAnsiEncoding >>',
    ].join(' ');
    final images = [
      for (var id = 0; id < _pictures.length; id++)
        '/I$id ${firstPicture + id * 2} 0 R',
    ].join(' ');
    object(resources, '<< /Font << $fonts >> /XObject << $images >> >>');
    object(info, '<< /Title ${_string(title)} /Producer (API Studio) >>');
    object(
        outlines,
        _bookmarks.isEmpty
            ? '<< /Type /Outlines /Count 0 >>'
            : '<< /Type /Outlines /Count ${_bookmarks.length} '
                '/First $firstBookmark 0 R /Last ${count - 1} 0 R >>');

    for (var id = 0; id < _pictures.length; id++) {
      final picture = _pictures[id];
      final pixels = picture.width * picture.height;
      final rgb = Uint8List(pixels * 3);
      final alpha = Uint8List(pixels);
      for (var i = 0; i < pixels; i++) {
        rgb[i * 3] = picture.rgba[i * 4];
        rgb[i * 3 + 1] = picture.rgba[i * 4 + 1];
        rgb[i * 3 + 2] = picture.rgba[i * 4 + 2];
        alpha[i] = picture.rgba[i * 4 + 3];
      }
      final imageId = firstPicture + id * 2;
      final common = '/Type /XObject /Subtype /Image /Width ${picture.width} '
          '/Height ${picture.height} /BitsPerComponent 8';
      object(imageId,
          '$common /ColorSpace /DeviceRGB /SMask ${imageId + 1} 0 R', rgb);
      object(imageId + 1, '$common /ColorSpace /DeviceGray', alpha);
    }

    for (var i = 0; i < _pages.length; i++) {
      final page = _pages[i];
      final label = encode('Page ${i + 1} of ${_pages.length}')!;
      _textOn(page, label, pageWidth - 40 - PdfFont.regular.measure(label, 8),
          pageHeight - 22, PdfFont.regular, 8, 0x5B6470);
      _textOn(page, encode(footer) ?? const [], 40, pageHeight - 22,
          PdfFont.regular, 8, 0x5B6470);
      final links = [
        for (final (x, y, w, h, name) in page.links)
          if (_anchors[name] case (final int target, final double top))
            '<< /Type /Annot /Subtype /Link /Border [0 0 0] /Rect '
                '[${_n(x)} ${_n(pageHeight - y - h)} ${_n(x + w)} '
                '${_n(pageHeight - y)}] /Dest ${destination(target, top)} >>',
      ];
      object(
          pageId(i),
          '<< /Type /Page /Parent $pageTree 0 R /MediaBox '
          '[0 0 ${_n(pageWidth)} ${_n(pageHeight)}] '
          '/Resources $resources 0 R /Contents ${pageId(i) + 1} 0 R'
          '${links.isEmpty ? '' : ' /Annots [${links.join(' ')}]'} >>');
      object(pageId(i) + 1, '', latin1.encode(page.content.toString()));
    }

    for (var i = 0; i < _bookmarks.length; i++) {
      final (name, page, y) = _bookmarks[i];
      final id = firstBookmark + i;
      object(
          id,
          '<< /Title ${_string(name)} /Parent $outlines 0 R '
          '/Dest ${destination(page, y)}'
          '${i > 0 ? ' /Prev ${id - 1} 0 R' : ''}'
          '${i < _bookmarks.length - 1 ? ' /Next ${id + 1} 0 R' : ''} >>');
    }

    final xref = out.length;
    write('xref\n0 $count\n0000000000 65535 f \n');
    for (var id = 1; id < count; id++) {
      write('${'${offsets[id]}'.padLeft(10, '0')} 00000 n \n');
    }
    write('trailer\n<< /Size $count /Root $catalog 0 R /Info $info 0 R >>\n'
        'startxref\n$xref\n%%EOF\n');
    return out.takeBytes();
  }

  /// A document-level string (title, bookmark) as UTF-16, in hex.
  static String _string(String value) =>
      '<FEFF${value.codeUnits.map((c) => c.toRadixString(16).padLeft(4, '0')).join()}>';

  static String _n(double v) => v.toStringAsFixed(2);

  static String _rgb(int color) => [16, 8, 0]
      .map((shift) => ((color >> shift & 0xFF) / 255).toStringAsFixed(3))
      .join(' ');
}

class _Page {
  final StringBuffer content = StringBuffer();
  final List<(double, double, double, double, String)> links = [];
}

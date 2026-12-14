import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// The text drawn on every page of a PDF made by `PdfWriter`, one drawn
/// line per line.
String pdfText(Uint8List pdf) {
  final raw = latin1.decode(pdf);
  final out = StringBuffer();
  for (final m in RegExp(r'/Length (\d+) >>\nstream\n').allMatches(raw)) {
    final dict = raw.substring(raw.lastIndexOf(' obj\n', m.start), m.start);
    if (dict.contains('/Subtype /Image')) continue;
    final data = pdf.sublist(m.end, m.end + int.parse(m.group(1)!));
    final content = latin1.decode(zlib.decode(data));
    for (final t in RegExp(r'Td \((.*)\) Tj').allMatches(content)) {
      out.writeln(t.group(1)!.replaceAllMapped(
          RegExp(r'\\([()\\])'), (escaped) => escaped.group(1)!));
    }
  }
  return out.toString();
}

/// Number of pictures placed in a PDF made by `PdfWriter`.
int pdfPictures(Uint8List pdf) =>
    '/ColorSpace /DeviceRGB'.allMatches(latin1.decode(pdf)).length;

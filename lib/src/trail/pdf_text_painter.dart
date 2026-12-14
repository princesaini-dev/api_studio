import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'pdf_writer.dart';
import 'support_report_pdf.dart';

/// Draws text the standard PDF fonts lack (Hindi, Arabic, emoji, …) with
/// Flutter, which shapes every script with the device's own fonts.
/// Internal; main isolate only.
Future<Map<PdfTextRun, PdfPicture>> paintTextRuns(
    Iterable<PdfTextRun> runs) async {
  const scale = SupportReportPdf.pictureScale;
  final out = <PdfTextRun, PdfPicture>{};
  for (final run in runs) {
    final painter = TextPainter(
      text: TextSpan(
        text: run.text,
        style: TextStyle(
          color: Color(0xFF000000 | run.color),
          fontSize: run.size,
          height: 1.35,
          fontWeight:
              run.font == PdfFont.bold ? FontWeight.bold : FontWeight.normal,
          fontFamily: run.font == PdfFont.mono ? 'monospace' : null,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: run.width);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..scale(scale);
    painter.paint(canvas, Offset.zero);
    final picture = recorder.endRecording();
    final width = (painter.width * scale).ceil().clamp(1, 4096);
    final height = (painter.height * scale).ceil().clamp(1, 4096);
    painter.dispose();
    final image = await picture.toImage(width, height);
    picture.dispose();
    final bytes =
        await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    image.dispose();
    if (bytes == null) continue;
    out[run] = (
      rgba: bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      width: width,
      height: height,
    );
  }
  return out;
}

// Reads a QR code out of a photo or scan.
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:zxing2/qrcode.dart';

String? _read(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return null;
  // a phone photo is larger than the reader needs; a smaller copy also smooths
  // the grain of a scan
  for (final width in [decoded.width, 1600, 1000]) {
    if (width > decoded.width) continue;
    final sized = width == decoded.width
        ? decoded
        : img.copyResize(decoded, width: width);
    final pixels = Int32List(sized.width * sized.height);
    var i = 0;
    for (final p in sized) {
      // on white: a see-through background is paper
      final a = p.a / p.maxChannelValue;
      int on(num c) =>
          (255 * (1 - a) + 255 * a * c / p.maxChannelValue).round();
      pixels[i++] = (on(p.r) << 16) | (on(p.g) << 8) | on(p.b);
    }
    try {
      final source = RGBLuminanceSource(sized.width, sized.height, pixels);
      return QRCodeReader()
          .decode(
            BinaryBitmap(HybridBinarizer(source)),
            hints: DecodeHints()..put(DecodeHintType.tryHarder),
          )
          .text;
    } catch (_) {}
  }
  return null;
}

/// The code in a PNG or JPEG, or null when none can be read.
Future<String?> readQr(Uint8List image) => Isolate.run(() => _read(image));

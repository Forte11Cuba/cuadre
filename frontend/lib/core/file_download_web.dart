import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// Implementación Web mediante Blob y descarga directa por anchor.
Future<void> saveAndShareFileImpl({
  required List<int> bytes,
  required String filename,
  required String mimeType,
}) async {
  final uint8 = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  final blobParts = <web.BlobPart>[uint8.toJS].toJS;
  final blob = web.Blob(blobParts, web.BlobPropertyBag(type: mimeType));
  final url = web.URL.createObjectURL(blob);

  final anchor = web.document.createElement('a') as web.HTMLAnchorElement
    ..href = url
    ..download = filename
    ..style.display = 'none';

  web.document.body?.append(anchor);
  anchor.click();
  anchor.remove();
  web.URL.revokeObjectURL(url);
}

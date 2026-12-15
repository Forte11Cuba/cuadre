import 'file_download_io.dart'
    if (dart.library.js_interop) 'file_download_web.dart' as impl;

/// Descarga (Web) o guarda y comparte (Android) un archivo binario (`.xlsx`, `.pdf`, etc.).
Future<void> saveAndShareFile({
  required List<int> bytes,
  required String filename,
  required String mimeType,
}) {
  return impl.saveAndShareFileImpl(
    bytes: bytes,
    filename: filename,
    mimeType: mimeType,
  );
}

import 'package:web/web.dart' as web;

class PlatformKvStorage {
  PlatformKvStorage([Object? _]);

  Future<String?> read(String key) async {
    try {
      return web.window.localStorage.getItem(key);
    } catch (_) {
      return null;
    }
  }

  Future<void> write(String key, String value) async {
    try {
      web.window.localStorage.setItem(key, value);
    } catch (_) {}
  }

  Future<void> delete(String key) async {
    try {
      web.window.localStorage.removeItem(key);
    } catch (_) {}
  }
}

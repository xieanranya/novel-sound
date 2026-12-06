import 'shelf_identity.dart';

String novelBookCacheId(String source, String bookId) =>
    source == ShelfIdentity.defaultSource
    ? bookId
    : novelPluginBookId(source, bookId);

String novelPluginBookId(String source, String bookId) =>
    'plugin:$source:$bookId';

({String source, String bookId})? parseNovelPluginBookId(String key) {
  final parts = key.split(':');
  if (parts.length != 3 ||
      parts.first != 'plugin' ||
      !ShelfIdentity.isValidSource(parts[1]) ||
      !ShelfIdentity.isValidContentId(parts[2])) {
    return null;
  }
  return (source: parts[1], bookId: parts[2]);
}

/// Earlier cached books used a simple source prefix.
({String source, String bookId})? parseScopedBookId(String key) {
  final plugin = parseNovelPluginBookId(key);
  if (plugin != null) return plugin;
  final parts = key.split(':');
  if (parts.length != 2 ||
      !ShelfIdentity.isValidSource(parts[0]) ||
      ShelfIdentity.kinds.contains(parts[0]) ||
      !RegExp(r'^[0-9]{1,128}$').hasMatch(parts[1])) {
    return null;
  }
  return (source: parts[0], bookId: parts[1]);
}

bool hasScopedBookPrefix(String key) {
  final separator = key.indexOf(':');
  if (separator <= 0) return false;
  final source = key.substring(0, separator);
  return ShelfIdentity.isValidSource(source) &&
      !ShelfIdentity.kinds.contains(source);
}

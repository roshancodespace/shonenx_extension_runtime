/// Compares dotted extension version strings (e.g. `"1.4.2"` vs `"1.4.10"`).
///
/// Returns `true` when [available] is strictly newer than [installed].
bool isNewerVersion(String available, String installed) {
  final a = _parseSegments(available);
  final b = _parseSegments(installed);
  final maxLen = a.length > b.length ? a.length : b.length;
  for (var i = 0; i < maxLen; i++) {
    final av = i < a.length ? a[i] : 0;
    final bv = i < b.length ? b[i] : 0;
    if (av > bv) return true;
    if (av < bv) return false;
  }
  return false;
}

List<int> _parseSegments(String version) {
  return version
      .replaceAll(RegExp(r'^v', caseSensitive: false), '')
      .split(RegExp(r'[.\-_+]'))
      .map((s) => int.tryParse(s) ?? 0)
      .toList();
}

/// Cores can wrap an upstream rejection in HTTP 500. Older bridges can
/// return business codes directly inside a 200 envelope. Only inspect known
/// response wrappers, never arbitrary chapter data or signed URL text.
class ComicRejection {
  const ComicRejection(this.code, {this.explicit = false});

  final int? code;
  final bool explicit;

  /// A generic gateway code may still be a local transport failure.
  bool get definitive => explicit || const {110, 401, 403, 429}.contains(code);

  static ComicRejection? fromEnvelope(Object? value) {
    var node = value;
    int? code;
    var explicit = false;
    for (var depth = 0; depth < 8 && node is Map; depth++) {
      for (final envelope in [node, node['BaseResp'], node['base_resp']]) {
        if (envelope is! Map) continue;
        for (final key in ['code', 'Code', 'StatusCode', 'status_code']) {
          final raw = envelope[key];
          final number = raw is int
              ? raw
              : raw is String
              ? int.tryParse(raw.trim())
              : null;
          if (number == null || number == 0 || number == 200) continue;
          if (number == 110) return const ComicRejection(110);
          code ??= number;
        }
      }
      for (final message in [node['error'], node['message']]) {
        const prefix = 'manga chapter: upstream rejected request';
        if (message is! String || !message.startsWith(prefix)) continue;
        if (message.startsWith('$prefix (code=110)')) {
          return const ComicRejection(110);
        }
        explicit = true;
      }
      node = node['data'];
    }
    return explicit || code != null
        ? ComicRejection(code, explicit: explicit)
        : null;
  }
}

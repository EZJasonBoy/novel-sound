import 'package:flutter/foundation.dart' show compute;

import 'chapter_text_formatter.dart';
import 'legado_text_cleanup.dart';

typedef _Picture = ({int after, ChapterImage image});

/// Record pictures separately from the plain text passed to replacement
/// scripts, access checks, fingerprints, speech and export. A picture inside
/// a sentence follows that paragraph without splitting the original sentence.
class LegadoChapterImages {
  static final _tag = RegExp(r'<img(?=[\s/>])', caseSensitive: false);
  static final _space = RegExp(r'\s+');
  final _pages = <int, List<_Picture>>{};

  static bool hasPictures(String html) => _tag.hasMatch(html);

  Future<void> add(int part, String html, String url, String text) async {
    final input = (html: html, url: url, text: text);
    final pictures = html.length < 64 * 1024
        ? _extract(input)
        : await compute(_extract, input);
    if (pictures.isNotEmpty) {
      (_pages[part] ??= []).addAll(pictures);
    }
  }

  static List<_Picture> _extract(
    ({String html, String url, String text}) page,
  ) {
    final base = Uri.tryParse(page.url);
    if (base == null) return const [];
    final content = parseChapterContent(
      page.html,
      imageUrlResolver: (raw) {
        // Web chapters use RFC-relative paths, including root-relative links.
        // Local imports and backend-relative resources use different bases.
        final value = Uri.tryParse(raw);
        if (value == null || raw.contains(r'\')) return 'invalid:';
        final uri = base.resolveUri(value);
        if (!const {'http', 'https'}.contains(uri.scheme) ||
            uri.host.isEmpty ||
            uri.userInfo.isNotEmpty ||
            uri.port < 1 ||
            uri.port > 65535 ||
            raw.length > 8192) {
          return 'invalid:';
        }
        return value.hasScheme ? raw : uri.toString();
      },
    );
    if (!content.hasImages) return const [];
    final paragraphs = cleanLegadoParagraphs(page.text);
    final result = <_Picture>[];
    var chars = 0;
    var covered = 0;
    var after = 0;
    for (final block in content.blocks) {
      if (block is ChapterImage) {
        while (covered < chars && after < paragraphs.length) {
          covered += paragraphs[after++].replaceAll(_space, '').length;
        }
        result.add((after: after, image: block));
      } else if (block is! ChapterParagraph || !block.isImageCaption) {
        chars += block.readerText.replaceAll(_space, '').length;
      }
    }
    return result;
  }

  ChapterContent? attach(List<String> parts, List<String> paragraphs) {
    if (_pages.isEmpty) return null;
    final before = <String>[];
    final pictures = <_Picture>[];
    for (var part = 0; part <= parts.length; part++) {
      for (final picture in _pages[part] ?? const <_Picture>[]) {
        pictures.add((
          after: before.length + picture.after,
          image: picture.image,
        ));
      }
      if (part < parts.length) {
        before.addAll(cleanLegadoParagraphs(parts[part]));
      }
    }
    // A source replacement may have removed whole paragraphs. Locate a unique
    // surviving neighbour where possible, preserving the order of pictures.
    final positions = <String, int>{};
    if (before.length != paragraphs.length) {
      for (final (i, text) in paragraphs.indexed) {
        positions.update(text, (_) => -1, ifAbsent: () => i);
      }
    }
    final blocks = <ChapterBlock>[];
    var at = 0;
    for (final picture in pictures) {
      final index = picture.after;
      final next = index < before.length ? positions[before[index]] : null;
      final prev = index > 0 ? positions[before[index - 1]] : null;
      final slot = next != null && next >= 0
          ? next
          : prev != null && prev >= 0
          ? prev + 1
          : index;
      while (at < slot && at < paragraphs.length) {
        blocks.add(ChapterParagraph(paragraphs[at++]));
      }
      blocks.add(picture.image);
    }
    blocks.addAll(paragraphs.skip(at).map(ChapterParagraph.new));
    return ChapterContent(blocks: blocks, imageMarkupChecked: true);
  }
}

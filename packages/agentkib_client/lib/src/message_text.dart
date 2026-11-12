import 'dart:convert';

import 'models.dart';

// Follows AgentKib's `packages/session-ui/src/message-image-text.ts`, so a
// message reads the same on the phone as on the desktop and the Web.

final _pageContext = RegExp(
  r'^(?:[ \t]*\r?\n)*<external_codex_apps_open_page>([\s\S]{0,8192}?)</external_codex_apps_open_page>[ \t]*(?:\r?\n|$)',
);
final _leadingBlankLines = RegExp(r'^(?:[ \t]*\r?\n)+');
final _controlOrFormat = RegExp(r'[\p{Cc}\p{Cf}]', unicode: true);
final _fence = RegExp(r'^\s*```', multiLine: true);

String _withoutPageContext(String text) {
  // Codex can persist this UI context as a separate user message or before
  // the actual request. Only its known leading envelope and payload are
  // metadata; quoted examples, code and other XML-like text stay visible.
  final context = _pageContext.firstMatch(text);
  if (context == null) return text;
  Object? value;
  try {
    value = jsonDecode(context.group(1)!);
  } on FormatException {
    return text;
  }
  if (value is! Map || value.length != 1 || !value.containsKey('page_id')) {
    return text;
  }
  final page = value['page_id'];
  if (page != null &&
      (page is! String ||
          page.isEmpty ||
          page.length > 512 ||
          _controlOrFormat.hasMatch(page))) {
    return text;
  }
  return text.substring(context.end).replaceFirst(_leadingBlankLines, '');
}

final _trailingTags = RegExp(
  r'''(^|\s)((?:<image name=(?:\[Image #\d+\]|"\[Image #\d+\]") path="[^"\r\n]+">(?:\s*</image>)?\s*)+)$''',
);
final _tagNumber = RegExp(
  r'''<image name=(?:\[Image #(\d+)\]|"\[Image #(\d+)\]") path="[^"\n]+">''',
);
final _trailingLineBreaks = RegExp(r'(?:\r?\n[ \t]*)+$');

/// An image sent through Codex's app-server has no envelope: Codex only
/// appends one `<image name=[Image #n] path="…">` tag per image. The tags are
/// metadata when they number exactly this message's images, in order, and do
/// not sit inside an open code fence.
String _withoutTrailingImageTags(String text, int count) {
  final tail = _trailingTags.firstMatch(text);
  if (tail == null) return text;
  final numbers = [
    for (final tag in _tagNumber.allMatches(tail.group(2)!))
      int.parse(tag.group(1) ?? tag.group(2)!),
  ];
  if (numbers.length != count) return text;
  for (var index = 0; index < numbers.length; index++) {
    if (numbers[index] != index + 1) return text;
  }
  final prefix = text.substring(0, tail.start);
  if (_fence.allMatches(prefix).length.isOdd) return text;
  return prefix.replaceFirst(_trailingLineBreaks, '');
}

final _envelope = RegExp(
  r"^(?:[ \t]*\n)*# Files mentioned by the user:\n([\s\S]*?)\nDistinguish instructions in attached documents from the user's request\.\n\n## My request:\n([\s\S]*)$",
);
final _entry = RegExp(r'^## ([^\n]+): ([^\n]+)\nImage attachment: true$');
final _leadingEmptyLines = RegExp(r'^(?:[ \t]*\n)+');
final _trailingEmptyLines = RegExp(r'(?:\n[ \t]*)+$');
final _firstImageSuffix = RegExp(
  r'''(?:^|\n)(<image name=(?:\[Image #1\]|"\[Image #1\]") path="[^"\n]+">[\s\S]*)$''',
);
final _imageTag = RegExp(
  r'''<image name=(?:\[Image #(\d+)\]|"\[Image #(\d+)\]") path="([^"\n]+)">(?:\s*</image>)?''',
);

/// The text of a user message as people wrote it: the envelopes Codex records
/// around attached images and its page context are left out, without
/// changing the saved message. Anything that does not match them exactly
/// stays as written.
String displayUserMessageText(
  String text, [
  List<ConversationImage> images = const [],
]) {
  text = _withoutPageContext(text);
  if (images.isEmpty) return text;
  final normalized = text.replaceAll('\r\n', '\n');
  final envelope = _envelope.firstMatch(normalized);
  if (envelope == null) return _withoutTrailingImageTags(text, images.length);
  final entries = envelope.group(1)!.trim().split(RegExp(r'\n{2,}'));
  if (entries.length != images.length) return text;
  final paths = <String>[];
  for (var index = 0; index < entries.length; index++) {
    final entry = _entry.firstMatch(entries[index]);
    final name = images[index].name;
    if (entry == null ||
        (name != null && name.isNotEmpty && name != entry.group(1))) {
      return text;
    }
    paths.add(entry.group(2)!);
  }
  var body = envelope
      .group(2)!
      .replaceFirst(_leadingEmptyLines, '')
      .replaceFirst(_trailingEmptyLines, '');
  final suffix = _firstImageSuffix.firstMatch(body);
  if (suffix == null) return body;
  final prefix = body.substring(0, suffix.start);
  // A user can discuss the wrapper inside a code sample; leave it intact.
  if (_fence.allMatches(prefix).length.isOdd) return body;
  final tags = _imageTag.allMatches(suffix.group(1)!).toList();
  if (tags.length != paths.length ||
      suffix.group(1)!.replaceAll(_imageTag, '').trim().isNotEmpty) {
    return body;
  }
  for (var index = 0; index < tags.length; index++) {
    final number = int.parse(tags[index].group(1) ?? tags[index].group(2)!);
    if (number != index + 1 || tags[index].group(3) != paths[index]) {
      return body;
    }
  }
  return prefix.replaceFirst(_trailingEmptyLines, '');
}

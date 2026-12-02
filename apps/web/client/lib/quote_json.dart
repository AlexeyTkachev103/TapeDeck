import 'dart:convert';

const maxQuoteFileBytes = 4 * 1024 * 1024;

typedef CompletionQuote = ({String text, String author});
typedef QuoteFiles = ({
  Future<String?> Function() pick,
  void Function(String) save,
});

List<Map<String, String>> quoteEntries(List<CompletionQuote> quotes) => [
  for (final quote in quotes) {'text': quote.text, 'author': quote.author},
];

String encodeQuoteJson(List<CompletionQuote> quotes) =>
    '${const JsonEncoder.withIndent('  ').convert(quoteEntries(quotes))}\n';

List<CompletionQuote> decodeQuoteJson(String json) {
  final Object? value;
  try {
    value = jsonDecode(json);
  } on FormatException {
    throw const FormatException('Choose a valid JSON file.');
  }
  if (value is! List) {
    throw const FormatException('Expected a JSON array of quotes.');
  }
  final quotes = <CompletionQuote>[];
  for (final (index, item) in value.indexed) {
    final text = item is Map ? item['text'] : null;
    final author = item is Map ? item['author'] : null;
    if (text is! String ||
        text.trim().isEmpty ||
        (author != null && author is! String)) {
      throw FormatException(
        'Quote ${index + 1} needs text and an optional author.',
      );
    }
    quotes.add((
      text: text.trim(),
      author: (author as String?)?.trim() ?? '',
    ));
  }
  return quotes;
}

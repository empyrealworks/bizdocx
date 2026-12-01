import 'dart:convert';

class SmartField {
  final String key;
  final String value;

  SmartField({required this.key, required this.value});
}

class SmartFieldUtility {
  static final RegExp _regex = RegExp(
    r'<span[^>]*data-smart-field="([^"]+)"[^>]*>(.*?)</span>',
    caseSensitive: false,
    dotAll: true,
  );

  /// Parses the HTML and returns a list of [SmartField]s.
  static List<SmartField> parse(String html) {
    final matches = _regex.allMatches(html);
    final fields = <SmartField>[];
    final seenKeys = <String>{};

    for (final match in matches) {
      final key = match.group(1)!;
      final rawValue = match.group(2)!;
      
      if (!seenKeys.contains(key)) {
        fields.add(SmartField(key: key, value: _unescape(rawValue)));
        seenKeys.add(key);
      }
    }
    return fields;
  }

  /// Updates the HTML by replacing the values of the specified [fields].
  static String update(String html, Map<String, String> updates) {
    var result = html;
    
    updates.forEach((key, newValue) {
      final keyRegex = RegExp(
        r'(<span[^>]*data-smart-field="' + key + r'"[^>]*>)(.*?)(</span>)',
        caseSensitive: false,
        dotAll: true,
      );
      
      result = result.replaceAllMapped(keyRegex, (match) {
        return '${match.group(1)}${_escape(newValue)}${match.group(3)}';
      });
    });

    return result;
  }

  /// Injects the signature HTML into the placeholder.
  /// Note: Signature is actual HTML (SVG/Image), so it is NOT escaped.
  static String injectSignature(String html, String signatureHtml) {
    final keyRegex = RegExp(
      r'(<span[^>]*data-smart-field="signature"[^>]*>)(.*?)(</span>)',
      caseSensitive: false,
      dotAll: true,
    );
    
    return html.replaceFirstMapped(keyRegex, (match) {
      return signatureHtml;
    });
  }

  // ── Sanitization Helpers ──────────────────────────────────────────────────

  static String _escape(String value) {
    const escaper = HtmlEscape(HtmlEscapeMode.element);
    return escaper.convert(value).replaceAll('\n', '<br>');
  }

  static String _unescape(String value) {
    return value
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('<br>', '\n')
        .replaceAll('<br/>', '\n');
  }
}

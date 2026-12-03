class ArabicTextHelper {
  /// Cleans and normalizes Arabic text by removing diacritics, unifying
  /// Alef, Yaa, Taa Marbuta variations, and trimming spaces.
  static String normalize(String text) {
    var s = text.trim().toLowerCase();
    // Remove Arabic diacritics / tashkeel
    s = s.replaceAll(RegExp(r'[\u064B-\u065F\u0670]'), '');
    // Normalize Alef variations (أ, إ, آ, ٱ -> ا)
    s = s.replaceAll(RegExp(r'[أإآٱ]'), 'ا');
    // Normalize Yaa (ى -> ي)
    s = s.replaceAll('ى', 'ي');
    // Normalize Taa Marbuta (ة -> ه)
    s = s.replaceAll('ة', 'ه');
    // Normalize multiple spaces into single space
    s = s.replaceAll(RegExp(r'\s+'), ' ');
    return s;
  }

  /// Returns true if [target] contains [query] after Arabic normalization,
  /// also matching compound names with or without spaces (e.g. عبدالرحمن / عبد الرحمن).
  static bool containsNormalized(String target, String query) {
    final normQ = normalize(query);
    if (normQ.isEmpty) return true;
    final normT = normalize(target);
    if (normT.contains(normQ)) return true;
    final compactQ = normQ.replaceAll(' ', '');
    if (compactQ.isEmpty) return true;
    return normT.replaceAll(' ', '').contains(compactQ);
  }

  /// Returns true if two strings are identical after Arabic normalization.
  static bool isExactMatch(String a, String b) {
    final normA = normalize(a);
    final normB = normalize(b);
    return normA.isNotEmpty && normA == normB;
  }

  /// Returns true if target is similar to query (substring or word overlap).
  static bool isSimilar(String query, String target) {
    final normQ = normalize(query);
    final normT = normalize(target);
    if (normQ.isEmpty || normT.isEmpty) return false;
    if (normQ == normT) return true;

    // Substring match
    if (normQ.length >= 3 && normT.contains(normQ)) return true;
    if (normT.length >= 3 && normQ.contains(normT)) return true;

    // Word overlap match
    final wordsQ = normQ.split(' ').where((w) => w.length >= 2).toSet();
    final wordsT = normT.split(' ').where((w) => w.length >= 2).toSet();
    if (wordsQ.isNotEmpty && wordsT.isNotEmpty) {
      final intersection = wordsQ.intersection(wordsT);
      if (intersection.length >= 2) return true;
      if (wordsQ.length == 1 && intersection.isNotEmpty && normQ.length >= 3) return true;
    }

    return false;
  }

  /// Strips the Arabic definite article prefix `ال` from normalized tokens
  /// when the remaining stem is at least 2 characters long.
  static String stripAlPrefix(String normalizedWord) {
    if (normalizedWord.length > 3 && normalizedWord.startsWith('ال')) {
      return normalizedWord.substring(2);
    }
    return normalizedWord;
  }

  static bool _matchesSingleToken(
    String normTarget,
    String compactTarget,
    List<String> targetWords,
    String rawToken,
  ) {
    final token = normalize(rawToken);
    if (token.isEmpty) return true;
    if (normTarget.contains(token)) return true;
    if (token.length >= 3 && compactTarget.contains(token)) return true;

    final strippedToken = stripAlPrefix(token);
    if (strippedToken != token) {
      if (normTarget.contains(strippedToken)) return true;
      if (strippedToken.length >= 3 && compactTarget.contains(strippedToken)) {
        return true;
      }
    }

    if (strippedToken.length >= 2) {
      for (final w in targetWords) {
        final strippedTargetWord = stripAlPrefix(w);
        if (strippedTargetWord.contains(strippedToken)) {
          return true;
        }
      }
    }
    return false;
  }

  /// Returns true if EVERY whitespace-separated token in [query] matches
  /// [searchableText] in any order, after Arabic normalization and smart `الـ`
  /// prefix stripping.
  static bool matchesFlexibleTokens(String searchableText, String query) {
    final normQ = normalize(query);
    if (normQ.isEmpty) return true;
    final tokens = normQ.split(' ').where((t) => t.isNotEmpty).toList();
    if (tokens.isEmpty) return true;

    final normTarget = normalize(searchableText);
    if (normTarget.isEmpty) return false;
    final compactTarget = normTarget.replaceAll(' ', '');
    final targetWords =
        normTarget.split(' ').where((w) => w.isNotEmpty).toList();

    for (final token in tokens) {
      if (!_matchesSingleToken(normTarget, compactTarget, targetWords, token)) {
        return false;
      }
    }
    return true;
  }

  /// Computes a priority score (> 0 if matched, 0 if not matched) across
  /// [title], [subtitle], [category], and [keywords].
  /// Title matches receive higher priority than subtitle/category/keyword matches.
  static int matchScore({
    required String title,
    String subtitle = '',
    String category = '',
    List<String> keywords = const [],
    required String query,
  }) {
    final normQ = normalize(query);
    if (normQ.isEmpty) return 1;

    final combined = <String>[
      title,
      if (subtitle.isNotEmpty) subtitle,
      if (category.isNotEmpty) category,
      ...keywords,
    ].join(' ');

    if (!matchesFlexibleTokens(combined, normQ)) {
      return 0;
    }

    var score = 20;
    if (containsNormalized(title, normQ)) {
      score += 100;
    } else if (matchesFlexibleTokens(title, normQ)) {
      score += 60;
    } else {
      final tokens = normQ.split(' ').where((t) => t.isNotEmpty);
      final normTitle = normalize(title);
      final compactTitle = normTitle.replaceAll(' ', '');
      final titleWords =
          normTitle.split(' ').where((w) => w.isNotEmpty).toList();
      for (final token in tokens) {
        if (_matchesSingleToken(normTitle, compactTitle, titleWords, token)) {
          score += 12;
        }
      }
    }

    final subAndCat = '$subtitle $category'.trim();
    if (subAndCat.isNotEmpty && matchesFlexibleTokens(subAndCat, normQ)) {
      score += 35;
    }

    return score;
  }
}


/// Structured PICO clinical question elements and PubMed search query.
class PICOData {
  const PICOData({
    required this.population,
    required this.intervention,
    required this.comparison,
    required this.outcome,
    required this.pubmedQuery,
  });

  /// Creates a [PICOData] instance from a decoded JSON map.
  factory PICOData.fromJson(Map<String, dynamic> json) {
    return PICOData(
      population: _readString(json, 'population'),
      intervention: _readString(json, 'intervention'),
      comparison: _readString(json, 'comparison'),
      outcome: _readString(json, 'outcome'),
      pubmedQuery: _readString(json, 'pubmedQuery'),
    );
  }

  /// Target patient population or clinical condition (P).
  final String population;

  /// Primary intervention, exposure, or diagnostic test (I).
  final String intervention;

  /// Comparator, placebo, or standard of care (C).
  final String comparison;

  /// Clinical outcomes of interest (O).
  final String outcome;

  /// Boolean PubMed search string built from the PICO components.
  final String pubmedQuery;

  /// Converts this [PICOData] instance into a JSON-serializable map.
  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'population': population,
      'intervention': intervention,
      'comparison': comparison,
      'outcome': outcome,
      'pubmedQuery': pubmedQuery,
    };
  }

  static String _readString(Map<String, dynamic> json, String key) {
    final Object? value = json[key];
    return value == null ? '' : value.toString().trim();
  }

  @override
  String toString() {
    return 'PICOData(population: $population, intervention: $intervention, '
        'comparison: $comparison, outcome: $outcome, '
        'pubmedQuery: $pubmedQuery)';
  }
}

/// Represents a PubMed literature record retrieved from NCBI Entrez.
class Article {
  const Article({
    required this.pmid,
    required this.title,
    required this.abstractText,
    required this.year,
  });

  /// Creates an [Article] instance from a decoded JSON map.
  factory Article.fromJson(Map<String, dynamic> json) {
    return Article(
      pmid: _readString(json, 'pmid'),
      title: _readString(json, 'title'),
      abstractText: _readString(json, 'abstractText'),
      year: _readString(json, 'year'),
    );
  }

  /// PubMed unique identifier.
  final String pmid;

  /// Article title.
  final String title;

  /// Combined abstract text, or an empty string if unavailable.
  final String abstractText;

  /// Publication year extracted from PubMed metadata.
  final String year;

  /// Converts this [Article] instance into a JSON-serializable map.
  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'pmid': pmid,
      'title': title,
      'abstractText': abstractText,
      'year': year,
    };
  }

  static String _readString(Map<String, dynamic> json, String key) {
    final Object? value = json[key];
    return value == null ? '' : value.toString().trim();
  }

  @override
  String toString() {
    return 'Article(pmid: $pmid, title: $title, year: $year)';
  }
}

/// Result of synthesizing clinical evidence from retrieved PubMed articles.
class SynthesisResult {
  const SynthesisResult({
    required this.text,
    required this.isRefusal,
    this.refusalReason,
  });

  /// Clinical recommendations text or the mandatory refusal message.
  final String text;

  /// Whether safety safeguards triggered a refusal.
  final bool isRefusal;

  /// Diagnostic explanation of why a refusal occurred, if [isRefusal] is true.
  final String? refusalReason;
}


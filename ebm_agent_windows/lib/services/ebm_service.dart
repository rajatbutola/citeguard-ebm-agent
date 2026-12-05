import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:google_generative_ai/google_generative_ai.dart';
import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import '../models/ebm_models.dart';

/// Exception thrown when an EBM service operation fails.
class EbmServiceException implements Exception {
  const EbmServiceException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  /// Human-readable message including the underlying [cause] when available.
  String get detailedMessage {
    final Object? underlying = cause;
    if (underlying == null) {
      return message;
    }
    final String detail = underlying is GenerativeAIException
        ? underlying.message
        : underlying.toString();
    return detail.trim().isEmpty ? message : '$message\n$detail';
  }

  @override
  String toString() =>
      cause == null ? 'EbmServiceException: $message' : 'EbmServiceException: $message ($cause)';
}

/// Business logic service for PICO extraction via Gemini and PubMed retrieval.
class EbmService {
  EbmService({
    http.Client? httpClient,
    this.modelName = defaultModelName,
  }) : _httpClient = httpClient ?? http.Client() {
    _geminiClient = _GeminiResponseSanitizingClient(_httpClient);
  }

  static const String defaultModelName = 'gemini-3.5-flash-lite';
  static const String insufficientEvidenceRefusal =
      '⚠️ 證據不足：PubMed 未檢索到足夠的高質量文獻，依據臨床安全規範拒絕推論。';
  static const String _ncbiHost = 'eutils.ncbi.nlm.nih.gov';
  static const String _esearchPath = '/entrez/eutils/esearch.fcgi';
  static const String _efetchPath = '/entrez/eutils/efetch.fcgi';
  static const String _envApiKey = String.fromEnvironment('GEMINI_API_KEY');

  final http.Client _httpClient;
  late final http.Client _geminiClient;
  final String modelName;

  /// Parses [clinicalQuestion] into structured [PICOData] and generates a
  /// precise PubMed search query using the official Gemini SDK.
  ///
  /// Uses [apiKey] if provided; otherwise falls back to the `GEMINI_API_KEY`
  /// environment variable.
  Future<PICOData> extractPICO(String clinicalQuestion, String apiKey) async {
    final String question = clinicalQuestion.trim();
    if (question.isEmpty) {
      throw const EbmServiceException('Clinical question must not be empty.');
    }

    final String resolvedApiKey = _resolveApiKey(apiKey);
    final GenerativeModel model = GenerativeModel(
      model: modelName,
      apiKey: resolvedApiKey,
      httpClient: _geminiClient,
      systemInstruction: Content.system(_picoSystemPrompt),
      generationConfig: GenerationConfig(
        temperature: 0.1,
        responseMimeType: 'application/json',
        responseSchema: _picoResponseSchema,
      ),
    );

    final GenerateContentResponse response;
    try {
      response = await model.generateContent(<Content>[
        Content.text('Clinical question:\n$question'),
      ]);
    } catch (error) {
      debugPrint('[EbmService.extractPICO] Exception: $error');
      throw EbmServiceException('Gemini PICO extraction request failed.', error);
    }

    final String rawText = _extractResponseText(response);
    if (rawText.isEmpty) {
      throw const EbmServiceException('Gemini returned an empty response for PICO extraction.');
    }

    return _decodePicoJson(rawText);
  }

  /// Searches PubMed via NCBI Entrez E-utilities (`esearch.fcgi` and
  /// `efetch.fcgi`) and returns parsed [Article] records.
  Future<List<Article>> searchPubMed(String query, {int maxResults = 5}) async {
    final String trimmedQuery = query.trim();
    if (trimmedQuery.isEmpty) {
      return const <Article>[];
    }
    if (maxResults <= 0) {
      throw const EbmServiceException('maxResults must be greater than zero.');
    }

    final List<String> pmids = await _fetchMatchingPmids(trimmedQuery, maxResults);
    if (pmids.isEmpty) {
      return const <Article>[];
    }

    return _fetchArticleDetails(pmids);
  }

  /// Synthesizes retrieved PubMed [articles] for [clinicalQuestion] using
  /// Gemini, enforcing strict `[PMID: xxxxxx]` citations and refusal safeguards.
  ///
  /// Returns [insufficientEvidenceRefusal] when evidence is insufficient or
  /// validation fails.
  Future<String> synthesizeEvidence(
    String clinicalQuestion,
    List<Article> articles,
    String apiKey, {
    PICOData? picoData,
  }) async {
    final SynthesisResult result = await synthesizeEvidenceDetailed(
      clinicalQuestion,
      articles,
      apiKey,
      picoData: picoData,
    );
    return result.text;
  }

  /// Synthesizes retrieved PubMed [articles] and returns a [SynthesisResult]
  /// containing diagnostic [SynthesisResult.refusalReason] when a refusal occurs.
  Future<SynthesisResult> synthesizeEvidenceDetailed(
    String clinicalQuestion,
    List<Article> articles,
    String apiKey, {
    PICOData? picoData,
  }) async {
    final String question = clinicalQuestion.trim();
    if (question.isEmpty) {
      throw const EbmServiceException('Clinical question must not be empty.');
    }

    final List<Article> usableArticles = articles
        .where(
          (Article a) =>
              a.pmid.trim().isNotEmpty &&
              (a.title.trim().isNotEmpty || a.abstractText.trim().isNotEmpty),
        )
        .toList(growable: false);

    if (usableArticles.isEmpty) {
      final String reason =
          'PubMed 未檢索到任何具標題或摘要的可用文獻（檢索筆數：${articles.length}）。';
      debugPrint(
        '[EbmService.synthesizeEvidence] Refusal path: no_usable_articles | '
        'totalArticles=${articles.length}',
      );
      return SynthesisResult(
        text: insufficientEvidenceRefusal,
        isRefusal: true,
        refusalReason: reason,
      );
    }

    final String resolvedApiKey = _resolveApiKey(apiKey);
    final GenerativeModel model = GenerativeModel(
      model: modelName,
      apiKey: resolvedApiKey,
      httpClient: _geminiClient,
      systemInstruction: Content.system(_synthesisSystemPrompt),
      generationConfig: GenerationConfig(
        temperature: 0.1,
        responseMimeType: 'application/json',
        responseSchema: _synthesisResponseSchema,
      ),
    );

    final String prompt = _buildSynthesisPrompt(
      question: question,
      articles: usableArticles,
      picoData: picoData,
    );

    final GenerateContentResponse response;
    try {
      response = await model.generateContent(<Content>[
        Content.text(prompt),
      ]);
    } catch (error) {
      debugPrint('[EbmService.synthesizeEvidence] Exception during generateContent: $error');
      throw EbmServiceException('Gemini evidence synthesis request failed.', error);
    }

    final String rawText;
    try {
      rawText = _extractResponseText(response);
    } catch (error) {
      debugPrint('[EbmService.synthesizeEvidence] Exception reading response.text: $error');
      throw EbmServiceException('Gemini evidence synthesis response was blocked.', error);
    }

    debugPrint(
      '[EbmService.synthesizeEvidence] Raw Gemini response '
      '(model=$modelName, candidates=${response.candidates.length}, '
      'finishReason=${response.candidates.firstOrNull?.finishReason}):\n$rawText',
    );

    if (rawText.isEmpty) {
      final FinishReason? finishReason = response.candidates.firstOrNull?.finishReason;
      final String reason =
          'Gemini 未回傳任何文字內容（finishReason: ${finishReason?.name ?? 'unknown'}）。';
      debugPrint(
        '[EbmService.synthesizeEvidence] Refusal path: empty_gemini_response | '
        'finishReason=$finishReason, promptFeedback=${response.promptFeedback?.blockReason}',
      );
      return SynthesisResult(
        text: insufficientEvidenceRefusal,
        isRefusal: true,
        refusalReason: reason,
      );
    }

    final Set<String> allowedPmids =
        usableArticles.map((Article a) => a.pmid.trim()).toSet();
    return validateSynthesisDetailed(rawText, allowedPmids);
  }

  String _extractResponseText(GenerateContentResponse response) {
    final String? text = response.text;
    if (text != null && text.trim().isNotEmpty) {
      return text.trim();
    }
    final List<Part>? parts = response.candidates.firstOrNull?.content.parts;
    if (parts == null || parts.isEmpty) {
      return '';
    }
    return parts.whereType<TextPart>().map((TextPart p) => p.text).join('').trim();
  }

  /// Releases the underlying HTTP client when the service owns it.
  void dispose() {
    _httpClient.close();
  }

  /// Returns whether `GEMINI_API_KEY` is available from environment configuration.
  static bool get hasEnvironmentApiKey =>
      _envApiKey.trim().isNotEmpty ||
      (Platform.environment['GEMINI_API_KEY']?.trim().isNotEmpty ?? false);

  String _resolveApiKey(String apiKey) {
    final String inputKey = apiKey.trim();
    if (inputKey.isNotEmpty) {
      return inputKey;
    }
    if (_envApiKey.trim().isNotEmpty) {
      return _envApiKey.trim();
    }
    final String platformKey = Platform.environment['GEMINI_API_KEY']?.trim() ?? '';
    if (platformKey.isNotEmpty) {
      return platformKey;
    }
    throw const EbmServiceException(
      'Missing Gemini API key. Provide it in UI input or set GEMINI_API_KEY.',
    );
  }

  PICOData _decodePicoJson(String rawText) {
    final String cleaned = _stripCodeFencesStatic(rawText);
    try {
      final Object? decoded = jsonDecode(cleaned);
      if (decoded is! Map<String, dynamic>) {
        throw const EbmServiceException('Gemini response JSON is not an object.');
      }
      final PICOData pico = PICOData.fromJson(decoded);
      if (pico.pubmedQuery.isEmpty) {
        throw const EbmServiceException('Gemini response did not include a pubmedQuery.');
      }
      return pico;
    } on EbmServiceException {
      rethrow;
    } catch (error) {
      throw EbmServiceException('Failed to parse Gemini PICO JSON response.', error);
    }
  }

  Future<List<String>> _fetchMatchingPmids(String query, int maxResults) async {
    final Uri searchUri = Uri.https(_ncbiHost, _esearchPath, <String, String>{
      'db': 'pubmed',
      'term': query,
      'retmax': maxResults.toString(),
      'retmode': 'xml',
      'sort': 'relevance',
    });

    final XmlDocument document = await _getXmlDocument(searchUri, 'esearch');
    return document
        .findAllElements('Id')
        .map((XmlElement element) => element.innerText.trim())
        .where((String id) => id.isNotEmpty)
        .toList(growable: false);
  }

  Future<List<Article>> _fetchArticleDetails(List<String> pmids) async {
    final Uri fetchUri = Uri.https(_ncbiHost, _efetchPath, <String, String>{
      'db': 'pubmed',
      'id': pmids.join(','),
      'retmode': 'xml',
    });

    final XmlDocument document = await _getXmlDocument(fetchUri, 'efetch');
    return document
        .findAllElements('PubmedArticle')
        .map(_parsePubmedArticle)
        .where((Article article) => article.pmid.isNotEmpty)
        .toList(growable: false);
  }

  Future<XmlDocument> _getXmlDocument(Uri uri, String endpointName) async {
    final http.Response response;
    try {
      response = await _httpClient.get(uri);
    } catch (error) {
      throw EbmServiceException('PubMed $endpointName request failed.', error);
    }

    if (response.statusCode != HttpStatus.ok) {
      throw EbmServiceException(
        'PubMed $endpointName returned HTTP ${response.statusCode}.',
      );
    }

    try {
      return XmlDocument.parse(response.body);
    } catch (error) {
      throw EbmServiceException('Failed to parse PubMed $endpointName XML.', error);
    }
  }

  Article _parsePubmedArticle(XmlElement articleElement) {
    final XmlElement? medlineCitation =
        articleElement.findAllElements('MedlineCitation').firstOrNull;
    final String pmid =
        medlineCitation?.getElement('PMID')?.innerText.trim() ??
        articleElement.findAllElements('PMID').firstOrNull?.innerText.trim() ??
        '';

    final String title =
        articleElement.findAllElements('ArticleTitle').firstOrNull?.innerText.trim() ?? '';

    final String abstractText = _extractAbstractText(articleElement);
    final String year = _extractPublicationYear(articleElement);

    return Article(
      pmid: pmid,
      title: title,
      abstractText: abstractText,
      year: year,
    );
  }

  String _extractAbstractText(XmlElement articleElement) {
    final Iterable<XmlElement> abstractSections =
        articleElement.findAllElements('AbstractText');
    final List<String> parts = <String>[];

    for (final XmlElement section in abstractSections) {
      final String text = section.innerText.trim();
      if (text.isEmpty) {
        continue;
      }
      final String? label = section.getAttribute('Label')?.trim();
      if (label != null && label.isNotEmpty) {
        parts.add('$label: $text');
      } else {
        parts.add(text);
      }
    }

    return parts.join('\n');
  }

  String _extractPublicationYear(XmlElement articleElement) {
    final XmlElement? pubDate =
        articleElement.findAllElements('PubDate').firstOrNull;
    final String? explicitYear = pubDate?.getElement('Year')?.innerText.trim();
    if (explicitYear != null && explicitYear.isNotEmpty) {
      return explicitYear;
    }

    final String? medlineDate = pubDate?.getElement('MedlineDate')?.innerText.trim();
    if (medlineDate != null && medlineDate.isNotEmpty) {
      final Match? yearMatch = RegExp(r'\b(19|20)\d{2}\b').firstMatch(medlineDate);
      if (yearMatch != null) {
        return yearMatch.group(0) ?? medlineDate;
      }
      return medlineDate;
    }

    final XmlElement? articleDate =
        articleElement.findAllElements('ArticleDate').firstOrNull;
    return articleDate?.getElement('Year')?.innerText.trim() ?? '';
  }

  String _buildSynthesisPrompt({
    required String question,
    required List<Article> articles,
    PICOData? picoData,
  }) {
    final StringBuffer buffer = StringBuffer()
      ..writeln('Clinical Question:')
      ..writeln(question)
      ..writeln();

    if (picoData != null) {
      buffer
        ..writeln('Extracted PICO:')
        ..writeln('- Population: ${picoData.population}')
        ..writeln('- Intervention: ${picoData.intervention}')
        ..writeln('- Comparison: ${picoData.comparison}')
        ..writeln('- Outcome: ${picoData.outcome}')
        ..writeln();
    }

    buffer.writeln('Retrieved PubMed Articles (${articles.length}):');
    for (int i = 0; i < articles.length; i++) {
      final Article article = articles[i];
      final String yearText = article.year.isEmpty ? 'Unknown' : article.year;
      final String abstractBody = article.abstractText.trim().isEmpty
          ? '(No abstract available)'
          : article.abstractText.trim();
      buffer
        ..writeln('[${i + 1}] PMID: ${article.pmid} | Year: $yearText')
        ..writeln('Title: ${article.title}')
        ..writeln('Abstract: $abstractBody')
        ..writeln();
    }

    return buffer.toString();
  }

  /// Validates Gemini's structured synthesis JSON against [allowedPmids] and
  /// formats bulleted clinical recommendations with mandatory `[PMID: xxxxxx]`
  /// citations, returning [insufficientEvidenceRefusal] on any safeguard failure.
  static String validateAndFormatSynthesis(
    String rawText,
    Set<String> allowedPmids,
  ) {
    return validateSynthesisDetailed(rawText, allowedPmids).text;
  }

  /// Validates Gemini's structured synthesis JSON against [allowedPmids] and
  /// returns a [SynthesisResult] with diagnostic refusal reasoning.
  static SynthesisResult validateSynthesisDetailed(
    String rawText,
    Set<String> allowedPmids,
  ) {
    if (allowedPmids.isEmpty) {
      const String reason = '無有效的 PubMed PMID 可供引用驗證。';
      debugPrint(
        '[EbmService.validateAndFormatSynthesis] Refusal path: allowed_pmids_empty',
      );
      return const SynthesisResult(
        text: insufficientEvidenceRefusal,
        isRefusal: true,
        refusalReason: reason,
      );
    }

    final String cleaned = _stripCodeFencesStatic(rawText);
    if (cleaned.contains('⚠️ 證據不足')) {
      const String reason = 'Gemini 模型直接回傳證據不足拒答標記。';
      debugPrint(
        '[EbmService.validateAndFormatSynthesis] Refusal path: gemini_refusal_marker | '
        'rawText=$rawText',
      );
      return const SynthesisResult(
        text: insufficientEvidenceRefusal,
        isRefusal: true,
        refusalReason: reason,
      );
    }

    final Object? decoded = _tryDecodeJsonObject(cleaned);
    if (decoded == null) {
      const String reason = 'Gemini 回傳內容非有效 JSON 物件，無法通過安全格式驗證。';
      debugPrint(
        '[EbmService.validateAndFormatSynthesis] Refusal path: invalid_json | '
        'rawText=$rawText',
      );
      return const SynthesisResult(
        text: insufficientEvidenceRefusal,
        isRefusal: true,
        refusalReason: reason,
      );
    }

    if (decoded is! Map<String, dynamic>) {
      final String reason = 'Gemini 回傳 JSON 結構不符（類型：${decoded.runtimeType}）。';
      debugPrint(
        '[EbmService.validateAndFormatSynthesis] Refusal path: json_not_object | '
        'type=${decoded.runtimeType} | rawText=$rawText',
      );
      return SynthesisResult(
        text: insufficientEvidenceRefusal,
        isRefusal: true,
        refusalReason: reason,
      );
    }

    final Object? sufficient = decoded['sufficientEvidence'];
    final Object? rawRecommendations = decoded['recommendations'];
    final String modelRefusalReason =
        (decoded['refusalReason'] ?? '').toString().trim();
    if (sufficient != true || rawRecommendations is! List) {
      final String reason = modelRefusalReason.isNotEmpty
          ? 'Gemini 判定證據不足：$modelRefusalReason'
          : 'Gemini 模型判定現有文獻證據不足以回答臨床問題（sufficientEvidence=$sufficient）。';
      debugPrint(
        '[EbmService.validateAndFormatSynthesis] Refusal path: gemini_insufficient_evidence | '
        'sufficientEvidence=$sufficient | refusalReason=$modelRefusalReason | rawText=$rawText',
      );
      return SynthesisResult(
        text: insufficientEvidenceRefusal,
        isRefusal: true,
        refusalReason: reason,
      );
    }

    // Accepts [PMID: 123], [PMID:123], [PMID 123], (PMID: 123), and
    // multi-ID brackets such as [PMID: 123, 456] or [PMID: 123; PMID: 456].
    final RegExp citationBlockPattern = RegExp(
      r'[\[\(]\s*PMID\s*:?\s*([0-9]+(?:\s*[,;/、]\s*(?:PMID\s*:?\s*)?[0-9]+)*)\s*[\]\)]',
      caseSensitive: false,
    );
    final RegExp trailingPmidPattern = RegExp(r'\[PMID:\s*[0-9]+\]$');
    final List<String> formatted = <String>[];

    for (final Object? entry in rawRecommendations) {
      if (entry == null) {
        continue;
      }
      String line = entry
          .toString()
          .trim()
          .replaceFirst(RegExp(r'^[-•*]\s+'), '')
          .trim();

      if (line.isEmpty) {
        continue;
      }

      final List<String> citedPmidsInLine = <String>[];
      line = line.replaceAllMapped(citationBlockPattern, (Match match) {
        final String group = match.group(1) ?? '';
        final List<String> ids = RegExp(r'[0-9]+')
            .allMatches(group)
            .map((RegExpMatch m) => m.group(0)!)
            .toList(growable: false);
        citedPmidsInLine.addAll(ids);
        return ids.map((String id) => '[PMID: $id]').join(' ');
      });

      // Strip trailing punctuation or markdown emphasis placed after the final citation.
      line = line
          .replaceFirstMapped(
            RegExp(r'(\[PMID:\s*[0-9]+\])[。．.,;；:：*`"\s]+$'),
            (Match m) => m.group(1) ?? '',
          )
          .trim();

      if (citedPmidsInLine.isEmpty || !trailingPmidPattern.hasMatch(line)) {
        final String reason = '臨床建議結尾缺少有效的 [PMID: xxxxxx] 引用標籤：「$line」';
        debugPrint(
          '[EbmService.validateAndFormatSynthesis] Refusal path: missing_or_non_trailing_pmid | '
          'offendingLine=$line | rawText=$rawText',
        );
        return SynthesisResult(
          text: insufficientEvidenceRefusal,
          isRefusal: true,
          refusalReason: reason,
        );
      }

      for (final String citedPmid in citedPmidsInLine) {
        if (!allowedPmids.contains(citedPmid)) {
          final String reason =
              '偵測到未在 PubMed 檢索結果中的引用 (PMID: $citedPmid)，已依安全規範攔截。';
          debugPrint(
            '[EbmService.validateAndFormatSynthesis] Refusal path: fabricated_or_unknown_pmid | '
            'citedPmid=$citedPmid | allowedPmids=$allowedPmids | line=$line',
          );
          return SynthesisResult(
            text: insufficientEvidenceRefusal,
            isRefusal: true,
            refusalReason: reason,
          );
        }
      }

      formatted.add('• $line');
    }

    if (formatted.isEmpty) {
      const String reason = 'Gemini 未產生任何有效的條列臨床建議。';
      debugPrint(
        '[EbmService.validateAndFormatSynthesis] Refusal path: no_valid_recommendations | '
        'rawText=$rawText',
      );
      return const SynthesisResult(
        text: insufficientEvidenceRefusal,
        isRefusal: true,
        refusalReason: reason,
      );
    }

    return SynthesisResult(
      text: formatted.join('\n\n'),
      isRefusal: false,
    );
  }

  static Object? _tryDecodeJsonObject(String cleaned) {
    try {
      return jsonDecode(cleaned);
    } catch (_) {
      final int start = cleaned.indexOf('{');
      final int end = cleaned.lastIndexOf('}');
      if (start >= 0 && end > start) {
        try {
          return jsonDecode(cleaned.substring(start, end + 1));
        } catch (innerError) {
          debugPrint(
            '[EbmService._tryDecodeJsonObject] Fallback JSON extraction failed: $innerError',
          );
        }
      }
      return null;
    }
  }

  static String _stripCodeFencesStatic(String text) {
    final RegExp fencePattern = RegExp(
      r'^```(?:json)?\s*([\s\S]*?)\s*```$',
      caseSensitive: false,
    );
    final Match? match = fencePattern.firstMatch(text.trim());
    return match != null ? (match.group(1) ?? '').trim() : text.trim();
  }

  static final Schema _picoResponseSchema = Schema.object(
    properties: <String, Schema>{
      'population': Schema.string(
        description: 'Target patient population or clinical condition.',
      ),
      'intervention': Schema.string(
        description: 'Primary intervention, exposure, or diagnostic test.',
      ),
      'comparison': Schema.string(
        description: 'Comparator, placebo, or standard of care (empty string if none).',
      ),
      'outcome': Schema.string(
        description: 'Clinical outcome(s) of interest.',
      ),
      'pubmedQuery': Schema.string(
        description: 'Precise boolean PubMed search query using MeSH and Title/Abstract terms.',
      ),
    },
    requiredProperties: <String>[
      'population',
      'intervention',
      'comparison',
      'outcome',
      'pubmedQuery',
    ],
  );

  static final Schema _synthesisResponseSchema = Schema.object(
    properties: <String, Schema>{
      'sufficientEvidence': Schema.boolean(
        description:
            'True when the provided PubMed articles contain relevant clinical trial, cohort, or guideline/meta-analysis evidence addressing the core clinical question; false only if off-topic or insufficient.',
      ),
      'refusalReason': Schema.string(
        description:
            'When sufficientEvidence is false, concise Traditional Chinese explanation of why the provided literature is insufficient.',
      ),
      'recommendations': Schema.array(
        items: Schema.string(
          description:
              'A single clinical recommendation sentence in Traditional Chinese ending strictly with [PMID: xxxxxx].',
        ),
        description:
            'Bulleted clinical recommendations derived solely from the provided articles. Empty array when sufficientEvidence is false.',
      ),
    },
    requiredProperties: <String>[
      'sufficientEvidence',
      'recommendations',
    ],
  );

  static const String _picoSystemPrompt = '''
You are an evidence-based medicine (EBM) clinical librarian and medical AI architect.
Extract the PICO elements (Population, Intervention, Comparison, Outcome) from the user's clinical question and construct a precise, high-recall/high-precision PubMed search query.

Guidelines:
- Translate non-English clinical concepts into standard English medical terminology and MeSH terms where appropriate.
- Build `pubmedQuery` using standard PubMed syntax: combine PICO concept groups with AND, synonyms within a concept with OR inside parentheses, and use [MeSH Terms] or [Title/Abstract] field tags.
- Omit the Comparison group from `pubmedQuery` if no explicit comparator is meaningful or needed, to avoid over-constraining search results.
- Do not fabricate clinical conclusions, treatment effects, or PMIDs.
- Return valid JSON matching the requested schema only.
''';

  static const String _synthesisSystemPrompt = '''
You are a strict evidence-based medicine (EBM) clinical AI architect.
Analyze and compare ONLY the provided PubMed articles to answer the user's clinical question.

Medical Safeguards (Mandatory):
1. Set `sufficientEvidence` to true when the retrieved PubMed articles provide relevant clinical evidence on the core population, intervention, and outcomes (e.g., landmark RCTs or meta-analyses for the disease and therapy). If a specific demographic modifier (such as elderly age) is not separately stratified in the retrieved abstracts, still synthesize the applicable findings and explicitly note that age-stratified subgroup data was not detailed in the retrieved abstracts, rather than falsely refusing.
2. Only set `sufficientEvidence` to false (and `recommendations` to [], with a clear `refusalReason` in Traditional Chinese) when the provided articles are off-topic, lack relevant intervention/outcome evidence, or cannot support any clinical conclusion.
3. Never fabricate treatment effects, statistics, or PMIDs. Only cite PMIDs explicitly provided in the prompt.
4. Write each item in `recommendations` in Traditional Chinese as a concise clinical conclusion comparing or synthesizing the findings.
5. Every single item in `recommendations` MUST strictly end with `[PMID: xxxxxx]` (use separate `[PMID: xxxxxx]` tags when citing multiple studies, with NO punctuation after the final bracket).
6. Return valid JSON matching the requested schema only.
''';
}

/// Wraps an [http.Client] to strip Gemini thinking/signature-only parts
/// (such as `thought: true` or `thoughtSignature`-only parts returned by
/// Gemini 3.x models) before `google_generative_ai` parses candidate parts.
class _GeminiResponseSanitizingClient extends http.BaseClient {
  _GeminiResponseSanitizingClient(this._inner);

  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final http.StreamedResponse response = await _inner.send(request);
    if (response.statusCode != HttpStatus.ok ||
        !request.url.path.contains(':generateContent')) {
      return response;
    }

    final List<int> bodyBytes = await response.stream.toBytes();
    final List<int> sanitizedBytes = _sanitizeGeminiBody(bodyBytes);
    final Map<String, String> updatedHeaders = Map<String, String>.from(response.headers)
      ..['content-length'] = sanitizedBytes.length.toString();

    return http.StreamedResponse(
      Stream<List<int>>.value(sanitizedBytes),
      response.statusCode,
      contentLength: sanitizedBytes.length,
      request: response.request,
      headers: updatedHeaders,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  List<int> _sanitizeGeminiBody(List<int> bodyBytes) {
    try {
      final Object? decoded = jsonDecode(utf8.decode(bodyBytes));
      if (decoded is! Map<String, dynamic>) {
        return bodyBytes;
      }
      final Object? candidates = decoded['candidates'];
      if (candidates is! List) {
        return bodyBytes;
      }

      bool modified = false;
      for (final Object? candidate in candidates) {
        if (candidate is! Map<String, dynamic>) {
          continue;
        }
        final Object? content = candidate['content'];
        if (content is! Map<String, dynamic>) {
          continue;
        }
        final Object? parts = content['parts'];
        if (parts is! List) {
          continue;
        }

        final List<Object?> filteredParts = <Object?>[];
        for (final Object? part in parts) {
          if (part is! Map<String, dynamic>) {
            filteredParts.add(part);
            continue;
          }
          if (part['thought'] == true) {
            modified = true;
            debugPrint('[EbmService] Stripped Gemini thought part from response.');
            continue;
          }
          if (part.containsKey('thoughtSignature')) {
            modified = true;
            final Map<String, dynamic> copy = Map<String, dynamic>.from(part)
              ..remove('thoughtSignature');
            final bool hasSupportedContent = copy.containsKey('text') ||
                copy.containsKey('functionCall') ||
                copy.containsKey('functionResponse') ||
                copy.containsKey('inlineData') ||
                copy.containsKey('executableCode') ||
                copy.containsKey('codeExecutionResult');
            if (!hasSupportedContent) {
              debugPrint(
                '[EbmService] Stripped thoughtSignature-only part from Gemini response.',
              );
              continue;
            }
            filteredParts.add(copy);
          } else {
            filteredParts.add(part);
          }
        }
        if (modified) {
          content['parts'] = filteredParts;
        }
      }

      if (!modified) {
        return bodyBytes;
      }
      return utf8.encode(jsonEncode(decoded));
    } catch (_) {
      return bodyBytes;
    }
  }
}

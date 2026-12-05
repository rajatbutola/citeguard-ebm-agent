import 'dart:convert';

import 'package:ebm_agent_windows/models/ebm_models.dart';
import 'package:ebm_agent_windows/services/ebm_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_generative_ai/google_generative_ai.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('PICOData', () {
    test('fromJson parses fields and trims whitespace', () {
      final PICOData pico = PICOData.fromJson(<String, dynamic>{
        'population': ' Adults with type 2 diabetes ',
        'intervention': 'SGLT2 inhibitors',
        'comparison': 'Placebo',
        'outcome': 'Heart failure hospitalization',
        'pubmedQuery': '("Diabetes Mellitus, Type 2"[MeSH Terms]) AND ("Sodium-Glucose Transporter 2 Inhibitors"[MeSH Terms])',
      });

      expect(pico.population, 'Adults with type 2 diabetes');
      expect(pico.intervention, 'SGLT2 inhibitors');
      expect(pico.comparison, 'Placebo');
      expect(pico.outcome, 'Heart failure hospitalization');
      expect(pico.pubmedQuery, contains('Diabetes Mellitus, Type 2'));
    });
  });

  group('EbmService.searchPubMed', () {
    test('fetches PMIDs from esearch and parses PubmedArticle XML from efetch', () async {
      final MockClient mockClient = MockClient((http.Request request) async {
        if (request.url.path.endsWith('esearch.fcgi')) {
          expect(request.url.queryParameters['db'], 'pubmed');
          expect(request.url.queryParameters['retmax'], '5');
          const String esearchXml = '''
<?xml version="1.0" encoding="UTF-8" ?>
<eSearchResult>
  <IdList>
    <Id>31535829</Id>
  </IdList>
</eSearchResult>
''';
          return http.Response(esearchXml, 200);
        }

        if (request.url.path.endsWith('efetch.fcgi')) {
          expect(request.url.queryParameters['id'], '31535829');
          const String efetchXml = '''
<?xml version="1.0" ?>
<PubmedArticleSet>
  <PubmedArticle>
    <MedlineCitation>
      <PMID Version="1">31535829</PMID>
      <Article>
        <Journal>
          <JournalIssue>
            <PubDate>
              <Year>2019</Year>
            </PubDate>
          </JournalIssue>
        </Journal>
        <ArticleTitle>Dapagliflozin in Patients with Heart Failure.</ArticleTitle>
        <Abstract>
          <AbstractText Label="BACKGROUND">SGLT2 inhibitors reduce risk.</AbstractText>
          <AbstractText Label="CONCLUSIONS">Lower worsening heart failure.</AbstractText>
        </Abstract>
      </Article>
    </MedlineCitation>
    <PubmedData>
      <ReferenceList>
        <Reference>
          <ArticleIdList>
            <ArticleId IdType="pubmed">12345678</ArticleId>
          </ArticleIdList>
        </Reference>
      </ReferenceList>
    </PubmedData>
  </PubmedArticle>
</PubmedArticleSet>
''';
          return http.Response.bytes(utf8.encode(efetchXml), 200);
        }

        return http.Response('Not Found', 404);
      });

      final EbmService service = EbmService(httpClient: mockClient);
      final List<Article> articles = await service.searchPubMed('dapagliflozin heart failure');

      expect(articles, hasLength(1));
      expect(articles.first.pmid, '31535829');
      expect(articles.first.title, 'Dapagliflozin in Patients with Heart Failure.');
      expect(articles.first.year, '2019');
      expect(articles.first.abstractText, contains('BACKGROUND: SGLT2 inhibitors reduce risk.'));
      expect(articles.first.abstractText, contains('CONCLUSIONS: Lower worsening heart failure.'));
    });

    test('returns empty list when esearch returns no PMIDs', () async {
      final MockClient mockClient = MockClient((http.Request request) async {
        return http.Response('<eSearchResult><IdList></IdList></eSearchResult>', 200);
      });

      final EbmService service = EbmService(httpClient: mockClient);
      final List<Article> articles = await service.searchPubMed('nonexistent query');

      expect(articles, isEmpty);
    });
  });

  group('EbmService.synthesizeEvidence & safeguards', () {
    test('returns strict refusal message when article list is empty', () async {
      final EbmService service = EbmService();
      final String result = await service.synthesizeEvidence(
        'Does SGLT2 reduce heart failure?',
        const <Article>[],
        '',
      );

      expect(
        result,
        '⚠️ 證據不足：PubMed 未檢索到足夠的高質量文獻，依據臨床安全規範拒絕推論。',
      );
    });

    test('formats valid recommendations with strict [PMID: xxxxxx] citations', () {
      const String rawJson = '''
{
  "sufficientEvidence": true,
  "recommendations": [
    "SGLT2 抑制劑可降低第2型糖尿病合併心衰竭患者住院風險 [PMID: 31535829]。"
  ]
}
''';
      final String result = EbmService.validateAndFormatSynthesis(
        rawJson,
        <String>{'31535829'},
      );

      expect(
        result,
        '• SGLT2 抑制劑可降低第2型糖尿病合併心衰竭患者住院風險 [PMID: 31535829]',
      );
    });

    test('refuses when fabricated PMID or missing trailing citation is detected', () {
      const String fabricatedJson = '''
{
  "sufficientEvidence": true,
  "recommendations": [
    "建議使用該藥物治療 [PMID: 99999999]"
  ]
}
''';
      expect(
        EbmService.validateAndFormatSynthesis(fabricatedJson, <String>{'31535829'}),
        EbmService.insufficientEvidenceRefusal,
      );

      const String uncitedJson = '''
{
  "sufficientEvidence": true,
  "recommendations": [
    "這是一條沒有附帶引用標籤的結論"
  ]
}
''';
      expect(
        EbmService.validateAndFormatSynthesis(uncitedJson, <String>{'31535829'}),
        EbmService.insufficientEvidenceRefusal,
      );
    });
  });

  group('Model defaults and error details', () {
    test('uses gemini-3.5-flash-lite as default model', () {
      expect(EbmService.defaultModelName, 'gemini-3.5-flash-lite');
      expect(EbmService().modelName, 'gemini-3.5-flash-lite');
    });

    test('EbmServiceException.detailedMessage exposes underlying Gemini error', () {
      final EbmServiceException exception = EbmServiceException(
        'Gemini PICO extraction request failed.',
        GenerativeAIException('models/gemini-2.5-flash is not found (404)'),
      );

      expect(
        exception.detailedMessage,
        'Gemini PICO extraction request failed.\nmodels/gemini-2.5-flash is not found (404)',
      );
    });
  });

  group('Gemini 3.5 thoughtSignature & flexible PMID tag validation', () {
    test('accepts [PMID:123] without space and multiple PMIDs in one tag', () {
      const String rawJson = '''
{
  "sufficientEvidence": true,
  "recommendations": [
    "SGLT2 抑制劑可顯著降低 CKD 惡化與心血管死亡風險 [PMID:32970396]。",
    "大型隨機對照試驗證實其在糖尿病與非糖尿病 CKD 均具腎臟保護效果 [PMID: 32970396, 36331190, PMID: 30990260]"
  ]
}
''';
      final SynthesisResult result = EbmService.validateSynthesisDetailed(
        rawJson,
        <String>{'32970396', '36331190', '30990260'},
      );

      expect(result.isRefusal, isFalse);
      expect(result.refusalReason, isNull);
      expect(
        result.text,
        contains('[PMID: 32970396]'),
      );
      expect(
        result.text,
        contains('[PMID: 32970396] [PMID: 36331190] [PMID: 30990260]'),
      );
    });

    test('still refuses when a multi-PMID tag includes an unretrieved PMID', () {
      const String rawJson = '''
{
  "sufficientEvidence": true,
  "recommendations": [
    "SGLT2 抑制劑可降低 CKD 風險 [PMID: 32970396, 99999999]"
  ]
}
''';
      final SynthesisResult result = EbmService.validateSynthesisDetailed(
        rawJson,
        <String>{'32970396', '36331190', '30990260'},
      );

      expect(result.isRefusal, isTrue);
      expect(result.text, EbmService.insufficientEvidenceRefusal);
      expect(result.refusalReason, contains('99999999'));
    });

    test('exposes Gemini refusalReason when sufficientEvidence is false', () {
      const String rawJson = '''
{
  "sufficientEvidence": false,
  "refusalReason": "檢索到的文獻僅涵蓋動物實驗，缺乏人體臨床結果。",
  "recommendations": []
}
''';
      final SynthesisResult result = EbmService.validateSynthesisDetailed(
        rawJson,
        <String>{'32970396'},
      );

      expect(result.isRefusal, isTrue);
      expect(result.text, EbmService.insufficientEvidenceRefusal);
      expect(result.refusalReason, contains('缺乏人體臨床結果'));
    });

    test('synthesizeEvidenceDetailed strips thought and thoughtSignature parts cleanly', () async {
      final MockClient mockClient = MockClient((http.Request request) async {
        final String body = jsonEncode(<String, Object?>{
          'candidates': <Object?>[
            <String, Object?>{
              'content': <String, Object?>{
                'role': 'model',
                'parts': <Object?>[
                  <String, Object?>{
                    'thought': true,
                    'text': 'Internal thinking that would otherwise break JSON parsing.',
                  },
                  <String, Object?>{
                    'thoughtSignature': 'CiYCoa9...',
                  },
                  <String, Object?>{
                    'text': jsonEncode(<String, Object?>{
                      'sufficientEvidence': true,
                      'recommendations': <String>[
                        'DAPA-CKD 與 EMPA-KIDNEY 顯示 SGLT2 抑制劑可降低 CKD 腎功能惡化風險 [PMID: 32970396, 36331190]',
                      ],
                    }),
                    'thoughtSignature': 'EqsBCqYB...',
                  },
                ],
              },
              'finishReason': 'STOP',
            },
          ],
        });
        return http.Response.bytes(
          utf8.encode(body),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      final EbmService service = EbmService(httpClient: mockClient);
      final SynthesisResult result = await service.synthesizeEvidenceDetailed(
        'SGLT2 inhibitors in elderly T2DM + CKD',
        const <Article>[
          Article(
            pmid: '32970396',
            title: 'Dapagliflozin in Patients with Chronic Kidney Disease',
            abstractText: 'Dapagliflozin lowered kidney failure risk.',
            year: '2020',
          ),
          Article(
            pmid: '36331190',
            title: 'Empagliflozin in Patients with Chronic Kidney Disease',
            abstractText: 'Empagliflozin reduced progression of kidney disease.',
            year: '2023',
          ),
        ],
        'fake-api-key',
      );

      expect(result.isRefusal, isFalse);
      expect(result.text, contains('[PMID: 32970396] [PMID: 36331190]'));
    });
  });
}

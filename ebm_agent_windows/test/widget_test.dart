import 'package:ebm_agent_windows/main.dart';
import 'package:ebm_agent_windows/models/ebm_models.dart';
import 'package:ebm_agent_windows/services/ebm_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_generative_ai/google_generative_ai.dart';
import 'package:material_ui/material_ui.dart';

class _FailingEbmService extends EbmService {
  @override
  Future<PICOData> extractPICO(String clinicalQuestion, String apiKey) async {
    throw EbmServiceException(
      'Gemini PICO extraction request failed.',
      GenerativeAIException('404: models/bad-model is not available'),
    );
  }
}

class _RefusalEbmService extends EbmService {
  @override
  Future<PICOData> extractPICO(String clinicalQuestion, String apiKey) async {
    return const PICOData(
      population: 'Elderly T2DM + CKD',
      intervention: 'SGLT2 inhibitors',
      comparison: 'Placebo',
      outcome: 'Renal progression',
      pubmedQuery: 'SGLT2 AND CKD',
    );
  }

  @override
  Future<List<Article>> searchPubMed(String query, {int maxResults = 5}) async {
    return const <Article>[];
  }

  @override
  Future<SynthesisResult> synthesizeEvidenceDetailed(
    String clinicalQuestion,
    List<Article> articles,
    String apiKey, {
    PICOData? picoData,
  }) async {
    return const SynthesisResult(
      text: EbmService.insufficientEvidenceRefusal,
      isRefusal: true,
      refusalReason: 'PubMed 未檢索到任何具標題或摘要的可用文獻（檢索筆數：0）。',
    );
  }
}

void main() {
  testWidgets('EbmAgentApp renders Windows desktop two-column UI and model options', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const EbmAgentApp());

    expect(find.text('🏥 實證醫學 (EBM) 智慧文獻 Agent (Windows)'), findsOneWidget);
    expect(find.text('Gemini API Key'), findsOneWidget);
    expect(find.text('gemini-3.5-flash-lite'), findsOneWidget);
    expect(find.text('臨床問題輸入'), findsOneWidget);
    expect(find.text('PICO 結構化解析'), findsOneWidget);
    expect(find.text('PubMed 檢索文獻列表'), findsOneWidget);
    expect(find.text('Gemini 臨床證據綜合建議與 PMID 引用'), findsOneWidget);

    await tester.tap(find.text('gemini-3.5-flash-lite'));
    await tester.pumpAndSettle();

    expect(find.text('gemini-flash-latest'), findsOneWidget);
  });

  testWidgets('Error banner displays underlying Gemini error message', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(EbmAgentApp(ebmService: _FailingEbmService()));

    await tester.enterText(
      find.byType(TextField).at(0),
      'test-api-key',
    );
    await tester.enterText(
      find.byType(TextField).at(1),
      'Does SGLT2 reduce heart failure?',
    );
    await tester.tap(find.text('啟動 PICO 解析與實證檢索'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('404: models/bad-model is not available'),
      findsOneWidget,
    );
  });

  testWidgets('Refusal panel displays refusal reason underneath refusal message', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(EbmAgentApp(ebmService: _RefusalEbmService()));

    await tester.enterText(find.byType(TextField).at(0), 'test-api-key');
    await tester.enterText(
      find.byType(TextField).at(1),
      'SGLT2 inhibitors in elderly T2DM + CKD',
    );
    await tester.tap(find.text('啟動 PICO 解析與實證檢索'));
    await tester.pumpAndSettle();

    expect(
      find.text(EbmService.insufficientEvidenceRefusal),
      findsOneWidget,
    );
    expect(
      find.textContaining('拒絕原因：PubMed 未檢索到任何具標題或摘要的可用文獻'),
      findsOneWidget,
    );
  });
}

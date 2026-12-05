import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'models/ebm_models.dart';
import 'services/ebm_service.dart';

const String _appTitle = '🏥 實證醫學 (EBM) 智慧文獻 Agent (Windows)';

void main() {
  runApp(const EbmAgentApp());
}

class EbmAgentApp extends StatelessWidget {
  const EbmAgentApp({super.key, this.ebmService});

  final EbmService? ebmService;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF0F6CBD),
      brightness: Brightness.light,
    );

    return MaterialApp(
      title: _appTitle,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: colorScheme,
        scaffoldBackgroundColor: const Color(0xFFF3F6FA),
        cardTheme: CardThemeData(
          elevation: 0,
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: Color(0xFFDCE4EE)),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: const Color(0xFFF9FBFD),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(color: colorScheme.primary, width: 1.6),
          ),
        ),
      ),
      home: EbmWorkspacePage(ebmService: ebmService),
    );
  }
}

class EbmWorkspacePage extends StatefulWidget {
  const EbmWorkspacePage({super.key, this.ebmService});

  final EbmService? ebmService;

  @override
  State<EbmWorkspacePage> createState() => _EbmWorkspacePageState();
}

class _EbmWorkspacePageState extends State<EbmWorkspacePage> {
  static const List<int> _maxResultOptions = <int>[3, 5, 10, 15];
  static const List<String> _modelOptions = <String>[
    'gemini-3.5-flash-lite',
    'gemini-flash-latest',
  ];
  static const List<String> _sampleQuestions = <String>[
    '第2型糖尿病合併心衰竭患者使用 SGLT2 抑制劑能否降低住院與死亡風險？',
    '急性缺血性中風發作 4.5 小時內接受靜脈血栓溶解劑的療效與出血風險為何？',
  ];

  final TextEditingController _apiKeyController = TextEditingController();
  final TextEditingController _questionController = TextEditingController();

  bool _obscureApiKey = true;
  bool _isLoading = false;
  int _maxResults = 5;
  String _selectedModel = EbmService.defaultModelName;
  String _statusMessage = '';
  String? _errorMessage;

  PICOData? _picoData;
  List<Article> _articles = const <Article>[];
  String? _synthesisResult;
  String? _refusalReason;

  EbmService? _ownedService;

  @override
  void dispose() {
    _apiKeyController.dispose();
    _questionController.dispose();
    _ownedService?.dispose();
    super.dispose();
  }

  EbmService _getService() {
    final EbmService? injected = widget.ebmService;
    if (injected != null) {
      return injected;
    }
    if (_ownedService != null && _ownedService!.modelName == _selectedModel) {
      return _ownedService!;
    }
    _ownedService?.dispose();
    _ownedService = EbmService(modelName: _selectedModel);
    return _ownedService!;
  }

  Future<void> _runEbmPipeline() async {
    final String question = _questionController.text.trim();
    if (question.isEmpty) {
      setState(() {
        _errorMessage = '請輸入臨床問題後再啟動分析。';
      });
      return;
    }

    final String apiKey = _apiKeyController.text.trim();
    if (apiKey.isEmpty && !EbmService.hasEnvironmentApiKey) {
      setState(() {
        _errorMessage = '請輸入 Gemini API Key，或設定 GEMINI_API_KEY 環境變數。';
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _statusMessage = '步驟 1/3：使用 Gemini 解析 PICO 與 PubMed 檢索式...';
      _picoData = null;
      _articles = const <Article>[];
      _synthesisResult = null;
      _refusalReason = null;
    });

    final EbmService service = _getService();

    try {
      final PICOData pico = await service.extractPICO(question, apiKey);
      if (!mounted) {
        return;
      }
      setState(() {
        _picoData = pico;
        _statusMessage = '步驟 2/3：檢索 PubMed 文獻（上限 $_maxResults 篇）...';
      });

      final List<Article> articles = await service.searchPubMed(
        pico.pubmedQuery,
        maxResults: _maxResults,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _articles = articles;
        _statusMessage = '步驟 3/3：比對文獻證據並產生附帶 PMID 引用之臨床建議...';
      });

      final SynthesisResult synthesis = await service.synthesizeEvidenceDetailed(
        question,
        articles,
        apiKey,
        picoData: pico,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _synthesisResult = synthesis.text;
        _refusalReason = synthesis.refusalReason;
        _statusMessage = synthesis.isRefusal
            ? '已完成安全檢查（共檢索 ${articles.length} 篇文獻，觸發拒絕推論）。'
            : '分析完成（共檢索 ${articles.length} 篇文獻）。';
        _isLoading = false;
      });
    } on EbmServiceException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _errorMessage = error.detailedMessage;
        _statusMessage = '';
        _isLoading = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _errorMessage = '執行過程發生未預期錯誤：$error';
        _statusMessage = '';
        _isLoading = false;
      });
    }
  }

  void _resetWorkspace() {
    setState(() {
      _questionController.clear();
      _picoData = null;
      _articles = const <Article>[];
      _synthesisResult = null;
      _refusalReason = null;
      _errorMessage = null;
      _statusMessage = '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final bool hasEnvKey = EbmService.hasEnvironmentApiKey;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          _appTitle,
          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18),
        ),
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Container(height: 1, color: const Color(0xFFDCE4EE)),
        ),
        actions: <Widget>[
          if (_statusMessage.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (_isLoading) ...<Widget>[
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Text(
                      _statusMessage,
                      style: TextStyle(
                        fontSize: 13,
                        color: Theme.of(context).colorScheme.primary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: <Widget>[
            _TopConfigBar(
              apiKeyController: _apiKeyController,
              obscureApiKey: _obscureApiKey,
              hasEnvKey: hasEnvKey,
              maxResults: _maxResults,
              maxResultOptions: _maxResultOptions,
              selectedModel: _selectedModel,
              modelOptions: _modelOptions,
              isLoading: _isLoading,
              onToggleObscure: () {
                setState(() {
                  _obscureApiKey = !_obscureApiKey;
                });
              },
              onMaxResultsChanged: (int? value) {
                if (value != null) {
                  setState(() {
                    _maxResults = value;
                  });
                }
              },
              onModelChanged: (String? value) {
                if (value != null) {
                  setState(() {
                    _selectedModel = value;
                  });
                }
              },
            ),
            if (_errorMessage != null) ...<Widget>[
              const SizedBox(height: 12),
              _ErrorBanner(
                message: _errorMessage!,
                onDismiss: () {
                  setState(() {
                    _errorMessage = null;
                  });
                },
              ),
            ],
            const SizedBox(height: 12),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Expanded(
                    flex: 5,
                    child: _LeftClinicalPanel(
                      questionController: _questionController,
                      sampleQuestions: _sampleQuestions,
                      isLoading: _isLoading,
                      picoData: _picoData,
                      onStartAnalysis: _runEbmPipeline,
                      onReset: _resetWorkspace,
                      onSelectSample: (String sample) {
                        setState(() {
                          _questionController.text = sample;
                        });
                      },
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    flex: 7,
                    child: _RightEvidencePanel(
                      articles: _articles,
                      synthesisResult: _synthesisResult,
                      refusalReason: _refusalReason,
                      isLoading: _isLoading,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TopConfigBar extends StatelessWidget {
  const _TopConfigBar({
    required this.apiKeyController,
    required this.obscureApiKey,
    required this.hasEnvKey,
    required this.maxResults,
    required this.maxResultOptions,
    required this.selectedModel,
    required this.modelOptions,
    required this.isLoading,
    required this.onToggleObscure,
    required this.onMaxResultsChanged,
    required this.onModelChanged,
  });

  final TextEditingController apiKeyController;
  final bool obscureApiKey;
  final bool hasEnvKey;
  final int maxResults;
  final List<int> maxResultOptions;
  final String selectedModel;
  final List<String> modelOptions;
  final bool isLoading;
  final VoidCallback onToggleObscure;
  final ValueChanged<int?> onMaxResultsChanged;
  final ValueChanged<String?> onModelChanged;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: <Widget>[
            Expanded(
              flex: 5,
              child: TextField(
                controller: apiKeyController,
                obscureText: obscureApiKey,
                enabled: !isLoading,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: 'Gemini API Key',
                  hintText: hasEnvKey
                      ? '已偵測 GEMINI_API_KEY 環境變數（可留空或在此覆寫）'
                      : '請輸入 Gemini API Key（或設定 GEMINI_API_KEY）',
                  prefixIcon: const Icon(Icons.key_outlined, size: 20),
                  suffixIcon: IconButton(
                    tooltip: obscureApiKey ? '顯示金鑰' : '隱藏金鑰',
                    onPressed: onToggleObscure,
                    icon: Icon(
                      obscureApiKey
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      size: 20,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 2,
              child: DropdownButtonFormField<int>(
                initialValue: maxResults,
                isExpanded: true,
                isDense: true,
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: 'PubMed 檢索上限',
                  prefixIcon: Icon(Icons.format_list_numbered, size: 18),
                ),
                items: maxResultOptions
                    .map(
                      (int count) => DropdownMenuItem<int>(
                        value: count,
                        child: Text(
                          '最多 $count 篇',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    )
                    .toList(growable: false),
                onChanged: isLoading ? null : onMaxResultsChanged,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 3,
              child: DropdownButtonFormField<String>(
                initialValue: selectedModel,
                isExpanded: true,
                isDense: true,
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: 'Gemini 模型',
                  prefixIcon: Icon(Icons.auto_awesome_outlined, size: 18),
                ),
                items: modelOptions
                    .map(
                      (String model) => DropdownMenuItem<String>(
                        value: model,
                        child: Text(model, overflow: TextOverflow.ellipsis),
                      ),
                    )
                    .toList(growable: false),
                onChanged: isLoading ? null : onModelChanged,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({
    required this.message,
    required this.onDismiss,
  });

  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF3F2),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFFECDCA)),
      ),
      child: Row(
        children: <Widget>[
          const Icon(Icons.error_outline, color: Color(0xFFB42318), size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 110),
              child: SingleChildScrollView(
                child: SelectableText(
                  message,
                  style: const TextStyle(
                    color: Color(0xFFB42318),
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: onDismiss,
            icon: const Icon(Icons.close, size: 18, color: Color(0xFFB42318)),
          ),
        ],
      ),
    );
  }
}

class _LeftClinicalPanel extends StatelessWidget {
  const _LeftClinicalPanel({
    required this.questionController,
    required this.sampleQuestions,
    required this.isLoading,
    required this.picoData,
    required this.onStartAnalysis,
    required this.onReset,
    required this.onSelectSample,
  });

  final TextEditingController questionController;
  final List<String> sampleQuestions;
  final bool isLoading;
  final PICOData? picoData;
  final VoidCallback onStartAnalysis;
  final VoidCallback onReset;
  final ValueChanged<String> onSelectSample;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.medical_information_outlined,
                      size: 20,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      '臨床問題輸入',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: questionController,
                  enabled: !isLoading,
                  minLines: 4,
                  maxLines: 6,
                  decoration: const InputDecoration(
                    hintText: '請輸入臨床疑問（例如：第2型糖尿病合併心衰竭患者使用 SGLT2 抑制劑能否降低住院風險？）',
                    alignLabelWithHint: true,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: sampleQuestions
                      .map(
                        (String sample) => ActionChip(
                          avatar: const Icon(Icons.lightbulb_outline, size: 16),
                          label: Text(
                            sample,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onPressed: isLoading ? null : () => onSelectSample(sample),
                        ),
                      )
                      .toList(growable: false),
                ),
                const SizedBox(height: 14),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: isLoading ? null : onStartAnalysis,
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        icon: isLoading
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.biotech_outlined),
                        label: Text(
                          isLoading ? '分析中...' : '啟動 PICO 解析與實證檢索',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    OutlinedButton.icon(
                      onPressed: isLoading ? null : onReset,
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 14,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      icon: const Icon(Icons.refresh, size: 18),
                      label: const Text('清除'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: _PicoCard(picoData: picoData),
        ),
      ],
    );
  }
}

class _PicoCard extends StatelessWidget {
  const _PicoCard({required this.picoData});

  final PICOData? picoData;

  @override
  Widget build(BuildContext context) {
    final PICOData? data = picoData;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.schema_outlined,
                  size: 20,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 8),
                const Text(
                  'PICO 結構化解析',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ],
            ),
            const Divider(height: 20),
            if (data == null)
              const Expanded(
                child: Center(
                  child: Text(
                    '尚未解析 PICO，請於上方輸入臨床問題並啟動分析。',
                    style: TextStyle(color: Color(0xFF64748B)),
                    textAlign: TextAlign.center,
                  ),
                ),
              )
            else
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      _PicoRow(
                        badge: 'P',
                        label: '族群 / 病症 (Population)',
                        value: data.population,
                        color: const Color(0xFF0F6CBD),
                      ),
                      _PicoRow(
                        badge: 'I',
                        label: '介入措施 (Intervention)',
                        value: data.intervention,
                        color: const Color(0xFF0E7490),
                      ),
                      _PicoRow(
                        badge: 'C',
                        label: '對照組 (Comparison)',
                        value: data.comparison.isEmpty ? '（未指定對照）' : data.comparison,
                        color: const Color(0xFF6D28D9),
                      ),
                      _PicoRow(
                        badge: 'O',
                        label: '臨床結局 (Outcome)',
                        value: data.outcome,
                        color: const Color(0xFF067647),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: const Color(0xFFE2E8F0)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: <Widget>[
                                const Text(
                                  'PubMed 檢索式',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFF475569),
                                  ),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  tooltip: '複製檢索式',
                                  onPressed: () {
                                    Clipboard.setData(
                                      ClipboardData(text: data.pubmedQuery),
                                    );
                                  },
                                  icon: const Icon(Icons.copy, size: 15),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            SelectableText(
                              data.pubmedQuery,
                              style: const TextStyle(
                                fontFamily: 'Consolas',
                                fontSize: 12.5,
                                color: Color(0xFF1E293B),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _PicoRow extends StatelessWidget {
  const _PicoRow({
    required this.badge,
    required this.label,
    required this.value,
    required this.color,
  });

  final String badge;
  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              badge,
              style: TextStyle(
                color: color,
                fontWeight: FontWeight.w800,
                fontSize: 13,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF64748B),
                  ),
                ),
                const SizedBox(height: 2),
                SelectableText(
                  value,
                  style: const TextStyle(
                    fontSize: 13.5,
                    color: Color(0xFF0F172A),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RightEvidencePanel extends StatelessWidget {
  const _RightEvidencePanel({
    required this.articles,
    required this.synthesisResult,
    required this.refusalReason,
    required this.isLoading,
  });

  final List<Article> articles;
  final String? synthesisResult;
  final String? refusalReason;
  final bool isLoading;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Expanded(
          flex: 6,
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Icon(
                        Icons.article_outlined,
                        size: 20,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      const Text(
                        'PubMed 檢索文獻列表',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFEFF6FF),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          '${articles.length} 篇',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const Divider(height: 20),
                  Expanded(
                    child: articles.isEmpty
                        ? Center(
                            child: Text(
                              isLoading ? '正在向 PubMed 檢索相關論文...' : '尚無檢索結果。',
                              style: const TextStyle(color: Color(0xFF64748B)),
                            ),
                          )
                        : ListView.separated(
                            itemCount: articles.length,
                            separatorBuilder: (_, _) => const SizedBox(height: 8),
                            itemBuilder: (BuildContext context, int index) {
                              return _ArticleExpansionCard(article: articles[index]);
                            },
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          flex: 4,
          child: _SynthesisHighlightPanel(
            synthesisResult: synthesisResult,
            refusalReason: refusalReason,
            isLoading: isLoading,
          ),
        ),
      ],
    );
  }
}

class _ArticleExpansionCard extends StatelessWidget {
  const _ArticleExpansionCard({required this.article});

  final Article article;

  @override
  Widget build(BuildContext context) {
    final String abstractContent = article.abstractText.trim().isEmpty
        ? '此篇文獻未提供摘要內容。'
        : article.abstractText.trim();

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFFF9FBFD),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          title: Text(
            article.title.isEmpty ? '（無標題）' : article.title,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: Color(0xFF0F172A),
            ),
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: <Widget>[
                _MetaBadge(
                  text: 'PMID: ${article.pmid}',
                  backgroundColor: const Color(0xFFE0F2FE),
                  foregroundColor: const Color(0xFF0369A1),
                ),
                if (article.year.isNotEmpty)
                  _MetaBadge(
                    text: article.year,
                    backgroundColor: const Color(0xFFF1F5F9),
                    foregroundColor: const Color(0xFF475569),
                  ),
              ],
            ),
          ),
          children: <Widget>[
            Align(
              alignment: Alignment.centerLeft,
              child: SelectableText(
                abstractContent,
                style: const TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: Color(0xFF334155),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MetaBadge extends StatelessWidget {
  const _MetaBadge({
    required this.text,
    required this.backgroundColor,
    required this.foregroundColor,
  });

  final String text;
  final Color backgroundColor;
  final Color foregroundColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: foregroundColor,
        ),
      ),
    );
  }
}

class _SynthesisHighlightPanel extends StatelessWidget {
  const _SynthesisHighlightPanel({
    required this.synthesisResult,
    required this.refusalReason,
    required this.isLoading,
  });

  final String? synthesisResult;
  final String? refusalReason;
  final bool isLoading;

  @override
  Widget build(BuildContext context) {
    final String? result = synthesisResult;
    final bool isRefusal = result != null && result.contains('⚠️ 證據不足');

    final Color bgColor = isRefusal
        ? const Color(0xFFFEF3F2)
        : result != null
            ? const Color(0xFFECFDF3)
            : const Color(0xFFF8FAFC);
    final Color borderColor = isRefusal
        ? const Color(0xFFFDA29B)
        : result != null
            ? const Color(0xFFA6F4C5)
            : const Color(0xFFDCE4EE);
    final Color accentColor = isRefusal
        ? const Color(0xFFB42318)
        : result != null
            ? const Color(0xFF067647)
            : const Color(0xFF475569);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor, width: 1.4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                isRefusal
                    ? Icons.gpp_maybe_outlined
                    : Icons.verified_user_outlined,
                size: 20,
                color: accentColor,
              ),
              const SizedBox(width: 8),
              Text(
                isRefusal
                    ? '臨床安全防護：拒絕推論 (Refusal)'
                    : 'Gemini 臨床證據綜合建議與 PMID 引用',
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w700,
                  color: accentColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: result == null
                ? Center(
                    child: Text(
                      isLoading
                          ? '正在比對檢索文獻並驗證引用標籤...'
                          : '分析完成後，將於此處顯示附帶 [PMID: xxxxxx] 標籤的臨床建議。',
                      style: const TextStyle(color: Color(0xFF64748B)),
                      textAlign: TextAlign.center,
                    ),
                  )
                : SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        SelectableText.rich(
                          _buildCitationRichText(result, isRefusal),
                          style: TextStyle(
                            fontSize: 13.8,
                            height: 1.6,
                            color: isRefusal
                                ? const Color(0xFF912018)
                                : const Color(0xFF0F172A),
                            fontWeight:
                                isRefusal ? FontWeight.w600 : FontWeight.w400,
                          ),
                        ),
                        if (isRefusal &&
                            refusalReason != null &&
                            refusalReason!.trim().isNotEmpty) ...<Widget>[
                          const SizedBox(height: 10),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.75),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: const Color(0xFFFECDCA),
                              ),
                            ),
                            child: SelectableText(
                              '拒絕原因：$refusalReason',
                              style: const TextStyle(
                                fontSize: 12.8,
                                height: 1.5,
                                color: Color(0xFF7A271A),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  TextSpan _buildCitationRichText(String text, bool isRefusal) {
    if (isRefusal) {
      return TextSpan(text: text);
    }

    final RegExp pmidPattern = RegExp(r'\[PMID:\s*[0-9]+\]');
    final List<InlineSpan> spans = <InlineSpan>[];
    int lastEnd = 0;

    for (final RegExpMatch match in pmidPattern.allMatches(text)) {
      if (match.start > lastEnd) {
        spans.add(TextSpan(text: text.substring(lastEnd, match.start)));
      }
      spans.add(
        TextSpan(
          text: ' ${match.group(0)} ',
          style: const TextStyle(
            backgroundColor: Color(0xFFD1FAE5),
            color: Color(0xFF065F46),
            fontWeight: FontWeight.w700,
            fontFamily: 'Consolas',
          ),
        ),
      );
      lastEnd = match.end;
    }

    if (lastEnd < text.length) {
      spans.add(TextSpan(text: text.substring(lastEnd)));
    }

    return TextSpan(children: spans);
  }
}

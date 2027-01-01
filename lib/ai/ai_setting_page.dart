import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';
import 'package:record/record.dart';

import '../setting/setting_pane_style.dart';
import '../util/app_theme.dart';
import '../widget/ambient_background.dart';
import '../widget/app_loading.dart';
import '../widget/app_toast.dart';

import 'ai_client.dart';
import 'ai_bailian_asr.dart';
import 'ai_config.dart';
import 'ai_edge_tts.dart';
import 'ai_local_tts.dart';
import 'ai_voice.dart';
import 'ai_tinyasr_asr.dart';
import 'ai_whisper_asr.dart';

/// 模型配置页（非 TV）：选服务商模板回填接口地址/模型，
/// 填 API Key 即可用；Tavily/LangSearch Key 可选，联网找源可关。
/// 样式与设置子页一致：黑底氛围背景 + 深色面板卡片 + 图标徽标行。
/// 文案走中英双语小 helper，不进 arb（与 AI 主页同一套路）。
class AiSettingPage extends StatefulWidget {
  const AiSettingPage({super.key});

  @override
  State<AiSettingPage> createState() => _AiSettingPageState();
}

class _AiSettingPageState extends State<AiSettingPage> {
  late String _providerId;
  late bool _webSearchEnabled;

  /// 搜索引擎优先：langsearch / tavily，用户自选，默认 LangSearch。
  /// 只有填了 Key 的一家才能被选为优先（见 [_effectiveSearchPriority]）。
  late String _searchPriority;

  /// 每家供应商一份独立草稿（接口地址/Key/模型），切换只换草稿，
  /// 绝不把上一家的 Key 带到下一家；保存时各进各的槽。
  late final Map<String, AiConfig> _drafts;
  late final TextEditingController _baseUrlController;
  late final TextEditingController _apiKeyController;
  late final TextEditingController _modelController;
  late final TextEditingController _tavilyKeyController;
  late final TextEditingController _langsearchKeyController;
  late final TextEditingController _bailianApiKeyController;
  late final TextEditingController _bailianWorkspaceController;
  late String _bailianModel;
  late String _speechEngine;
  late String _whisperModel;
  bool _whisperInstalled = false;
  double? _whisperProgress;
  late String _tinyasrLanguage;
  bool _tinyasrInstalled = false;
  double? _tinyasrProgress;
  bool _obscureSpeechKey = true;
  bool _testingSpeech = false;
  String? _speechTestMessage;
  bool _speechTestOk = false;

  bool _obscureApiKey = true;
  bool _obscureTavilyKey = true;
  bool _obscureLangsearchKey = true;
  bool _testing = false;
  List<AiTtsVoice> _voices = const [];
  String _voiceId = AiVoice.selectedVoiceId;

  /// 播报引擎：system 系统音色 / edge Edge 神经音色，各自音色独立存。
  String _ttsEngine = AiVoice.ttsEngine;
  String _edgeVoiceId = AiVoice.edgeVoiceId;
  String _miliVoiceId = LocalTtsEngine.miliVoiceId;
  String _neuttsVoiceId = LocalTtsEngine.neuttsVoiceId;
  final _cloneNameController = TextEditingController();
  final _cloneTranscriptController = TextEditingController(text: '你好，我是V仔，今天想看点什么节目呢。');
  final _cloneRecorder = AudioRecorder();
  bool _cloneRecording = false;
  int _cloneSeconds = 0;
  Timer? _cloneTimer;
  StreamSubscription<Uint8List>? _cloneSub;
  final BytesBuilder _clonePcm = BytesBuilder();
  bool _cloning = false;
  String? _cloneMessage;
  final _previewVoice = AiVoice();
  bool _previewing = false;
  bool _saving = false;
  bool _customModel = false;
  List<String>? _fetchedModels;
  bool _fetchingModels = false;
  bool _fetchFailed = false;
  Timer? _fetchDebounce;

  /// 最近一次测试连接结果文案（null 未测；成功/失败靠 [_testOk] 分色）。
  String? _testMessage;
  bool _testOk = false;

  bool get _zh => Localizations.localeOf(context).languageCode == 'zh';
  String _t(String zh, String en) => _zh ? zh : en;

  bool get _hasTavilyKey => _tavilyKeyController.text.trim().isNotEmpty;
  bool get _hasLangsearchKey => _langsearchKeyController.text.trim().isNotEmpty;

  /// 实际生效的优先引擎：选中的那家填了 Key 就用它；没填则自动
  /// 落到填了 Key 的另一家（只填一家时它自然优先）；两家都没填
  /// 时保留用户上次的选择，等填了 Key 再生效。
  String get _effectiveSearchPriority {
    if (_searchPriority == 'tavily' && _hasTavilyKey) return 'tavily';
    if (_searchPriority == 'langsearch' && _hasLangsearchKey) return 'langsearch';
    if (_hasLangsearchKey) return 'langsearch';
    if (_hasTavilyKey) return 'tavily';
    return _searchPriority;
  }

  /// 下拉菜单最大高度：不超过屏幕一半，选项多时菜单内滚动，
  /// 不撑满全屏（服务商/模型/音色列表都长）。
  double get _dropdownMenuMaxHeight => MediaQuery.sizeOf(context).height / 2;

  @override
  void initState() {
    super.initState();
    _drafts = AiConfig.loadAllSync();
    final config = AiConfig.loadSync();
    _providerId = config.providerId;
    _webSearchEnabled = config.webSearchEnabled;
    _baseUrlController = TextEditingController(text: config.baseUrl);
    _apiKeyController = TextEditingController(text: config.apiKey);
    _modelController = TextEditingController(text: config.model);
    _customModel = !AiConfig.templateById(config.providerId).models.contains(config.model);
    _tavilyKeyController = TextEditingController(text: config.tavilyKey);
    _langsearchKeyController = TextEditingController(text: config.langsearchKey);
    _searchPriority = config.searchPriority;
    _bailianApiKeyController = TextEditingController(text: config.bailianApiKey);
    _bailianWorkspaceController = TextEditingController(text: config.bailianWorkspaceId);
    _bailianModel = config.bailianModel;
    _speechEngine = config.speechEngine;
    _whisperModel = config.whisperModel;
    _tinyasrLanguage = AiTinyAsr.normalizeLanguage(config.tinyasrLanguage);
    unawaited(_refreshWhisperState());
    unawaited(_refreshTinyAsrState());
    unawaited(LocalTtsStore.instance.init());
    _scheduleFetchModels(immediate: true);
    unawaited(
      AiVoice.listVoices().then((voices) {
        if (mounted) setState(() => _voices = voices);
      }),
    );
  }

  @override
  void dispose() {
    _baseUrlController.dispose();
    _apiKeyController.dispose();
    _modelController.dispose();
    _tavilyKeyController.dispose();
    _langsearchKeyController.dispose();
    _bailianApiKeyController.dispose();
    _bailianWorkspaceController.dispose();
    _cloneNameController.dispose();
    _cloneTranscriptController.dispose();
    _cloneTimer?.cancel();
    unawaited(_cloneSub?.cancel());
    unawaited(_cloneRecorder.dispose());
    _fetchDebounce?.cancel();
    _previewVoice.dispose();
    super.dispose();
  }

  /// 当前表单值拼成的配置（测试连接用未保存的值，保存也用它）。
  AiConfig get _formConfig => AiConfig(
    providerId: _providerId,
    baseUrl: _baseUrlController.text.trim(),
    apiKey: _apiKeyController.text.trim(),
    model: _modelController.text.trim(),
    tavilyKey: _tavilyKeyController.text.trim(),
    langsearchKey: _langsearchKeyController.text.trim(),
    searchPriority: _effectiveSearchPriority,
    bailianApiKey: _bailianApiKeyController.text.trim(),
    bailianWorkspaceId: _bailianWorkspaceController.text.trim(),
    bailianModel: _bailianModel,
    speechEngine: _speechEngine,
    whisperModel: _whisperModel,
    tinyasrLanguage: _tinyasrLanguage,
    webSearchEnabled: _webSearchEnabled,
    floatingEnabled: AiConfig.loadSync().floatingEnabled,
    wakeEnabled: AiConfig.loadSync().wakeEnabled,
    floatingSize: AiConfig.loadSync().floatingSize,
  );

  String _templateLabel(AiProviderTemplate template) => switch (template.id) {
    'custom' => _t('自定义供应商', 'Custom Provider'),
    'glm' => _t('智谱 GLM 国内', 'Zhipu GLM (China)'),
    'glm-intl' => _t('智谱 GLM 国际', 'Zhipu GLM (International)'),
    'minimax' => _t('MiniMax 国内', 'MiniMax (China)'),
    'minimax-intl' => _t('MiniMax 国际', 'MiniMax (International)'),
    'kimi' => _t('Kimi 国内', 'Kimi (China)'),
    'kimi-intl' => _t('Kimi 国际', 'Kimi (International)'),
    'qwen' => _t('通义千问 国内', 'Qwen (China)'),
    'qwen-intl' => _t('通义千问 国际', 'Qwen (International)'),
    _ => template.name,
  };

  /// 当前表单值存回本供应商草稿（切换/保存前调用）。
  void _stashCurrent() {
    _drafts[_providerId] = _formConfig;
  }

  /// 把某家供应商的草稿回填到表单，只用它自己的数据。
  void _applyDraft(String providerId) {
    final draft = _drafts[providerId] ?? AiConfig.loadProviderSync(providerId);
    _baseUrlController.text = draft.baseUrl;
    _apiKeyController.text = draft.apiKey;
    _modelController.text = draft.model;
    _customModel = !AiConfig.templateById(providerId).models.contains(draft.model);
  }

  /// 切供应商：先把当前表单存回本家草稿，再回填目标家自己的草稿
  /// （没填过就是模板默认地址/模型 + 空 Key），数据互不复用。
  void _selectTemplate(AiProviderTemplate template) {
    if (template.id == _providerId) return;
    _stashCurrent();
    setState(() {
      _providerId = template.id;
      _applyDraft(template.id);
      _testMessage = null;
      _fetchedModels = null;
      _fetchFailed = false;
      _fetchingModels = false;
    });
    _scheduleFetchModels(immediate: true);
  }

  /// Key/地址填好后自动拉模型列表，防抖 800ms；失败回落预置列表。
  void _scheduleFetchModels({bool immediate = false}) {
    _fetchDebounce?.cancel();
    if (immediate) {
      unawaited(_fetchModels());
    } else {
      _fetchDebounce = Timer(const Duration(milliseconds: 800), () => unawaited(_fetchModels()));
    }
  }

  Future<void> _fetchModels() async {
    final baseUrl = _baseUrlController.text.trim();
    final apiKey = _apiKeyController.text.trim();
    if (!baseUrl.startsWith('http') || apiKey.isEmpty) {
      if (mounted) {
        setState(() {
          _fetchedModels = null;
          _fetchFailed = false;
          _fetchingModels = false;
        });
      }
      return;
    }
    setState(() => _fetchingModels = true);
    final models = await AiConfig.fetchModels(baseUrl: baseUrl, apiKey: apiKey);
    if (!mounted) return;
    // 拉取期间配置又变了，丢弃旧结果等新一轮。
    if (_baseUrlController.text.trim() != baseUrl || _apiKeyController.text.trim() != apiKey) return;
    setState(() {
      _fetchingModels = false;
      _fetchFailed = models == null;
      _fetchedModels = models == null ? null : _filterModels(models);
    });
  }

  /// OpenRouter 下拉只留免费模型，其余模型走
  /// 「自定义模型」手填；其他服务商全量，预置常用排前。
  List<String> _filterModels(List<String> models) {
    var list = models;
    if (_providerId == 'openrouter') {
      final free = list.where((m) => m.endsWith(':free') || m == 'openrouter/free').toList();
      if (free.isNotEmpty) list = free;
    }
    final preset = AiConfig.templateById(_providerId).models;
    list.sort((a, b) {
      final ia = preset.indexOf(a), ib = preset.indexOf(b);
      if (ia >= 0 || ib >= 0) return (ia < 0 ? 999 : ia).compareTo(ib < 0 ? 999 : ib);
      return a.compareTo(b);
    });
    // 拉取列表可能含重复/空白 id，先去重保序再进下拉。
    return <String>{...list.map((m) => m.trim()).where((m) => m.isNotEmpty)}.toList();
  }

  Future<void> _testConnection() async {
    if (_testing) return;
    final config = _formConfig;
    if (!config.isReady) {
      AppToast.show(_t('先把接口地址、API Key 和模型填全', 'Fill in the base URL, API key and model first'));
      return;
    }
    setState(() {
      _testing = true;
      _testMessage = null;
    });
    final client = AiClient(config);
    try {
      final ok = await client.testConnection();
      if (!mounted) return;
      setState(() {
        _testOk = ok;
        _testMessage = ok
            ? _t('连接成功，可以用了', 'Connected — ready to go')
            : (client.lastError ?? _t('连接失败，检查配置后重试', 'Connection failed, check the settings and retry'));
      });
    } finally {
      client.close();
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    final config = _formConfig;
    if (config.baseUrl.isNotEmpty && !config.baseUrl.startsWith('http')) {
      AppToast.show(_t('接口地址要以 http 开头', 'The base URL must start with http'));
      return;
    }
    setState(() => _saving = true);
    try {
      _stashCurrent();
      await AiConfig.saveAll(
        activeProviderId: _providerId,
        providers: _drafts.values,
        tavilyKey: _tavilyKeyController.text.trim(),
        langsearchKey: _langsearchKeyController.text.trim(),
        searchPriority: _effectiveSearchPriority,
        speechConfig: config,
        webSearchEnabled: _webSearchEnabled,
        floatingEnabled: AiConfig.loadSync().floatingEnabled,
        wakeEnabled: AiConfig.loadSync().wakeEnabled,
        floatingSize: AiConfig.loadSync().floatingSize,
      );
      if (!mounted) return;
      AppToast.success(_t('模型配置已保存', 'Model settings saved'));
      Navigator.of(context).pop(true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 560;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(backgroundColor: Colors.black, title: Text(_t('模型配置', 'Model Settings')), centerTitle: false),
      body: AmbientBackground(
        child: Stack(
          children: [
            Positioned.fill(
              child: SingleChildScrollView(
                // 底部留白避开浮动保存栏，最后一块内容能完整滚出。
                padding: EdgeInsets.fromLTRB(compact ? 16 : 24, 14, compact ? 16 : 24, 128),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _panel(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              SettingPaneRow(
                                icon: Icons.auto_awesome_outlined,
                                title: _t('AI 服务商', 'AI Provider'),
                                subtitle: _t('每家供应商的接口地址、Key、模型独立保存，切换互不影响', 'Each provider keeps its own base URL, key and model'),
                              ),
                              const SettingPaneDivider(),
                              _providerDropdown(),
                              _field(
                                label: _t('接口地址', 'Base URL'),
                                controller: _baseUrlController,
                                hint: 'https://openrouter.ai/api/v1',
                                icon: Icons.link,
                                keyboardType: TextInputType.url,
                                onChanged: (_) => _scheduleFetchModels(),
                              ),
                              _field(
                                label: 'API Key',
                                controller: _apiKeyController,
                                hint: _t('填服务商给你的 Key，只存本机', 'Your provider key, stored on this device only'),
                                icon: Icons.key_outlined,
                                obscure: _obscureApiKey,
                                onToggleObscure: () => setState(() => _obscureApiKey = !_obscureApiKey),
                                onChanged: (_) => _scheduleFetchModels(),
                              ),
                              _modelField(),
                              _modelTestSection(),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        _panel(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // 整行可点切换，开关同设置页配色。
                              InkWell(
                                onTap: () => setState(() => _webSearchEnabled = !_webSearchEnabled),
                                child: SettingPaneRow(
                                  icon: Icons.travel_explore_outlined,
                                  title: _t('联网找源', 'Online Source Search'),
                                  subtitle: _t('本地源搜不到时，允许 AI 上网找候选订阅源', 'Let AI search the web for sources when local ones have no match'),
                                  trailing: Switch(
                                    value: _webSearchEnabled,
                                    onChanged: (value) => setState(() => _webSearchEnabled = value),
                                    activeTrackColor: AppTheme.bright,
                                    activeThumbColor: Colors.white,
                                    inactiveTrackColor: Colors.white24,
                                    inactiveThumbColor: Colors.white70,
                                    trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
                                  ),
                                ),
                              ),
                              const SettingPaneDivider(),
                              _searchPrioritySelector(),
                              _field(
                                label: _t('Tavily Key（可选）', 'Tavily Key (optional)'),
                                controller: _tavilyKeyController,
                                hint: _t('填入 Tavily Key', 'Enter your Tavily key'),
                                note: _t(
                                  '与 LangSearch 任填一个即可；填了 Key 才能选为优先',
                                  'Fill either one; a key is required to make it the preferred engine',
                                ),
                                icon: Icons.search,
                                obscure: _obscureTavilyKey,
                                onToggleObscure: () => setState(() => _obscureTavilyKey = !_obscureTavilyKey),
                                onChanged: (_) => setState(() {}),
                              ),
                              _field(
                                label: _t('LangSearch Key（可选）', 'LangSearch Key (optional)'),
                                controller: _langsearchKeyController,
                                hint: _t('填入 LangSearch Key', 'Enter your LangSearch key'),
                                note: _t('填了 Key 才能选为优先', 'A key is required to make it the preferred engine'),
                                icon: Icons.travel_explore_outlined,
                                obscure: _obscureLangsearchKey,
                                onToggleObscure: () => setState(() => _obscureLangsearchKey = !_obscureLangsearchKey),
                                onChanged: (_) => setState(() {}),
                              ),
                              const SizedBox(height: 10),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        _panel(child: _speechPanel()),
                        const SizedBox(height: 16),
                        _panel(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              SettingPaneRow(
                                icon: Icons.record_voice_over_outlined,
                                title: _t('播报音色', 'Voice'),
                                subtitle: switch (_ttsEngine) {
                                  'edge' => _t('Edge 神经音色，免费免 Key，失败自动回落系统音色', 'Edge neural voice, free, falls back to system voice'),
                                  'mili' => _t('本地中文音色，模型下载后离线播报', 'On-device Mandarin voice, offline after model download'),
                                  'neutts' => _t('本地多语言音色，可克隆自己的声音', 'On-device multilingual voice with cloning'),
                                  _ => _t('系统语音合成音色，选好可试听', 'System text-to-speech voice'),
                                },
                              ),
                              const SettingPaneDivider(),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(12, 14, 12, 4),
                                child: Wrap(
                                  spacing: 10,
                                  runSpacing: 10,
                                  children: [
                                    _ttsChip('system', _t('系统音色', 'System')),
                                    _ttsChip('edge', 'Edge TTS'),
                                    _ttsChip('mili', _t('本地中文', 'Local ZH')),
                                    _ttsChip('neutts', 'NeuTTS'),
                                  ],
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(12, 14, 12, 16),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: switch (_ttsEngine) {
                                        'edge' => _edgeVoiceDropdown(),
                                        'mili' => _miliVoiceDropdown(),
                                        'neutts' => _neuttsVoiceDropdown(),
                                        _ => _voiceDropdown(),
                                      },
                                    ),
                                    const SizedBox(width: 12),
                                    OutlinedButton.icon(
                                      onPressed: _previewing ? null : () => unawaited(_preview()),
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: Colors.white70,
                                        minimumSize: const Size(0, 50),
                                        side: BorderSide(color: AppTheme.accent.withValues(alpha: 0.45)),
                                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
                                      ),
                                      icon: Icon(_previewing ? Icons.volume_up : Icons.play_arrow, size: 20),
                                      label: Text(_t('试听', 'Preview')),
                                    ),
                                  ],
                                ),
                              ),
                              if (_ttsEngine == 'mili' || _ttsEngine == 'neutts') _localTtsPanel(_ttsEngine),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            _floatingActionBar(compact),
          ],
        ),
      ),
    );
  }

  /// 底部浮动保存栏：只放保存，固定浮在页面最底部，
  /// 不随内容滚动；毛玻璃底衬托，内容从其下滚过。键盘弹起时随
  /// body 收缩贴在键盘上方。
  Widget _floatingActionBar(bool compact) {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(compact ? 16 : 24, 8, compact ? 16 : 24, 14),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF141C2E).withValues(alpha: 0.78),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
                      boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.45), blurRadius: 24, offset: const Offset(0, 10))],
                    ),
                    child: SizedBox(width: double.infinity, child: _saveButton()),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 语音识别配置：阿里百炼实时流式，识别模型下拉自选，
  /// 填 API Key 即可；业务空间 ID 可选（填了走专属域名）。
  Widget _speechPanel() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingPaneRow(
          icon: Icons.mic_outlined,
          title: _t('语音识别（可选）', 'Speech Recognition (optional)'),
          subtitle: switch (_speechEngine) {
            'tinyasr' => _t('本地 TinyASR 离线识别，免 Key 免额度；不配置就打字输入', 'Local TinyASR offline, no key or quota; type instead if not set up'),
            'whisper' => _t('本地 Whisper 离线识别，免 Key 免额度；不配置就打字输入', 'Local Whisper offline, no key or quota; type instead if not set up'),
            _ => _t('阿里百炼实时流式识别；不配置就打字输入', 'Alibaba Bailian realtime streaming; type instead if not set up'),
          },
        ),
        const SettingPaneDivider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 4),
          child: Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _speechChip('tinyasr', _t('本地 TinyASR', 'Local TinyASR')),
              _speechChip('whisper', _t('本地 Whisper', 'Local Whisper')),
              _speechChip('bailian', _t('阿里百炼', 'Bailian')),
            ],
          ),
        ),
        if (_speechEngine == 'tinyasr')
          _tinyAsrPanel()
        else if (_speechEngine == 'whisper')
          _whisperPanel()
        else ...[
          _speechModelDropdown(),
          _field(
            label: _t('阿里百炼 API Key', 'Bailian API Key'),
            controller: _bailianApiKeyController,
            hint: _t('填百炼控制台的 Key，只存本机', 'Your Bailian key, stored on this device only'),
            icon: Icons.key_outlined,
            obscure: _obscureSpeechKey,
            onToggleObscure: () => setState(() => _obscureSpeechKey = !_obscureSpeechKey),
          ),
          _field(
            label: _t('业务空间 ID（可选）', 'Workspace ID (optional)'),
            controller: _bailianWorkspaceController,
            hint: _t('不填走通用域名', 'Leave empty for the default endpoint'),
            icon: Icons.badge_outlined,
          ),
        ],
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 16),
          child: Row(
            children: [
              OutlinedButton.icon(
                onPressed: _testingSpeech ? null : () => unawaited(_testSpeech()),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white70,
                  minimumSize: const Size(0, 50),
                  side: BorderSide(color: AppTheme.accent.withValues(alpha: 0.45)),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
                ),
                icon: _testingSpeech
                    ? const AppLoadingIndicator(size: 18, strokeWidth: 2.2, color: Colors.white)
                    : const Icon(Icons.graphic_eq, size: 20),
                label: Text(_testingSpeech ? _t('测试中…', 'Testing…') : _t('测试语音识别', 'Test Speech')),
              ),
              if (_speechTestMessage != null) ...[
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    _speechTestMessage!,
                    style: TextStyle(fontSize: 13.5, height: 1.45, color: _speechTestOk ? Colors.white70 : Colors.orangeAccent),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _speechChip(String id, String label) {
    final selected = _speechEngine == id;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => setState(() {
          _speechEngine = id;
          _speechTestMessage = null;
        }),
        borderRadius: BorderRadius.circular(999),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: selected ? AppTheme.accent : Colors.white.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: selected ? AppTheme.accent : Colors.white.withValues(alpha: 0.14)),
          ),
          child: Text(
            label,
            style: TextStyle(fontSize: 14.5, fontWeight: selected ? FontWeight.w600 : FontWeight.w400, color: Colors.white),
          ),
        ),
      ),
    );
  }

  Future<void> _refreshWhisperState() async {
    final installed = await AiWhisperAsr.isInstalled(_whisperModel);
    if (mounted) setState(() => _whisperInstalled = installed);
  }

  Future<void> _downloadWhisper() async {
    if (_whisperProgress != null) return;
    setState(() {
      _whisperProgress = 0;
      _speechTestMessage = null;
    });
    try {
      await AiWhisperAsr.download(
        _whisperModel,
        onProgress: (progress) {
          if (mounted) setState(() => _whisperProgress = progress);
        },
      );
      if (!mounted) return;
      setState(() {
        _whisperInstalled = true;
        _speechTestOk = true;
        _speechTestMessage = _t('模型下载完成，保存后即可用', 'Model downloaded — save to use it');
      });
    } on AiWhisperException catch (e) {
      if (!mounted) return;
      setState(() {
        _speechTestOk = false;
        _speechTestMessage = e.message;
      });
    } finally {
      if (mounted) setState(() => _whisperProgress = null);
    }
  }

  Future<void> _refreshTinyAsrState() async {
    final installed = await AiTinyAsr.isInstalled(_tinyasrLanguage);
    if (mounted) setState(() => _tinyasrInstalled = installed);
  }

  Future<void> _downloadTinyAsr() async {
    if (_tinyasrProgress != null) return;
    setState(() {
      _tinyasrProgress = 0;
      _speechTestMessage = null;
    });
    try {
      await AiTinyAsr.download(
        _tinyasrLanguage,
        onProgress: (progress) {
          if (mounted) setState(() => _tinyasrProgress = progress);
        },
      );
      if (!mounted) return;
      setState(() {
        _tinyasrInstalled = true;
        _speechTestOk = true;
        _speechTestMessage = _t('模型下载完成，保存后即可用', 'Model downloaded — save to use it');
      });
    } on AiTinyAsrException catch (e) {
      if (!mounted) return;
      setState(() {
        _speechTestOk = false;
        _speechTestMessage = e.message;
      });
    } finally {
      if (mounted) setState(() => _tinyasrProgress = null);
    }
  }

  /// 本地 TinyASR：语言包下拉（默认跟设备语言）+ 下载状态。
  Widget _tinyAsrPanel() {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(13),
      borderSide: BorderSide(color: AppTheme.accent.withValues(alpha: 0.18)),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _t('识别语言', 'Recognition Language'),
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white54, letterSpacing: 0.6),
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            key: ValueKey('tinyasr-language-$_tinyasrLanguage'),
            initialValue: _tinyasrLanguage,
            isExpanded: true,
            dropdownColor: const Color(0xFF1C2029),
            menuMaxHeight: _dropdownMenuMaxHeight,
            iconEnabledColor: Colors.white54,
            style: const TextStyle(fontSize: 15, color: Colors.white),
            decoration: InputDecoration(
              prefixIcon: Icon(Icons.language_outlined, size: 20, color: AppTheme.accent),
              filled: true,
              fillColor: Colors.white.withValues(alpha: 0.04),
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
              border: border,
              enabledBorder: border,
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(13),
                borderSide: BorderSide(color: AppTheme.accent, width: 1.6),
              ),
            ),
            items: [
              for (final language in AiTinyAsr.languages)
                DropdownMenuItem(
                  value: language.code,
                  child: Text(
                    '${language.nativeName} · ${language.name} · ${AiTinyAsr.sizeLabel(language.code)}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: _tinyasrProgress != null
                ? null
                : (code) {
                    if (code == null) return;
                    setState(() {
                      _tinyasrLanguage = code;
                      _tinyasrInstalled = AiTinyAsr.installedFlag(code);
                      _speechTestMessage = null;
                    });
                    unawaited(_refreshTinyAsrState());
                    unawaited(LocalTtsStore.instance.init());
                  },
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: (_tinyasrInstalled || _tinyasrProgress != null) ? null : () => unawaited(_downloadTinyAsr()),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white70,
                  minimumSize: const Size(0, 50),
                  side: BorderSide(color: AppTheme.accent.withValues(alpha: 0.45)),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
                ),
                icon: _tinyasrProgress != null
                    ? const AppLoadingIndicator(size: 18, strokeWidth: 2.2, color: Colors.white)
                    : Icon(_tinyasrInstalled ? Icons.check_circle_outline : Icons.download_outlined, size: 20),
                label: Text(
                  _tinyasrInstalled
                      ? _t('模型已下载', 'Model downloaded')
                      : _tinyasrProgress != null
                      ? _t('下载中 ${(_tinyasrProgress! * 100).round()}%', 'Downloading ${(_tinyasrProgress! * 100).round()}%')
                      : _t('下载模型 ${AiTinyAsr.sizeLabel(_tinyasrLanguage)}', 'Download model ${AiTinyAsr.sizeLabel(_tinyasrLanguage)}'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  _t('离线可用，模型按语言下载', 'Works offline; model downloads per language'),
                  style: const TextStyle(fontSize: 13.5, height: 1.45, color: Colors.white54),
                ),
              ),
            ],
          ),
          if (_tinyasrProgress != null) ...[
            const SizedBox(height: 10),
            LinearProgressIndicator(value: _tinyasrProgress, color: AppTheme.accent, backgroundColor: Colors.white12),
          ],
        ],
      ),
    );
  }

  /// 本地 Whisper：模型下拉 + 下载状态。base 快但中文弱，
  /// small 中文好些但下载大、推理慢。
  Widget _whisperPanel() {
    final model = AiWhisperAsr.modelById(_whisperModel);
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(13),
      borderSide: BorderSide(color: AppTheme.accent.withValues(alpha: 0.18)),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _t('识别模型', 'Recognition Model'),
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white54, letterSpacing: 0.6),
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            key: ValueKey('whisper-model-$_whisperModel'),
            initialValue: _whisperModel,
            isExpanded: true,
            dropdownColor: const Color(0xFF1C2029),
            menuMaxHeight: _dropdownMenuMaxHeight,
            iconEnabledColor: Colors.white54,
            style: const TextStyle(fontSize: 15, color: Colors.white),
            decoration: InputDecoration(
              prefixIcon: Icon(Icons.graphic_eq, size: 20, color: AppTheme.accent),
              filled: true,
              fillColor: Colors.white.withValues(alpha: 0.04),
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
              border: border,
              enabledBorder: border,
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(13),
                borderSide: BorderSide(color: AppTheme.accent, width: 1.6),
              ),
            ),
            items: [
              for (final m in AiWhisperAsr.models)
                DropdownMenuItem(
                  value: m.id,
                  child: Text('whisper-${m.id} · ${m.sizeLabel}', overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: _whisperProgress != null
                ? null
                : (id) {
                    if (id == null) return;
                    setState(() {
                      _whisperModel = id;
                      _whisperInstalled = AiWhisperAsr.installedFlag(id);
                      _speechTestMessage = null;
                    });
                    unawaited(_refreshWhisperState());
                  },
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: (_whisperInstalled || _whisperProgress != null) ? null : () => unawaited(_downloadWhisper()),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white70,
                  minimumSize: const Size(0, 50),
                  side: BorderSide(color: AppTheme.accent.withValues(alpha: 0.45)),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
                ),
                icon: _whisperProgress != null
                    ? const AppLoadingIndicator(size: 18, strokeWidth: 2.2, color: Colors.white)
                    : Icon(_whisperInstalled ? Icons.check_circle_outline : Icons.download_outlined, size: 20),
                label: Text(
                  _whisperInstalled
                      ? _t('模型已下载', 'Model downloaded')
                      : _whisperProgress != null
                      ? _t('下载中 ${(_whisperProgress! * 100).round()}%', 'Downloading ${(_whisperProgress! * 100).round()}%')
                      : _t('下载模型 ${model.sizeLabel}', 'Download model ${model.sizeLabel}'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  _t('离线可用；中文准确率不如百炼，small 好于 base', 'Works offline; Chinese accuracy below Bailian, small beats base'),
                  style: const TextStyle(fontSize: 13.5, height: 1.45, color: Colors.white54),
                ),
              ),
            ],
          ),
          if (_whisperProgress != null) ...[
            const SizedBox(height: 10),
            LinearProgressIndicator(value: _whisperProgress, color: AppTheme.accent, backgroundColor: Colors.white12),
          ],
        ],
      ),
    );
  }

  /// 识别模型下拉：实时模型，只显示模型名，保存后持久化。
  /// 切换后测试按钮测的就是当前选中的模型（未保存也生效于测试）。
  Widget _speechModelDropdown() {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(13),
      borderSide: BorderSide(color: AppTheme.accent.withValues(alpha: 0.18)),
    );
    final value = AiConfig.normalizeSpeechModel(_bailianModel);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _t('识别模型', 'Recognition Model'),
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white54, letterSpacing: 0.6),
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            key: ValueKey('speech-model-$value'),
            initialValue: value,
            isExpanded: true,
            dropdownColor: const Color(0xFF1C2029),
            menuMaxHeight: _dropdownMenuMaxHeight,
            iconEnabledColor: Colors.white54,
            style: const TextStyle(fontSize: 15, color: Colors.white),
            decoration: InputDecoration(
              prefixIcon: Icon(Icons.graphic_eq, size: 20, color: AppTheme.accent),
              filled: true,
              fillColor: Colors.white.withValues(alpha: 0.04),
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
              border: border,
              enabledBorder: border,
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(13),
                borderSide: BorderSide(color: AppTheme.accent, width: 1.6),
              ),
            ),
            items: [
              for (final model in AiConfig.speechModels)
                DropdownMenuItem(
                  value: model,
                  child: Text(model, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (id) {
              if (id == null) return;
              setState(() {
                _bailianModel = id;
                _speechTestMessage = null;
              });
            },
          ),
        ],
      ),
    );
  }

  /// 建连百炼流式会话探活：task-started 即凭据/网络通。
  Future<void> _testSpeech() async {
    if (_testingSpeech) return;
    final config = _formConfig;
    if (!config.speechReady) {
      AppToast.show(
        config.useLocalSpeech
            ? _t('先下载${config.speechProviderName}模型', 'Download the ${config.speechProviderName} model first')
            : _t('先填阿里百炼 API Key', 'Fill in the Bailian API key first'),
      );
      return;
    }
    setState(() {
      _testingSpeech = true;
      _speechTestMessage = null;
    });
    try {
      if (config.useTinyAsr) {
        await AiTinyAsr.instance.ensureLoaded(config.tinyasrLanguage);
      } else if (config.useWhisper) {
        await AiWhisperAsr.instance.ensureLoaded(config.whisperModel, AiVoice.systemLanguageCode == 'zh' ? 'zh' : 'en');
      } else {
        await AiBailianAsr(config).testConnection();
      }
      if (!mounted) return;
      setState(() {
        _speechTestOk = true;
        _speechTestMessage = _t('语音识别连接成功', 'Speech recognition connected');
      });
    } on AiBailianAsrException catch (e) {
      if (!mounted) return;
      setState(() {
        _speechTestOk = false;
        _speechTestMessage = e.message;
      });
    } on AiWhisperException catch (e) {
      if (!mounted) return;
      setState(() {
        _speechTestOk = false;
        _speechTestMessage = e.message;
      });
    } on AiTinyAsrException catch (e) {
      if (!mounted) return;
      setState(() {
        _speechTestOk = false;
        _speechTestMessage = e.message;
      });
    } finally {
      if (mounted) setState(() => _testingSpeech = false);
    }
  }

  /// 模型下拉：模板预置常用模型 + 自定义输入。
  Widget _modelField() {
    final template = AiConfig.templateById(_providerId);
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(13),
      borderSide: BorderSide(color: AppTheme.accent.withValues(alpha: 0.18)),
    );
    // 模型列表去重保序：拉取列表可能含重复 id，下拉 value 必须唯一。
    // 当前已选模型必须留在列表里：拉取列表可能已下线该模型
    // （如 deepseek/deepseek-r1-0528:free），缺失会触发下拉断言，
    // 也不能因此把用户已保存的选择悄悄改掉。
    final currentModel = _modelController.text.trim();
    final models = <String>{
      if (!_customModel && currentModel.isNotEmpty) currentModel,
      ...(_fetchedModels ?? template.models).map((m) => m.trim()).where((m) => m.isNotEmpty && m != '__custom__'),
    }.toList();
    final value = _customModel || currentModel.isEmpty ? '__custom__' : currentModel;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _t('模型', 'Model'),
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white54, letterSpacing: 0.6),
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            // initialValue 只在首帧生效：切供应商/拉取列表后值变了必须
            // 换 key 重建，否则 FormField 残留旧值不在新列表里触发断言。
            key: ValueKey('model-$_providerId-$value'),
            initialValue: value,
            isExpanded: true,
            dropdownColor: const Color(0xFF1C2029),
            menuMaxHeight: _dropdownMenuMaxHeight,
            iconEnabledColor: Colors.white54,
            style: const TextStyle(fontSize: 15, color: Colors.white),
            decoration: InputDecoration(
              prefixIcon: Icon(Icons.psychology_outlined, size: 20, color: AppTheme.accent),
              filled: true,
              fillColor: Colors.white.withValues(alpha: 0.04),
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
              border: border,
              enabledBorder: border,
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(13),
                borderSide: BorderSide(color: AppTheme.accent, width: 1.6),
              ),
            ),
            items: [
              for (final model in models)
                DropdownMenuItem(
                  value: model,
                  child: Text(model, overflow: TextOverflow.ellipsis),
                ),
              DropdownMenuItem(value: '__custom__', child: Text(_t('自定义模型…', 'Custom model…'))),
            ],
            onChanged: (v) {
              if (v == null) return;
              setState(() {
                _customModel = v == '__custom__';
                if (!_customModel) _modelController.text = v;
                _testMessage = null;
              });
            },
          ),
          if (_fetchingModels || _fetchFailed || _fetchedModels != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _fetchingModels
                    ? _t('正在拉取模型列表…', 'Fetching models…')
                    : _fetchFailed
                    ? _t('模型列表拉取失败，已用预置列表', 'Failed to fetch models, using presets')
                    : _t('已拉取 ${_fetchedModels!.length} 个模型', '${_fetchedModels!.length} models fetched'),
                style: const TextStyle(fontSize: 12.5, color: Colors.white38),
              ),
            ),
          if (_customModel)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: TextField(
                controller: _modelController,
                autocorrect: false,
                enableSuggestions: false,
                maxLines: 1,
                textInputAction: TextInputAction.next,
                cursorColor: AppTheme.accent,
                style: const TextStyle(fontSize: 15, color: Colors.white),
                decoration: InputDecoration(
                  hintText: _t('填模型 ID', 'Model ID'),
                  hintStyle: const TextStyle(color: Colors.white38, fontSize: 14.5),
                  filled: true,
                  fillColor: Colors.white.withValues(alpha: 0.04),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
                  border: border,
                  enabledBorder: border,
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(13),
                    borderSide: BorderSide(color: AppTheme.accent, width: 1.6),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 搜索引擎优先选择：两家各一个胶囊，填了 Key 的才能点选；
  /// 只填一家时它自动优先，另一家灰显；两家都填可自由切换，
  /// 优先的那家失败或无结果自动切另一家。
  Widget _searchPrioritySelector() {
    final effective = _effectiveSearchPriority;
    final both = _hasLangsearchKey && _hasTavilyKey;
    final none = !_hasLangsearchKey && !_hasTavilyKey;
    final firstName = effective == 'tavily' ? 'Tavily' : 'LangSearch';
    final secondName = effective == 'tavily' ? 'LangSearch' : 'Tavily';
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_t('搜索引擎优先', 'Preferred Search Engine'), style: const TextStyle(fontSize: 15, color: Colors.white)),
          const SizedBox(height: 6),
          Text(
            none
                ? _t('先填任意一家的 Key，才能选优先', 'Enter a key for either engine to choose the preferred one')
                : both
                ? _t('先用 $firstName，失败或无结果自动切 $secondName', '$firstName first; falls back to $secondName on failure or no results')
                : _t(
                    '已填 Key 的 $firstName 自动优先；再填 $secondName 可作备用并切换优先',
                    '$firstName is preferred; add $secondName as a fallback to switch',
                  ),
            style: TextStyle(fontSize: 12.5, color: Colors.white.withValues(alpha: 0.55)),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _searchPriorityChip('langsearch', 'LangSearch', enabled: _hasLangsearchKey, selected: !none && effective == 'langsearch'),
              _searchPriorityChip('tavily', 'Tavily', enabled: _hasTavilyKey, selected: !none && effective == 'tavily'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _searchPriorityChip(String id, String label, {required bool enabled, required bool selected}) {
    return Opacity(
      opacity: enabled ? 1 : 0.38,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: enabled ? () => setState(() => _searchPriority = id) : null,
          borderRadius: BorderRadius.circular(999),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: selected ? AppTheme.accent : Colors.white.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: selected ? AppTheme.accent : Colors.white.withValues(alpha: 0.14)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (selected) ...[const Icon(Icons.check, size: 16, color: Colors.white), const SizedBox(width: 6)],
                Text(
                  label,
                  style: TextStyle(fontSize: 14.5, fontWeight: selected ? FontWeight.w600 : FontWeight.w400, color: Colors.white),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _ttsChip(String id, String label) {
    final selected = _ttsEngine == id;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          setState(() => _ttsEngine = id);
          unawaited(AiVoice.setTtsEngine(id));
        },
        borderRadius: BorderRadius.circular(999),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: selected ? AppTheme.accent : Colors.white.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: selected ? AppTheme.accent : Colors.white.withValues(alpha: 0.14)),
          ),
          child: Text(
            label,
            style: TextStyle(fontSize: 14.5, fontWeight: selected ? FontWeight.w600 : FontWeight.w400, color: Colors.white),
          ),
        ),
      ),
    );
  }

  /// Edge 音色下拉：中文神经音色为主，未选过按系统语言默认。
  Widget _edgeVoiceDropdown() {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(13),
      borderSide: BorderSide(color: AppTheme.accent.withValues(alpha: 0.18)),
    );
    final value = AiEdgeTts.voiceById(_edgeVoiceId, AiVoice.systemLanguageCode).id;
    return DropdownButtonFormField<String>(
      key: ValueKey('edge-voice-$value'),
      initialValue: value,
      isExpanded: true,
      dropdownColor: const Color(0xFF1C2029),
      menuMaxHeight: _dropdownMenuMaxHeight,
      iconEnabledColor: Colors.white54,
      style: const TextStyle(fontSize: 15, color: Colors.white),
      decoration: InputDecoration(
        prefixIcon: Icon(Icons.graphic_eq, size: 20, color: AppTheme.accent),
        filled: true,
        fillColor: Colors.white.withValues(alpha: 0.04),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
        border: border,
        enabledBorder: border,
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(color: AppTheme.accent, width: 1.6),
        ),
      ),
      items: [
        for (final voice in AiEdgeTts.voices)
          DropdownMenuItem(
            value: voice.id,
            child: Text('${voice.name} · ${voice.locale}', overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (id) {
        setState(() => _edgeVoiceId = id ?? '');
        unawaited(AiVoice.setEdgeVoiceId(_edgeVoiceId));
      },
    );
  }

  Widget _voiceDropdown() {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(13),
      borderSide: BorderSide(color: AppTheme.accent.withValues(alpha: 0.18)),
    );
    // 音色按 id 去重保序（Linux espeak 多条 id 同为 zh 等语言码），
    // 下拉 value 必须唯一；已选音色不在枚举里（换机/卸载）回落系统默认。
    final seenVoiceIds = <String>{};
    final voices = _voices.where((v) => v.id.isNotEmpty && seenVoiceIds.add(v.id)).toList();
    final value = voices.any((v) => v.id == _voiceId) ? _voiceId : '';
    return DropdownButtonFormField<String>(
      // 同模型下拉：音色枚举异步到达后值变化，换 key 重建防残留旧值断言。
      key: ValueKey('voice-$value'),
      initialValue: value,
      isExpanded: true,
      dropdownColor: const Color(0xFF1C2029),
      menuMaxHeight: _dropdownMenuMaxHeight,
      iconEnabledColor: Colors.white54,
      style: const TextStyle(fontSize: 15, color: Colors.white),
      decoration: InputDecoration(
        prefixIcon: Icon(Icons.graphic_eq, size: 20, color: AppTheme.accent),
        filled: true,
        fillColor: Colors.white.withValues(alpha: 0.04),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
        border: border,
        enabledBorder: border,
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(color: AppTheme.accent, width: 1.6),
        ),
      ),
      items: [
        DropdownMenuItem(value: '', child: Text(_t('系统默认', 'System default'))),
        for (final voice in voices)
          DropdownMenuItem(
            value: voice.id,
            child: Text('${voice.name} · ${voice.locale}', overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (id) {
        setState(() => _voiceId = id ?? '');
        unawaited(AiVoice.setSelectedVoiceId(_voiceId));
      },
    );
  }

  InputDecoration _dropdownDecoration() {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(13),
      borderSide: BorderSide(color: AppTheme.accent.withValues(alpha: 0.18)),
    );
    return InputDecoration(
      prefixIcon: Icon(Icons.graphic_eq, size: 20, color: AppTheme.accent),
      filled: true,
      fillColor: Colors.white.withValues(alpha: 0.04),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      border: border,
      enabledBorder: border,
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(13),
        borderSide: BorderSide(color: AppTheme.accent, width: 1.6),
      ),
    );
  }

  Widget _miliVoiceDropdown() {
    return ListenableBuilder(
      listenable: LocalTtsStore.instance,
      builder: (context, _) => DropdownButtonFormField<String>(
        key: ValueKey('mili-voice-$_miliVoiceId'),
        initialValue: _miliVoiceId,
        isExpanded: true,
        dropdownColor: const Color(0xFF1C2029),
        menuMaxHeight: _dropdownMenuMaxHeight,
        iconEnabledColor: Colors.white54,
        style: const TextStyle(fontSize: 15, color: Colors.white),
        decoration: _dropdownDecoration(),
        items: [
          for (final id in miliVoiceIds)
            DropdownMenuItem(
              value: id,
              child: Text(
                '${miliVoiceNames[id]}${LocalTtsStore.instance.isDownloaded('mili-$id') ? '' : _t('（未下载）', ' (not downloaded)')}',
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: (id) {
          setState(() => _miliVoiceId = id ?? 'suqing');
          unawaited(LocalTtsEngine.setMiliVoiceId(_miliVoiceId));
        },
      ),
    );
  }

  Widget _neuttsVoiceDropdown() {
    final cloned = LocalTtsEngine.clonedVoiceNames();
    final values = [...neuttsVoices.map((v) => v.name), for (final n in cloned) 'clone:$n'];
    final value = values.contains(_neuttsVoiceId) ? _neuttsVoiceId : 'wei';
    return ListenableBuilder(
      listenable: LocalTtsStore.instance,
      builder: (context, _) => DropdownButtonFormField<String>(
        key: ValueKey('neutts-voice-$value'),
        initialValue: value,
        isExpanded: true,
        dropdownColor: const Color(0xFF1C2029),
        menuMaxHeight: _dropdownMenuMaxHeight,
        iconEnabledColor: Colors.white54,
        style: const TextStyle(fontSize: 15, color: Colors.white),
        decoration: _dropdownDecoration(),
        items: [
          for (final v in neuttsVoices)
            DropdownMenuItem(
              value: v.name,
              child: Text(
                '${v.displayName}${LocalTtsStore.instance.isDownloaded('neutts-voice-${v.name}') ? '' : _t('（未下载）', ' (not downloaded)')}',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          for (final n in cloned)
            DropdownMenuItem(
              value: 'clone:$n',
              child: Text('${_t('我的声音', 'My voice')} · $n', overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: (id) {
          setState(() => _neuttsVoiceId = id ?? 'wei');
          unawaited(LocalTtsEngine.setNeuttsVoiceId(_neuttsVoiceId));
        },
      ),
    );
  }

  /// 本地引擎模型下载区：必需在前、可选在后，每行独立进度/
  /// 重试，已下载绿勾；状态读 LocalTtsStore 单一来源，
  /// 下载完成立即翻转。NeuTTS 另带克隆区。
  Widget _localTtsPanel(String engine) {
    final files = filesForEngine(engine);
    final required = files.where((f) => f.required).toList();
    final optional = files.where((f) => !f.required).toList();
    String sizeOf(List<LocalTtsFile> list) => (list.fold<int>(0, (sum, f) => sum + f.bytes) / 1024 / 1024).toStringAsFixed(1);
    return ListenableBuilder(
      listenable: LocalTtsStore.instance,
      builder: (context, _) {
        final store = LocalTtsStore.instance;
        final voiceId = engine == 'mili' ? _miliVoiceId : _neuttsVoiceId;
        final ready = store.engineReady(engine, voiceId);
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                ready
                    ? _t('模型已就绪，离线播报可用', 'Models ready — offline voice available')
                    : _t(
                        '模型未下载完整，播报会回落系统音色；下载必需模型后即可离线播报',
                        'Models incomplete — falls back to system voice until required models are downloaded',
                      ),
                style: TextStyle(fontSize: 13.5, color: ready ? Colors.greenAccent : Colors.white60),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: FilledButton(
                      onPressed: store.busy ? null : () => unawaited(_downloadLocalFiles(required)),
                      style: FilledButton.styleFrom(backgroundColor: AppTheme.accent, minimumSize: const Size(0, 46)),
                      child: Text(
                        _t(
                          '下载必需模型（${required.length} 个，约 ${sizeOf(required)} MiB）',
                          'Download required (${required.length}, ~${sizeOf(required)} MiB)',
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  OutlinedButton(
                    onPressed: store.busy ? null : () => unawaited(_downloadLocalFiles(files)),
                    style: OutlinedButton.styleFrom(foregroundColor: Colors.white70, minimumSize: const Size(0, 46)),
                    child: Text(_t('全部下载（${files.length} 个）', 'Download all (${files.length})')),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                _t('必需下载', 'Required'),
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white54),
              ),
              for (final f in required) _localFileRow(f),
              const SizedBox(height: 10),
              Text(
                _t('可选下载（按需）', 'Optional'),
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white54),
              ),
              for (final f in optional) _localFileRow(f),
              if (engine == 'neutts') _clonePanel(),
            ],
          ),
        );
      },
    );
  }

  Future<void> _downloadLocalFiles(List<LocalTtsFile> files) async {
    final failed = await LocalTtsStore.instance.downloadMany(files);
    if (!mounted) return;
    if (failed.isNotEmpty) {
      AppToast.error(_t('下载未完成，失败：${failed.join('、')}，点行内重试', 'Download incomplete: ${failed.join(', ')} — retry per row'));
    }
  }

  Widget _localFileRow(LocalTtsFile f) {
    final state = LocalTtsStore.instance.states[f.id]!;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(13),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: f.required ? AppTheme.accent.withValues(alpha: 0.25) : Colors.white.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    f.required ? _t('必需', 'Required') : _t('可选', 'Optional'),
                    style: const TextStyle(fontSize: 12, color: Colors.white),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(f.displayName, style: const TextStyle(fontSize: 14.5, color: Colors.white)),
                ),
                Text(f.sizeLabel, style: const TextStyle(fontSize: 13, color: Colors.white54)),
              ],
            ),
            const SizedBox(height: 4),
            Text('${f.purpose} · ${f.localName}', style: const TextStyle(fontSize: 12.5, color: Colors.white54)),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: state.downloaded ? 1 : (state.downloading ? state.progress : 0),
              minHeight: 4,
              backgroundColor: Colors.white.withValues(alpha: 0.08),
              color: AppTheme.accent,
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    state.downloaded ? _t('已下载，校验通过', 'Downloaded, verified') : state.error ?? state.note ?? _t('未下载', 'Not downloaded'),
                    style: TextStyle(fontSize: 13, color: state.error != null ? Colors.redAccent : Colors.white60),
                  ),
                ),
                if (state.downloaded)
                  const Icon(Icons.check_circle, color: Colors.greenAccent, size: 24)
                else if (state.downloading)
                  Text('${(state.progress * 100).toStringAsFixed(0)}%', style: const TextStyle(color: Colors.white70))
                else
                  OutlinedButton(
                    onPressed: () => unawaited(_downloadLocalFiles([f])),
                    style: OutlinedButton.styleFrom(foregroundColor: Colors.white70, minimumSize: const Size(0, 38)),
                    child: Text(state.error != null ? _t('重试', 'Retry') : _t('下载', 'Download')),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// NeuTTS 声音克隆：录 5–8 秒照读文本，保存为自己的音色复用。
  Widget _clonePanel() {
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _t('克隆我的声音', 'Clone my voice'),
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white54),
          ),
          const SizedBox(height: 8),
          Text(
            _t(
              '先下载上方克隆编码器，再录 5–8 秒照读下面这句话，克隆出的声音保存后长期可用。',
              'Download the clone encoder above, then record 5–8 seconds reading the sentence below.',
            ),
            style: const TextStyle(fontSize: 13, color: Colors.white60),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _cloneNameController,
            style: const TextStyle(color: Colors.white),
            decoration: InputDecoration(
              labelText: _t('声音名字', 'Voice name'),
              labelStyle: const TextStyle(color: Colors.white54),
              filled: true,
              fillColor: Colors.white.withValues(alpha: 0.04),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(13)),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _cloneTranscriptController,
            style: const TextStyle(color: Colors.white),
            decoration: InputDecoration(
              labelText: _t('照读文本', 'Read this aloud'),
              labelStyle: const TextStyle(color: Colors.white54),
              filled: true,
              fillColor: Colors.white.withValues(alpha: 0.04),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(13)),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _cloning ? null : () => unawaited(_toggleCloneRecord()),
                  style: OutlinedButton.styleFrom(foregroundColor: Colors.white70, minimumSize: const Size(0, 46)),
                  icon: Icon(_cloneRecording ? Icons.stop : Icons.mic, size: 20),
                  label: Text(_cloneRecording ? _t('停止录音（${_cloneSeconds}s）', 'Stop (${_cloneSeconds}s)') : _t('开始录音', 'Record')),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  onPressed: (_cloning || _cloneRecording) ? null : () => unawaited(_createClone()),
                  style: FilledButton.styleFrom(backgroundColor: AppTheme.accent, minimumSize: const Size(0, 46)),
                  child: Text(_cloning ? _t('克隆中…', 'Cloning…') : _t('生成我的声音', 'Create voice')),
                ),
              ),
            ],
          ),
          if (_cloneMessage != null) ...[
            const SizedBox(height: 10),
            Text(_cloneMessage!, style: const TextStyle(fontSize: 13, color: Colors.white70)),
          ],
        ],
      ),
    );
  }

  Float32List? _cloneSamples;

  Future<void> _toggleCloneRecord() async {
    if (_cloneRecording) {
      await _cloneSub?.cancel();
      _cloneSub = null;
      await _cloneRecorder.stop();
      _cloneTimer?.cancel();
      final bytes = _clonePcm.takeBytes();
      final samples = Float32List(bytes.length ~/ 2);
      final data = ByteData.sublistView(bytes);
      for (var i = 0; i < samples.length; i++) {
        samples[i] = data.getInt16(i * 2, Endian.little) / 32768.0;
      }
      setState(() {
        _cloneRecording = false;
        _cloneSamples = samples;
        _cloneMessage = _t('已录 $_cloneSeconds 秒，点「生成我的声音」', 'Recorded ${_cloneSeconds}s — tap Create voice');
      });
      return;
    }
    if (!await _cloneRecorder.hasPermission()) {
      if (mounted) setState(() => _cloneMessage = _t('没有麦克风权限，请在系统设置里允许后重试', 'Microphone permission denied'));
      return;
    }
    _clonePcm.clear();
    _cloneSamples = null;
    final stream = await _cloneRecorder.startStream(const RecordConfig(encoder: AudioEncoder.pcm16bits, sampleRate: 16000, numChannels: 1));
    _cloneSub = stream.listen(_clonePcm.add);
    setState(() {
      _cloneRecording = true;
      _cloneSeconds = 0;
      _cloneMessage = null;
    });
    _cloneTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _cloneSeconds++);
      if (_cloneSeconds >= 15) unawaited(_toggleCloneRecord());
    });
  }

  Future<void> _createClone() async {
    final name = _cloneNameController.text.trim();
    final transcript = _cloneTranscriptController.text.trim();
    if (name.isEmpty || transcript.isEmpty || _cloneSamples == null) {
      setState(() => _cloneMessage = _t('先填名字、照读文本并完成录音', 'Fill name, transcript and record first'));
      return;
    }
    setState(() {
      _cloning = true;
      _cloneMessage = null;
    });
    try {
      final warnings = await LocalTtsEngine.instance.cloneVoice(
        name: name,
        samples: _cloneSamples!,
        sampleRate: 16000,
        transcript: transcript,
      );
      await LocalTtsEngine.setNeuttsVoiceId('clone:$name');
      if (!mounted) return;
      setState(() {
        _neuttsVoiceId = 'clone:$name';
        _cloneMessage = warnings.isEmpty
            ? _t('克隆完成，已切换为你的声音', 'Clone ready — now using your voice')
            : _t('克隆完成（提示：${warnings.join('；')}）', 'Clone ready (${warnings.join('; ')})');
      });
    } catch (e) {
      if (mounted) setState(() => _cloneMessage = _t('克隆失败：$e', 'Clone failed: $e'));
    } finally {
      if (mounted) setState(() => _cloning = false);
    }
  }

  Future<void> _preview() async {
    setState(() => _previewing = true);
    final String lang;
    if (_ttsEngine == 'edge') {
      lang = AiEdgeTts.voiceById(_edgeVoiceId, AiVoice.systemLanguageCode).locale;
    } else {
      final voice = _voices.where((v) => v.id == _voiceId).firstOrNull;
      lang = voice?.locale.isNotEmpty == true ? voice!.locale : AiVoice.systemLocaleTag;
    }
    await _previewVoice.speak(
      lang.toLowerCase().startsWith('zh') ? '你好，我是V仔，想看什么告诉我。' : 'Hello, I am V仔. What would you like to watch?',
      languageTag: lang,
      onDone: () {
        if (mounted) setState(() => _previewing = false);
      },
    );
  }

  /// 设置页分组卡片同款面板：深色底、圆角 18、内边距 6。
  Widget _panel({required Widget child}) {
    return Container(
      decoration: BoxDecoration(color: SettingPaneStyle.panelColor, borderRadius: BorderRadius.circular(18)),
      clipBehavior: Clip.antiAlias,
      padding: const EdgeInsets.all(6),
      child: child,
    );
  }

  /// 服务商下拉：分国内版/国际版的各占一行，选中切换到该家草稿。
  Widget _providerDropdown() {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(13),
      borderSide: BorderSide(color: AppTheme.accent.withValues(alpha: 0.18)),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _t('服务商', 'Provider'),
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white54, letterSpacing: 0.6),
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            key: ValueKey('provider-$_providerId'),
            initialValue: _providerId,
            isExpanded: true,
            dropdownColor: const Color(0xFF1C2029),
            menuMaxHeight: _dropdownMenuMaxHeight,
            iconEnabledColor: Colors.white54,
            style: const TextStyle(fontSize: 15, color: Colors.white),
            decoration: InputDecoration(
              prefixIcon: Icon(Icons.auto_awesome_outlined, size: 20, color: AppTheme.accent),
              filled: true,
              fillColor: Colors.white.withValues(alpha: 0.04),
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
              border: border,
              enabledBorder: border,
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(13),
                borderSide: BorderSide(color: AppTheme.accent, width: 1.6),
              ),
            ),
            items: [
              for (final template in AiConfig.templates)
                DropdownMenuItem(
                  value: template.id,
                  child: Text(_templateLabel(template), overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (id) {
              if (id == null) return;
              _selectTemplate(AiConfig.templateById(id));
            },
          ),
        ],
      ),
    );
  }

  /// 标签 + 输入框：输入框样式与远程配置页同一套（淡填充、圆角 13、
  /// 主题色描边，聚焦加粗）。
  Widget _field({
    required String label,
    required TextEditingController controller,
    required String hint,
    String? note,
    required IconData icon,
    TextInputType? keyboardType,
    bool obscure = false,
    VoidCallback? onToggleObscure,
    ValueChanged<String>? onChanged,
  }) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(13),
      borderSide: BorderSide(color: AppTheme.accent.withValues(alpha: 0.18)),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white54, letterSpacing: 0.6),
          ),
          if (note != null) ...[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Text(note, style: const TextStyle(fontSize: 12.5, height: 1.45, color: Colors.white38)),
            ),
          ],
          const SizedBox(height: 8),
          TextField(
            controller: controller,
            obscureText: obscure,
            autocorrect: false,
            enableSuggestions: false,
            maxLines: 1,
            keyboardType: keyboardType,
            textInputAction: TextInputAction.next,
            cursorColor: AppTheme.accent,
            onChanged: onChanged,
            style: const TextStyle(fontSize: 15, color: Colors.white),
            decoration: InputDecoration(
              hintText: hint,
              hintStyle: const TextStyle(color: Colors.white38, fontSize: 14.5),
              prefixIcon: Icon(icon, size: 20, color: AppTheme.accent),
              suffixIcon: onToggleObscure == null
                  ? null
                  : IconButton(
                      tooltip: obscure ? _t('显示', 'Show') : _t('隐藏', 'Hide'),
                      onPressed: onToggleObscure,
                      icon: Icon(obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 20, color: Colors.white54),
                    ),
              filled: true,
              fillColor: Colors.white.withValues(alpha: 0.04),
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
              border: border,
              enabledBorder: border,
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(13),
                borderSide: BorderSide(color: AppTheme.accent, width: 1.6),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 模型配置下方的测试连接：按钮与结果都留在 AI 服务商面板内，
  /// 底部浮栏只负责保存。
  Widget _modelTestSection() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _testButton(),
          if (_testMessage != null) ...[
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  _testOk ? Icons.check_circle_outline : Icons.error_outline,
                  size: 18,
                  color: _testOk ? AppTheme.bright : Colors.orangeAccent,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _testMessage!,
                    style: TextStyle(fontSize: 13.5, height: 1.45, color: _testOk ? Colors.white70 : Colors.orangeAccent),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _testButton() {
    return OutlinedButton.icon(
      onPressed: _testing ? null : () => unawaited(_testConnection()),
      style: OutlinedButton.styleFrom(
        foregroundColor: Colors.white70,
        disabledForegroundColor: Colors.white38,
        minimumSize: const Size(0, 50),
        padding: const EdgeInsets.symmetric(horizontal: 18),
        side: BorderSide(color: AppTheme.accent.withValues(alpha: 0.45)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
        textStyle: Theme.of(context).textTheme.labelLarge
            ?.copyWith(fontSize: 15, fontWeight: FontWeight.w600, height: 1, leadingDistribution: TextLeadingDistribution.even),
      ),
      icon: _testing
          ? const AppLoadingIndicator(size: 18, strokeWidth: 2.2, color: Colors.white)
          : const Icon(Icons.wifi_tethering, size: 20),
      label: Text(_testing ? _t('测试中…', 'Testing…') : _t('测试连接', 'Test Connection')),
    );
  }

  Widget _saveButton() {
    return FilledButton.icon(
      onPressed: _saving ? null : () => unawaited(_save()),
      style: FilledButton.styleFrom(
        backgroundColor: AppTheme.bright,
        foregroundColor: Colors.white,
        disabledBackgroundColor: const Color(0xFF2A2E37),
        disabledForegroundColor: Colors.white70,
        minimumSize: const Size(0, 50),
        padding: const EdgeInsets.symmetric(horizontal: 18),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
        textStyle: Theme.of(context).textTheme.labelLarge
            ?.copyWith(fontSize: 15, fontWeight: FontWeight.w600, height: 1, leadingDistribution: TextLeadingDistribution.even),
      ),
      icon: _saving ? const AppLoadingIndicator(size: 18, strokeWidth: 2.2, color: Colors.white) : const Icon(Icons.check, size: 20),
      label: Text(_t('保存', 'Save')),
    );
  }
}

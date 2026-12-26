import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../setting/setting_pane_style.dart';
import '../util/app_theme.dart';
import '../widget/ambient_background.dart';
import '../widget/app_loading.dart';
import '../widget/app_toast.dart';
import 'ai_client.dart';
import 'ai_config.dart';
import 'ai_voice.dart';

/// V仔配置页（非 TV）：选服务商模板回填接口地址/模型，
/// 填 API Key 即可用；Tavily Key 可选，联网找源可关。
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
  late bool _floatingEnabled;
  late bool _wakeEnabled;

  /// 每家供应商一份独立草稿（接口地址/Key/模型），切换只换草稿，
  /// 绝不把上一家的 Key 带到下一家；保存时各进各的槽。
  late final Map<String, AiConfig> _drafts;
  late final TextEditingController _baseUrlController;
  late final TextEditingController _apiKeyController;
  late final TextEditingController _modelController;
  late final TextEditingController _tavilyKeyController;

  bool _obscureApiKey = true;
  bool _obscureTavilyKey = true;
  bool _testing = false;
  List<AiTtsVoice> _voices = const [];
  String _voiceId = AiVoice.selectedVoiceId;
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

  @override
  void initState() {
    super.initState();
    _drafts = AiConfig.loadAllSync();
    final config = AiConfig.loadSync();
    _providerId = config.providerId;
    _webSearchEnabled = config.webSearchEnabled;
    _floatingEnabled = config.floatingEnabled;
    _wakeEnabled = config.wakeEnabled;
    _baseUrlController = TextEditingController(text: config.baseUrl);
    _apiKeyController = TextEditingController(text: config.apiKey);
    _modelController = TextEditingController(text: config.model);
    _customModel = !AiConfig.templateById(config.providerId).models.contains(config.model);
    _tavilyKeyController = TextEditingController(text: config.tavilyKey);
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
    webSearchEnabled: _webSearchEnabled,
    floatingEnabled: _floatingEnabled,
    wakeEnabled: _wakeEnabled,
  );

  String _templateLabel(AiProviderTemplate template) => switch (template.id) {
    'openrouter' => _t('OpenRouter 免费', 'OpenRouter Free'),
    'custom' => _t('自定义供应商', 'Custom Provider'),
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
    final template = AiConfig.templateById(_providerId);
    final models = await AiConfig.fetchModels(
      baseUrl: baseUrl,
      apiKey: apiKey,
      // 接口地址还是模板原值时，模型列表走模板专用地址（OpenCode）。
      modelsUrl: baseUrl == template.baseUrl ? template.modelsUrl : '',
    );
    if (!mounted) return;
    // 拉取期间配置又变了，丢弃旧结果等新一轮。
    if (_baseUrlController.text.trim() != baseUrl || _apiKeyController.text.trim() != apiKey) return;
    setState(() {
      _fetchingModels = false;
      _fetchFailed = models == null;
      _fetchedModels = models == null ? null : _filterModels(models);
    });
  }

  /// OpenRouter 免费模板只留免费模型；其余全量，预置常用排前。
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
    return list;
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
        webSearchEnabled: _webSearchEnabled,
        floatingEnabled: _floatingEnabled,
        wakeEnabled: _wakeEnabled,
      );
      if (!mounted) return;
      AppToast.success(_t('AI 配置已保存', 'AI settings saved'));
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
      appBar: AppBar(backgroundColor: Colors.black, title: Text(_t('V仔', 'V仔')), centerTitle: false),
      body: AmbientBackground(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(compact ? 16 : 24, 14, compact ? 16 : 24, 36),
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
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 14, 12, 4),
                          child: Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: [for (final template in AiConfig.templates) _templateChip(template)],
                          ),
                        ),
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
                        const SizedBox(height: 10),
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
                        _field(
                          label: _t('Tavily Key（可选）', 'Tavily Key (optional)'),
                          controller: _tavilyKeyController,
                          hint: _t('填了联网检索更准，不填走免费检索', 'Improves web search; free search is used when empty'),
                          icon: Icons.search,
                          obscure: _obscureTavilyKey,
                          onToggleObscure: () => setState(() => _obscureTavilyKey = !_obscureTavilyKey),
                        ),
                        const SizedBox(height: 10),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  _panel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        InkWell(
                          onTap: () => setState(() => _floatingEnabled = !_floatingEnabled),
                          child: SettingPaneRow(
                            icon: Icons.smart_toy_outlined,
                            title: _t('显示悬浮窗', 'Floating Assistant'),
                            subtitle: _t('任意页面悬浮小助手，无人对话时吸附边缘收成小条', 'Floating bot on every page, docks to the edge when idle'),
                            trailing: _switch(_floatingEnabled, (v) => setState(() => _floatingEnabled = v)),
                          ),
                        ),
                        const SettingPaneDivider(),
                        InkWell(
                          onTap: () => setState(() => _wakeEnabled = !_wakeEnabled),
                          child: SettingPaneRow(
                            icon: Icons.mic_outlined,
                            title: _t('开启语音唤醒', 'Voice Wake-up'),
                            subtitle: _t('前台任意页面说「你好V仔」唤醒对话', 'Say "你好V仔" on any page to start talking'),
                            trailing: _switch(_wakeEnabled, (v) => setState(() => _wakeEnabled = v)),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  _panel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SettingPaneRow(
                          icon: Icons.record_voice_over_outlined,
                          title: _t('播报音色', 'Voice'),
                          subtitle: _t('系统语音合成音色，选好可试听', 'System text-to-speech voice'),
                        ),
                        const SettingPaneDivider(),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 14, 12, 16),
                          child: Row(
                            children: [
                              Expanded(child: _voiceDropdown()),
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
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(child: _testButton()),
                      const SizedBox(width: 12),
                      Expanded(child: _saveButton()),
                    ],
                  ),
                  if (_testMessage != null) ...[
                    const SizedBox(height: 14),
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
            ),
          ),
        ),
      ),
    );
  }

  /// 模型下拉：模板预置常用模型 + 自定义输入。
  Widget _modelField() {
    final template = AiConfig.templateById(_providerId);
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(13),
      borderSide: BorderSide(color: AppTheme.accent.withValues(alpha: 0.18)),
    );
    // 模型列表去重保序：拉取列表可能含重复 id，下拉 value 必须唯一。
    final models = <String>{...(_fetchedModels ?? template.models)}.toList();
    final value = _customModel || !models.contains(_modelController.text.trim()) ? '__custom__' : _modelController.text.trim();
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
            initialValue: value,
            isExpanded: true,
            dropdownColor: const Color(0xFF1C2029),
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
      initialValue: value,
      isExpanded: true,
      dropdownColor: const Color(0xFF1C2029),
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

  Future<void> _preview() async {
    setState(() => _previewing = true);
    final voice = _voices.where((v) => v.id == _voiceId).firstOrNull;
    final lang = voice?.locale.isNotEmpty == true ? voice!.locale : AiVoice.systemLocaleTag;
    await _previewVoice.speak(
      lang.toLowerCase().startsWith('zh') ? '你好，我是V仔，想看什么告诉我。' : 'Hello, I am V仔. What would you like to watch?',
      languageTag: lang,
      onDone: () {
        if (mounted) setState(() => _previewing = false);
      },
    );
  }

  Widget _switch(bool value, ValueChanged<bool> onChanged) => Switch(
    value: value,
    onChanged: onChanged,
    activeTrackColor: AppTheme.bright,
    activeThumbColor: Colors.white,
    inactiveTrackColor: Colors.white24,
    inactiveThumbColor: Colors.white70,
    trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
  );

  /// 设置页分组卡片同款面板：深色底、圆角 18、内边距 6。
  Widget _panel({required Widget child}) {
    return Container(
      decoration: BoxDecoration(color: SettingPaneStyle.panelColor, borderRadius: BorderRadius.circular(18)),
      clipBehavior: Clip.antiAlias,
      padding: const EdgeInsets.all(6),
      child: child,
    );
  }

  Widget _templateChip(AiProviderTemplate template) {
    final selected = _providerId == template.id;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _selectTemplate(template),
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
            _templateLabel(template),
            style: TextStyle(fontSize: 14.5, fontWeight: selected ? FontWeight.w600 : FontWeight.w400, color: Colors.white),
          ),
        ),
      ),
    );
  }

  /// 标签 + 输入框：输入框样式与远程配置页同一套（淡填充、圆角 13、
  /// 主题色描边，聚焦加粗）。
  Widget _field({
    required String label,
    required TextEditingController controller,
    required String hint,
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

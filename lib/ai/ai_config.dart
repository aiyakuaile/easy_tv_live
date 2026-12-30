import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:sp_util/sp_util.dart';

import 'ai_tinyasr_asr.dart';
import 'ai_whisper_asr.dart';

/// AI 服务商模板：主流服务商内置（OpenRouter / NVIDIA / DeepSeek /
/// 智谱 GLM / MiniMax / Kimi / 通义千问），
/// 外加一个自定义供应商（任意 OpenAI 兼容接口）。全部走 OpenAI
/// 兼容 chat/completions，差异只有接口地址与模型名。
/// GLM / MiniMax / Kimi / 通义分国内版与国际版两个分站：账号与
/// API Key 不通用，各自一个模板、各自存槽，国内版在前。
class AiProviderTemplate {
  final String id;
  final String name;
  final String baseUrl;
  final String defaultModel;

  /// 预置常用模型下拉列表（首个为默认）；自定义为空，只走手填/拉取。
  final List<String> models;

  const AiProviderTemplate({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.defaultModel,
    this.models = const [],
  });
}

/// V仔配置。每个供应商一份独立数据（接口地址/Key/模型各自存槽），
/// 切换供应商只换槽，绝不把上一家的 Key/模型带过去。
/// Tavily/LangSearch Key 与联网开关是全局项，不属于任何供应商。
/// apiKey/tavilyKey/langsearchKey 只存本地 SpUtil，不进日志、不回传。
class AiConfig {
  final String providerId;
  final String baseUrl;
  final String apiKey;
  final String model;

  /// Tavily 联网检索 key，可空。全局共享。
  final String tavilyKey;

  /// LangSearch 联网检索 key，可空，与 Tavily 任填一个即可
  /// 联网检索；两个都填只用一家（优先哪家由用户在设置里选，
  /// 见 [searchPriority]），失败或无结果自动切另一家。全局共享。
  final String langsearchKey;

  /// 搜索引擎优先顺序：langsearch / tavily，用户在设置里选，
  /// 默认 LangSearch。选中的那家没配 Key 时自动用配了 Key 的
  /// 另一家（设置页也只允许选已填 Key 的一家）。全局共享。
  final String searchPriority;

  /// 语音识别：阿里百炼实时流式（模型下拉自选）。全局共享，
  /// 与对话模型供应商互不影响。业务空间 ID 可空（空走通用域名）。
  final String bailianApiKey;
  final String bailianWorkspaceId;

  /// 语音识别模型（下拉自选，见 [speechModels]），持久化保存。
  final String bailianModel;

  /// 语音识别引擎：tinyasr 本地离线 / whisper 本地离线 /
  /// bailian 阿里百炼云端流式。展示顺序 TinyASR 在 Whisper 前，
  /// 默认 tinyasr；已保存的选择优先，不覆盖。
  final String speechEngine;

  /// 本地 Whisper 模型：base / small（下载后可用）。
  final String whisperModel;

  /// 本地 TinyASR 识别语言码（语言包随语言下载，默认跟设备语言）。
  final String tinyasrLanguage;

  /// 是否允许联网找源（find_sources_online）。默认开，用户可关。全局共享。
  final bool webSearchEnabled;

  /// 显示 AI 悬浮窗（全局 GrokBot，吸附边缘收小条）。默认关。
  final bool floatingEnabled;

  /// 开启语音唤醒（「你好V仔」，前台常听）。默认关。
  final bool wakeEnabled;

  /// 悬浮按钮大小（逻辑像素），最小 64（原大小），最大 112。
  final double floatingSize;

  static const String defaultSpeechModel = 'qwen-audio-3.1-asr-flash-streaming';

  /// 实时模型清单（同一 WebSocket 协议，只换 model 名与参数小差异）。
  /// 8k 版采样率 8000，送流时自动降采样。
  static const List<String> speechModels = [
    defaultSpeechModel,
    'qwen-audio-3.1-asr-flash-message',
    'fun-asr-realtime',
    'fun-asr-flash-8k-realtime',
  ];

  /// 已存模型不在清单里（下线/手改）时回落默认，保证下拉值唯一存在。
  static String normalizeSpeechModel(String? id) => speechModels.contains(id) ? id! : defaultSpeechModel;

  /// 搜索引擎优先值归一：只认 tavily，其余一律 langsearch（默认）。
  static String normalizeSearchPriority(String? id) => id == 'tavily' ? 'tavily' : 'langsearch';

  static const double minFloatingSize = 64;
  static const double maxFloatingSize = 112;

  const AiConfig({
    this.providerId = 'openrouter',
    this.baseUrl = 'https://openrouter.ai/api/v1',
    this.apiKey = '',
    this.model = 'meta-llama/llama-3.3-70b-instruct:free',
    this.tavilyKey = '',
    this.langsearchKey = '',
    this.searchPriority = 'langsearch',
    this.bailianApiKey = '',
    this.bailianWorkspaceId = '',
    this.bailianModel = defaultSpeechModel,
    this.speechEngine = 'tinyasr',
    this.whisperModel = 'base',
    this.tinyasrLanguage = '',
    this.webSearchEnabled = true,
    this.floatingEnabled = false,
    this.wakeEnabled = false,
    this.floatingSize = minFloatingSize,
  });

  static const List<AiProviderTemplate> templates = [
    AiProviderTemplate(
      id: 'openrouter',
      name: 'OpenRouter',
      baseUrl: 'https://openrouter.ai/api/v1',
      defaultModel: 'meta-llama/llama-3.3-70b-instruct:free',
      models: [
        'meta-llama/llama-3.3-70b-instruct:free',
        'openrouter/free',
        'xiaomi/mimo-v2-flash:free',
        'deepseek/deepseek-r1-0528:free',
        'qwen/qwen3-coder-480b-a35b-07-25:free',
        'openai/gpt-oss-120b:free',
        'google/gemma-3-27b-it:free',
      ],
    ),
    // NVIDIA NIM（build.nvidia.com）OpenAI 兼容面在
    // integrate.api.nvidia.com/v1，预置快档模型，填 Key 后
    // 拉取列表覆盖下拉。
    AiProviderTemplate(
      id: 'nvidia',
      name: 'NVIDIA',
      baseUrl: 'https://integrate.api.nvidia.com/v1',
      defaultModel: 'deepseek-ai/deepseek-v4.1-flash',
      models: [
        'deepseek-ai/deepseek-v4.1-flash',
        'z-ai/glm-5.3-flash',
        'minimaxai/minimax-m3.1-flash',
        'nvidia/nemotron-3.5-lightning-30b-a3b',
        'openai/gpt-oss-20b',
      ],
    ),
    // DeepSeek 官方：OpenAI 兼容面在域名根（不带 /v1），
    // 旧名 deepseek-chat/deepseek-reasoner 已停用，只放 V4 两档。
    AiProviderTemplate(
      id: 'deepseek',
      name: 'DeepSeek',
      baseUrl: 'https://api.deepseek.com',
      defaultModel: 'deepseek-v4-flash',
      models: ['deepseek-v4-flash', 'deepseek-v4-pro'],
    ),
    // 智谱 GLM 国内版（open.bigmodel.cn）标准 API；Coding Plan
    // 套餐 Key 走 /api/coding/paas/v4，用户可在接口地址里改。
    AiProviderTemplate(
      id: 'glm',
      name: '智谱 GLM 国内',
      baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
      defaultModel: 'glm-5.3-flash',
      models: ['glm-5.3-flash', 'glm-5.3', 'glm-4.7-flash'],
    ),
    // 智谱 GLM 国际版（Z.ai）；Coding Plan 套餐 Key 走
    // https://api.z.ai/api/coding/paas/v4。
    AiProviderTemplate(
      id: 'glm-intl',
      name: '智谱 GLM 国际',
      baseUrl: 'https://api.z.ai/api/paas/v4',
      defaultModel: 'glm-5.3-flash',
      models: ['glm-5.3-flash', 'glm-5.3', 'glm-4.7-flash'],
    ),
    // MiniMax 国内版（api.minimaxi.com）OpenAI 兼容面；
    // M2.x 系列已下线，只放现行档。
    AiProviderTemplate(
      id: 'minimax',
      name: 'MiniMax 国内',
      baseUrl: 'https://api.minimaxi.com/v1',
      defaultModel: 'MiniMax-M3.1-Flash',
      models: ['MiniMax-M3.1-Flash', 'MiniMax-M4', 'MiniMax-M4-Highspeed', 'MiniMax-M3'],
    ),
    // MiniMax 国际版（api.minimax.io）。
    AiProviderTemplate(
      id: 'minimax-intl',
      name: 'MiniMax 国际',
      baseUrl: 'https://api.minimax.io/v1',
      defaultModel: 'MiniMax-M3.1-Flash',
      models: ['MiniMax-M3.1-Flash', 'MiniMax-M4', 'MiniMax-M4-Highspeed', 'MiniMax-M3'],
    ),
    // Kimi（月之暗面）国内版（api.moonshot.cn）OpenAI 兼容面。
    AiProviderTemplate(
      id: 'kimi',
      name: 'Kimi 国内',
      baseUrl: 'https://api.moonshot.cn/v1',
      defaultModel: 'kimi-k2.6',
      models: ['kimi-k2.6', 'kimi-k3', 'kimi-k2.7-code', 'kimi-k2.7-code-highspeed'],
    ),
    // Kimi 国际版（api.moonshot.ai）。
    AiProviderTemplate(
      id: 'kimi-intl',
      name: 'Kimi 国际',
      baseUrl: 'https://api.moonshot.ai/v1',
      defaultModel: 'kimi-k2.6',
      models: ['kimi-k2.6', 'kimi-k3', 'kimi-k2.7-code', 'kimi-k2.7-code-highspeed'],
    ),
    // 通义千问国内版走阿里百炼 OpenAI 兼容面（北京地域通用域名；
    // 业务空间专属域名用户可在接口地址里改）。
    AiProviderTemplate(
      id: 'qwen',
      name: '通义千问 国内',
      baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
      defaultModel: 'qwen3.7-flash',
      models: ['qwen3.7-flash', 'qwen3.7-plus', 'qwen3.7-max', 'qwen3.6-plus'],
    ),
    // 通义千问国际版（新加坡地域 dashscope-intl；Key 只在所属
    // 地域有效，业务空间专属域名用户可在接口地址里改）。
    AiProviderTemplate(
      id: 'qwen-intl',
      name: '通义千问 国际',
      baseUrl: 'https://dashscope-intl.aliyuncs.com/compatible-mode/v1',
      defaultModel: 'qwen3.7-flash',
      models: ['qwen3.7-flash', 'qwen3.7-plus', 'qwen3.7-max', 'qwen3.6-plus'],
    ),
    AiProviderTemplate(id: 'custom', name: '自定义', baseUrl: '', defaultModel: ''),
  ];

  static AiProviderTemplate templateById(String id) => templates.firstWhere((e) => e.id == id, orElse: () => templates.last);

  static bool isKnownProvider(String id) => templates.any((e) => e.id == id);

  /// 可发起对话：接口地址、key、模型齐全。
  bool get isReady => baseUrl.trim().startsWith('http') && apiKey.trim().isNotEmpty && model.trim().isNotEmpty;

  bool get useWhisper => speechEngine == 'whisper';
  bool get useTinyAsr => speechEngine == 'tinyasr';

  /// 本地识别档（TinyASR / Whisper），与云端百炼相对。
  bool get useLocalSpeech => useWhisper || useTinyAsr;

  /// 语音识别是否就绪：百炼填了 Key，或本地模型已下载。
  bool get speechReady => switch (speechEngine) {
    'tinyasr' => AiTinyAsr.installedFlag(tinyasrLanguage),
    'whisper' => AiWhisperAsr.installedFlag(whisperModel),
    _ => bailianApiKey.trim().isNotEmpty,
  };

  String get speechProviderName => switch (speechEngine) {
    'tinyasr' => '本地 TinyASR',
    'whisper' => '本地 Whisper',
    _ => '阿里百炼',
  };

  /// 引擎值归一：只认 whisper / bailian，其余一律 tinyasr（默认）。
  static String normalizeSpeechEngine(String? id) => switch (id) {
    'whisper' => 'whisper',
    'bailian' => 'bailian',
    _ => 'tinyasr',
  };

  AiConfig copyWith({
    String? providerId,
    String? baseUrl,
    String? apiKey,
    String? model,
    String? tavilyKey,
    String? langsearchKey,
    String? searchPriority,
    String? bailianApiKey,
    String? bailianWorkspaceId,
    String? bailianModel,
    String? speechEngine,
    String? whisperModel,
    String? tinyasrLanguage,
    bool? webSearchEnabled,
    bool? floatingEnabled,
    bool? wakeEnabled,
    double? floatingSize,
  }) => AiConfig(
    providerId: providerId ?? this.providerId,
    baseUrl: baseUrl ?? this.baseUrl,
    apiKey: apiKey ?? this.apiKey,
    model: model ?? this.model,
    tavilyKey: tavilyKey ?? this.tavilyKey,
    langsearchKey: langsearchKey ?? this.langsearchKey,
    searchPriority: normalizeSearchPriority(searchPriority ?? this.searchPriority),
    bailianApiKey: bailianApiKey ?? this.bailianApiKey,
    bailianWorkspaceId: bailianWorkspaceId ?? this.bailianWorkspaceId,
    bailianModel: normalizeSpeechModel(bailianModel ?? this.bailianModel),
    speechEngine: normalizeSpeechEngine(speechEngine ?? this.speechEngine),
    whisperModel: (whisperModel ?? this.whisperModel) == 'small' ? 'small' : 'base',
    tinyasrLanguage: AiTinyAsr.normalizeLanguage(tinyasrLanguage ?? this.tinyasrLanguage),
    webSearchEnabled: webSearchEnabled ?? this.webSearchEnabled,
    floatingEnabled: floatingEnabled ?? this.floatingEnabled,
    wakeEnabled: wakeEnabled ?? this.wakeEnabled,
    floatingSize: (floatingSize ?? this.floatingSize).clamp(minFloatingSize, maxFloatingSize),
  );

  // 存储：激活供应商 + 全局项各一键；每家供应商的
  // baseUrl/apiKey/model 存自己的槽 ai_provider_<id>_xxx，互不串。
  static const _activeProviderKey = 'ai_provider_id';
  static const _tavilyKeyKey = 'ai_tavily_key';
  static const _langsearchKeyKey = 'ai_langsearch_key';
  static const _searchPriorityKey = 'ai_search_priority';
  static const _bailianApiKeyKey = 'ai_speech_bailian_api_key';
  static const _bailianWorkspaceIdKey = 'ai_speech_bailian_workspace_id';
  static const _bailianModelKey = 'ai_speech_bailian_model';
  static const _speechEngineKey = 'ai_speech_engine';
  static const _whisperModelKey = 'ai_speech_whisper_model';
  static const _tinyasrLanguageKey = 'ai_speech_tinyasr_language';
  static const _webSearchKey = 'ai_web_search_enabled';
  static const _floatingKey = 'ai_floating_enabled';
  static const _wakeKey = 'ai_wake_enabled';
  static const _floatingSizeKey = 'ai_floating_size';

  /// 配置保存后自增，悬浮层据此刷新开关状态。
  static final ValueNotifier<int> settingsRevision = ValueNotifier(0);
  static String _slotKey(String providerId, String field) => 'ai_provider_${providerId}_$field';

  // 旧版单槽键（所有供应商共用一份，切换串 Key 的根源），迁移后删除。
  static const _legacyBaseUrlKey = 'ai_base_url';
  static const _legacyApiKeyKey = 'ai_api_key';
  static const _legacyModelKey = 'ai_model';

  static Future<AiConfig> load() async => loadSync();

  /// 当前激活供应商的配置（同步读，SpUtil 启动时已初始化）。
  static AiConfig loadSync() {
    _migrateLegacyOnce();
    final activeId = SpUtil.getString(_activeProviderKey, defValue: 'openrouter') ?? 'openrouter';
    return loadProviderSync(isKnownProvider(activeId) ? activeId : 'openrouter');
  }

  /// 读某一家供应商自己的槽；槽里没存过就用模板默认值（Key 为空）。
  static AiConfig loadProviderSync(String providerId) {
    _migrateLegacyOnce();
    final template = templateById(providerId);
    final storedBaseUrl = SpUtil.getString(_slotKey(template.id, 'base_url'), defValue: template.baseUrl) ?? template.baseUrl;
    return AiConfig(
      providerId: template.id,
      baseUrl: storedBaseUrl,
      apiKey: SpUtil.getString(_slotKey(template.id, 'api_key'), defValue: '') ?? '',
      model: SpUtil.getString(_slotKey(template.id, 'model'), defValue: template.defaultModel) ?? template.defaultModel,
      tavilyKey: SpUtil.getString(_tavilyKeyKey, defValue: '') ?? '',
      langsearchKey: SpUtil.getString(_langsearchKeyKey, defValue: '') ?? '',
      searchPriority: normalizeSearchPriority(SpUtil.getString(_searchPriorityKey, defValue: 'langsearch')),
      bailianApiKey: SpUtil.getString(_bailianApiKeyKey, defValue: '') ?? '',
      bailianWorkspaceId: SpUtil.getString(_bailianWorkspaceIdKey, defValue: '') ?? '',
      bailianModel: normalizeSpeechModel(SpUtil.getString(_bailianModelKey, defValue: defaultSpeechModel)),
      speechEngine: normalizeSpeechEngine(SpUtil.getString(_speechEngineKey, defValue: 'tinyasr')),
      whisperModel: SpUtil.getString(_whisperModelKey, defValue: 'base') == 'small' ? 'small' : 'base',
      tinyasrLanguage: AiTinyAsr.normalizeLanguage(SpUtil.getString(_tinyasrLanguageKey, defValue: '')),
      webSearchEnabled: SpUtil.getBool(_webSearchKey, defValue: true) ?? true,
      floatingEnabled: SpUtil.getBool(_floatingKey, defValue: false) ?? false,
      wakeEnabled: SpUtil.getBool(_wakeKey, defValue: false) ?? false,
      floatingSize: (SpUtil.getDouble(_floatingSizeKey, defValue: minFloatingSize) ?? minFloatingSize).clamp(
        minFloatingSize,
        maxFloatingSize,
      ),
    );
  }

  /// 全部供应商各自的配置（设置页切换时按槽回填）。
  static Map<String, AiConfig> loadAllSync() => {for (final t in templates) t.id: loadProviderSync(t.id)};

  /// 旧单槽数据一次性搬进对应供应商的槽：旧供应商还在默认列表里就进
  /// 它自己的槽；已下线的（如硅基流动）进自定义槽，不丢 Key。
  /// 搬完删旧键，之后每家数据完全独立。
  static bool _migrated = false;
  static void _migrateLegacyOnce() {
    if (_migrated) return;
    _migrated = true;
    final legacyKey = SpUtil.getString(_legacyApiKeyKey, defValue: '') ?? '';
    final legacyBaseUrl = SpUtil.getString(_legacyBaseUrlKey, defValue: '') ?? '';
    final legacyModel = SpUtil.getString(_legacyModelKey, defValue: '') ?? '';
    if (legacyKey.isEmpty && legacyBaseUrl.isEmpty && legacyModel.isEmpty) return;
    final legacyProvider = SpUtil.getString(_activeProviderKey, defValue: 'openrouter') ?? 'openrouter';
    final targetId = isKnownProvider(legacyProvider) ? legacyProvider : 'custom';
    // 目标槽已有数据时不覆盖。
    if ((SpUtil.getString(_slotKey(targetId, 'api_key'), defValue: '') ?? '').isEmpty) {
      SpUtil.putString(_slotKey(targetId, 'base_url'), legacyBaseUrl);
      SpUtil.putString(_slotKey(targetId, 'api_key'), legacyKey);
      SpUtil.putString(_slotKey(targetId, 'model'), legacyModel);
      SpUtil.putString(_activeProviderKey, targetId);
    }
    SpUtil.remove(_legacyBaseUrlKey);
    SpUtil.remove(_legacyApiKeyKey);
    SpUtil.remove(_legacyModelKey);
  }

  /// 拉取服务商模型列表（OpenAI 兼容 GET /models），失败返回 null 回落预置。
  static Future<List<String>?> fetchModels({required String baseUrl, required String apiKey}) async {
    final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final url = '$base/models';
    if (!url.startsWith('http') || apiKey.trim().isEmpty) return null;
    try {
      final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 10), receiveTimeout: const Duration(seconds: 15)));
      final resp = await dio.get<dynamic>(url, options: Options(headers: {'Authorization': 'Bearer ${apiKey.trim()}'}));
      final data = resp.data;
      final list = data is Map ? data['data'] : null;
      if (list is! List) return null;
      final ids = <String>{
        for (final e in list)
          if (e is Map && e['id'] is String && (e['id'] as String).isNotEmpty) e['id'] as String,
      }.toList()..sort();
      return ids.isEmpty ? null : ids;
    } catch (_) {
      return null;
    }
  }

  /// 保存本供应商的槽，并把它设为激活供应商；全局项一并存。
  Future<void> save() async {
    await _saveSlot();
    await SpUtil.putString(_activeProviderKey, providerId);
    await SpUtil.putString(_tavilyKeyKey, tavilyKey.trim());
    await SpUtil.putString(_langsearchKeyKey, langsearchKey.trim());
    await SpUtil.putString(_searchPriorityKey, normalizeSearchPriority(searchPriority));
    await _saveSpeech();
    await SpUtil.putBool(_webSearchKey, webSearchEnabled);
    await SpUtil.putBool(_floatingKey, floatingEnabled);
    await SpUtil.putBool(_wakeKey, wakeEnabled);
    settingsRevision.value++;
  }

  Future<void> _saveSpeech() async {
    await SpUtil.putString(_bailianApiKeyKey, bailianApiKey.trim());
    await SpUtil.putString(_bailianWorkspaceIdKey, bailianWorkspaceId.trim());
    await SpUtil.putString(_bailianModelKey, normalizeSpeechModel(bailianModel));
    await SpUtil.putString(_speechEngineKey, normalizeSpeechEngine(speechEngine));
    await SpUtil.putString(_whisperModelKey, whisperModel);
    await SpUtil.putString(_tinyasrLanguageKey, AiTinyAsr.normalizeLanguage(tinyasrLanguage));
  }

  Future<void> _saveSlot() async {
    await SpUtil.putString(_slotKey(providerId, 'base_url'), baseUrl.trim());
    await SpUtil.putString(_slotKey(providerId, 'api_key'), apiKey.trim());
    await SpUtil.putString(_slotKey(providerId, 'model'), model.trim());
  }

  /// 设置页保存：各家草稿分别进自己的槽，激活供应商为当前选中的一家。
  static Future<void> saveAll({
    required String activeProviderId,
    required Iterable<AiConfig> providers,
    required String tavilyKey,
    required String langsearchKey,
    String searchPriority = 'langsearch',
    AiConfig? speechConfig,
    required bool webSearchEnabled,
    bool floatingEnabled = false,
    bool wakeEnabled = false,
    double floatingSize = minFloatingSize,
  }) async {
    for (final config in providers) {
      await config._saveSlot();
    }
    await SpUtil.putString(_activeProviderKey, activeProviderId);
    await SpUtil.putString(_tavilyKeyKey, tavilyKey.trim());
    await SpUtil.putString(_langsearchKeyKey, langsearchKey.trim());
    await SpUtil.putString(_searchPriorityKey, normalizeSearchPriority(searchPriority));
    if (speechConfig != null) await speechConfig._saveSpeech();
    await SpUtil.putBool(_webSearchKey, webSearchEnabled);
    await SpUtil.putBool(_floatingKey, floatingEnabled);
    await SpUtil.putBool(_wakeKey, wakeEnabled);
    await SpUtil.putDouble(_floatingSizeKey, floatingSize.clamp(minFloatingSize, maxFloatingSize));
    settingsRevision.value++;
  }

  /// 设置页「显示 V仔」开关：只改显示状态，不动供应商槽。
  /// 悬浮层靠 settingsRevision 感知关→开并播开启动画。
  static Future<void> setFloatingEnabled(bool enabled) async {
    await SpUtil.putBool(_floatingKey, enabled);
    settingsRevision.value++;
  }

  /// 设置页「开启语音唤醒」开关：只改唤醒状态，不动供应商槽。
  static Future<void> setWakeEnabled(bool enabled) async {
    await SpUtil.putBool(_wakeKey, enabled);
    settingsRevision.value++;
  }

  /// 悬浮按钮大小（设置页滑杆，64 起调大）。
  static Future<void> setFloatingSize(double size) async {
    await SpUtil.putDouble(_floatingSizeKey, size.clamp(minFloatingSize, maxFloatingSize));
    settingsRevision.value++;
  }
}

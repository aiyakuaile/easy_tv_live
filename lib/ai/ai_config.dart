import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:sp_util/sp_util.dart';

/// AI 服务商模板。默认仅 OpenRouter / OpenCode Zen / OpenCode Go，
/// 外加一个自定义供应商（任意 OpenAI 兼容接口）。
class AiProviderTemplate {
  final String id;
  final String name;
  final String baseUrl;
  final String defaultModel;

  /// 预置常用模型下拉列表（首个为默认）；自定义为空，只走手填/拉取。
  final List<String> models;

  /// 模型列表接口与 baseUrl 不同源时单独指定（如 OpenCode 的
  /// /inference/v1/models 不在 /inference/openai/v1 之下）；空则用
  /// `$baseUrl/models`。
  final String modelsUrl;

  const AiProviderTemplate({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.defaultModel,
    this.models = const [],
    this.modelsUrl = '',
  });
}

/// V仔配置。每个供应商一份独立数据（接口地址/Key/模型各自存槽），
/// 切换供应商只换槽，绝不把上一家的 Key/模型带过去。
/// Tavily Key 与联网开关是全局项，不属于任何供应商。
/// apiKey/tavilyKey 只存本地 SpUtil，不进日志、不回传。
class AiConfig {
  final String providerId;
  final String baseUrl;
  final String apiKey;
  final String model;

  /// Tavily 联网检索 key，可空（空则只用免费检索）。全局共享。
  final String tavilyKey;

  /// 是否允许联网找源（find_sources_online）。默认开，用户可关。全局共享。
  final bool webSearchEnabled;

  /// 显示 AI 悬浮窗（全局 GrokBot，吸附边缘收小条）。默认关。
  final bool floatingEnabled;

  /// 开启语音唤醒（「你好V仔」，前台常听）。默认关。
  final bool wakeEnabled;

  const AiConfig({
    this.providerId = 'openrouter',
    this.baseUrl = 'https://openrouter.ai/api/v1',
    this.apiKey = '',
    this.model = 'meta-llama/llama-3.3-70b-instruct:free',
    this.tavilyKey = '',
    this.webSearchEnabled = true,
    this.floatingEnabled = false,
    this.wakeEnabled = false,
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
    // OpenCode Zen：按量付费目录，OpenAI 兼容面在 /inference/openai/v1，
    // 模型列表在 /inference/v1/models。预置只放走 chat/completions 的模型。
    AiProviderTemplate(
      id: 'opencode-zen',
      name: 'OpenCode Zen',
      baseUrl: 'https://opencode.ai/inference/openai/v1',
      defaultModel: 'deepseek-v4-flash',
      models: ['deepseek-v4-flash', 'deepseek-v4-pro', 'glm-5.2', 'kimi-k2.6', 'minimax-m2.7', 'grok-4.5'],
      modelsUrl: 'https://opencode.ai/inference/v1/models',
    ),
    // OpenCode Go：订阅制开放模型，OpenAI 兼容面在 /inference/go/openai/v1，
    // 模型列表在 /inference/go/v1/models。
    AiProviderTemplate(
      id: 'opencode-go',
      name: 'OpenCode Go',
      baseUrl: 'https://opencode.ai/inference/go/openai/v1',
      defaultModel: 'glm-5.1',
      models: ['glm-5.1', 'deepseek-v4-pro', 'kimi-k2.7-code', 'kimi-k2.6', 'mimo-v2.5-pro'],
      modelsUrl: 'https://opencode.ai/inference/go/v1/models',
    ),
    AiProviderTemplate(id: 'custom', name: '自定义', baseUrl: '', defaultModel: ''),
  ];

  static AiProviderTemplate templateById(String id) => templates.firstWhere((e) => e.id == id, orElse: () => templates.last);

  static bool isKnownProvider(String id) => templates.any((e) => e.id == id);

  /// 可发起对话：接口地址、key、模型齐全。
  bool get isReady => baseUrl.trim().startsWith('http') && apiKey.trim().isNotEmpty && model.trim().isNotEmpty;

  AiConfig copyWith({
    String? providerId,
    String? baseUrl,
    String? apiKey,
    String? model,
    String? tavilyKey,
    bool? webSearchEnabled,
    bool? floatingEnabled,
    bool? wakeEnabled,
  }) => AiConfig(
    providerId: providerId ?? this.providerId,
    baseUrl: baseUrl ?? this.baseUrl,
    apiKey: apiKey ?? this.apiKey,
    model: model ?? this.model,
    tavilyKey: tavilyKey ?? this.tavilyKey,
    webSearchEnabled: webSearchEnabled ?? this.webSearchEnabled,
    floatingEnabled: floatingEnabled ?? this.floatingEnabled,
    wakeEnabled: wakeEnabled ?? this.wakeEnabled,
  );

  // 存储：激活供应商 + 全局项各一键；每家供应商的
  // baseUrl/apiKey/model 存自己的槽 ai_provider_<id>_xxx，互不串。
  static const _activeProviderKey = 'ai_provider_id';
  static const _tavilyKeyKey = 'ai_tavily_key';
  static const _webSearchKey = 'ai_web_search_enabled';
  static const _floatingKey = 'ai_floating_enabled';
  static const _wakeKey = 'ai_wake_enabled';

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
    return AiConfig(
      providerId: template.id,
      baseUrl: SpUtil.getString(_slotKey(template.id, 'base_url'), defValue: template.baseUrl) ?? template.baseUrl,
      apiKey: SpUtil.getString(_slotKey(template.id, 'api_key'), defValue: '') ?? '',
      model: SpUtil.getString(_slotKey(template.id, 'model'), defValue: template.defaultModel) ?? template.defaultModel,
      tavilyKey: SpUtil.getString(_tavilyKeyKey, defValue: '') ?? '',
      webSearchEnabled: SpUtil.getBool(_webSearchKey, defValue: true) ?? true,
      floatingEnabled: SpUtil.getBool(_floatingKey, defValue: false) ?? false,
      wakeEnabled: SpUtil.getBool(_wakeKey, defValue: false) ?? false,
    );
  }

  /// 全部供应商各自的配置（设置页切换时按槽回填）。
  static Map<String, AiConfig> loadAllSync() => {for (final t in templates) t.id: loadProviderSync(t.id)};

  /// 旧单槽数据一次性搬进对应供应商的槽：旧供应商还在默认列表里就进
  /// 它自己的槽；已下线的（硅基流动/DeepSeek）进自定义槽，不丢 Key。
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
  /// [modelsUrl] 非空时用它（OpenCode 列表接口不在 baseUrl 之下）。
  static Future<List<String>?> fetchModels({required String baseUrl, required String apiKey, String modelsUrl = ''}) async {
    final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final url = modelsUrl.trim().isNotEmpty ? modelsUrl.trim() : '$base/models';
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
    await SpUtil.putBool(_webSearchKey, webSearchEnabled);
    await SpUtil.putBool(_floatingKey, floatingEnabled);
    await SpUtil.putBool(_wakeKey, wakeEnabled);
    settingsRevision.value++;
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
    required bool webSearchEnabled,
    bool floatingEnabled = false,
    bool wakeEnabled = false,
  }) async {
    for (final config in providers) {
      await config._saveSlot();
    }
    await SpUtil.putString(_activeProviderKey, activeProviderId);
    await SpUtil.putString(_tavilyKeyKey, tavilyKey.trim());
    await SpUtil.putBool(_webSearchKey, webSearchEnabled);
    await SpUtil.putBool(_floatingKey, floatingEnabled);
    await SpUtil.putBool(_wakeKey, wakeEnabled);
    settingsRevision.value++;
  }
}

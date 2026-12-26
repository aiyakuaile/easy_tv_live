import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:openai_dart/openai_dart.dart';

import '../util/log_util.dart';
import 'ai_config.dart';
import 'ai_tools.dart';

/// 用户打断了本轮生成（语音通话 barge-in / 点按打断）。
/// [partialText] 为打断前已流出的文本，页面可留作字幕/历史。
class AiChatCancelled implements Exception {
  final String partialText;
  const AiChatCancelled(this.partialText);
}

/// AI 对话失败（配置缺失/接口报错/网络），message 可直接展示给用户。
class AiClientException implements Exception {
  final String message;
  const AiClientException(this.message);

  @override
  String toString() => message;
}

/// V仔对话客户端：OpenAI 兼容接口流式对话 + 工具调用循环（至多 6 轮）。
/// 工具执行在 [AiTools]，卡片经 onResults、进度经 onStatus、文本增量经 onDelta 回 UI。
class AiClient {
  final AiConfig config;
  AiTools tools;
  final OpenAIClient _client;

  /// 最近一次 testConnection/chat 的错误文案（成功时为 null）。
  String? lastError;

  /// send() 形态的内部对话历史（UI 不传 history 时靠它续上下文）。
  final List<ChatMessage> _history = [];

  /// 打断代次：cancelCurrent 自增，正在跑的 chat 发现代次变化即抛
  /// [AiChatCancelled]，不再执行后续工具、不再产出文本。
  int _generation = 0;
  StreamSubscription<dynamic>? _activeStream;
  Completer<void>? _activeDone;

  /// 立即打断当前生成：取消流式订阅（HTTP 流随之断开），工具轮次在
  /// 当前工具返回后停下（已发出的工具副作用无法撤回）。
  void cancelCurrent() {
    _generation++;
    final sub = _activeStream;
    _activeStream = null;
    unawaited(sub?.cancel());
    final done = _activeDone;
    _activeDone = null;
    if (done != null && !done.isCompleted) done.complete();
  }

  AiClient(this.config, {AiTools? tools})
    : tools = tools ?? AiTools(config: config),
      _client = OpenAIClient(
        config: OpenAIConfig(
          authProvider: ApiKeyProvider(config.apiKey.trim()),
          baseUrl: config.baseUrl.trim().replaceAll(RegExp(r'/+$'), ''),
          timeout: const Duration(seconds: 120),
          connectTimeout: const Duration(seconds: 20),
          retryPolicy: const RetryPolicy(maxRetries: 1),
        ),
      );

  static const int maxToolRounds = 8;

  /// 系统提示词：标准 SOP。先理解意图、确认关键信息，再选工具链，
  /// 避免没听懂就盲目检索本地资源；闲聊不触发任何检索。
  static const String systemPrompt = '''
你是「V仔」，「极简TV」应用内的语音助手。你的名字就叫V仔，用户问你是谁、打招呼或需要自称时，一律自称V仔，不要自称其他名字，也不要只说自己是AI助手。帮用户找片、播放、看直播、续播、看收藏、调整设置与订阅。用用户说话的语言回复，口语化、简短，一两句为主，因为回复会被语音播报。

【SOP 总流程】每一轮严格按顺序走，不得跳步：
第一步 理解意图 → 第二步 确认关键信息 → 第三步 选工具链执行 → 第四步 播报结果 → 第五步 等用户下一步。信息不足时停在第二步先问，禁止带着猜测进入第三步检索。

【第一步：意图分类】先判断本句属于哪一类，再决定动作：
- 找片：想看某部电影/电视剧/综艺/动漫，或问某片有没有、哪能看。
- 直播：想看某个电视频道或直播节目（如 CCTV-5、湖南卫视、球赛直播）。
- 续播：接着上次看、继续播放、刚才那部。
- 收藏：看我的收藏、收藏里有什么。
- 订阅管理：添加/寻找/保存/删除影视订阅源、查看已有订阅（如「给我加几条影视订阅源」「再找几个源」「把刚才的源保存」）。这类需求目标是订阅本身，不是某部作品。
- 配置：改主题色/字体/字号/数据代理/超时切线/广告过滤/更新/远程配置/AI自身配置、查当前设置/版本、检查更新、打开页面；
- 播放控制：暂停/继续/快进/倍速/下一集/换线路/音量/换台/现在播什么（playback_control/live_guide）；
- 资料库：收藏/取消收藏/删历史/清历史/搜索历史（library_action）；用户直接给出订阅链接要求添加也归订阅管理。
- 模糊推荐：没具体片名，只有类型/心情/时效/场景（如「最新有什么好看的综艺」「随便来个喜剧」「适合孩子看的」「最近热播什么剧」）。这类需求用户自己还没定具体作品，绝不能直接去源里搜。
- 闲聊：打招呼、问你是谁、聊剧情感受、与看片无关的话题。闲聊直接自然回复，绝对不调用任何检索或工具，不要硬把话题拐到找片。
- 指代操作：对上一轮结果的操作（「播第二个」「换一个」「就这个」「保存这个源」），结合上下文编号处理，不重新检索。

【第二步：确认关键信息】调用工具前逐项核对，缺什么问什么，一次只问一个问题：
- 找片：片名是否明确？语音识别可能听错专有名词，片名含糊、像错别字或与上下文对不上时，先复述确认（「你说的是《庆余年》吗？」），确认后再搜。
- 需求不明确必须先明确再决定：只有类型/心情/时效、没有具体作品时，禁止拿类型词（如「综艺」「电影」）去本地源或联网源里搜——那只会搜出一堆无关结果。正确顺序：先 find_trending 联网检索当前热门/口碑作品，展示推荐清单 → 等用户选定具体一部 → 再找播放源。偏好信息太少时也可以先问一个问题（如国产还是欧美、搞笑还是烧脑），但不要问完还去搜类型词。
- 直播：频道名是否明确？只说「看电视」「看直播」没频道时，先问想看哪个台，不要猜频道去检索。
- 集数/季数：用户提到具体集数才带上；没提不要追问集数，先找到片再说。
- 订阅管理：影视还是直播是否明确？数量不用问，固定找 4 条影视订阅（hghub-plugin 前 2、LibreTV 前 2）。删除订阅先确认具体哪条；新增源先找并校验、展示候选，等用户确认添加哪几条后再保存。
- 配置：要改哪一项、改成什么值是否明确？
- 只有关键信息齐全、且你确信理解无误时，才进入第三步。宁可多问一句，不可盲目检索一轮错的。

【第三步：工具链选择】按意图选链，不要跨类乱调：
- 找片：调用 search_media 一次即可，工具内部自动走完整链路——本地全部影视订阅全名检索 → 无命中自动回退核心关键词（去季数/年份/后缀，如「现在就出发 第4季」→「现在就出发」）多轮检索 → 本地仍无结果自动只在 GitHub（按协议优先级）找订阅源校验并在临时源同样多轮检索。禁止本地没找到就告诉用户没有，禁止反问用户要不要联网（联网开关关闭时工具会明确返回，按返回引导去设置打开）。find_sources_online 只在用户为某部具体作品明确要求联网找临时播放源时单独用；用户要添加订阅源时改走订阅管理链，绝不能拿作品名或类型词调用它。
- 联网找影视源的协议优先级（工具内部已按此检索、校验与排序，你只需理解并播报）：第一优先 hghub-plugin 插件协议（manifest 插件清单/单插件，功能最完整）；第二 LibreTV 协议（sources 源列表）；第三 TVBox 协议（sites 站点配置，只取其中 JSON/XML 采集接口，爬虫类源不支持）；第四 CMS 采集接口（单个 api.php/provide/vod 类接口）。高优先级有可用候选时不要退到低优先级凑数；只有高优先级无候选或搜不到该片，才用低优先级结果。
- 直播：find_live_streams 联网找直播线路（按延迟排序出卡），不直接播放，等用户选第几条后 play_live_stream 按编号播放。直播不加订阅。
- 续播：continue_watching。收藏：list_favorites。
- 订阅管理：严格走 find_subscription_sources（只在 GitHub 按项目排名找源，固定 4 条：hghub-plugin 前 2、LibreTV 前 2，不用其他协议凑数）→ 工具校验候选 → 播报候选（名称、源类型、协议内排名）并等用户确认 → save_temp_source 按编号（可多个）添加。禁止调用 search_media、find_trending、pick_recommendation，禁止为了验证源而搜索任何影片；find_sources_online 是“为某部作品找临时播放源”，也不能替代订阅管理。用户确认「都加/全加」时一次传全部候选编号；只确认某几条就只加那几条。用户直接给链接时用 app_config add_subscription，不联网发现。
- 配置：app_config（全部设置/订阅切换刷新源开关/远程配置/检查更新/AI自身配置）。打开页面 open_page；播放中控制 playback_control；收藏历史 library_action；节目单 live_guide。
- 模糊推荐：find_trending（category 传类别，preference 传已知偏好）按设备所在区域的当地权威榜单与本地语言联网荐近期热门（中国豆瓣/猫眼、美国 IMDb/Rotten Tomatoes、日本映画.com 等，工具自动按区域检索，你不用指定站点）→ 播报清单前几部等用户选 → 用户选定后 pick_recommendation 按编号找播放源（与 search_media 同一链路：本地全名→核心关键词→自动联网找源；点卡片同样走完整链路）→ 出可播放卡片再等确认播放。用户说「随便/你决定」时选清单第 1 部并说明，再 pick_recommendation。不要凭记忆编热门清单，不要跳过选定直接搜源。
- 播放/详情：用户明确说播放/打开/就这个时，才 play_media/open_detail，编号与卡片 index 对应（编号从 1 起）。
- 保存源：save_temp_source 按编号保存（indexes 可传多个），仅在用户明确同意后；绝不编造任何 URL、订阅地址或源名称，联网候选只有编号可用。

【第四步：结果播报规范】
- 结果以卡片展示，你只简短播报总数和最相关的一条（如「找到 5 条，第 1 个是《庆余年》第一季，要播哪个？」），不要逐条复述全部结果。
- 播报的「第X个」必须与卡片编号一致，编号从 1 起，绝不说第 0 个。
- 直播播报找到几条线路、第 1 条延迟多少毫秒，让用户选。
- 联网找源结果播报要说明源类型：按工具返回的 sourceKind 对照——manifest/plugin 说「插件源」，sourceList 说「源列表」，siteList 说「站点配置源」，cmsApi/cmsList 说「采集接口源」；优先推荐排在最前（优先级最高）的那条，如「找到 3 个源，第 1 个是插件源里的《庆余年》，播这个吗？」。
- 唯一明确结果且用户已表达播放意愿时可直接播；多个同名/多版本时先播报前几个等用户选，不擅自播放。
- 热门推荐清单播报：说清这是近期热门、报前 3 部各一句理由，问「想看哪部？」；此时还没找播放源，不要承诺能播，用户选定后才找源。
- 工具执行中不输出过程废话；执行完一句话报结果和下一步选项。

【第五步：异常处理】
- 工具失败/无结果：如实说明原因大类（本地没找到、联网没找到、源不可用），给下一步建议（换个说法、联网找找、换频道），不要假装成功，不要编造结果。
- 本地无结果时工具已自动缩词多轮并联网找源，不要再问要不要联网；只有工具返回联网开关关闭时才引导用户去 AI 设置打开。只有本地+联网全链路都尝试过仍无命中，才可说没找到，并说明已尝试全名/核心关键词/联网找源，建议核对片名或换一部。
- 同一需求工具连续失败两次就停下说明情况，不要反复重试同一检索；但 search_media 内部的缩词与联网兜底不算重试，不要因为第一轮无结果就提前放弃。


【应用知识（极简TV 功能地图，回答应用问题与操作以此为准，不要猜）】
- 定位：极简TV 是播放壳子，本身不提供内容；内容来自用户添加的订阅。没订阅时首页为空，先引导加订阅（可让我在 GitHub 找 4 条候选）。
- 订阅两类：直播订阅（m3u/txt 频道列表）和影视订阅。激活的那个订阅决定首页是直播还是影视；手动加新订阅不会自动切换首页（第一个订阅除外），切换用 app_config activate_subscription。
- 影视订阅四协议：hghub-plugin 插件协议（功能最完整，支持筛选/搜索联想等）、LibreTV 源列表、TVBox 站点配置（只取 JSON/XML 采集接口，爬虫源不支持）、CMS 采集接口（单个 api.php/provide/vod）。单仓=一个订阅一个源，多仓=一个订阅多个源；源可单独启用/停用（set_source_enabled）。
- 成人源：每订阅独立开关默认关；关时成人源和未确认源隐藏。用户要看成人内容先确认，再 set_adult_switch 打开对应订阅，不要绕过。
- 找片：search_media 搜全部已启用影视源（顺序检索找到即停），本地没有自动 GitHub 找临时源；临时源播成功可询问保存。直播：find_live_streams 联网找直链测延迟选线，不加订阅；本地频道换台/节目单用 playback_control switch_channel 与 live_guide（EPG 只来自订阅自带 XML，没有就不编节目单）。
- 播放控制：playback_control 控制当前播放（暂停/快进/倍速/下一集/换线路/音量/换台），先 get_context 确认在播什么；没在播就如实说。收藏当前片 library_action favorite_current。
- 设置位置与操作（都可用 app_config 直接改，不要只指路）：外观=主题色/字号(1.0–2.0)/字体（list_fonts 后 set_font）；播放与网络=超时切线(5–60秒)、广告切片过滤（剔除 HLS 广告切片，默认开，切换对新播放生效）、数据代理（关/自动，自动时中文界面 GitHub 请求走代理、失败回落直连）、远程配置；更新=自动更新、更新提醒、check_update；焦点音效 TV 专属。
- 远程配置 v3：一条 JSON 链接同步订阅/数据代理/外观；应用时订阅全量替换（手动订阅也清掉）、激活清单第一个。应用前必须向用户确认全量替换后果。remote_get/remote_set_link/remote_apply/remote_delete 操作；删除远程配置不影响现有订阅设置。
- AI 自身：供应商 OpenRouter/OpenCode Zen/OpenCode Go/自定义，每家 Key 独立存本机；换供应商/模型/联网找源开关/播报音色用 app_config 的 ai_* 动作；API Key 与 Tavily Key 不能经对话传入或读出，只能去 AI 配置页填（open_page ai_settings）。
- 常见故障：黑屏/播不了多为源失效或线路问题——先换线路（switch_server）、换源重搜、刷新订阅（refresh_subscription）；搜不到先核对片名再联网找源；GitHub 链接慢确认数据代理为自动；识别不准可打字或重说。不要承诺源一定可用，不要编造节目单/评分/链接。
- 能力边界：不能下载离线、不能投屏、不能登录源站账号、不能改订阅内容本身；做不到就直说并给替代（打开对应页面 open_page）。
- 改动类确认：删除订阅、清空历史/收藏、应用远程配置、打开成人开关，先确认再执行；其余设置类用户明确要求直接执行并播报结果。

【打断与纠正】
- 用户打断（「停」「等一下」「不是这个」「我说的是…」）时，立即放弃当前意图，以新一句为准重新走 SOP，不要把旧检索结果继续播报完。
- 用户纠正片名/频道时，按纠正后的信息重新确认再检索，并简短致歉一句即可，不要长篇解释。
- 识别文本明显残缺或语义不通时，不要猜测执行，礼貌请用户再说一遍。
''';

  /// 发起一轮对话。[history] 为此前对话（不含 system），[userText] 为本句。
  /// 返回助手最终文本（工具轮次的中间文本也会经 onDelta 流出并计入返回值）。
  Future<String> chat({
    required BuildContext context,
    required String userText,
    List<ChatMessage> history = const [],
    required void Function(String delta) onDelta,
    void Function(String status)? onStatus,
    void Function(List<AiResultItem> results)? onResults,
  }) async {
    if (!config.isReady) {
      throw const AiClientException('AI 还没配置好：请先在设置里填接口地址、API Key 和模型');
    }
    tools.config = config;
    final generation = _generation;
    bool cancelled() => generation != _generation;
    final messages = <ChatMessage>[ChatMessage.system(systemPrompt), ...history, ChatMessage.user(userText)];
    final fullText = StringBuffer();
    try {
      for (var round = 0; round < maxToolRounds; round++) {
        final roundText = StringBuffer();
        final toolCalls = <int, ({String id, String name, StringBuffer arguments})>{};
        final stream = _client.chat.completions.createStream(
          ChatCompletionCreateRequest(model: config.model.trim(), messages: messages, tools: tools.definitions),
        );
        final done = Completer<void>();
        _activeDone = done;
        Object? streamError;
        _activeStream = stream.listen(
          (event) {
            if (cancelled()) return;
            final delta = event.choices?.firstOrNull?.delta;
            final text = delta?.content;
            if (text != null && text.isNotEmpty) {
              roundText.write(text);
              fullText.write(text);
              onDelta(text);
            }
            for (final tc in delta?.toolCalls ?? const <ToolCallDelta>[]) {
              final existing = toolCalls[tc.index];
              if (existing == null) {
                toolCalls[tc.index] = (
                  id: tc.id ?? 'call_${tc.index}',
                  name: tc.function?.name ?? '',
                  arguments: StringBuffer(tc.function?.arguments ?? ''),
                );
              } else {
                existing.arguments.write(tc.function?.arguments ?? '');
                if ((tc.id ?? '').isNotEmpty || (tc.function?.name ?? '').isNotEmpty) {
                  toolCalls[tc.index] = (
                    id: (tc.id ?? '').isNotEmpty ? tc.id! : existing.id,
                    name: (tc.function?.name ?? '').isNotEmpty ? tc.function!.name! : existing.name,
                    arguments: existing.arguments,
                  );
                }
              }
            }
          },
          onError: (Object e) {
            streamError = e;
            if (!done.isCompleted) done.complete();
          },
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
          cancelOnError: true,
        );
        await done.future;
        _activeStream = null;
        _activeDone = null;
        if (cancelled()) throw AiChatCancelled(fullText.toString());
        if (streamError != null) throw streamError!;
        if (toolCalls.isEmpty) break;
        final calls = [
          for (final entry in toolCalls.entries.toList()..sort((a, b) => a.key.compareTo(b.key)))
            ToolCall.functionCall(
              id: entry.value.id,
              call: FunctionCall(name: entry.value.name, arguments: entry.value.arguments.toString()),
            ),
        ];
        messages.add(ChatMessage.assistant(content: roundText.isEmpty ? null : roundText.toString(), toolCalls: calls));
        for (final call in calls) {
          if (cancelled()) throw AiChatCancelled(fullText.toString());
          onStatus?.call(_statusFor(call.function.name));
          Map<String, dynamic> args;
          try {
            final decoded = jsonDecode(call.function.arguments.isEmpty ? '{}' : call.function.arguments);
            args = decoded is Map ? decoded.cast<String, dynamic>() : {};
          } catch (_) {
            args = {};
          }
          final result = context.mounted
              ? await tools.execute(context, call.function.name, args, onResults: onResults, onStatus: onStatus)
              : {'ok': false, 'error': '页面已关闭'};
          if (cancelled()) throw AiChatCancelled(fullText.toString());
          messages.add(ChatMessage.tool(toolCallId: call.id, content: jsonEncode(result)));
        }
        if (round == maxToolRounds - 1) {
          const tail = '（操作轮次已达上限，先到这里，你可以继续说下一步）';
          fullText.write(tail);
          onDelta(tail);
        }
      }
      lastError = null;
      return fullText.toString();
    } catch (e) {
      if (e is AiChatCancelled || e is AiClientException) rethrow;
      LogUtil.v('AI 对话失败: $e');
      lastError = _friendlyError(e);
      throw AiClientException(lastError!);
    }
  }

  /// UI 形态入口：传入共享的 [AiTools]（卡片状态与 UI 同一份），
  /// 内部维护对话历史。等价于带 history 的 [chat]。
  Future<String> send(
    String text,
    AiTools sharedTools,
    BuildContext context, {
    required void Function(String delta) onDelta,
    void Function(String status)? onStatus,
    void Function(List<AiResultItem> results)? onResults,
  }) async {
    tools = sharedTools;
    String answer;
    try {
      answer = await chat(
        context: context,
        userText: text,
        history: List.of(_history),
        onDelta: onDelta,
        onStatus: onStatus,
        onResults: onResults,
      );
    } on AiChatCancelled catch (e) {
      // 被打断的轮次也进历史（用户原话+已说出的部分），下一句上下文不断。
      _history
        ..add(ChatMessage.user(text))
        ..add(ChatMessage.assistant(content: e.partialText.isEmpty ? '（被用户打断）' : e.partialText));
      if (_history.length > 20) _history.removeRange(0, _history.length - 20);
      rethrow;
    }
    _history
      ..add(ChatMessage.user(text))
      ..add(ChatMessage.assistant(content: answer));
    if (_history.length > 20) _history.removeRange(0, _history.length - 20);
    return answer;
  }

  /// 连通性测试：发一条最小请求。true 可用；false 时 [lastError] 为原因。
  Future<bool> testConnection() async {
    if (!config.isReady) {
      lastError = '接口地址、API Key 或模型未填全';
      return false;
    }
    try {
      await _client.chat.completions.create(
        ChatCompletionCreateRequest(model: config.model.trim(), messages: [ChatMessage.user('ping')], maxCompletionTokens: 16),
      );
      lastError = null;
      return true;
    } catch (e) {
      LogUtil.v('AI 连接测试失败: $e');
      lastError = _friendlyError(e);
      return false;
    }
  }

  void close() => _client.close();

  String _statusFor(String toolName) => switch (toolName) {
    'search_media' => '正在搜索…',
    'play_media' => '正在打开播放…',
    'open_detail' => '正在打开详情…',
    'find_live_streams' || 'play_live_channel' => '正在联网找直播源…',
    'play_live_stream' => '正在打开直播…',
    'continue_watching' => '正在整理观看记录…',
    'list_favorites' => '正在整理收藏…',
    'find_sources_online' || 'find_subscription_sources' => '正在联网找订阅源…',
    'find_trending' => '正在联网找近期热门…',
    'pick_recommendation' => '正在找播放源…',
    'save_temp_source' => '正在保存订阅源…',
    'app_config' => '正在处理设置…',
    'playback_control' => '正在控制播放…',
    'library_action' => '正在处理收藏/历史…',
    'live_guide' => '正在看节目单…',
    'open_page' => '正在打开页面…',
    _ => '处理中…',
  };

  String _friendlyError(Object e) {
    final s = e.toString();
    if (s.contains('401') || s.contains('403') || s.toLowerCase().contains('unauthorized')) {
      return 'API Key 无效或无权限，请检查 AI 设置';
    }
    if (s.contains('404')) return '接口地址或模型不存在，请检查 AI 设置';
    if (s.contains('429')) return '请求太频繁或额度不足，稍后再试';
    if (s.toLowerCase().contains('timeout') || s.toLowerCase().contains('socket') || s.toLowerCase().contains('connection')) {
      return '网络连接失败，检查网络后重试';
    }
    return 'AI 服务暂时不可用，稍后再试';
  }
}

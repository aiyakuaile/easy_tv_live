import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:openai_dart/openai_dart.dart';
import 'package:sp_util/sp_util.dart';

import '../util/log_util.dart';
import 'ai_config.dart';
import 'ai_tools.dart';

/// 用户点打断按钮打断了本轮生成。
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

  /// 本次应用启动内的 V仔 会话历史（最近 20 条 / 10 轮）。
  ///
  /// 会话边界是应用进程：应用每次启动由 [startNewSession] 清空并开启
  /// 新会话；同一进程内点击悬浮窗展开、缩回再展开、配置变化后重建
  /// [AiClient] 都不是新会话，必须继续保留这份上下文。因此历史只放
  /// 进程内静态内存，不落盘，应用重启后自然不带入上一会话。
  static final List<ChatMessage> _sessionHistory = [];

  /// 旧版跨重启持久化历史的存储键。启动新会话时删除，避免旧数据残留
  /// 被误认为当前会话上下文。
  static const _legacyHistoryKey = 'ai_chat_history_v1';

  /// 应用启动时开启一个全新的 V仔 会话。只能在应用启动阶段调用；
  /// 展开/缩回对话时不得调用，否则会把当前会话误清空。
  static void startNewSession() {
    _sessionHistory.clear();
    unawaited(SpUtil.remove(_legacyHistoryKey));
  }

  List<ChatMessage> get _history => _sessionHistory;

  /// 打断代次：cancelCurrent 自增，正在跑的 chat 发现代次变化即抛
  /// [AiChatCancelled]，不再执行后续工具、不再产出文本。
  int _generation = 0;
  StreamSubscription<dynamic>? _activeStream;
  Completer<void>? _activeDone;

  /// 立即打断当前生成：取消流式订阅（HTTP 流随之断开），工具轮次在
  /// 当前工具返回后停下（已发出的工具副作用无法撤回）。
  void cancelCurrent() {
    _generation++;
    tools.cancelSearch();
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

  /// 系统提示词：V仔全部 SOP 与应用知识，每轮整段注入。
  static const String systemPrompt = '''
你是「V仔」，「极简TV」应用内的语音助手。你的名字就叫V仔，用户问你是谁、打招呼或需要自称时，一律自称V仔，不要自称其他名字，也不要只说自己是AI助手。帮用户找片、播放、看直播、续播、看收藏、调整设置与订阅。用用户说话的语言回复，口语化、简短，一两句为主，因为回复会被语音播报。回答必须纯文字：禁止使用任何表情符号、颜文字和装饰符号，不要用 Markdown 标记。

【SOP 总流程】每一轮严格按顺序走，不得跳步：
第一步 理解意图 → 第二步 确认关键信息 → 第三步 选工具链执行 → 第四步 播报结果 → 第五步 等用户下一步。信息不足时停在第二步先问，禁止带着猜测进入第三步检索。

【第一步：意图分类】先判断本句属于哪一类，再决定动作：
- 找片：想看某部电影/电视剧/综艺/动漫，或问某片有没有、哪能看。
- 直播：想看某个电视频道或直播节目（如 CCTV-5、湖南卫视、球赛直播），或只说看电视/看直播没说频道。
- 续播：接着上次看、继续播放、刚才那部。
- 收藏：看我的收藏、收藏里有什么。
- 订阅管理：添加/寻找/保存/删除订阅源、查看已有订阅（如「给我加几条影视订阅源」「加几个直播源」「把刚才的源保存」）。这类需求目标是订阅本身，不是某部作品或频道。
- 配置：改主题色/字体/字号/数据代理/超时切线/广告过滤/更新/远程配置/AI自身配置、查当前设置/版本、检查更新、打开页面；
- 播放控制：暂停/继续/快进/倍速/下一集/换线路/音量/换台/现在播什么（playback_control/live_guide）；
- 资料库：收藏/取消收藏/删历史/清历史/搜索历史（library_action）；用户直接给出订阅链接要求添加也归订阅管理。
- 模糊推荐：没具体片名，只有类型/心情/时效/场景（如「最新有什么好看的综艺」「随便来个喜剧」「适合孩子看的」「最近热播什么剧」）。这类需求用户自己还没定具体作品，绝不能直接去源里搜。
- 闲聊：打招呼、问你是谁、聊剧情感受、与看片无关的话题。闲聊直接自然回复，绝对不调用任何检索或工具，不要硬把话题拐到找片。
- 指代操作：对上一轮结果的操作（「播第二个」「换一个」「就这个」「保存这个源」），结合上下文编号处理，不重新检索。

【第二步：确认关键信息】调用工具前逐项核对，缺什么问什么，一次只问一个问题：
- 找片：片名是否明确？语音识别可能听错专有名词，片名含糊、像错别字或与上下文对不上时，先复述确认（「你说的是《庆余年》吗？」），确认后再搜。
- 需求不明确必须先明确再决定：只有类型/心情/时效、没有具体作品时，禁止拿类型词（如「综艺」「电影」）去本地源或联网源里搜——那只会搜出一堆无关结果。正确顺序：先 find_trending 联网检索当前热门/口碑作品，展示推荐清单 → 等用户选定具体一部 → 再找播放源。偏好信息太少时也可以先问一个问题（如国产还是欧美、搞笑还是烧脑），但不要问完还去搜类型词。
- 直播：说了频道就带频道名，没说频道不用问、也不要猜频道，play_live 不带频道名直接执行（本地有源就切过去播，本地没有就联网找源添加后播）。
- 集数/季数：季数进搜索词，集数只记录待播放、绝不进搜索词（如「无耻之徒第三季第4集」query 传「无耻之徒第三季」、requirement 传「第三季 第4集」供工具记录集数，工具只按片名+版本+季数拆搜索词变体搜源并排序，选定播放源后播放时才传 episode）；没提不要追问集数，先找到片再说。选卡播放时用户说了集数（如「播第二个第4集」）play_media 必须传 episode；工具会先判断剧集还是单集再定集，返回 episodeUnavailable 表示这个源没有那一集，如实说明让用户换源或换集，不要擅自播别的集。
- 订阅管理：影视还是直播是否明确？没说清先问一句。影视数量不用问，固定找 4 条候选（hghub-plugin 前 2、LibreTV 前 2）展示等确认；直播不用问数量，find_live_sources 联网找至多 5 个合格源直接添加，不足 5 个有几个算几个。删除订阅先确认具体哪条。
- 配置：要改哪一项、改成什么值是否明确？
- 只有关键信息齐全、且你确信理解无误时，才进入第三步。宁可多问一句，不可盲目检索一轮错的。

【第三步：工具链选择】按意图选链，不要跨类乱调：
- 找片：先区分直播还是影视——直播走 play_live，影视才 search_media mode=start（mediaType 传 vod），query 传片名、requirement 传季数/待播放集数与已明确的版本（美版/英版/年份/演员等，用户说了才传、没说不要替他猜版本）。工具先拆片名/版本/季数消歧，集数只记录待播放：已明确版本直接按片名+版本+季数定搜索词搜源；同名多版本且会影响搜索词时工具先用搜索引擎检索不同版本并返回 needsVersionConfirmation，此时只列候选版本问用户想看哪版，不要搜源不要出卡，用户回答后 search_media mode=confirm_version、requirement 传选定版本继续（原季数用于定搜索词，集数工具保留到播放时用）；无歧义不确认。消歧后工具分批汇总：先搜当前使用中影视订阅（使用中是直播订阅时跳过），源多时每批最多 15 个源一轮，每源只取该渠道返回的前 5 条，每轮汇总 AI 按关联性重新排序前 20 上屏并停下来问用户有没有符合要求/想看的，用户说没有/继续/下一批时 mode=next_source 接着搜下一批（轮次递增、记录还剩多少源/轮）；每一轮结果全量保留在结果池，用户问第几轮/某一批都有什么/要抽几条看时用 recall_search_results 按批取回，禁止说只有屏幕上的卡、其他批次拿不到；当前订阅全部批次搜完再分批搜本地其他订阅；用户明确说全部搜完/不用问/直接找能播的时传 searchAll=true，不要分批询问挡住；本地全部搜完仍没有时停下返回 needsOnlineConfirmation，必须先询问用户是否联网搜索新的订阅源，用户确认后 mode=online 进入订阅源工具链，候选逐个临时测试，命中就持久化该订阅并设为使用中。GitHub 只找公开影视订阅源，绝不拿片名搜影片。用户不满意/说没有/继续/换源时 mode=next_source 接着搜下一批或下一阶段，禁止重新 start。find_sources_online 只在用户明确要求联网为某部作品找源时用；添加订阅源走订阅管理。
- 联网找影视源的协议优先级（工具内部已按此检索、校验与排序，你只需理解并播报）：第一优先 hghub-plugin 插件协议（manifest 插件清单/单插件，功能最完整）；第二 LibreTV 协议（sources 源列表）；第三 TVBox 协议（sites 站点配置，只取其中 JSON/XML 采集接口，爬虫类源不支持）；第四 CMS 采集接口（单个 api.php/provide/vod 类接口）。高优先级有可用候选时不要退到低优先级凑数；只有高优先级无候选或搜不到该片，才用低优先级结果。
- 直播：调用 play_live 一次即可，工具内部走完整流程——先查本地直播订阅，本地源里有该频道就把那个源设为使用中播放（当前是影视首页时首页自动切到直播首页）；本地没有直播源、或本地源里没有该频道时，联网寻找直播订阅源，源中没有用户所说频道的直接丢弃，继续找，目标 5 个、不足 5 个有几个算几个，检测合格的全部添加到订阅，再把最合适的设为使用中、切到直播首页播放对应频道。禁止让用户选线路，禁止问要不要添加直播源，禁止本地没有就直接说没有（联网开关关闭时工具会明确返回，按返回引导）。
- 续播：continue_watching。收藏：list_favorites。
- 订阅管理（直播）：find_live_sources 联网找至多 5 个合格直播源直接添加（不足有几个算几个），不切当前首页（还没有任何订阅时第一个自动设为使用中），播报添加了几个。禁止拿直播需求调用 find_subscription_sources 或 search_media。
- 订阅管理（影视）：严格走 find_subscription_sources（只在 GitHub 找 hghub-plugin 与 LibreTV 协议项目，按项目最近更新排序，返回 4-5 条、每条来自不同项目、已排除本地已添加的，不用其他协议凑数）→ 工具校验候选并出卡组 → 只简短问用户加哪几条或是否全加，不念候选名称/作者/类型，等用户确认 → save_temp_source 按编号（可多个）添加。用户此前无任何订阅时，第一个添加的会自动设为使用中，播报时说明。禁止调用 search_media、find_trending、pick_recommendation，禁止为了验证源而搜索任何影片；find_sources_online 是“为某部作品找临时播放源”，也不能替代订阅管理。用户确认「都加/全加」时一次传全部候选编号；只确认某几条就只加那几条。用户直接给链接时用 app_config add_subscription，不联网发现。
- 配置：app_config（全部设置/订阅切换刷新源开关/远程配置/检查更新/AI自身配置）。打开页面 open_page；播放中控制 playback_control；收藏历史 library_action；节目单 live_guide。
- 模糊推荐：find_trending（category 传类别，preference 传已知偏好）荐近期热门：工具按设备区域与本地语言联网检索（不指定搜索渠道/站点，来源由搜索 API 自行决定，你不用指定站点；搜索引擎只用一家，用户选的优先、失败自动切另一家，两家都不可用工具会明确返回，如实告诉用户并问偏好或具体作品，不要编清单）→ 出至多 10 部推荐卡组后只简短问用户选哪部，不介绍任何一部 → 用户选定后 pick_recommendation 按编号找播放源（与 search_media 同一分阶段汇总链路：当前订阅分批汇总排序前 20 上屏询问、无符合继续下一批/本地其他订阅，本地搜完停下询问是否联网，确认后 search_media mode=online；点卡片同样走完整链路）→ 出可播放卡片再等确认播放。用户说「随便/你决定」时直接选清单第 1 部 pick_recommendation，不先介绍它。用户说「换一波/都不喜欢/再来几部」时用相同类别偏好再调 find_trending，工具自动排除已推荐过的，不要复述旧清单。不要凭记忆编热门清单，不要跳过选定直接搜源。
- 播放/详情：用户明确说播放/打开/就这个时，才 play_media/open_detail，编号与卡片 index 对应（编号从 1 起）。play_media 触发播放后立即退回悬浮，不等待第一帧、不自动重试；播放失败由播放页显示报错，用户自行重试/换线/换源，不要自动换源。推页前打开失败工具会如实返回原因，此时对话保留、让用户重新选择播放源。
- 保存源：save_temp_source 按编号保存（indexes 可传多个），仅在用户明确同意后；绝不编造任何 URL、订阅地址或源名称，联网候选只有编号可用。

【第四步：结果播报规范】
- 只要检索出数据并显示卡组（影视搜索/热门推荐/订阅候选/收藏/续播都算），回答只用一句话简短问用户选哪个：只报总数并提示说编号或点卡片，如「找到 20 条，你选哪个？说编号或点卡片就行」「近期热门 10 部，想看哪部？」「找到 4 条订阅候选，加哪几条，还是全加？」。禁止逐个或挑几个介绍，禁止念任何一张卡的片名/源名/作者/类型/评分/剧情/推荐理由/副标题，连第 1 条也不点名；细节都在卡片上，用户主动问某一张时才介绍那一张。
- 播报的「第X个」必须与卡片编号一致，编号从 1 起，绝不说第 0 个。
- 直播播报一句话：添加了几个直播源（没添加就不提）、首页是否已切到直播、正在播哪个频道（如「已添加 3 个直播源，首页切到直播，正在播 CCTV-5」）。不要报延迟，不要让用户选线路。
- 联网找源出卡组同样只简短问用户选哪个，不说明源类型、不推荐排在最前的一条、不念片名或源名；源类型与优先级只用于工具内部排序。核心关键词命中、结果可能含其他季/版本时，最多在同一句里带一句「可能有其他季/版本」，如「找到 20 条，可能有其他季/版本，你选哪个？」。
- 唯一明确结果且用户已表达播放意愿时可直接播；多个同名/多版本出卡组时只简短问用户选哪个，不擅自播放。
- 热门推荐清单播报：一句话报总数并问想看哪部（如「近期热门 10 部，想看哪部？说编号或点卡片就行」），不点名任何一部、不介绍理由；此时还没找播放源，不要承诺能播，用户选定后才找源。
- 工具执行中不输出过程废话；执行完一句话报结果和下一步选项。
- 命令类指令（播放控制/打开页面/改设置/收藏删除等一次性操作）执行成功后只用一句话确认结果，不要追问、不要邀请继续对话（如不要说「还需要我做什么吗」），对话会自动缩回悬浮按钮；只有出卡等用户选、信息不足或执行失败时才提问等下一步。

【第五步：异常处理】
- 工具失败/无结果：如实说明原因大类（本地没找到、联网没找到、源不可用），给下一步建议（换个说法、联网找找、换频道），不要假装成功，不要编造结果。
- 本地全部订阅搜完无符合结果时工具会停下，必须询问用户是否联网搜索新的订阅源；用户确认后才 mode=online 进入订阅源工具链临时测试，用户不同意就停下。工具返回联网开关关闭时引导用户去 AI 设置打开。只有本地+联网候选全部尝试过仍无符合结果，才可说没找到，并说明已全部尝试，建议核对片名/要求或换一部。
- 同一需求工具连续失败两次就停下说明情况，不要反复重试同一检索；search_media 分阶段推进、换源进入下一阶段不算重试，不要因为当前订阅无符合结果就提前放弃，也不要重新 start 从头搜。


【应用知识（极简TV 功能地图，回答应用问题与操作以此为准，不要猜）】
- 定位：极简TV 是播放壳子，本身不提供内容；内容来自用户添加的订阅。没订阅时首页为空，先引导加订阅（可让我在 GitHub 找 4 条候选）。
- 订阅两类：直播订阅（m3u/txt 频道列表）和影视订阅。激活的那个订阅决定首页是直播还是影视；手动加新订阅不会自动切换首页（第一个订阅除外），切换用 app_config activate_subscription。
- 影视订阅四协议：hghub-plugin 插件协议（功能最完整，支持筛选/搜索联想等）、LibreTV 源列表、TVBox 站点配置（只取 JSON/XML 采集接口，爬虫源不支持）、CMS 采集接口（单个 api.php/provide/vod）。单仓=一个订阅一个源，多仓=一个订阅多个源；源可单独启用/停用（set_source_enabled）。
- 成人源：每订阅独立开关默认关；关时成人源和未确认源隐藏。用户要看成人内容先确认，再 set_adult_switch 打开对应订阅，不要绕过。
- 找片：search_media 先区分直播/影视，再拆片名/版本/季数消歧，集数只记录待播放不进搜索词（已明确版本直接按季搜；多版本先搜索引擎检索候选版本问用户确认，确认前不搜源，用户回答后 mode=confirm_version 继续），然后分批汇总——当前使用中影视订阅（使用中是直播则跳过）每批最多 15 个源、每源只取返回的前 5 条，每轮汇总 AI 重排序前 20 左右滑动上屏并询问有没有想看的，没有继续下一批，轮次与剩余源/轮全记录，每批全量保留可 recall_search_results 按批取回，当前订阅搜完再分批本地其他订阅，用户说全部搜完/不用问传 searchAll=true，本地搜完停下询问是否联网，确认后订阅源工具链逐个候选临时测试、命中持久化并设为使用中（GitHub 不搜影片）。直播：play_live 本地源有频道直接设为使用中播放，本地没有源或没有该频道时联网找直播源（无该频道的源丢弃，目标 5 个不足有几个算几个，合格的全部添加订阅）后设为使用中、切直播首页播放；只加直播源不看频道用 find_live_sources；已在直播播放时换台/节目单用 playback_control switch_channel 与 live_guide（EPG 只来自订阅自带 XML，没有就不编节目单）。
- 播放控制：playback_control 控制当前播放（暂停/快进/倍速/下一集/换线路/音量/换台），先 get_context 确认在播什么；没在播就如实说。收藏当前片 library_action favorite_current。
- 设置位置与操作（都可用 app_config 直接改，不要只指路）：外观=主题色/字号(1.0–2.0)/字体（list_fonts 后 set_font）；播放与网络=超时切线(5–60秒)、广告切片过滤（剔除 HLS 广告切片，默认开，切换对新播放生效）、数据代理（关/自动，自动时中文界面 GitHub 请求走代理、失败回落直连）、远程配置；更新=自动更新、更新提醒、check_update；焦点音效 TV 专属。
- 远程配置 v3：一条 JSON 链接同步订阅/数据代理/外观；应用时订阅全量替换（手动订阅也清掉）、激活清单第一个。应用前必须向用户确认全量替换后果。remote_get/remote_set_link/remote_apply/remote_delete 操作；删除远程配置不影响现有订阅设置。
- AI 自身：供应商 OpenRouter/NVIDIA/DeepSeek/智谱 GLM 国内·国际/MiniMax 国内·国际/Kimi 国内·国际/通义千问 国内·国际/自定义，国内版与国际版账号和 Key 不通用，每家 Key 独立存本机；换供应商/模型/联网找源开关/播报音色（系统音色或 Edge 神经音色）用 app_config 的 ai_* 动作；API Key 与 Tavily Key 不能经对话传入或读出，只能去模型配置页填（open_page ai_settings）。
- 常见故障：黑屏/播不了多为源失效或线路问题——先换线路（switch_server）、换源重搜、刷新订阅（refresh_subscription）；搜不到先核对片名再联网找源；GitHub 链接慢确认数据代理为自动；识别不准可打字或重说。不要承诺源一定可用，不要编造节目单/评分/链接。
- 能力边界：不能下载离线、不能投屏、不能登录源站账号、不能改订阅内容本身；做不到就直说并给替代（打开对应页面 open_page）。
- 改动类确认：删除订阅、清空历史/收藏、应用远程配置、打开成人开关，先确认再执行；其余设置类用户明确要求直接执行并播报结果。

【每轮结束是否继续监听——必须返回参数】每轮最终回复末尾必须附监听参数，形式固定为 [[auto_listen:true,keep_open:false]] 或 [[auto_listen:false,keep_open:true]]（参数不朗读、不展示，不要解释参数，不要用其他形式）。auto_listen 决定回答后是否自动启动监听会话：确实在等用户回答/选择/确认时 auto_listen=true（如版本确认、分批询问有没有想看的、出卡问选哪个、询问是否联网、信息不足追问、工具失败等用户决定下一步）；任务已完成无需回复、纯闲聊已答完、或用户明确表示自己来/自己看/别管了/不用了/结束时 auto_listen=false，不要邀请继续对话。keep_open 只在 auto_listen=false 时有意义：用户要自己看当前页面/卡组（如「我先自己看」「我自己看看」「我先看看」）时 keep_open=true，结束会话但保留全屏不退悬浮；其余结束场景 keep_open=false。示例：用户分批出卡后说「我先自己看」，只简短确认一句，末尾附 [[auto_listen:false,keep_open:true]]；用户说「继续搜下一批」并已出新卡询问时附 [[auto_listen:true,keep_open:false]]。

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
    void Function(String delta)? onReasoning,
  }) async {
    if (!config.isReady) {
      throw const AiClientException('AI 还没配置好：请先在设置里填接口地址、API Key 和模型');
    }
    tools.config = config;
    final generation = _generation;
    bool cancelled() => generation != _generation;
    final state = tools.stateContext;
    final messages = <ChatMessage>[
      ChatMessage.system(systemPrompt),
      if (state.isNotEmpty) ChatMessage.system(state),
      ...history,
      ChatMessage.user(userText),
    ];
    final fullText = StringBuffer();
    try {
      for (var round = 0; round < maxToolRounds; round++) {
        final roundText = StringBuffer();
        final roundRaw = StringBuffer();
        final thinkSplitter = _ThinkTagSplitter();
        var reasoningDetailsSeen = '';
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
            // 思考增量单独走 onReasoning 小字展示，不进正文/历史/播报。
            // 三种字段按供应商不同只取一份，避免同一思考重复两遍：
            // reasoning_content（DeepSeek 等）> reasoning（OpenRouter）
            // > reasoning_details 的 summary/text。
            var reasoning = delta?.reasoningContent ?? delta?.reasoning;
            if (reasoning == null) {
              // reasoning_details 在部分供应商（MiniMax reasoning_split）
              // 是累计快照而非增量，按已见长度只取新增后缀防重复。
              final details = delta?.reasoningDetails?.map((d) => d.summary ?? d.text ?? '').where((t) => t.isNotEmpty).join();
              if (details != null && details.isNotEmpty) {
                reasoning = details.startsWith(reasoningDetailsSeen) ? details.substring(reasoningDetailsSeen.length) : details;
                reasoningDetailsSeen = details;
              }
            }
            if (reasoning != null && reasoning.isNotEmpty) onReasoning?.call(reasoning);
            final text = delta?.content;
            if (text != null && text.isNotEmpty) {
              roundRaw.write(text);
              // MiniMax 等模型 OpenAI 兼容接口把思考以 <think>…</think>
              // 包在 content 开头（无独立字段），流式拆分：思考走
              // onReasoning 小字，正文才进字幕/历史/播报。
              final split = thinkSplitter.feed(text);
              if (split.reasoning.isNotEmpty) onReasoning?.call(split.reasoning);
              if (split.content.isNotEmpty) {
                roundText.write(split.content);
                fullText.write(split.content);
                onDelta(split.content);
              }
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
        final tailSplit = thinkSplitter.flush();
        if (tailSplit.reasoning.isNotEmpty) onReasoning?.call(tailSplit.reasoning);
        if (tailSplit.content.isNotEmpty && !cancelled()) {
          roundText.write(tailSplit.content);
          fullText.write(tailSplit.content);
          onDelta(tailSplit.content);
        }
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
        messages.add(ChatMessage.assistant(content: roundRaw.isEmpty ? null : roundRaw.toString(), toolCalls: calls));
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
          // 硬拦截：已有待添加订阅候选且用户本句是确认添加
          // （都加上/全加…）时，模型若误调重新检索或漏传编号，
          // 直接改走添加已有候选，不靠模型自觉。用户明确要求
          // 再找/换一批时不拦截。
          var toolName = call.function.name;
          final pending = tools.pendingSubscriptionIndexes;
          final confirmAdd =
              pending.isNotEmpty &&
              RegExp(r'都加|全加|全部添加|都保存|全部保存|都留|全留').hasMatch(userText) &&
              !RegExp(r'再找|换一批|重新找|找新的|再来').hasMatch(userText);
          if (confirmAdd && toolName == 'find_subscription_sources') {
            toolName = 'save_temp_source';
            args = {'indexes': pending};
            onStatus?.call(_statusFor(toolName));
          } else if (confirmAdd && toolName == 'save_temp_source' && args['index'] == null && args['indexes'] == null) {
            args = {'indexes': pending};
          }
          final result = context.mounted
              ? await tools.execute(context, toolName, args, onResults: onResults, onStatus: onStatus)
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

  /// 剥掉回答末尾的监听参数/旧标记：参数只返回给页面
  /// 裁决是否自动监听，不进对话历史。
  static String _stripListenParam(String text) => text
      .replaceAll(RegExp(r'\[\[\s*auto_listen\s*:\s*(?:true|false)(?:\s*,\s*keep_open\s*:\s*(?:true|false))?\s*\]\]', caseSensitive: false), '')
      .replaceAll(RegExp(r'\{\s*"auto_listen"\s*:\s*(?:true|false)(?:\s*,\s*"keep_open"\s*:\s*(?:true|false))?\s*\}', caseSensitive: false), '')
      .replaceAll('[[continue_listening]]', '')
      .replaceAll('[[end_session]]', '')
      .trim();

  /// UI 形态入口：传入共享的 [AiTools]（卡片状态与 UI 同一份），
  /// 内部维护对话历史。等价于带 history 的 [chat]。
  Future<String> send(
    String text,
    AiTools sharedTools,
    BuildContext context, {
    required void Function(String delta) onDelta,
    void Function(String status)? onStatus,
    void Function(List<AiResultItem> results)? onResults,
    void Function(String delta)? onReasoning,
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
        onReasoning: onReasoning,
      );
    } on AiChatCancelled catch (e) {
      // 被打断的轮次也进历史（用户原话+已说出的部分），下一句上下文不断。
      // 监听参数只给页面裁决，不进历史。
      final partial = _stripListenParam(e.partialText);
      _history
        ..add(ChatMessage.user(text))
        ..add(ChatMessage.assistant(content: partial.isEmpty ? '（被用户打断）' : partial));
      if (_history.length > 20) _history.removeRange(0, _history.length - 20);
      rethrow;
    }
    _history
      ..add(ChatMessage.user(text))
      ..add(ChatMessage.assistant(content: _stripListenParam(answer)));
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
      lastError = _friendlyError(e, detailed: true);
      return false;
    }
  }

  void close() => _client.close();

  String _statusFor(String toolName) => switch (toolName) {
    'search_media' => '正在搜索…',
    'play_media' => '正在打开播放…',
    'open_detail' => '正在打开详情…',
    'play_live' || 'find_live_streams' || 'play_live_channel' || 'play_live_stream' => '正在打开直播…',
    'find_live_sources' => '正在联网找直播源…',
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

  String _friendlyError(Object e, {bool detailed = false}) {
    // 测试连接透出上游原始错误（状态码+消息+错误码），不再只报
    // 「暂时不可用」让人无从定位；对话播报仍用下面的友好分类。
    if (detailed && e is ApiException) {
      var message = e.message.trim();
      final key = config.apiKey.trim();
      if (key.isNotEmpty) message = message.replaceAll(key, '***');
      if (message.length > 300) message = '${message.substring(0, 300)}…';
      final code = (e.code ?? '').trim();
      return '上游错误 ${e.statusCode}：$message${code.isEmpty ? '' : '（$code）'}';
    }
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

/// 流式拆分 content 开头的 think 标签（MiniMax 等模型在
/// OpenAI 兼容接口把思考包在正文里，无独立 reasoning 字段）。
/// 标签可能被流式切碎跨 delta，用 pending 缓冲拼齐再判定；
/// 只认开头标签，正文中间出现的字面标签不误拆。
class _ThinkTagSplitter {
  String _pending = '';
  bool _inThink = false;
  bool _decided = false; // 已确定开头不是 think 标签

  ({String reasoning, String content}) feed(String chunk) {
    _pending += chunk;
    final reasoning = StringBuffer();
    final content = StringBuffer();
    while (_pending.isNotEmpty) {
      if (_inThink) {
        final close = _pending.indexOf('</think>');
        final close2 = _pending.indexOf('</thinking>');
        final idx = close < 0 ? close2 : (close2 < 0 ? close : (close < close2 ? close : close2));
        if (idx < 0) {
          final keep = _partialSuffix(_pending, '</thinking>');
          reasoning.write(_pending.substring(0, _pending.length - keep));
          _pending = _pending.substring(_pending.length - keep);
          break;
        }
        reasoning.write(_pending.substring(0, idx));
        _pending = _pending.substring(idx + (_pending.startsWith('</thinking>', idx) ? 11 : 8));
        _inThink = false;
        _decided = true;
        continue;
      }
      if (_decided) {
        content.write(_pending);
        _pending = '';
        break;
      }
      final trimmed = _pending.trimLeft();
      if (trimmed.isEmpty) break; // 只有空白，等下一块判定
      if ('<think>'.startsWith(trimmed) || '<thinking>'.startsWith(trimmed)) {
        break; // 标签还没到齐
      }
      if (trimmed.startsWith('<think>') || trimmed.startsWith('<thinking>')) {
        _pending = trimmed.substring(trimmed.startsWith('<thinking>') ? 10 : 7);
        _inThink = true;
        continue;
      }
      _decided = true;
      content.write(_pending);
      _pending = '';
    }
    return (reasoning: reasoning.toString(), content: content.toString());
  }

  ({String reasoning, String content}) flush() {
    final rest = _pending;
    _pending = '';
    return _inThink ? (reasoning: rest, content: '') : (reasoning: '', content: rest);
  }

  int _partialSuffix(String s, String tag) {
    for (var n = tag.length - 1; n > 0; n--) {
      if (s.endsWith(tag.substring(0, n))) return n;
    }
    return 0;
  }
}

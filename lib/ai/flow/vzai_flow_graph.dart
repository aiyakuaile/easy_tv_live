import 'package:flutter/services.dart' show rootBundle;

import 'ai_flow_engine.dart';

/// V仔完整工作流图：所有工具链节点串联在一张图里。
/// 图定义以 assets/flow/vzai_flow.json 为准（Web 编排器导出后覆盖该文件），
/// 引擎启动时解析 JSON；解析/校验失败回退下方内置图，流程不中断。
/// 找片链（版本消歧→分阶段汇总重排）、播放链（判断剧集/单集→触发播放即退悬浮）与推荐链（搜索引擎单用切换）已接引擎驱动；
/// 其余节点先入图（直通），逐个优化时接 handler。
abstract final class VzaiFlow {
  static FlowGraph? _loaded;
  static Future<FlowGraph>? _loading;

  /// 当前生效的图：JSON 已加载用 JSON，否则内置图。
  static FlowGraph get graph => _loaded ?? fallbackGraph;

  /// 加载并解析编排 JSON（只加载一次）。校验不过回退内置图。
  static Future<FlowGraph> load() {
    if (_loaded != null) return Future.value(_loaded);
    return _loading ??= () async {
      try {
        final text = await rootBundle.loadString('assets/flow/vzai_flow.json');
        final parsed = FlowGraph.fromJsonString(text);
        if (parsed.nodes.isEmpty || parsed.validate().isNotEmpty) return fallbackGraph;
        return _loaded = parsed;
      } catch (_) {
        return fallbackGraph;
      }
    }();
  }

  static const fallbackGraph = FlowGraph(
    id: 'vzai',
    title: 'V仔 AI 工作流',
    nodes: [
      FlowNode('intent', '理解意图', FlowNodeKind.start, '区分直播/影视/推荐/订阅/配置/闲聊，拆片名/版本/季数，集数只记录待播放', column: 0, row: 2),
      FlowNode('confirm', '确认关键信息', FlowNodeKind.decision, '信息不足先问，一次一个问题', column: 1, row: 2),
      // 找片链
      FlowNode(
        'find.disambiguate',
        '版本确认/消歧',
        FlowNodeKind.wait,
        '拆片名/版本/季数与已明确版本，集数只记录待播放不进搜索词；多版本先搜索引擎检索候选版本问用户，确认前不搜源；无歧义直接按季定搜索词',
        column: 1,
        row: 0,
      ),
      FlowNode('find.current', '搜当前订阅', FlowNodeKind.action, '当前影视订阅分批搜，每批最多15个源、每源最多5条汇总', column: 2, row: 0),
      FlowNode('find.rerank', 'AI重新排序', FlowNodeKind.action, '本轮汇总重排取前20上屏询问，记录轮次与剩余源', column: 3, row: 0),
      FlowNode('find.other', '搜本地其他订阅', FlowNodeKind.action, '其他订阅分批搜，每批汇总重排上屏询问', column: 2, row: 1),
      FlowNode('cards', '卡组上屏', FlowNodeKind.wait, '左右滑动大卡常驻，新卡组才替换，等用户选/换源', column: 4, row: 0),
      FlowNode('find.askOnline', '询问联网', FlowNodeKind.wait, '本地搜完停下，问是否联网搜订阅源', column: 4, row: 1),
      FlowNode('subs.discover', '订阅源发现', FlowNodeKind.action, 'GitHub找公开订阅源，协议优先级排序', column: 5, row: 1),
      FlowNode('find.tempTest', '临时源测试', FlowNodeKind.action, '候选逐个临时搜，命中持久化设使用中', column: 6, row: 1),
      FlowNode('play.decide', '判断剧集/单集', FlowNodeKind.decision, '开详情看集数：单集直接播；剧集看用户指定集，没指定续播/第一集，指定集没有回卡组', column: 5, row: 0),
      FlowNode('play.media', '播放影视', FlowNodeKind.action, '设源使用中，切影视首页，推播放页播判断出的那一集，触发后立即退回悬浮', column: 6, row: 0),
      FlowNode('find.exhausted', '全部搜完', FlowNodeKind.end, '如实说明，建议核对片名', column: 7, row: 1),
      // 直播链
      FlowNode('live.local', '本地直播源', FlowNodeKind.action, '本地有源直接切频道', column: 2, row: 2),
      FlowNode('live.discover', '联网找直播源', FlowNodeKind.action, '找源校验添加，含目标频道才留', column: 3, row: 2),
      FlowNode('play.live', '播放直播', FlowNodeKind.action, '设直播源使用中，切直播首页播频道', column: 4, row: 2),
      // 推荐链
      FlowNode('recommend.trending', '热门榜单', FlowNodeKind.action, '按区域备多组检索词，至多10部，换一波不重复', column: 2, row: 3),
      FlowNode('web.search', '搜索引擎', FlowNodeKind.decision, '只用一家：用户选优先（需配Key），失败/无结果切另一家，都不可用告知用户', column: 3, row: 3),
      FlowNode('recommend.pick', '选定作品', FlowNodeKind.wait, '用户选定后进找片链', column: 4, row: 3),
      // 订阅管理
      FlowNode('subs.candidates', '订阅候选', FlowNodeKind.wait, '候选卡确认添加', column: 2, row: 4),
      FlowNode('subs.manage', '订阅管理', FlowNodeKind.action, '添加/删除/切换/刷新订阅', column: 3, row: 4),
      // 续播收藏与控制
      FlowNode('library', '续播收藏', FlowNodeKind.action, '继续观看/收藏卡组', column: 2, row: 5),
      FlowNode('playback', '播放控制', FlowNodeKind.action, '暂停/快进/倍速/换台/换线路', column: 3, row: 5),
      // 配置与闲聊
      FlowNode('config', '配置与页面', FlowNodeKind.action, '设置/远程配置/打开页面/查版本', column: 2, row: 6),
      FlowNode('chat', '闲聊指代', FlowNodeKind.end, '直接回复不调工具', column: 2, row: 7),
      FlowNode('done', '完成缩回', FlowNodeKind.end, '命令完成只收起界面回悬浮，不中断任务', column: 7, row: 0),
    ],
    edges: [
      FlowEdge('intent', 'needConfirm', 'confirm', '信息不足'),
      FlowEdge('confirm', 'confirmed', 'intent', '确认后'),
      FlowEdge('intent', 'findMedia', 'find.disambiguate', '影视找片先消歧'),
      FlowEdge('intent', 'live', 'live.local', '直播'),
      FlowEdge('intent', 'recommend', 'recommend.trending', '模糊推荐'),
      FlowEdge('intent', 'subscriptions', 'subs.candidates', '订阅管理'),
      FlowEdge('intent', 'library', 'library', '续播收藏'),
      FlowEdge('intent', 'playback', 'playback', '播放控制'),
      FlowEdge('intent', 'config', 'config', '配置'),
      FlowEdge('intent', 'chat', 'chat', '闲聊'),
      // 版本消歧转移（引擎驱动：确认前不搜源）
      FlowEdge('find.disambiguate', 'clear', 'find.current', '已明确版本/无歧义，定搜索词搜当前订阅'),
      FlowEdge('find.disambiguate', 'clearOther', 'find.other', '无当前影视订阅，搜本地其他订阅'),
      FlowEdge('find.disambiguate', 'clearOnline', 'subs.discover', '无歧义，联网找订阅源'),
      FlowEdge('find.disambiguate', 'confirmed', 'find.current', '用户确认版本，定搜索词搜当前订阅'),
      FlowEdge('find.disambiguate', 'confirmedOther', 'find.other', '用户确认版本，搜本地其他订阅'),
      FlowEdge('find.disambiguate', 'confirmedOnline', 'subs.discover', '用户确认版本，联网找订阅源'),
      FlowEdge('find.disambiguate', 'askVersion', 'confirm', '多版本等用户确认，确认前不搜源'),
      // 找片阶段转移（引擎驱动）
      FlowEdge('find.current', 'collected', 'find.rerank', '汇总交重排序'),
      FlowEdge('find.other', 'collected', 'find.rerank', '合并汇总交重排序'),
      FlowEdge('find.rerank', 'satisfactory', 'cards', '有符合结果'),
      FlowEdge('find.rerank', 'unsatisfactory', 'find.other', '当前没有，续搜其他'),
      FlowEdge('find.rerank', 'noOther', 'cards', '无其他订阅，上屏问联网'),
      FlowEdge('find.rerank', 'localDone', 'cards', '本地搜完上屏'),
      FlowEdge('cards', 'pick', 'play.decide', '选卡先判断剧集/单集'),
      FlowEdge('cards', 'nextStage', 'find.other', '不满意换源'),
      FlowEdge('cards', 'askOnline', 'find.askOnline', '本地已完'),
      FlowEdge('find.askOnline', 'confirmedOnline', 'subs.discover', '确认联网'),
      FlowEdge('find.askOnline', 'declined', 'find.exhausted', '不联网'),
      FlowEdge('subs.discover', 'candidates', 'find.tempTest', '候选就绪'),
      FlowEdge('subs.discover', 'none', 'find.exhausted', '无候选'),
      FlowEdge('find.tempTest', 'hit', 'cards', '命中持久化上屏'),
      FlowEdge('find.tempTest', 'miss', 'find.exhausted', '全部没命中'),
      // 播放判断转移（引擎驱动）
      FlowEdge('play.decide', 'single', 'play.media', '单集直接播'),
      FlowEdge('play.decide', 'episodeSpecified', 'play.media', '剧集播用户指定集'),
      FlowEdge('play.decide', 'episodeDefault', 'play.media', '剧集没指定，续播/第一集'),
      FlowEdge('play.decide', 'episodeUnavailable', 'cards', '指定集没有，回卡组'),
      FlowEdge('play.decide', 'noPlayable', 'cards', '无可播集，回卡组'),
      FlowEdge('play.media', 'started', 'done', '已触发播放，退回悬浮'),
      FlowEdge('play.media', 'failed', 'cards', '打开失败回卡组'),
      // 直播
      FlowEdge('live.local', 'found', 'play.live', '本地有频道'),
      FlowEdge('live.local', 'notFound', 'live.discover', '本地没有'),
      FlowEdge('live.discover', 'found', 'play.live', '联网找到'),
      FlowEdge('play.live', 'played', 'done', '播放中'),
      // 推荐（引擎驱动：备词→搜索引擎单用切换→上屏等选）
      FlowEdge('recommend.trending', 'search', 'web.search', '交搜索引擎检索'),
      FlowEdge('web.search', 'broaden', 'web.search', '抽不满10部放宽再搜'),
      FlowEdge('web.search', 'shown', 'recommend.pick', '推荐上屏'),
      FlowEdge('web.search', 'unavailable', 'chat', '两家都不可用，告知用户'),
      FlowEdge('web.search', 'noPicks', 'chat', '抽不出清单，如实回复'),
      FlowEdge('recommend.pick', 'picked', 'find.disambiguate', '选定先消歧再找源'),
      FlowEdge('recommend.pick', 'refresh', 'recommend.trending', '换一波'),
      // 订阅/资料库/控制/配置
      FlowEdge('subs.candidates', 'confirmed', 'subs.manage', '确认添加'),
      FlowEdge('subs.manage', 'done', 'done'),
      FlowEdge('library', 'pick', 'play.decide', '选卡先判断剧集/单集'),
      FlowEdge('playback', 'done', 'done'),
      FlowEdge('config', 'done', 'done'),
    ],
  );
}

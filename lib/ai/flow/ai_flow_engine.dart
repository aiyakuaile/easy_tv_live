import 'dart:async';
import 'dart:convert';

/// Dart AI 流程引擎：节点只做事并返回事件，转移表决定下一步。
/// 等待用户选择/确认的节点返回 wait 事件，引擎停在该节点，
/// 外部事件（换源、确认联网、打断）经 resume 继续。
enum FlowNodeKind { start, action, decision, wait, end }

class FlowNode {
  final String id;
  final String title;
  final FlowNodeKind kind;
  final String description;
  final int column;
  final int row;

  /// Web 编排器里的像素坐标；-1 表示未编排，按 column/row 网格摆放。
  final double x;
  final double y;
  const FlowNode(this.id, this.title, this.kind, this.description, {this.column = 0, this.row = 0, this.x = -1, this.y = -1});

  factory FlowNode.fromJson(Map<String, dynamic> json) => FlowNode(
    json['id'] as String? ?? '',
    json['title'] as String? ?? '',
    FlowNodeKind.values.firstWhere((k) => k.name == json['kind'], orElse: () => FlowNodeKind.action),
    json['description'] as String? ?? '',
    column: (json['column'] as num?)?.toInt() ?? 0,
    row: (json['row'] as num?)?.toInt() ?? 0,
    x: (json['x'] as num?)?.toDouble() ?? -1,
    y: (json['y'] as num?)?.toDouble() ?? -1,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'kind': kind.name,
    'description': description,
    'column': column,
    'row': row,
    'x': x,
    'y': y,
  };
}

class FlowEdge {
  final String from;
  final String event;
  final String to;
  final String label;
  const FlowEdge(this.from, this.event, this.to, [this.label = '']);

  factory FlowEdge.fromJson(Map<String, dynamic> json) =>
      FlowEdge(json['from'] as String? ?? '', json['event'] as String? ?? '', json['to'] as String? ?? '', json['label'] as String? ?? '');

  Map<String, dynamic> toJson() => {'from': from, 'event': event, 'to': to, 'label': label};
}

class FlowGraph {
  final String id;
  final String title;
  final List<FlowNode> nodes;
  final List<FlowEdge> edges;
  const FlowGraph({required this.id, required this.title, required this.nodes, required this.edges});

  /// 解析 Web 编排器导出的 JSON（version 1）：
  /// {version,id,title,nodes:[{id,title,kind,description,column,row,x,y}],
  ///  edges:[{from,event,to,label}]}
  factory FlowGraph.fromJson(Map<String, dynamic> json) => FlowGraph(
    id: json['id'] as String? ?? 'flow',
    title: json['title'] as String? ?? '',
    nodes: [for (final n in (json['nodes'] as List? ?? const [])) FlowNode.fromJson((n as Map).cast<String, dynamic>())],
    edges: [for (final e in (json['edges'] as List? ?? const [])) FlowEdge.fromJson((e as Map).cast<String, dynamic>())],
  );

  factory FlowGraph.fromJsonString(String text) => FlowGraph.fromJson((jsonDecode(text) as Map).cast<String, dynamic>());

  Map<String, dynamic> toJson() => {
    'version': 1,
    'id': id,
    'title': title,
    'nodes': [for (final n in nodes) n.toJson()],
    'edges': [for (final e in edges) e.toJson()],
  };

  String toJsonString() => const JsonEncoder.withIndent('  ').convert(toJson());

  FlowNode? node(String id) {
    for (final n in nodes) {
      if (n.id == id) return n;
    }
    return null;
  }

  String? next(String from, String event) {
    for (final e in edges) {
      if (e.from == from && e.event == event) return e.to;
    }
    return null;
  }

  List<String> validate() {
    final errors = <String>[];
    final ids = <String>{};
    for (final n in nodes) {
      if (!ids.add(n.id)) errors.add('节点重复: ${n.id}');
    }
    final seen = <String>{};
    for (final e in edges) {
      if (!ids.contains(e.from)) errors.add('边起点不存在: ${e.from}');
      if (!ids.contains(e.to)) errors.add('边终点不存在: ${e.to}');
      if (!seen.add('${e.from}|${e.event}')) errors.add('转移重复: ${e.from} --${e.event}');
    }
    return errors;
  }
}

class FlowTraceEntry {
  final DateTime at;
  final String graphId;
  final String nodeId;
  final String event;
  final String? toNodeId;
  final String detail;
  const FlowTraceEntry({
    required this.at,
    required this.graphId,
    required this.nodeId,
    required this.event,
    this.toNodeId,
    this.detail = '',
  });
}

/// 全局轨迹：可视化调试页读这里，看当前停在哪个节点、走过哪些边。
class AiFlowTrace {
  AiFlowTrace._();
  static final List<FlowTraceEntry> entries = [];
  static String currentGraphId = '';
  static String currentNodeId = '';
  static final _listeners = <void Function()>[];

  static void listen(void Function() fn) => _listeners.add(fn);
  static void unlisten(void Function() fn) => _listeners.remove(fn);

  static void record(String graphId, String nodeId, String event, {String? toNodeId, String detail = ''}) {
    currentGraphId = graphId;
    currentNodeId = toNodeId ?? nodeId;
    entries.add(FlowTraceEntry(at: DateTime.now(), graphId: graphId, nodeId: nodeId, event: event, toNodeId: toNodeId, detail: detail));
    if (entries.length > 200) entries.removeRange(0, entries.length - 200);
    for (final fn in List.of(_listeners)) {
      fn();
    }
  }

  static void clear() {
    entries.clear();
    currentNodeId = '';
    for (final fn in List.of(_listeners)) {
      fn();
    }
  }
}

/// 节点执行结果：event 驱动转移；wait=true 时引擎停住等外部事件。
class FlowOutcome<R> {
  final String event;
  final R? result;
  final bool wait;
  final String detail;
  const FlowOutcome(this.event, {this.result, this.wait = false, this.detail = ''});
  const FlowOutcome.wait(this.event, {this.result, this.detail = ''}) : wait = true;
  const FlowOutcome.end({this.result, this.detail = ''}) : event = 'end', wait = false;
}

typedef FlowHandler<C, R> = Future<FlowOutcome<R>> Function(C context);

/// 运行器：按转移表串联节点。handler 缺失的节点视为直通（事件 pass），
/// 这样全节点图可以先定义、逐个接实现，未接节点不挡流程。
class FlowRunner<C, R> {
  final FlowGraph graph;
  final Map<String, FlowHandler<C, R>> handlers;
  final bool Function() isCancelled;
  String currentNodeId = '';
  bool _running = false;

  FlowRunner({required this.graph, required this.handlers, bool Function()? isCancelled}) : isCancelled = isCancelled ?? (() => false);

  bool get running => _running;

  Future<FlowOutcome<R>> run(String startNodeId, C context) async {
    if (_running) return const FlowOutcome('busy', wait: true, detail: '流程正在运行');
    _running = true;
    try {
      var nodeId = startNodeId;
      while (true) {
        if (isCancelled()) {
          AiFlowTrace.record(graph.id, nodeId, 'cancelled', detail: '打断');
          return const FlowOutcome('cancelled');
        }
        currentNodeId = nodeId;
        final node = graph.node(nodeId);
        if (node == null) return FlowOutcome('error', detail: '节点不存在: $nodeId');
        final handler = handlers[nodeId];
        final outcome = handler == null ? const FlowOutcome<dynamic>('pass') : await handler(context);
        final typed = FlowOutcome<R>(outcome.event, result: outcome.result as R?, wait: outcome.wait, detail: outcome.detail);
        if (typed.wait || node.kind == FlowNodeKind.end || typed.event == 'end') {
          AiFlowTrace.record(graph.id, nodeId, typed.event, detail: typed.detail.isEmpty ? '等待' : typed.detail);
          return typed;
        }
        final next = graph.next(nodeId, typed.event);
        AiFlowTrace.record(graph.id, nodeId, typed.event, toNodeId: next, detail: typed.detail);
        if (next == null) return typed;
        nodeId = next;
      }
    } finally {
      _running = false;
    }
  }
}

import 'package:material_ui/material_ui.dart';

import 'ai_flow_engine.dart';
import 'vzai_flow_graph.dart';

/// 工作流可视化调试：节点图（当前节点高亮）+ 运行轨迹。
class AiFlowDebugPage extends StatefulWidget {
  const AiFlowDebugPage({super.key});
  @override
  State<AiFlowDebugPage> createState() => _AiFlowDebugPageState();
}

class _AiFlowDebugPageState extends State<AiFlowDebugPage> {
  static const _nodeW = 150.0;
  static const _nodeH = 64.0;
  static const _gapX = 56.0;
  static const _gapY = 28.0;

  @override
  void initState() {
    super.initState();
    AiFlowTrace.listen(_refresh);
    VzaiFlow.load().then((_) => _refresh());
  }

  @override
  void dispose() {
    AiFlowTrace.unlisten(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Offset _pos(FlowNode n) =>
      n.x >= 0 && n.y >= 0 ? Offset(n.x, n.y) : Offset(16 + n.column * (_nodeW + _gapX), 16 + n.row * (_nodeH + _gapY));

  @override
  Widget build(BuildContext context) {
    final graph = VzaiFlow.graph;
    final errors = graph.validate();
    final width = graph.nodes.map((n) => _pos(n).dx).reduce((a, b) => a > b ? a : b) + _nodeW + 16;
    final height = graph.nodes.map((n) => _pos(n).dy).reduce((a, b) => a > b ? a : b) + _nodeH + 16;
    final trace = AiFlowTrace.entries.reversed.toList();
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: const Text('AI 工作流调试'),
        actions: [IconButton(icon: const Icon(Icons.delete_outline), tooltip: '清空轨迹', onPressed: AiFlowTrace.clear)],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text(
              errors.isEmpty
                  ? '图校验通过 · ${graph.nodes.length} 节点 ${graph.edges.length} 边 · 当前节点：${AiFlowTrace.currentNodeId.isEmpty ? '未运行' : AiFlowTrace.currentNodeId}'
                  : '图校验失败：${errors.join('；')}',
              style: TextStyle(color: errors.isEmpty ? Colors.white70 : Colors.redAccent, fontSize: 13),
            ),
          ),
          Expanded(
            flex: 3,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SingleChildScrollView(
                child: SizedBox(
                  width: width,
                  height: height,
                  child: Stack(
                    children: [
                      CustomPaint(size: Size(width, height), painter: _EdgePainter(graph, _pos, _nodeW, _nodeH, AiFlowTrace.currentNodeId)),
                      for (final n in graph.nodes)
                        Positioned(
                          left: _pos(n).dx,
                          top: _pos(n).dy,
                          width: _nodeW,
                          height: _nodeH,
                          child: _nodeCard(n, n.id == AiFlowTrace.currentNodeId),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const Divider(color: Colors.white24, height: 1),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text(
              '运行轨迹',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
            ),
          ),
          Expanded(
            flex: 2,
            child: trace.isEmpty
                ? const Center(
                    child: Text('还没有运行轨迹，让 V仔找一次片再来看', style: TextStyle(color: Colors.white54)),
                  )
                : ListView.builder(
                    itemCount: trace.length,
                    itemBuilder: (_, i) {
                      final e = trace[i];
                      final time =
                          '${e.at.hour.toString().padLeft(2, '0')}:${e.at.minute.toString().padLeft(2, '0')}:${e.at.second.toString().padLeft(2, '0')}';
                      return ListTile(
                        dense: true,
                        title: Text(
                          '${e.nodeId} --${e.event}--> ${e.toNodeId ?? '停住'}',
                          style: const TextStyle(color: Colors.white, fontSize: 13),
                        ),
                        subtitle: Text('$time ${e.detail}', style: const TextStyle(color: Colors.white54, fontSize: 12)),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _nodeCard(FlowNode n, bool active) {
    final color = switch (n.kind) {
      FlowNodeKind.start => Colors.teal,
      FlowNodeKind.decision => Colors.amber,
      FlowNodeKind.wait => Colors.deepPurple,
      FlowNodeKind.end => Colors.blueGrey,
      FlowNodeKind.action => Colors.indigo,
    };
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: active ? color : color.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: active ? Colors.white : Colors.white24, width: active ? 2 : 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            n.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
          ),
          Text(
            n.id,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white70, fontSize: 11),
          ),
          Text(
            n.description,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white54, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

class _EdgePainter extends CustomPainter {
  final FlowGraph graph;
  final Offset Function(FlowNode) pos;
  final double nodeW;
  final double nodeH;
  final String activeNodeId;
  const _EdgePainter(this.graph, this.pos, this.nodeW, this.nodeH, this.activeNodeId);

  @override
  void paint(Canvas canvas, Size size) {
    for (final e in graph.edges) {
      final from = graph.node(e.from);
      final to = graph.node(e.to);
      if (from == null || to == null) continue;
      final a = pos(from) + Offset(nodeW, nodeH / 2);
      final b = pos(to) + Offset(0, nodeH / 2);
      final active = e.from == activeNodeId;
      final paint = Paint()
        ..color = active ? Colors.white : Colors.white30
        ..strokeWidth = active ? 2 : 1
        ..style = PaintingStyle.stroke;
      final midX = (a.dx + b.dx) / 2;
      final path = Path()
        ..moveTo(a.dx, a.dy)
        ..cubicTo(midX, a.dy, midX, b.dy, b.dx, b.dy);
      canvas.drawPath(path, paint);
      canvas.drawCircle(b, 3, Paint()..color = active ? Colors.white : Colors.white30);
      if (e.label.isNotEmpty) {
        final tp = TextPainter(
          text: TextSpan(
            text: e.label,
            style: const TextStyle(color: Colors.white54, fontSize: 10),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(midX - tp.width / 2, (a.dy + b.dy) / 2 - 14));
      }
    }
  }

  @override
  bool shouldRepaint(_EdgePainter old) => old.activeNodeId != activeNodeId;
}

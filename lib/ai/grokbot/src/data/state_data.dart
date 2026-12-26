import '../models.dart';

class GrokBotCadence {
  const GrokBotCadence(this.minimum, this.maximum);

  final Duration minimum;
  final Duration maximum;
}

class GrokBotStateData {
  const GrokBotStateData(this.expressions, this.expressionCadence, this.blinkCadence);

  final List<GrokBotExpression> expressions;
  final GrokBotCadence expressionCadence;
  final GrokBotCadence? blinkCadence;
}

GrokBotCadence _cadence(int minimum, int maximum) => GrokBotCadence(Duration(milliseconds: minimum), Duration(milliseconds: maximum));

List<GrokBotExpression> _expressions(List<int> indexes) => indexes.map((index) => GrokBotExpression.values[index]).toList(growable: false);

final grokBotStateData = <GrokBotState, GrokBotStateData>{
  GrokBotState.sleeping: GrokBotStateData(_expressions([13, 22, 4]), _cadence(6000, 10000), null),
  GrokBotState.waking: GrokBotStateData(_expressions([13]), _cadence(800, 800), null),
  GrokBotState.idle: GrokBotStateData(_expressions([0, 8]), _cadence(9000, 16000), _cadence(6000, 14000)),
  GrokBotState.listening: GrokBotStateData(_expressions([10, 1, 19]), _cadence(2800, 5000), _cadence(3000, 7000)),
  GrokBotState.thinking: GrokBotStateData(_expressions([8, 16, 14, 17, 5]), _cadence(2000, 3600), _cadence(3500, 7000)),
  GrokBotState.searching: GrokBotStateData(_expressions([15, 9, 3, 20, 12, 18]), _cadence(1000, 1800), _cadence(1600, 4000)),
  GrokBotState.working: GrokBotStateData(_expressions([7, 16, 11, 10]), _cadence(1800, 3200), _cadence(2800, 5500)),
  GrokBotState.excited: GrokBotStateData(_expressions([2, 17, 21, 3, 11]), _cadence(1100, 2000), _cadence(2000, 4000)),
  GrokBotState.surprised: GrokBotStateData(_expressions([3, 21]), _cadence(2500, 4000), _cadence(1800, 3500)),
  GrokBotState.suspicious: GrokBotStateData(_expressions([14, 5, 23]), _cadence(2600, 4500), _cadence(4500, 8000)),
  GrokBotState.angry: GrokBotStateData(_expressions([7, 16]), _cadence(2200, 3800), _cadence(3500, 7000)),
  GrokBotState.drowsy: GrokBotStateData(_expressions([4, 22, 13]), _cadence(4000, 8000), null),
  GrokBotState.happy: GrokBotStateData(_expressions([2, 11, 17, 19]), _cadence(2500, 4500), _cadence(2500, 5000)),
  GrokBotState.curious: GrokBotStateData(_expressions([3, 21, 0, 15]), _cadence(1800, 3200), _cadence(2500, 5500)),
  GrokBotState.confused: GrokBotStateData(_expressions([14, 5, 8]), _cadence(2200, 3800), _cadence(2800, 5500)),
  GrokBotState.bored: GrokBotStateData(_expressions([4, 22, 0]), _cadence(3500, 6000), _cadence(4000, 8000)),
  GrokBotState.proud: GrokBotStateData(_expressions([15, 8, 2]), _cadence(3500, 6000), _cadence(3500, 7000)),
  GrokBotState.shy: GrokBotStateData(_expressions([0, 24, 13]), _cadence(3000, 5500), _cadence(3000, 6000)),
  GrokBotState.sad: GrokBotStateData(_expressions([4, 13, 22]), _cadence(4000, 7000), _cadence(4000, 8000)),
  GrokBotState.laughing: GrokBotStateData(_expressions([2, 11, 17]), _cadence(1200, 2400), _cadence(2500, 5000)),
  GrokBotState.scared: GrokBotStateData(_expressions([3, 21]), _cadence(900, 1800), _cadence(1200, 3000)),
  GrokBotState.playful: GrokBotStateData(_expressions([2, 17, 11, 8]), _cadence(1500, 3000), _cadence(2000, 4500)),
  GrokBotState.celebrate: GrokBotStateData(_expressions([2, 8, 17]), _cadence(1400, 2600), _cadence(2200, 4500)),
  GrokBotState.orbit: GrokBotStateData(_expressions([0, 8]), _cadence(4000, 8000), null),
  GrokBotState.radar: GrokBotStateData(_expressions([0, 8]), _cadence(4000, 8000), null),
  GrokBotState.progress: GrokBotStateData(_expressions([0, 8]), _cadence(4000, 8000), null),
  GrokBotState.spawning: GrokBotStateData(_expressions([3, 0]), _cadence(1200, 1200), null),
  GrokBotState.humming: GrokBotStateData(_expressions([0, 8]), _cadence(5000, 9000), _cadence(4000, 8000)),
  GrokBotState.loading: GrokBotStateData(_expressions([0, 8]), _cadence(6000, 10000), null),
  GrokBotState.dictating: GrokBotStateData(_expressions([10, 1, 19]), _cadence(4000, 8000), null),
  GrokBotState.writing: GrokBotStateData(_expressions([15, 9]), _cadence(4000, 8000), null),
  GrokBotState.sending: GrokBotStateData(_expressions([0, 8]), _cadence(4000, 8000), null),
  GrokBotState.receiving: GrokBotStateData(_expressions([19, 0, 8]), _cadence(4000, 8000), null),
  GrokBotState.uploading: GrokBotStateData(_expressions([15, 9, 8]), _cadence(4000, 8000), null),
  GrokBotState.notifying: GrokBotStateData(_expressions([3, 21, 0]), _cadence(1500, 2600), _cadence(2000, 4000)),
  GrokBotState.alerting: GrokBotStateData(_expressions([3, 21]), _cadence(2000, 3600), null),
  GrokBotState.dragging: GrokBotStateData(_expressions([3, 15, 0]), _cadence(1600, 3000), _cadence(2200, 4500)),
  GrokBotState.bouncing: GrokBotStateData(_expressions([2, 17]), _cadence(3000, 6000), null),
  GrokBotState.poweringDown: GrokBotStateData(_expressions([13, 22]), _cadence(6000, 9000), null),
};

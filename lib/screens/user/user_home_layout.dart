part of 'user_home_screen.dart';

// 근로자 홈 — 구역 보정 기록·세로 리듬 배치(RenderBox).

// ─────────────────────────────────────────────────────────────
// [CP03 Q9] 홈 본문 세로 리듬 — 보이는(높이>0) 블록 사이에만 간격을 둔다.
//   같은 수준 카드끼리 12, 그 밖(섹션 앞·뒤, 머리·날짜띠 뒤) 24(정밀 §8 V8).
//   카드들은 숨을 때 SizedBox.shrink(높이 0)를 돌려준다 — 그 자리에는 간격도 남지 않는다.
//   폭은 부모 폭 그대로(세로 Column 의 stretch 와 같다). 그리기·누르기는 자식 위치 그대로다.
// ─────────────────────────────────────────────────────────────
/// [판정290 D290-02] 보정 예약 — 바뀌기 전 기하와 그때의 입력·회차·계정.
class _ZoneAnchor {
  _ZoneAnchor({
    required this.position,
    required this.pixels,
    required this.viewport,
    required this.endY,
    required this.epoch,
    required this.seq,
    required this.uid,
  });
  final ScrollPosition position;
  final double pixels;
  final double viewport;
  /// 바뀌기 전 기준 블록(통합 날짜 영역)의 내용 좌표.
  final double endY;
  final int epoch;
  final int seq;
  final String? uid;
}

enum _Rhythm { block, card, section }

class _RhythmColumn extends MultiChildRenderObjectWidget {
  const _RhythmColumn({required super.children});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderRhythmColumn();
}

class _RhythmSlot extends ParentDataWidget<_RhythmParentData> {
  const _RhythmSlot({required this.kind, required super.child});

  final _Rhythm kind;

  @override
  void applyParentData(RenderObject renderObject) {
    final pd = renderObject.parentData! as _RhythmParentData;
    if (pd.kind != kind) {
      pd.kind = kind;
      renderObject.parent?.markNeedsLayout();
    }
  }

  @override
  Type get debugTypicalAncestorWidgetClass => _RhythmColumn;
}

class _RhythmParentData extends ContainerBoxParentData<RenderBox> {
  _Rhythm kind = _Rhythm.block;
}

class _RenderRhythmColumn extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _RhythmParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _RhythmParentData> {
  /// 같은 수준 카드끼리 12, 그 밖 24.
  static double _gap(_Rhythm prev, _Rhythm next) =>
      (prev == _Rhythm.card && next == _Rhythm.card) ? ConceptSpace.cardGap : ConceptSpace.sectionGap;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _RhythmParentData) child.parentData = _RhythmParentData();
  }

  /// 자식 높이(측정 함수)로 전체 높이를 셈한다 — 높이 0 인 자식은 간격도 더하지 않는다.
  double _stack(double Function(RenderBox child) heightOf) {
    var y = 0.0;
    _Rhythm? prev;
    var child = firstChild;
    while (child != null) {
      final pd = child.parentData! as _RhythmParentData;
      final h = heightOf(child);
      if (h > 0) {
        if (prev != null) y += _gap(prev, pd.kind);
        y += h;
        prev = pd.kind;
      }
      child = pd.nextSibling;
    }
    return y;
  }

  @override
  void performLayout() {
    final w = constraints.maxWidth;
    final childConstraints = BoxConstraints.tightFor(width: w);
    var y = 0.0;
    _Rhythm? prev;
    var child = firstChild;
    while (child != null) {
      final pd = child.parentData! as _RhythmParentData;
      child.layout(childConstraints, parentUsesSize: true);
      final h = child.size.height;
      if (h > 0) {
        if (prev != null) y += _gap(prev, pd.kind);
        pd.offset = Offset(0, y);
        y += h;
        prev = pd.kind;
      } else {
        pd.offset = Offset(0, y);
      }
      child = pd.nextSibling;
    }
    size = constraints.constrain(Size(w, y));
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final w = constraints.maxWidth;
    final childConstraints = BoxConstraints.tightFor(width: w);
    return constraints.constrain(Size(w, _stack((c) => c.getDryLayout(childConstraints).height)));
  }

  @override
  double computeMinIntrinsicHeight(double width) => _stack((c) => c.getMinIntrinsicHeight(width));

  @override
  double computeMaxIntrinsicHeight(double width) => _stack((c) => c.getMaxIntrinsicHeight(width));

  @override
  double computeMinIntrinsicWidth(double height) {
    var w = 0.0;
    var child = firstChild;
    while (child != null) {
      final cw = child.getMinIntrinsicWidth(double.infinity);
      if (cw > w) w = cw;
      child = (child.parentData! as _RhythmParentData).nextSibling;
    }
    return w;
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    var w = 0.0;
    var child = firstChild;
    while (child != null) {
      final cw = child.getMaxIntrinsicWidth(double.infinity);
      if (cw > w) w = cw;
      child = (child.parentData! as _RhythmParentData).nextSibling;
    }
    return w;
  }

  @override
  void paint(PaintingContext context, Offset offset) => defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

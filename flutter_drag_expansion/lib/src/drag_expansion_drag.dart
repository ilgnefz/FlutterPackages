part of '../flutter_drag_expansion.dart';

// ── 拖动层：手势、数据、落点 ──────────────────────────────────────────────

/// 一次拖动携带的东西：要么是一组文件，要么是一组文件夹。
@immutable
class _DragPayload {
  const _DragPayload({required this.folderIds, required this.fileIds});

  /// 拖的是文件夹标题时，存放被一起拖走的文件夹 id。
  final List<String> folderIds;

  /// 拖文件时，存放 `folderId:fileId` 形式的 id（可多个 = 多选整组）。
  final List<String> fileIds;

  bool get isFolder => folderIds.isNotEmpty;

  int get count => isFolder ? folderIds.length : fileIds.length;

  static String fileKey(String folderId, String fileId) => '$folderId:$fileId';
}

/// 落点：拖到哪个文件夹的哪个位置。
@immutable
class _DropSpot {
  const _DropSpot({
    required this.zoneId,
    this.folderId,
    this.index = -1,
    this.side = _DropSide.before,
  });

  /// 产生这个落点的 zone，用来比对 `onLeave`，避免被后一个 zone 的
  /// `onMove` 清掉（Flutter 的 leave 回调先于 move）。
  final String zoneId;

  /// 目标文件夹 id。null = 列表末尾（只用于文件夹排序）。
  final String? folderId;

  /// 插到目标文件夹文件列表的下标；-1 = 放到末尾。
  final int index;

  final _DropSide side;

  @override
  bool operator ==(Object other) =>
      other is _DropSpot &&
      other.zoneId == zoneId &&
      other.folderId == folderId &&
      other.index == index &&
      other.side == side;

  @override
  int get hashCode => Object.hash(zoneId, folderId, index, side);
}

enum _DropSide { before, after }

/// 落点区域：把 `DragTarget` 的命中简化成「上报一个候选位置」。
///
/// 列表按上 / 下半区判断插到前面还是后面；网格按左 / 右半区。
class _DropZone extends StatelessWidget {
  const _DropZone({
    required this.zoneId,
    required this.grab,
    required this.onHover,
    required this.onLeave,
    required this.onDrop,
    required this.child,
    this.acceptsFile = false,
    this.acceptsFolder = false,
    this.axis = Axis.vertical,
    this.spotAt,
    super.key,
  });

  final String zoneId;

  /// 这次拖动的抓取偏移，用来把「浮层左上角」还原成真实指针位置。
  final _GrabOffset grab;
  final void Function(_DragPayload data, _DropSpot spot) onHover;
  final VoidCallback onLeave;

  /// 松手回调带上 [DragTargetDetails]：里面的 `offset` 是浮层左上角在屏幕上的
  /// 位置，落位动画要拿它当起点（跟手浮层会在 `onDragEnd` 之后被 Flutter 移除）。
  final void Function(
    _DragPayload data,
    DragTargetDetails<_DragPayload> details,
  )
  onDrop;
  final Widget child;
  final bool acceptsFile;
  final bool acceptsFolder;
  final Axis axis;

  /// 按坐标算落点；给了它就不再走上 / 下半区那套判断。
  ///
  /// 文件区整块是一层 `DragTarget`：网格的格子之间有间距、最后一行还常常排
  /// 不满，如果只有格子自己是落点，指针一进这些空隙就「谁都没命中」——占位
  /// 和正在拖的那一项会一起凭空消失。这层兜底把空隙里的指针也映射到最近的
  /// 槽位上。
  ///
  /// 给的是**指针的全局坐标**，不是局部坐标：局部坐标会被祖先 `Transform`
  /// （让位动画）带偏，动画期间指针不动、坐标却在每帧变，落点跟着来回翻。
  /// 返回 null 表示「这次不参与判断」，退回上 / 下半区那套。
  final _DropSpot? Function(Offset global, Size size)? spotAt;

  bool _accepts(_DragPayload data) =>
      data.isFolder ? acceptsFolder : acceptsFile;

  @override
  Widget build(BuildContext context) {
    return DragTarget<_DragPayload>(
      onWillAcceptWithDetails: (DragTargetDetails<_DragPayload> details) =>
          _accepts(details.data),
      onMove: (DragTargetDetails<_DragPayload> details) {
        final RenderBox? box = context.findRenderObject() as RenderBox?;
        if (box == null || !box.hasSize) return;
        // `details.offset` 是**浮层左上角**（`指针 − 起拖锚点`），不是指针：
        // 锚点策略被换成了「锚在条目左上角」，不加回去就会整体偏一个锚点，
        // 半区判断随之偏、落点差一格。
        final Offset pointer = grab.pointerOf(details.offset);
        final Offset local = box.globalToLocal(pointer);
        final _DropSpot? resolved = spotAt?.call(pointer, box.size);
        if (resolved != null) {
          onHover(details.data, resolved);
          return;
        }
        final bool before = axis == Axis.horizontal
            ? local.dx < box.size.width / 2
            : local.dy < box.size.height / 2;
        onHover(
          details.data,
          _DropSpot(
            zoneId: zoneId,
            folderId: null,
            side: before ? _DropSide.before : _DropSide.after,
          ),
        );
      },
      onLeave: (_) => onLeave(),
      onAcceptWithDetails: (DragTargetDetails<_DragPayload> details) =>
          onDrop(details.data, details),
      builder: (
        BuildContext context,
        List<_DragPayload?> candidate,
        List<dynamic> rejected,
      ) => child,
    );
  }
}

/// 鼠标按下就拖、手指 / 笔长按 500ms 才拖的混合手势。
///
/// `LongPressDraggable` 在按住期间一动就 reject（桌面端等于拖不动）；
/// 直接用 `Draggable` 又会在触屏上吃掉父级滚动。这里按设备类型分流。
class _HybridDragRecognizer extends MultiDragGestureRecognizer {
  _HybridDragRecognizer({required this.dragSlop, super.debugOwner});

  /// 鼠标 / 触控板的起拖阈值，来自 `DragExpansionStyle.dragSlop`。
  final double dragSlop;

  @override
  String get debugDescription => 'hybrid drag (mouse immediate, touch delayed)';

  @override
  MultiDragPointerState createNewPointerState(PointerDownEvent event) {
    final bool pointer =
        event.kind == PointerDeviceKind.mouse ||
        event.kind == PointerDeviceKind.trackpad;
    return pointer
        ? _ImmediatePointerState(
            event.position,
            event.kind,
            gestureSettings,
            dragSlop,
          )
        : _DelayedPointerState(
            event.position,
            kLongPressTimeout,
            event.kind,
            gestureSettings,
          );
  }
}

/// 鼠标 / 触控板：移动超过 [slop] 就进入拖动。
///
/// 阈值取 `DragExpansionStyle.dragSlop`（默认 4，和 `MultiSelectStyle.dragSlop`
/// 一致），不用 Flutter 给鼠标的 1px——否则点文件夹标题时手一抖就会变成拖动，
/// 把展开 / 收起吞掉。
class _ImmediatePointerState extends MultiDragPointerState {
  _ImmediatePointerState(
    super.initialPosition,
    super.kind,
    super.gestureSettings,
    this.slop,
  );

  final double slop;

  @override
  void checkForResolutionAfterMove() {
    final Offset? delta = pendingDelta;
    if (delta != null && delta.distance > slop) {
      resolve(GestureDisposition.accepted);
    }
  }

  @override
  void accepted(GestureMultiDragStartCallback starter) {
    starter(initialPosition);
  }
}

/// 手指 / 笔：按住 [delay] 之后才算拖动；期间移动超阈值就放弃，把滚动让给父级。
class _DelayedPointerState extends MultiDragPointerState {
  _DelayedPointerState(
    Offset initialPosition,
    this.delay,
    PointerDeviceKind kind,
    DeviceGestureSettings? gestureSettings,
  ) : super(initialPosition, kind, gestureSettings) {
    _timer = Timer(delay, _delayPassed);
  }

  final Duration delay;
  Timer? _timer;
  GestureMultiDragStartCallback? _starter;

  void _delayPassed() {
    _timer = null;
    final GestureMultiDragStartCallback? starter = _starter;
    if (starter != null) {
      _starter = null;
      starter(initialPosition);
    } else {
      resolve(GestureDisposition.accepted);
    }
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void accepted(GestureMultiDragStartCallback starter) {
    if (_timer == null) {
      starter(initialPosition);
    } else {
      _starter = starter;
    }
  }

  @override
  void checkForResolutionAfterMove() {
    if (_timer == null) return;
    final Offset? delta = pendingDelta;
    if (delta != null && delta.distance > kTouchSlop) {
      resolve(GestureDisposition.rejected);
      _stopTimer();
    }
  }

  @override
  void rejected() {
    _stopTimer();
    super.rejected();
  }

  @override
  void dispose() {
    _stopTimer();
    super.dispose();
  }
}

/// 起拖时指针在被拖条目内的位置（= 浮层左上角到指针的那一段）。
///
/// 用可变对象在所有落点之间共享：锚点策略在起拖那一帧写入，后面每次命中
/// 都读同一个实例，不需要靠重建把值传下去。
class _GrabOffset {
  Offset value = Offset.zero;

  /// 浮层左上角 → 真实指针位置。
  Offset pointerOf(Offset feedbackTopLeft) => feedbackTopLeft + value;
}

/// 让浮层左上角对齐被拖条目的左上角。
///
/// 默认的 `pointerDragAnchorStrategy` 把浮层左上角钉在指针上，起拖那一帧
/// 卡片就「瞬移」到鼠标处。这里返回指针在条目内的本地坐标，Draggable 用它
/// 反推浮层位置，卡片于是正好盖住刚被隐藏的条目，再靠拾起动画浮起来。
///
/// 副作用是 `DragTargetDetails.offset` 从此变成「浮层左上角」，所以要顺手
/// 把这段距离记进 [grab]，落点判断时再加回去。
Offset _itemTopLeftAnchor(
  _GrabOffset grab,
  Draggable<Object> draggable,
  BuildContext context,
  Offset position,
) {
  final RenderBox? box = context.findRenderObject() as RenderBox?;
  if (box == null || !box.hasSize) {
    grab.value = Offset.zero;
    return Offset.zero;
  }
  final Offset local = box.globalToLocal(position);
  // 快速起手时指针可能已经在条目外，夹一下免得浮层整体飘走。
  grab.value = Offset(
    local.dx.clamp(0.0, box.size.width),
    local.dy.clamp(0.0, box.size.height),
  );
  return grab.value;
}

/// 用混合手势的 `Draggable`。
class _ExpansionDraggable extends Draggable<_DragPayload> {
  const _ExpansionDraggable({
    required super.data,
    required super.feedback,
    required super.child,
    required super.dragAnchorStrategy,
    required this.dragSlop,
    super.onDragStarted,
    super.onDragEnd,
  });

  /// 鼠标 / 触控板起拖阈值，透传给 [_HybridDragRecognizer]。
  final double dragSlop;

  @override
  MultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) {
    return _HybridDragRecognizer(dragSlop: dragSlop)..onStart = onStart;
  }
}

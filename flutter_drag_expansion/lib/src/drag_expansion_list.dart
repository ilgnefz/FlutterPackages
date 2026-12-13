part of '../flutter_drag_expansion.dart';

/// 两级拖动列表。
///
/// 渲染时把「文件夹标题 / 一个文件 / 网格里的一行 / 组间间隔」**拍平成行**，
/// 每一行是 `ListView.builder` 的一个 item：只有看得见的那几十行会被构建，
/// 上千条文件也不会一次性全建出来。行高由几何算出，所以落点换算、让位补间、
/// 整组高度都还是原来那套算法。
///
/// 展开 / 收起按行逐格露出：文件夹里第 i 行只露出「目标高度盖过前 i 行之后的
/// 那一段」，求和恰好等于 `总高 × 进度`，观感和原来整块 `AnimatedSize` 一样
/// 是从下往上长出来的，但不用把整组当成一个 widget。
///
/// 高度无界时（外层又套了 `SingleChildScrollView` 之类）退化成 `Column`，
/// 否则 `ListView` 拿不到高度约束会报错。
class DragExpansionList extends StatefulWidget {
  const DragExpansionList({
    super.key,
    required this.folders,
    required this.onChanged,
    this.style = const DragExpansionStyle(),
    this.controller,
    this.padding = EdgeInsets.zero,
  });

  final List<DragExpansionFolder> folders;
  final ValueChanged<List<DragExpansionFolder>> onChanged;
  final DragExpansionStyle style;

  /// 内容区的滚动控制器。要挂 `Scrollbar`（或者从外面控制滚动位置）时传进来，
  /// 不传就由 `ListView` 用默认的 `PrimaryScrollController`。
  final ScrollController? controller;

  /// 内容内边距，作用在滚动区域里层：行宽会相应减掉左右边距。
  final EdgeInsets padding;

  @override
  State<DragExpansionList> createState() => _DragExpansionListState();
}

class _DragExpansionListState extends State<DragExpansionList>
    with TickerProviderStateMixin {
  final Set<String> _expanded = <String>{};
  final Set<String> _seenFolders = <String>{};

  /// 选中的文件（只存**文件 id**，按点选顺序）。
  ///
  /// 以前存的是 `folderId:fileId`，有问题：文件被拖到别的分组、或调用方重新
  /// 解析后分组 id 变了（`TVGroup` 这种按文件名算出来的 id 就会变），同一个
  /// 文件在两帧之间就不是同一个 key 了 —— 数据一重建选中就整片消失。文件 id
  /// 才是身份，分组 id 只是它「此刻挂在哪」，用的时候现查。
  final Set<String> _selected = <String>{};

  /// 正在播展开 / 收起动画的文件夹；播完就从这里移除并销毁 controller。
  final Map<String, AnimationController> _folds =
      <String, AnimationController>{};

  /// Shift 连选的起点（上一次点过的文件）。
  String? _anchorKey;

  /// 起拖时指针在被拖条目内的位置，落点判断用它把「浮层左上角」还原成指针。
  final _GrabOffset _grab = _GrabOffset();

  _DragPayload? _dragging;
  _DropSpot? _dropSpot;

  // 网格 / 行的几何，build 里按可用宽度算一次。
  double _fileWidth = 0;
  int _columns = 1;
  double _cellWidth = 0;
  double _cellHeight = 0;

  /// 本帧行列表的下标表，`findChildIndexCallback` 靠它把 key 映回新下标
  /// ——插入 / 移除一行时，行的 State（让位动画）才能跟着条目走，而不是按
  /// 下标顺延错位。
  Map<Key, int> _rowIndex = <Key, int>{};

  /// 起拖时 0→1 的「拾起」进度，喂给浮层的阴影和缩放。
  ///
  /// 浮层在起拖那一帧就建好了，后面不会再重建，所以它的外观动画只能靠
  /// 这个 notifier 推（不能用 setState，那会重建整个列表）。
  final ValueNotifier<double> _lift = ValueNotifier<double>(0);
  AnimationController? _liftController;

  /// 松手后的落位飞行：Flutter 在 `onDragEnd` 之后会把跟手浮层从 overlay 摘掉，
  /// 所以这里放一份「副本」，从松手那一刻的位置补间到落点占位，飞完再提交数据。
  /// 只用一份（同时只会有一项在飞），字段为 null 表示没在飞。
  OverlayEntry? _flightEntry;
  AnimationController? _flightController;

  /// 起拖时节点 builder 给出的内容。跟手浮层和落位飞行都用它，保证「拎起来
  /// 的东西」和列表里那一格长得一样。没有 builder 时为 null，走默认卡片。
  Widget? _dragContent;

  /// 刚落位的文件：`folder:file` → 松手那一刻它相对**最终槽位**的偏移。
  ///
  /// 行 / 格子首次挂载时拿它当起点，滑回零；落位那一帧之后的下一帧清空，避免
  /// 后续重建又按旧偏移起飞。
  Map<String, Offset> _landing = const <String, Offset>{};

  /// 松手算出来的新顺序，先自己按它画，不等父组件重建。
  ///
  /// 只等父组件的话，中间那一帧还是「旧顺序 + 条目抽走」的样子：条目先回原位
  /// 再滑到落点，看着就是闪一下；父组件要是晚一帧、或者干脆同步 setState 排到
  /// 下一帧，落位动画的起点还会错。这里自己顶上，落位从松手那一刻就开始了。
  List<DragExpansionFolder>? _settled;

  /// 新顺序已经交给父组件了。交给它之前父级哪怕重建，也不能把 [_settled] 丢掉
  /// ——那正是「旧顺序闪一帧」的来路。
  bool _dropSent = false;

  /// 上一帧每个格子 / 每一行的绝对位置（内容坐标，不含 padding）。
  /// 元素因为换行 / 换行序被重建时，用它算出「从哪儿滑过来」。
  Map<String, Offset> _prevTops = const <String, Offset>{};

  /// 本帧的绝对位置，[_buildRows] 里填；[_prevTops] 的下一帧版本。
  Map<String, Offset> _tops = const <String, Offset>{};

  /// 本帧每一组占的内容区间（标题顶 → 组末尾，含组后那道间隔；内容坐标）。
  ///
  /// 拖分组时**只用它**算落点，不再看指针命中了哪一层 `DropZone`。原因：命中
  /// 测试走的是行的绘制位置，而让位动画期间行还在 `Transform` 里移动——指针
  /// 不动、命中的行却在换，落点跟着翻，占位一会儿插到这儿、一会儿弹回末尾。
  /// 按内容坐标查区间就跟动画无关了，指针不动落点就一定不动。
  ///
  /// 被拖的那一组不在里面（它已经从行序列里换成占位了）。
  Map<String, ({double top, double bottom})> _folderRanges =
      const <String, ({double top, double bottom})>{};

  /// 本帧分组占位实际占的区间（内容坐标，含占位后面那道间隔）；没在拖分组时
  /// 是 null。
  ({double top, double bottom})? _placeholderSpan;

  /// 落位那一帧的起点偏移。[_applyDrop] 打开 [_dropFrame]，下面这次 build 里
  /// 按绝对位置差算出来，给每一行 / 每一格当起点；下一帧清掉。
  bool _dropFrame = false;

  /// 落点刚变过：这一帧要按「上一帧位置 → 这一帧位置」给行算让位起点。
  ///
  /// 拖分组时占位会跟着落点换位置，下面的组要整体挪一段。不补这一段起点的话
  /// 就是硬跳（用户看到的就是「其他项不让位」），补了才和文件行一样滑过去。
  bool _spotFrame = false;
  Map<String, Offset> _dropShift = const <String, Offset>{};

  /// 占位的 key：飞行终点直接从它的 RenderBox 取屏幕坐标。
  /// 同一时刻只有一个占位（文件格或整组），共用一个 key 即可。
  final GlobalKey _placeholderKey = GlobalKey(debugLabel: 'drop-flight-target');

  @override
  void initState() {
    super.initState();
    _rememberFolders(widget.folders);
    // 起拖后条目本身会被抽走（占位替它站着），承载手势识别器的 State 跟着
    // 销毁，识别器一并 dispose —— 松手时如果指针不在任何落点上（列表下方
    // 的空白、窗口外），`onDragEnd` 永远不来。全局指针路由不依赖识别器，
    // 用它兜底收尾，否则被拖的条目就永久消失了。
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointerUp);
  }

  @override
  void didUpdateWidget(covariant DragExpansionList oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 按**内容**比，不看引用：ConsumerWidget 每次 build 都造一份新 List 是常态，
    // 内容没变就什么都不用做。旧版只看 identical，父组件一重建就 `_endDrag()`，
    // 拖动当场被掐断、占位消失，跨组落点自然也就接不上了。
    if (_sameFolders(oldWidget.folders, widget.folders)) return;
    _rememberFolders(widget.folders);
    // 父级换数据了：正常情况这就是我们自己交出去的那份 next（结构一致，画面
    // 上没有任何变化）；被外部覆盖时以父级为准，才知道该显示什么。还没交出去
    // 就重建的那种，先留着自己这份，否则又闪回旧顺序。
    if (_dropSent) {
      _settled = null;
      _dropSent = false;
    }
    _endDrag();
    _selected.retainWhere((String id) => _folderOfFile(id) != null);
    _dropMissingFolds();
  }

  /// 当前要画的分组：松手后的一小段时间用自己算出来的顺序（[`_settled`]），
  /// 其余时候就是父组件给的。
  List<DragExpansionFolder> get _folders => _settled ?? widget.folders;

  /// 只比「结构」：分组顺序、id，以及每个组里的文件 id 顺序。
  ///
  /// 标题变化（改名）不算——id 才是身份，改名不影响展开 / 选中 / 拖动定位，
  /// 不该把正在进行的手势打断。文件标题、展开状态同理都不比。
  static bool _sameFolders(
    List<DragExpansionFolder> a,
    List<DragExpansionFolder> b,
  ) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      final DragExpansionFolder x = a[i];
      final DragExpansionFolder y = b[i];
      if (x.id != y.id) return false;
      if (x.files.length != y.files.length) return false;
      for (int j = 0; j < x.files.length; j++) {
        if (x.files[j].id != y.files[j].id) return false;
      }
    }
    return true;
  }

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointerUp);
    for (final AnimationController controller in _folds.values) {
      controller.dispose();
    }
    _folds.clear();
    _cancelFlight();
    _liftController?.dispose();
    _lift.dispose();
    super.dispose();
  }

  /// 松手兜底：落点没接住时，按最后一次已知落点自己落位。
  ///
  /// 正常路径是 `DragTarget.onAcceptWithDetails`，那时 [\_dragging] 已经清空，
  /// 这里什么都不做。但 `DragTarget` 的接收看的是**上一次 move 命中的那个
  /// State**：拖动中我们一直在换行 / 换占位，命中的那个 element 经常被重建，
  /// 松手时 `didDrop` 发现 `!mounted` 直接返回——拖动静默失败，占位消失、顺序
  /// 回到原样，看着就是「松手没动画」外加「别的项瞬移」。而且被拖条目的
  /// `Draggable` 自己也早被抽走了（`onDragEnd` 不会来），只能靠这里补。
  ///
  /// 补的时候只要指针还在组件内、手里还有落点，就当正常落位；指针已经出了
  /// 组件（拖到别处）才算取消。
  void _onPointerUp(PointerEvent event) {
    if (event is! PointerUpEvent) return;
    if (_dragging == null) return;
    // 落位飞行期间，手势那头已经走完 didDrop，这里的 up 是迟到的兜底：
    // 别把飞行中的占位 / 状态清掉，让 [_finishFlight] 收尾。
    if (_flightController != null) return;
    final Offset pointer = event.position;
    // 等这一轮事件里 Draggable 自己的收尾跑完：落点接住了的话 [_dragging] 就空了。
    scheduleMicrotask(() {
      if (!mounted || _dragging == null) return;
      if (_flightController != null) return;
      final _DragPayload data = _dragging!;
      if (_dropSpot == null || !_contains(pointer)) {
        _endDrag();
        return;
      }
      // 浮层左上角 = 指针 - 起拖时记下的抓取偏移，和 `details.offset` 同义。
      _dropPayload(data, pointer - _grab.value);
    });
  }

  /// 这个全局坐标落在组件里吗？
  bool _contains(Offset global) {
    final RenderBox? box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return false;
    return (Offset.zero & box.size).contains(box.globalToLocal(global));
  }

  void _rememberFolders(List<DragExpansionFolder> folders) {
    for (final DragExpansionFolder folder in folders) {
      if (_seenFolders.add(folder.id) && folder.initiallyExpanded) {
        _expanded.add(folder.id);
      }
    }
  }

  /// 文件夹被删掉时，顺手收掉它还在跑的展开动画。
  void _dropMissingFolds() {
    final Set<String> alive = <String>{
      for (final DragExpansionFolder folder in _folders) folder.id,
    };
    final List<String> gone = <String>[
      for (final String id in _folds.keys)
        if (!alive.contains(id)) id,
    ];
    for (final String id in gone) {
      _folds.remove(id)?.dispose();
    }
    _expanded.retainWhere(alive.contains);
  }

  bool _isExpanded(String id) => _expanded.contains(id);

  /// 这一组的文件行要不要画：目标是展开，或者正在收起的动画里（还得占位）。
  bool _rowsVisible(String id) =>
      _expanded.contains(id) || _folds.containsKey(id);

  /// 展开进度：0 = 完全收起，1 = 完全展开。
  double _foldProgress(String id) {
    final AnimationController? controller = _folds[id];
    if (controller == null) return _isExpanded(id) ? 1.0 : 0.0;
    return widget.style.curve.transform(controller.value);
  }

  void _toggle(String id) {
    final bool expand = !_expanded.contains(id);
    if (expand) {
      _expanded.add(id);
    } else {
      _expanded.remove(id);
    }
    final AnimationController controller = _folds.putIfAbsent(id, () {
      final AnimationController created = AnimationController(
        vsync: this,
        duration: widget.style.duration,
        value: expand ? 0.0 : 1.0,
      );
      created.addListener(_onFoldTick);
      created.addStatusListener(
        (AnimationStatus status) => _onFoldStatus(id, status),
      );
      return created;
    });
    setState(() {});
    if (expand) {
      controller.forward();
    } else {
      controller.reverse();
    }
  }

  void _onFoldTick() {
    if (!mounted) return;
    setState(() {});
  }

  void _onFoldStatus(String id, AnimationStatus status) {
    if (status != AnimationStatus.completed &&
        status != AnimationStatus.dismissed) {
      return;
    }
    final AnimationController? controller = _folds.remove(id);
    controller?.dispose();
    if (mounted) setState(() {});
  }

  void _setSpot(_DropSpot spot) {
    if (spot == _dropSpot) return;
    final _DragPayload? dragging = _dragging;
    // 拖文件悬到折叠的组上：当场把它展开，占位才有地方落。原先只在松手
    // 落位时才 `_expanded.add(target)`，拖动过程中那组一直是收起的，指针
    // 移过去既看不到占位也看不到让位，像「拖过去没反应 / 卡住」。
    final String? target = spot.folderId;
    final bool expandTarget =
        dragging != null &&
        !dragging.isFolder &&
        target != null &&
        !_expanded.contains(target);
    setState(() {
      _dropSpot = spot;
      // 拖分组：占位要挪到新落点上，下面的组跟着让位。让这次挪动走动画（见
      // `_recordTops`），否则整块瞬移——看着就是「拖起来除了占位什么都不动」。
      _spotFrame = true;
      if (expandTarget) {
        _expanded.add(target);
        // 走展开动画，别直接摊开：一瞬间长出一整块会把下面的行整体顶掉，
        // 看着就是「别的项瞬移」。动画里下面的行是一点点让开的。
        _replayFold(target);
      }
    });
    // 起点只给这一帧用：下一帧清掉，滚动重建的行才不会又按旧偏移起飞。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _dropFrame || _dropShift.isEmpty) return;
      setState(() => _dropShift = const <String, Offset>{});
    });
  }

  /// 指针离开某个落点：**拖动期间不收占位**。
  ///
  /// 占位只在三处变：起拖时落在原位、hover 到新落点挪过去、松手时由
  /// [_endDrag] 清掉。`onLeave` 不清的理由有两条：
  ///
  /// - 跨行 / 跨组时 Flutter 的 leave 回调先于下一个 move，清了会闪一帧；
  ///   原先靠比对 `zoneId` 挡着，只在「离开后压根没有新落点」时才真的清。
  /// - 拖出组件（右侧面板、别的可滚动区、窗口外）时后面**没有**任何落点接手，
  ///   一清就再也补不回来：被拖项已经从槽位里抽走，整块塌一格，看着像丢了
  ///   东西。官方 `ReorderableListView` 的做法也是让 gap 停在最后一次有效
  ///   落点，直到松手。
  ///
  /// 松手时指针不在任何落点上 → `DragTarget` 不会 `onAccept`，由
  /// [_onPointerUp] 兜底 [_endDrag]，等价取消，数据不动。
  void _clearSpot(String zoneId) {
    if (_dragging != null) return;
    if (_dropSpot?.zoneId != zoneId) return;
    setState(() => _dropSpot = null);
  }

  void _startDrag(_DragPayload data, _DropSpot spot, Widget? content) {
    _liftController?.dispose();
    _lift.value = 0;
    final AnimationController lift = AnimationController(
      vsync: this,
      // 和官方 `ReorderableListView` 的拾起动画、以及
      // 让位动画（`DragExpansionStyle.duration`）同一个量级。
      duration: widget.style.duration,
    )..addListener(_tickLift);
    _liftController = lift;
    lift.forward();
    setState(() {
      _dragContent = content;
      _dragging = data;
      // 起拖即落在「自己原来那一格」：占位先占住原位，条目不会被抽走一格
      // 再补回来（那样一松手就先塌一块再弹开）。
      _dropSpot = spot;
    });
  }

  void _tickLift() {
    final AnimationController? controller = _liftController;
    if (controller == null) return;
    _lift.value = controller.value;
  }

  void _endDrag() {
    if (_dragging == null && _dropSpot == null && _liftController == null) {
      return;
    }
    _liftController?.dispose();
    _liftController = null;
    // 直接把 `_lift` 归零会**同步**通知 `ValueListenableBuilder` 重建；从
    // `didUpdateWidget` 这类 build 阶段进来的话就是「构建期间 markNeedsBuild」。
    // 归零只是复位浮层缩放，等这一帧过去再设即可，观感不受影响。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _lift.value = 0;
    });
    // 取消拖动（松在列表外）：拖分组时所有组都收起过，这里也要让它们长回来，
    // 否则整列会「啪」一下摊开。
    final bool folderDrag = _dragging?.isFolder ?? false;
    setState(() {
      _dragging = null;
      _dropSpot = null;
      _dragContent = null;
    });
    if (folderDrag) {
      for (final DragExpansionFolder folder in _folders) {
        if (_expanded.contains(folder.id)) _replayFold(folder.id);
      }
    }
  }

  _DragPayload _payloadForFile(String folderId, String fileId) {
    if (_selected.length > 1 && _selected.contains(fileId)) {
      // 按**点选顺序**收集（`_selected` 是插入有序的 LinkedHashSet），不要按
      // 文件夹 / 文件顺序扫一遍：那样整组拖走时组内次序会退回列表顺序，
      // 「先点的那一项落在最前面」在整组落位里就看不到——浮层、落位、以及
      // 拖完之后的组内换位都按点选顺序。
      //
      // 负载里仍需 `folderId:fileId`（落位要按「从哪一组搬走」算），分组 id
      // 现查：选中的文件可能刚被挪到别的组。
      final List<String> ids = <String>[
        for (final String id in _selected)
          if (_folderOfFile(id) case final String folder)
            _DragPayload.fileKey(folder, id),
      ];
      return _DragPayload(folderIds: const <String>[], fileIds: ids);
    }
    return _DragPayload(
      folderIds: const <String>[],
      fileIds: <String>[_DragPayload.fileKey(folderId, fileId)],
    );
  }

  void _onFileTap(String fileId) {
    final String key = fileId;
    final Set<LogicalKeyboardKey> keys =
        HardwareKeyboard.instance.logicalKeysPressed;
    final bool multi =
        keys.contains(LogicalKeyboardKey.controlLeft) ||
        keys.contains(LogicalKeyboardKey.controlRight) ||
        keys.contains(LogicalKeyboardKey.metaLeft) ||
        keys.contains(LogicalKeyboardKey.metaRight);
    final bool shift =
        keys.contains(LogicalKeyboardKey.shiftLeft) ||
        keys.contains(LogicalKeyboardKey.shiftRight);

    if (shift && _anchorKey != null) {
      _selectRange(key, additive: multi);
      return;
    }
    setState(() {
      _anchorKey = key;
      if (multi) {
        if (!_selected.remove(key)) _selected.add(key);
        return;
      }
      // 再点一次「已经选中的那一项」就取消选中：选中状态得能点掉。
      // 之前不管点几次都是「清空 + 选中这一项」，选错了只能 Ctrl 点回来。
      // 多选时仍然收敛到这一项——从一堆里挑一个是常见语义，不在这里取消。
      if (_selected.length == 1 && _selected.contains(key)) {
        _selected.remove(key);
      } else {
        _selected
          ..clear()
          ..add(key);
      }
    });
  }

  /// Shift 点选：把「锚点到当前文件」这一段并进选区。
  ///
  /// 范围按**可见顺序**算（只算展开的文件夹），不会偷偷选中折叠文件夹里
  /// 看不见的文件。锚点留在原地，所以连续 Shift 点选是从同一起点伸缩。
  /// 带 Ctrl / Cmd 时是并集，否则替换成这一段。
  ///
  /// 顺序按**手势方向**排：锚点是 1 号，越靠近这次点的那一端号越大。从第 6
  /// 个 Shift 点到第 4 个，序号就该是 6→1、5→2、4→3；按可见顺序正着排会变成
  /// 4→1、5→2、6→3，和手指走的方向反着来。整组拖走时也按这个顺序落位，
  /// 序号和落位顺序是同一套。
  void _selectRange(String key, {required bool additive}) {
    final List<String> order = _visibleFileIds();
    final int to = order.indexOf(key);
    final int from = order.indexOf(_anchorKey ?? '');
    if (from < 0 || to < 0) {
      // 锚点所在的文件夹被收起 / 删掉了，退回单选。
      setState(() {
        _anchorKey = key;
        _selected
          ..clear()
          ..add(key);
      });
      return;
    }
    final List<String> range = from <= to
        ? order.sublist(from, to + 1)
        : order.sublist(to, from + 1).reversed.toList();
    setState(() {
      if (!additive) _selected.clear();
      for (final String id in range) {
        // 先删再插：已经在选区里的也要挪到这次手势排出来的位置上，
        // 否则「往回缩一段」时序号还停在上一轮。
        _selected.remove(id);
        _selected.add(id);
      }
    });
  }

  /// 浮层左上角锚在条目左上角（而不是指针上），起拖时卡片不会瞬移到鼠标处。
  Offset _anchor(
    Draggable<Object> draggable,
    BuildContext context,
    Offset position,
  ) => _itemTopLeftAnchor(_grab, draggable, context, position);

  /// 当前看得见的文件（按渲染顺序）：折叠文件夹里的不算。
  List<String> _visibleFileIds() {
    final List<String> ids = <String>[];
    for (final DragExpansionFolder folder in _folders) {
      if (!_isExpanded(folder.id)) continue;
      for (final DragExpansionFile file in folder.files) {
        ids.add(file.id);
      }
    }
    return ids;
  }

  /// 这个文件现在挂在哪个分组（选中只记文件 id，用到分组时现查）。
  String? _folderOfFile(String fileId) {
    for (final DragExpansionFolder folder in _folders) {
      for (final DragExpansionFile file in folder.files) {
        if (file.id == fileId) return folder.id;
      }
    }
    return null;
  }

  ({DragExpansionFolder folder, DragExpansionFile file})? _findFileByKey(
    String key,
  ) {
    for (final DragExpansionFolder folder in _folders) {
      for (final DragExpansionFile file in folder.files) {
        if (_DragPayload.fileKey(folder.id, file.id) == key) {
          return (folder: folder, file: file);
        }
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final DragExpansionStyle style = widget.style;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = constraints.maxWidth.isFinite
            ? math.max(1.0, constraints.maxWidth - widget.padding.horizontal)
            : 600.0;
        // 文件格和文件夹条同宽：`indent` 是**内容**的左缩进（图标 / 文字往
        // 右让，做出层级感），不参与几何计算。早先把它从宽度里减掉，文件行
        // 就比父级窄一条、右边空出 32px，看着像没对齐。
        _fileWidth = width;
        if (style.viewMode == DragExpansionViewMode.grid) {
          _columns = math.max(
            1,
            (_fileWidth /
                    math.max(
                      1.0,
                      style.gridMaxCellWidth + style.gridCrossAxisSpacing,
                    ))
                .ceil(),
          );
          _cellWidth = math.max(
            1.0,
            (_fileWidth - style.gridCrossAxisSpacing * (_columns - 1)) /
                _columns,
          );
          _cellHeight = math.max(
            1.0,
            style.gridMainAxisExtent ??
                _cellWidth / math.max(0.01, style.gridAspectRatio),
          );
        } else {
          _columns = 1;
          _cellWidth = _fileWidth;
          _cellHeight = style.fileHeight;
        }

        final List<_RowSpec> rows = _buildRows();
        // 拖动期间指针下面是别的行 / 空白，那些地方没有「手型」光标，光标会
        // 掉回箭头。整块兜一层：拖动中一律是可点手型，和列表 / 网格里一致。
        final MouseCursor cursor = _dragging != null
            ? SystemMouseCursors.click
            : MouseCursor.defer;
        if (!constraints.hasBoundedHeight) {
          // 外层没给高度（比如又套了一层 SingleChildScrollView）：
          // `ListView` 拿不到高度约束会报错，退回 Column，行为与旧版一致。
          return MouseRegion(
            cursor: cursor,
            child: Padding(
              padding: widget.padding,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  for (final _RowSpec row in rows) _buildRow(context, row),
                ],
              ),
            ),
          );
        }
        // 内容比视口短时，最后一行之下、内边距里都是空白：行级落点一个都
        // 覆盖不到，指针一进这些地方就「谁都不接」，占位和被拖的条目会一起
        // 消失。把整张列表包成一层落点当兜底——它是行落点的**祖先**，只在其
        // 后面排队，行内命中时轮不到它，指针落在空白处才由它接手。
        return MouseRegion(
          cursor: cursor,
          child: _DropZone(
            zoneId: 'list-tail',
            grab: _grab,
            acceptsFile: true,
            acceptsFolder: true,
            onHover: (data, spot) =>
                _setSpot(data.isFolder ? spot : _tailSpot(data)),
            onLeave: () => _clearSpot('list-tail'),
            onDrop: _dropAtSpot,
            // 拖分组时整块列表的空白也得按内容坐标算。这条兜底平时兜住「指针
            // 落在最后一行之下」，可让位动画把行移开时指针也可能落到它上面；
            // 不给它 `spotAt` 就只剩「落到末尾」，占位就被一下打回最下面。
            spotAt: (Offset global, Size size) =>
                (_dragging?.isFolder ?? false) ? _folderSpotAt(global) : null,
            child: ListView.builder(
              controller: widget.controller,
              padding: widget.padding,
              itemCount: rows.length,
              // 行插入 / 移除时按 key 找回旧下标：让位动画的 State 跟着条目走。
              findChildIndexCallback: (Key key) => _rowIndex[key],
              itemBuilder: (BuildContext context, int index) =>
                  _buildRow(context, rows[index]),
            ),
          ),
        );
      },
    );
  }

  /// 列表空白处（最后一行之下、内边距里）算落到哪儿。
  ///
  /// 文件落到最后一组的结尾——用户把东西拖到列表末尾，就是要它排在最后；
  /// 分组落到整张列表之后。没有分组时给 null，`_dropFiles` 会退回被拖项
  /// 自己所在的组。
  _DropSpot _tailSpot(_DragPayload data) {
    if (!data.isFolder && _folders.isNotEmpty) {
      return _DropSpot(zoneId: 'list-tail', folderId: _folders.last.id);
    }
    return const _DropSpot(zoneId: 'list-tail', folderId: null);
  }

  // ── 行 ──────────────────────────────────────────────────────────────────

  /// 把当前状态拍平成行序列。顺序 = 标题、展开区（按槽位分行）、组间间隔。
  ///
  /// 拖分组时被拖的那一组不再按原位画：整组收成一条「标题高」的占位，插到
  /// 落点指示的位置上（[`_folderInsertIndex`]），其余分组跟着上下让位。占位
  /// 挂在原位不动的话，指针扫过别的组时什么都不会变，用户根本看不出松手会
  /// 落在第几个位置——只剩末尾一条空档，看起来就是「占位永远在最后一个」。
  List<_RowSpec> _buildRows() {
    final DragExpansionStyle style = widget.style;
    final List<_RowSpec> rows = <_RowSpec>[];
    final Map<Key, int> index = <Key, int>{};
    final List<DragExpansionFolder> folders = _folders;

    void add(_RowSpec row) {
      index[row.key] = rows.length;
      rows.add(row);
    }

    final _DragPayload? dragging = _dragging;
    final bool folderDrag = dragging?.isFolder ?? false;
    final Set<String> moving = folderDrag
        ? dragging!.folderIds.toSet()
        : const <String>{};
    DragExpansionFolder? dragged;
    if (folderDrag) {
      for (final DragExpansionFolder folder in folders) {
        if (moving.contains(folder.id)) {
          dragged = folder;
          break;
        }
      }
    }
    // 其余的组：占位要插在它们中间，所以先排好再往里插。
    final List<DragExpansionFolder> rest = folderDrag
        ? <DragExpansionFolder>[
            for (final DragExpansionFolder folder in folders)
              if (!moving.contains(folder.id)) folder,
          ]
        : folders;
    final int insert = folderDrag ? _folderInsertIndex(rest, moving) : -1;

    void addPlaceholder() {
      final DragExpansionFolder folder = dragged!;
      // 拖动期间整组收起，占位只有标题高：占位和松手后放下的东西一样高，
      // 拖动中列表不会因为「占位比目标矮/高一截」而反复跳。
      add(_FolderPlaceholderRow(folder: folder, height: style.folderHeight));
      // 间隔跟着占位走，否则占位贴着下一组，看着少一道缝。
      add(_GapRow(folderId: folder.id, height: style.folderSpacing));
    }

    int emitted = 0;
    for (int i = 0; i < rest.length; i++) {
      final DragExpansionFolder folder = rest[i];
      if (folderDrag && emitted == insert) addPlaceholder();
      add(_HeaderRow(folder: folder, index: i, height: style.folderHeight));
      // 拖分组时**所有**组都先收起成标题条，只留一个紧凑的标题列表。
      //
      // 只收被拖的那一组不行：别的组还摊着几十行文件，落点「放到这一组后面」
      // 意味着占位要跳过这一整组的高度——指针只往下挪了十几像素，占位却从
      // 第 1 个位置一下蹦到第 3 个位置附近，看着就像「一次跳过两个」，而且
      // 收 / 放之间整块内容还在位移。全收起之后每个组都只有标题那么高，
      // 指针走一格、占位就挪一格，看到的就是落到的位置。
      if (!folderDrag && _rowsVisible(folder.id)) {
        _addFileRows(folder, add);
      }
      add(_GapRow(folderId: folder.id, height: style.folderSpacing));
      emitted++;
    }
    if (folderDrag && emitted == insert) addPlaceholder();

    _rowIndex = index;
    _recordTops(rows);
    return rows;
  }

  /// 拖分组时占位该插到 [rest] 的第几个位置（0 = 最前，`rest.length` = 最后）。
  ///
  /// 和 `_foldersAfterDrop` 用同一套换算：落点在哪一组的前 / 后，就插到那一组
  /// 的前 / 后；落点还是被拖的组自己（起拖那一帧的默认落点）就留在原位，否则
  /// 一拎起来就先跳到末尾，看着像「分组永远只能拖到最后」。
  int _folderInsertIndex(List<DragExpansionFolder> rest, Set<String> moving) {
    final _DropSpot? spot = _dropSpot;
    final String? target = spot?.folderId;
    if (target != null) {
      final int at = rest.indexWhere(
        (DragExpansionFolder folder) => folder.id == target,
      );
      if (at >= 0) {
        return at + (spot!.side == _DropSide.before ? 0 : 1);
      }
      if (moving.contains(target)) {
        final int origin = _folders.indexWhere(
          (DragExpansionFolder folder) => moving.contains(folder.id),
        );
        if (origin >= 0) {
          return <DragExpansionFolder>[
            for (int i = 0; i < origin; i++)
              if (!moving.contains(_folders[i].id)) _folders[i],
          ].length;
        }
      }
    }
    // 没落在任何组上（列表末尾的空白）：放到最后。
    return rest.length;
  }

  /// 记下这一帧每一行 / 每个文件格的绝对位置（内容坐标）。
  ///
  /// 两个用途：
  ///
  /// - 网格里一格换行（前面插了一格，整行往左挤、最后一格掉到下一行）时，它
  ///   所在的 `Stack` 变了，element 只能新建。新建的 element 不知道「自己原来
  ///   在哪」，就只剩瞬移；有上一帧的位置就能从旧位置滑过来。
  /// - 落位那一帧整体挪了位置（分组换了顺序、整组展开把下面的行顶开）：按下标
  ///   记的 `anchor` 一点没变，靠它算不出位移，只有绝对位置差能说明「谁该滑
  ///   多远」。
  void _recordTops(List<_RowSpec> rows) {
    final DragExpansionStyle style = widget.style;
    final bool grid = style.viewMode == DragExpansionViewMode.grid;
    final double stepX = grid ? _cellWidth + style.gridCrossAxisSpacing : 0;
    final Map<String, Offset> tops = <String, Offset>{};
    final Map<String, ({double top, double bottom})> ranges =
        <String, ({double top, double bottom})>{};
    double top = 0;
    // 参考布局的坐标：跳过分组占位，也就是「占位不存在时」每一组会出现在哪。
    // 落点判断必须用这一套——用含占位的实际位置就有反馈：占位一挪，组的
    // 区间跟着挪，指针落在新位置又得出相反的落点，两套布局互相追，屏幕上看
    // 就是其它项闪来闪去。
    double ref = 0;
    ({double top, double bottom})? placeholder;
    // 被拖走的那一组（含它后面那道间隔）不许进参考布局：它已经不在列表里
    // 了，占着一段参考高度就会把后面几组的区间整体推下去，指针一越过它就被
    // 判成「落到被拖组自己身上」。
    final Set<String> moving = _dragging?.folderIds.toSet() ?? const <String>{};
    for (final _RowSpec row in rows) {
      if (row is _FilesRow) {
        for (int i = 0; i < row.count; i++) {
          final DragExpansionFile? file = row.slots[row.start + i].file;
          if (file == null) continue;
          tops[_DragPayload.fileKey(row.folder.id, file.id)] = Offset(
            grid ? i * stepX : 0,
            top,
          );
        }
      }
      tops[_rowTopKey(row)] = Offset(0, top);
      if (row is _FolderPlaceholderRow) {
        // 占位本身不是可落的位置，但从指针的屏幕位置换回参考坐标时要用它的
        // 实际区间（占位在指针上方就得把那一段高度扣掉）。
        placeholder = (top: top, bottom: top + row.height);
      } else if (row is _GapRow &&
          placeholder != null &&
          moving.contains(row.folderId) &&
          placeholder.bottom == top) {
        // 占位后面那道间隔也归占位。只扣占位本身的话参考坐标会比实际坐标
        // 少扣一道缝，指针在下组里还差几像素就提前翻面。
        placeholder = (top: placeholder.top, bottom: top + row.height);
      } else {
        // 每一组的上下边界：标题 / 文件行 / 组间间隔都算在所属那组里（间隔算
        // 上一组的尾巴），拖分组时用它按内容坐标判「指针落在哪一组、过了中线
        // 没有」。
        final String folderId = switch (row) {
          _HeaderRow r => r.folder.id,
          _FilesRow r => r.folder.id,
          _GapRow r => r.folderId,
          _FolderPlaceholderRow r => r.folder.id,
        };
        final ({double top, double bottom})? prev = ranges[folderId];
        if (!moving.contains(folderId)) {
          ranges[folderId] = (top: prev?.top ?? ref, bottom: ref + row.height);
        }
        if (!moving.contains(folderId)) ref += row.height;
      }
      top += row.height;
    }
    _folderRanges = ranges;
    _placeholderSpan = placeholder;
    if (_dropFrame || _spotFrame) {
      // 落位 / 落点变化这一帧：把「上一帧在哪 → 这一帧在哪」一次性算成起点
      // 偏移。只在这一帧用，下一帧就清掉，否则展开动画里每帧都在动，行会一直
      // 重新起跑。
      //
      // 同一帧里 build 可能跑不止一次（父级也跟着 setState），第二次的
      // `_prevTops` 已经是新布局、算出来全是 0——所以只算第一次。
      _dropFrame = false;
      _spotFrame = false;
      _dropShift = <String, Offset>{
        for (final MapEntry<String, Offset> e in tops.entries)
          if (_prevTops[e.key] case final Offset before when before != e.value)
            e.key: before - e.value,
      };
    }
    _prevTops = _tops;
    _tops = tops;
  }

  /// 行在 [_tops] 里的 key（和文件格的 `folder:file` 区分开）。
  static String _rowTopKey(_RowSpec row) =>
      '#${(row.key as ValueKey<String>).value}';

  /// 这一格从上一帧的位置滑过来的起点偏移；没有上一帧（或没动）就是 null。
  Offset? _shiftOf(String key) {
    final Offset? before = _prevTops[key];
    if (before == null) return null;
    final Offset? now = _tops[key];
    if (now == null) return null;
    final Offset delta = before - now;
    return delta == Offset.zero ? null : delta;
  }

  /// 落位那一帧这一格要滑多远；别的帧恒为 null。
  Offset? _dropShiftOf(String key) => _dropShift[key];

  /// 一个文件夹的展开区：按槽位切成行（列表模式一行一个，网格一行 `_columns` 个）。
  void _addFileRows(DragExpansionFolder folder, void Function(_RowSpec) add) {
    final DragExpansionStyle style = widget.style;
    final List<_FileSlot> slots = _slotsFor(folder);
    if (slots.isEmpty) return;

    final int perRow = style.viewMode == DragExpansionViewMode.grid
        ? _columns
        : 1;
    final int count = (slots.length / perRow).ceil();

    // 每行全高：最后一行后面不带间隔，和 `_contentHeight` 的公式对得上。
    final List<double> heights = <double>[];
    for (int r = 0; r < count; r++) {
      final bool last = r == count - 1;
      heights.add(
        style.viewMode == DragExpansionViewMode.grid
            ? _cellHeight + (last ? 0 : style.gridMainAxisSpacing)
            : style.fileHeight + (last ? 0 : style.fileSpacing),
      );
    }
    final double total = heights.fold(0.0, (double a, double b) => a + b);
    // 展开进度换算成「露出多少高度」，再按行切分：前面的行整行露出，正在
    // 长出来的那行露一半，后面的行高度为 0（直接不建，省得建一堆空 item）。
    final double reveal = total * _foldProgress(folder.id);
    double done = 0;

    for (int r = 0; r < count; r++) {
      final double full = heights[r];
      final double visible = (reveal - done).clamp(0.0, full);
      if (visible <= 0) break;
      final int start = r * perRow;
      add(
        _FilesRow(
          folder: folder,
          slots: slots,
          start: start,
          count: math.min(perRow, slots.length - start),
          index: r,
          fullHeight: full,
          height: visible,
          anchor: Offset(
            0,
            style.viewMode == DragExpansionViewMode.grid
                ? r * (_cellHeight + style.gridMainAxisSpacing)
                : r * (style.fileHeight + style.fileSpacing),
          ),
          animated: style.viewMode == DragExpansionViewMode.list,
        ),
      );
      done += full;
    }
  }

  Widget _buildRow(BuildContext context, _RowSpec row) {
    final Widget content = switch (row) {
      _HeaderRow r => _buildFolderTile(context, r.folder, r.index),
      _FilesRow r => _buildFilesRow(context, r),
      _GapRow r => _buildGapRow(context, r),
      _FolderPlaceholderRow r => _buildFolderPlaceholder(
        context,
        r.folder,
        r.height,
      ),
    };

    Widget body = content;
    if (row.progress < 1) {
      // 只露出已经长出来的那一段：内容按全高画，外层裁掉下半截。
      body = ClipRect(
        child: Align(
          alignment: Alignment.topCenter,
          heightFactor: row.progress,
          child: SizedBox(
            width: double.infinity,
            height: row.fullHeight,
            child: body,
          ),
        ),
      );
    }
    // 让位动画：布局已经在新的位置上，首帧把绘制拉回旧位置再滑过去。
    //
    // 文件行按槽位算（[_AnimatedRow.position]），标题 / 间隔 / 分组占位按绝对
    // 位置算：它们没有「槽位」可言，分组换了顺序时整块挪动只能靠绝对位置差。
    if (row is _FilesRow && row.animated) {
      final DragExpansionFile? file = row.slots[row.start].file;
      body = _AnimatedRow(
        position: row.anchor,
        duration: widget.style.duration,
        curve: widget.style.curve,
        // 落位起点比「旧槽位差」更准：它量的是松手那一刻卡片的真实位置。
        dropOffset: _landingOfRow(row) ?? _dropShiftOf(_rowTopKey(row)),
        shift: file == null
            ? null
            : _shiftOf(_DragPayload.fileKey(row.folder.id, file.id)),
        child: body,
      );
    } else if (row is! _FilesRow) {
      // 标题 / 组间间隔 / 分组占位 / 尾部：位置只在落位那一帧会整块变。
      body = _AnimatedRow(
        position: Offset.zero,
        duration: widget.style.duration,
        curve: widget.style.curve,
        dropOffset: _dropShiftOf(_rowTopKey(row)),
        child: body,
      );
    }

    return SizedBox(
      key: row.key,
      width: double.infinity,
      height: row.height,
      // 拖动期间把已建出来的行保活：被拖的条目一旦滚出可视区就会被回收，
      // `Draggable` 的 State 没了就收不到 `onDragEnd`，占位会卡住。
      child: _RowKeepAlive(alive: _dragging != null, child: body),
    );
  }

  /// 列表模式下这一行的落位起点（松手那一刻它离最终槽位多远）；没有就是 null。
  ///
  /// 列表里一行恰好一个槽位，所以按文件 id 查一次就够了。网格模式走
  /// [_gridSlot] 里的逐格判断。
  Offset? _landingOfRow(_FilesRow row) {
    if (_landing.isEmpty || row.count != 1) return null;
    final DragExpansionFile? file = row.slots[row.start].file;
    if (file == null) return null;
    return _landing[_DragPayload.fileKey(row.folder.id, file.id)];
  }

  Widget _buildFilesRow(BuildContext context, _FilesRow row) {
    final DragExpansionFolder folder = row.folder;
    final DragExpansionStyle style = widget.style;
    // 落点 id 按槽位身份走（列表模式是文件 id），行被挪动时不会变；这一层
    // **不能加 key**：key 一变整棵子树重建，`DragTarget` 的 State 跟着丢，
    // 正悬停的落点就收不到松手事件。
    final String zoneId = row.animated
        ? 'file-area-${folder.id}-${row.slots[row.start].file?.id ?? 'placeholder-${row.start}'}'
        : 'file-area-${folder.id}-${row.index}';
    final Widget inner;

    if (style.viewMode == DragExpansionViewMode.grid) {
      final double stepX = _cellWidth + style.gridCrossAxisSpacing;
      // 占位要画在**最底下**：同一行里的格子是按槽位下标从前往后排的，向前拖
      // 时占位落在较高的下标上，就会盖住刚被挤走、还在往左/往右滑的那一格
      // ——屏幕上就是「松手前那一格的缩略图被一块空白遮住」。把它挪到第一个
      // 画，让位的格子无论如何都从它上面滑过去。
      //
      // 命中不受影响：这一格本来就空着，占位自己的 DropZone 只在没有格子
      // 盖住它的地方接事件；被格子盖住时事件落到格子上，再冒泡到整行那层
      // 落点（`_rowSpotAt` 按坐标算，算出来还是同一个槽位）。
      final List<Widget> cells = <Widget>[];
      Widget? emptySlot;
      for (int i = 0; i < row.count; i++) {
        final Widget slot = _gridSlot(context, folder, row, i, stepX);
        if (row.slots[row.start + i].file == null) {
          emptySlot ??= slot;
        } else {
          cells.add(slot);
        }
      }
      inner = Stack(
        clipBehavior: Clip.none,
        children: <Widget>[?emptySlot, ...cells],
      );
    } else {
      final _FileSlot slot = row.slots[row.start];
      final DragExpansionFile? file = slot.file;
      // 行高包含两行之间那段间隔，条目本身只占 `fileHeight`。
      final bool placeholder = file == null;
      final Widget tile = placeholder
          ? _buildFilePlaceholder(context, folder, slot.index)
          : _buildFileTile(context, folder, slot.index, file);
      inner = Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          height: style.fileHeight,
          width: double.infinity,
          // 和网格里那一格同名：外面按这个 key 找「落点占位」。
          child: placeholder
              ? KeyedSubtree(
                  key: const ValueKey<String>('file-placeholder'),
                  child: tile,
                )
              : tile,
        ),
      );
    }

    // 整行也是一层落点：行与行之间的间隔、网格行末那块空白都归它管，
    // 否则指针一进空隙就没人接，占位和拖动项会一起消失。
    return _DropZone(
      zoneId: zoneId,
      grab: _grab,
      acceptsFile: true,
      // 整组拖过别组的内容区时，这一整块也用来定「落到这一组前 / 后」。
      acceptsFolder: true,
      spotAt: (Offset global, Size size) =>
          _rowSpotAt(context, row, global, zoneId),
      onHover: (data, spot) => _setSpot(spot),
      onLeave: () => _clearSpot(zoneId),
      onDrop: _dropAtSpot,
      // `Stack` 在空白处不命中（hitTest 返回 false），`DragTarget` 也就拿不到
      // 事件。垫一层透明的 `ColoredBox` 把整行变成可命中。
      child: ColoredBox(color: const Color(0x00000000), child: inner),
    );
  }

  /// 网格里的一格。按 `file == null` 判断占位，不再对可空字段用 `!`。
  Widget _gridSlot(
    BuildContext context,
    DragExpansionFolder folder,
    _FilesRow row,
    int i,
    double stepX,
  ) {
    final DragExpansionStyle style = widget.style;
    final _FileSlot slot = row.slots[row.start + i];
    final DragExpansionFile? file = slot.file;
    final bool placeholder = file == null;
    final String? key = placeholder
        ? null
        : _DragPayload.fileKey(folder.id, file.id);
    return _AnimatedSlot(
      key: placeholder
          ? const ValueKey<String>('file-placeholder')
          : ValueKey<String>('file-slot-${folder.id}-${file.id}'),
      position: Offset(i * stepX, 0),
      width: _cellWidth,
      height: _cellHeight,
      duration: style.duration,
      curve: style.curve,
      dropOffset: key == null ? null : (_landing[key] ?? _dropShiftOf(key)),
      // 换行（前面插了一格，整行往左挤）会让这一格落到另一行的 `Stack` 里，
      // element 只能新建 —— 那就用上一帧的绝对位置当起点，而不是凭空出现。
      shift: key == null ? null : _shiftOf(key),
      child: RepaintBoundary(
        child: placeholder
            ? _buildFilePlaceholder(context, folder, slot.index)
            : _buildFileTile(context, folder, slot.index, file),
      ),
    );
  }

  /// 组与组之间那道间隔：算「上一组的末尾」。
  ///
  /// 这道间隔原本谁都不接，指针扫过去时上一条文件行先收到 leave、下一行还没
  /// 接手，占位会闪一下甚至消失。给它一个落点：拖文件落进上一组末尾，拖分组
  /// 落到这一组后面——正好是指针在那个位置上的意思。
  Widget _buildGapRow(BuildContext context, _GapRow row) {
    final String zoneId = 'group-gap-${row.folderId}';
    return _DropZone(
      zoneId: zoneId,
      grab: _grab,
      acceptsFile: true,
      acceptsFolder: true,
      // 拖分组时 `spotAt` 已经按内容坐标算好了落点，照抄即可；拖文件时它
      // 返回 null，这条间隔就是「上一组的末尾」。
      onHover: (data, spot) => _setSpot(
        data.isFolder
            ? spot
            : _DropSpot(
                zoneId: zoneId,
                folderId: row.folderId,
                side: _DropSide.after,
              ),
      ),
      onLeave: () => _clearSpot(zoneId),
      onDrop: _dropAtSpot,
      // 拖分组时这一条也按内容坐标判：间隔紧挨着上一组的尾巴，命中它跟命中
      // 上一组的文件行必须是同一个答案，否则指针在交界处扫一下就翻一次。
      spotAt: (Offset global, Size size) =>
          (_dragging?.isFolder ?? false) ? _folderSpotAt(global) : null,
      // 高度可能是 0（`folderSpacing: 0`），也可能是 8：垫一层透明底色让它
      // 整条都能命中，否则 `SizedBox` 自己 hitTest 不通过。
      child: const ColoredBox(color: Color(0x00000000)),
    );
  }

  /// 指针落在这一行的哪个槽位。
  ///
  /// 一律按**最终布局**的内容坐标算，不用 [global] 到本行的局部坐标：本行外
  /// 面套着让位的 `Transform`，动画每跑一帧局部坐标就变一次，而指针根本没动
  /// —— 落点跟着反复翻转，屏幕上就是「别的项来回摆、找不到该停在哪」。
  ///
  /// 列表模式一行一个槽位，上下半区决定插前还是插后（间隔里算插在后面）；
  /// 拖整组时按**整组**的中线判（见 [_folderBounds]）；网格模式按横坐标算列，
  /// 行末的空白 / 行距都归这一行的最后一格。
  _DropSpot _rowSpotAt(
    BuildContext context,
    _FilesRow row,
    Offset global,
    String zoneId,
  ) {
    final DragExpansionStyle style = widget.style;
    final Offset? content = _contentOf(global);
    // 拿不到内容坐标（极端的嵌套 / 没布局完）：保住上一个落点别动，宁可慢
    // 一拍也别乱跳。
    if (content == null) {
      return _dropSpot ?? _DropSpot(zoneId: zoneId, folderId: row.folder.id);
    }
    // 拖的是**整组**：落点只看指针的内容坐标（[_folderSpotAt]），和这一行是
    // 谁无关。否则同一指针位置在让位动画的不同帧会命中不同的行，给出的
    // 「插到哪一组前 / 后」也跟着翻。
    if (_dragging?.isFolder ?? false) {
      return _folderSpotAt(global) ??
          _DropSpot(zoneId: zoneId, folderId: row.folder.id);
    }
    if (style.viewMode == DragExpansionViewMode.grid) {
      final double stepX = _cellWidth + style.gridCrossAxisSpacing;
      final int col = (content.dx / stepX).floor().clamp(0, _columns - 1);
      // 列号**按几何算、不夹到本行槽位数**：最后一行没排满时，右边那块空白
      // 要让落点算成「本组末尾」，夹回去会变成插到最后一个文件前面。
      final int slot = row.start + col;
      final bool after =
          col >= row.count || content.dx - col * stepX >= _cellWidth / 2;
      return _spotAtSlot(row.folder, row.slots, slot, after, zoneId);
    }
    final bool after = content.dy >= _topOf(row) + row.fullHeight / 2;
    return _spotAtSlot(row.folder, row.slots, row.start, after, zoneId);
  }

  /// 这一行在本帧布局里的顶（内容坐标）；还没有记录就当 0。
  double _topOf(_RowSpec row) => _tops[_rowTopKey(row)]?.dy ?? 0;

  /// 拖整组时指针落到哪一组的前 / 后。
  ///
  /// 一律按**内容坐标**（[_contentOf]）在 [_folderRanges] 里查区间，不看指针
  /// 命中了哪一层 `DropZone`——命中走的是行的绘制位置，让位动画期间行还在
  /// `Transform` 里滑，指针不动也会换行；两次判断给出相反的落点，占位就在
  /// 「插进中间」和「弹回末尾」之间来回闪。
  ///
  /// 分界线取这一组**标题条的中线**：标题上半 → 插组前，其余（标题下半 +
  /// 整个内容区）→ 插组后。一组展开十几行时，指针从标题滑到内容区不该改判。
  ///
  /// 落在两组之间的缝里（那里正好是占位在占的高度）就归下一组之前，等价于
  /// 上一组之后，指针往上 / 往下移动时落点是单调的。
  _DropSpot? _folderSpotAt(Offset global) {
    final Offset? content = _contentOf(global);
    if (content == null) return null;
    final Map<String, ({double top, double bottom})> ranges = _folderRanges;
    if (ranges.isEmpty) return null;
    // 换算到参考布局（没有占位）的坐标系：占位在指针上方时，视觉位置比参考
    // 位置多出占位那一段高度，扣掉之后「指针看着压在哪个组的哪儿」才对得上。
    double y = content.dy;
    final ({double top, double bottom})? span = _placeholderSpan;
    if (span != null) {
      if (content.dy >= span.top && content.dy < span.bottom) {
        // 指针正压在占位身上：占位就是**当前**的插入点，保持不动。
        // 继续按参考坐标查会跳过一格——占位占的那段高度在参考布局里正好
        // 顶在下一组的开头（扣高度的那步要 `y >= span.bottom` 才生效），
        // 指针停在占位上就被判成「再往后放一组」。从前往后拖时表现为
        // 「拖一下，下一组和再下一组一起移上去」，落点直接跳两格。
        final _DropSpot? current = _dropSpot;
        if (current != null) return current;
      } else if (content.dy >= span.bottom) {
        y -= span.bottom - span.top;
      }
    }
    const String zoneId = 'folder-spot';
    for (final MapEntry<String, ({double top, double bottom})> e
        in ranges.entries) {
      if (y < e.value.top || y >= e.value.bottom) continue;
      final bool after = y >= e.value.top + widget.style.folderHeight / 2;
      return _DropSpot(
        zoneId: zoneId,
        folderId: e.key,
        side: after ? _DropSide.after : _DropSide.before,
      );
    }
    // 不在任何一组的区间里：要么落在组间那道缝上，要么在所有组之外。
    for (final MapEntry<String, ({double top, double bottom})> e
        in ranges.entries) {
      if (e.value.top > y) {
        return _DropSpot(
          zoneId: zoneId,
          folderId: e.key,
          side: _DropSide.before,
        );
      }
    }
    // 指针在所有组的下方 → 落到最后一组之后。
    return _DropSpot(
      zoneId: zoneId,
      folderId: ranges.keys.last,
      side: _DropSide.after,
    );
  }

  /// 指针的全局坐标 → 列表内容坐标（不含 padding，不含让位 / 落位动画）。
  ///
  /// 取的是**组件自己**（= 滚动视口）的 RenderBox：它不参与任何行的位移动画，
  /// 算出来的位置才等于「这一行最终会停在哪」。滚动偏移从 controller 补回来，
  /// 内容坐标和 [_recordTops] 里累加的行高才在同一个坐标系里。
  Offset? _contentOf(Offset global) {
    final RenderBox? root = context.findRenderObject() as RenderBox?;
    if (root == null || !root.hasSize) return null;
    final Offset local = root.globalToLocal(global);
    return Offset(
      local.dx - widget.padding.left,
      local.dy - widget.padding.top + _scrollOffset(),
    );
  }

  /// 当前滚动偏移；没接 controller（或还没布局）就当 0。
  double _scrollOffset() {
    final ScrollController? own = widget.controller;
    if (own != null && own.hasClients && own.positions.length == 1) {
      return own.position.pixels;
    }
    final ScrollController? primary = PrimaryScrollController.maybeOf(context);
    if (primary != null &&
        primary.hasClients &&
        primary.positions.length == 1) {
      return primary.position.pixels;
    }
    return Scrollable.maybeOf(context)?.position.pixels ?? 0;
  }

  // ── 槽位几何 ────────────────────────────────────────────────────────────

  /// 一个文件格子的尺寸：列表是「满宽 × 行高」，网格是「格宽 × 格高」。
  Size get _slotSize => widget.style.viewMode == DragExpansionViewMode.grid
      ? Size(_cellWidth, _cellHeight)
      : Size(_fileWidth, widget.style.fileHeight);

  // ── 文件夹 ──────────────────────────────────────────────────────────────

  Widget _buildFolderTile(
    BuildContext context,
    DragExpansionFolder folder,
    int folderIndex,
  ) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final DragExpansionStyle style = widget.style;
    final BorderRadius radius = BorderRadius.circular(style.radius);
    final String zoneId = 'folder-${folder.id}';

    // 标题行的「内容」由节点自己给（图标 / 名字 / 改名按钮），展开箭头统一
    // 由组件画在行尾——这样 `expandIcon` 换图标 / 隐藏在所有模式下都一致。
    final Widget? custom = folder.builder?.call(context);
    // 浮层复用标题内容：整条一起拎起来，而不是退化成一行 id。
    final Widget? feedbackContent = custom == null
        ? null
        : _wrapFeedbackContent(custom, style.radius);
    final IconData? expandIcon = style.expandIcon;
    final bool expanded = _isExpanded(folder.id);

    final Widget tile = Container(
      key: ValueKey<String>('folder-${folder.id}'),
      height: style.folderHeight,
      // 一个属性管左右：内容从左内边距起，展开图标贴右内边距。
      padding: style.folderPadding,
      decoration: BoxDecoration(
        color: style.folderColor ?? scheme.surfaceContainerHighest,
        borderRadius: radius,
      ),
      child: Row(
        // 节点给的内容撑满标题行高：builder 只负责内容，高度由 `folderHeight`
        // 一处定。不 stretch 的话，builder 自己写死的高度（比如 32）会在 40 高
        // 的行里上下各留一条 4px 的缝，看着像「组与组之间还有一圈外边距」。
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(
            child:
                custom ??
                Text(
                  folder.id,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style.folderTextStyle ?? theme.textTheme.titleSmall,
                ),
          ),
          // 同一颗箭头转 180° 表示展开，不换图标：`expand_more` 转上去就是
          // 收起的样子，换别的 IconData 也照样对。
          if (expandIcon != null)
            AnimatedRotation(
              turns: expanded ? 0.5 : 0,
              duration: style.duration,
              curve: style.curve,
              child: Icon(
                expandIcon,
                size: style.expandIconSize,
                color: style.expandIconColor ?? scheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );

    final _DragPayload payload = _DragPayload(
      folderIds: <String>[folder.id],
      fileIds: const <String>[],
    );

    return _DropZone(
      key: ValueKey<String>('folder-zone-${folder.id}'),
      zoneId: zoneId,
      grab: _grab,
      acceptsFile: true,
      acceptsFolder: true,
      // 拖分组时照抄 `spotAt` 算出来的落点（它可能落在别的组上）；拖文件时
      // 标题条本身就是「落到本组末尾」。
      onHover: (data, spot) => _setSpot(
        data.isFolder
            ? spot
            : _DropSpot(
                zoneId: spot.zoneId,
                folderId: folder.id,
                index: -1,
                side: spot.side,
              ),
      ),
      onLeave: () => _clearSpot(zoneId),
      onDrop: _dropAtSpot,
      // 拖整组时标题条这一块也走同一套「按内容坐标查区间」的判断，不然指针
      // 在标题上算「组后」、挪到组中间的文件行又算「组前」，占位来回跳。拖
      // 文件仍然走默认判断（标题上不分前后，落到本组末尾）。
      spotAt: (Offset global, Size size) =>
          (_dragging?.isFolder ?? false) ? _folderSpotAt(global) : null,
      child: _ExpansionDraggable(
        data: payload,
        feedback: _buildFeedback(
          context,
          payload,
          Size(_fileWidth, style.folderHeight),
          feedbackContent,
        ),
        dragSlop: style.dragSlop,
        dragAnchorStrategy: _anchor,
        onDragStarted: () => _startDrag(
          payload,
          _DropSpot(
            zoneId: zoneId,
            folderId: folder.id,
            side: _DropSide.before,
          ),
          feedbackContent,
        ),
        onDragEnd: (DraggableDetails details) =>
            _onDraggableEnd(payload, details),
        child: _TapSurface(
          onTap: () => _toggle(folder.id),
          radius: radius,
          child: tile,
        ),
      ),
    );
  }

  // ── 文件 ────────────────────────────────────────────────────────────────

  /// 当前要渲染的槽位序列：被拖的文件整格不出现，落点位置插一个 null。
  ///
  /// 这样「槽位总数」比原文件数少 `k - 1` 个（整组拖动时），其余条目的
  /// 坐标只跟槽位下标有关，补间动画就是「一格一格挪」。
  List<_FileSlot> _slotsFor(DragExpansionFolder folder) {
    final _DragPayload? dragging = _dragging;
    final _DropSpot? spot = _dropSpot;
    final bool fileDrag = dragging != null && !dragging.isFolder;
    final bool wantsPlaceholder = fileDrag && spot?.folderId == folder.id;
    // -1 = 落在标题上，占位补在末尾。
    final int at = wantsPlaceholder ? (spot?.index ?? -1) : -1;
    bool placed = !wantsPlaceholder;

    final List<_FileSlot> slots = <_FileSlot>[];
    for (int i = 0; i < folder.files.length; i++) {
      final DragExpansionFile file = folder.files[i];
      if (fileDrag &&
          dragging.fileIds.contains(_DragPayload.fileKey(folder.id, file.id))) {
        continue;
      }
      if (!placed && at >= 0 && at <= i) {
        slots.add(_FileSlot.placeholder(at));
        placed = true;
      }
      slots.add(_FileSlot.file(i, file));
    }
    if (!placed) slots.add(_FileSlot.placeholder(folder.files.length));
    return slots;
  }

  _DropSpot _spotAtSlot(
    DragExpansionFolder folder,
    List<_FileSlot> slots,
    int slot,
    bool after,
    String zoneId,
  ) {
    if (slot >= slots.length) {
      return _DropSpot(
        zoneId: zoneId,
        folderId: folder.id,
        index: folder.files.length,
        side: _DropSide.after,
      );
    }
    final _FileSlot target = slots[slot];
    // 占位自己就代表「插到第 index 个之前」，停在自己的右 / 下半边不用再 +1。
    final int index = target.isPlaceholder
        ? target.index
        : target.index + (after ? 1 : 0);
    return _DropSpot(
      zoneId: zoneId,
      folderId: folder.id,
      index: index,
      side: after ? _DropSide.after : _DropSide.before,
    );
  }

  /// 文件行的选中状态：是否选中 + 在点选顺序里的位置。
  ///
  /// 只选中一个时序号没有区分作用，项目里的 `SelectedItem` 也是这个约定
  /// （画底色、不画角标），所以这里同样只在多选时给 index。
  DragExpansionFileSelection _selectionOf(String folderId, String fileId) {
    if (!_selected.contains(fileId)) return DragExpansionFileSelection.none;
    final int at = _selected.toList().indexOf(fileId);
    return DragExpansionFileSelection(
      selected: true,
      index: _selected.length > 1 ? at : null,
    );
  }

  Widget _buildFileTile(
    BuildContext context,
    DragExpansionFolder folder,
    int index,
    DragExpansionFile file,
  ) {
    final DragExpansionStyle style = widget.style;
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final BorderRadius radius = BorderRadius.circular(style.radius);
    final String zoneId = 'file-${folder.id}-${file.id}';
    final bool selected = _selected.contains(file.id);
    final _DragPayload payload = _payloadForFile(folder.id, file.id);
    final Axis axis = style.viewMode == DragExpansionViewMode.grid
        ? Axis.horizontal
        : Axis.vertical;

    final Widget? custom = file.builder?.call(
      context,
      _selectionOf(folder.id, file.id),
    );
    // 浮层复用这一格的内容：缩略图 / 勾选框 / 改名对比都跟着一起飞。
    final Widget? feedbackContent = custom == null
        ? null
        : _wrapFeedbackContent(custom, style.radius);

    // 自定义内容也挂同名 key：外面的定位、测试里的 find.byKey 都按它找这一格。
    final Widget tile = custom != null
        ? KeyedSubtree(
            key: ValueKey<String>('file-${folder.id}-${file.id}'),
            child: custom,
          )
        : Container(
            key: ValueKey<String>('file-${folder.id}-${file.id}'),
            // 列表里把 `indent` 作内容缩进用：底色 / 选中框仍是满宽，只有图标和
            // 文字往右让，和文件夹条对齐的右边缘不会歪；网格的格子本来就窄，不加缩进。
            padding: style.viewMode == DragExpansionViewMode.grid
                ? const EdgeInsets.symmetric(horizontal: 8)
                : EdgeInsets.only(left: 8 + style.indent, right: 12),
            decoration: BoxDecoration(
              color: style.fileColor ?? scheme.surfaceContainerHighest,
              borderRadius: radius,
              border: selected
                  ? Border.all(
                      color: style.dropIndicatorColor ?? scheme.primary,
                    )
                  : null,
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  Icons.insert_drive_file_outlined,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    file.id,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style.fileTextStyle ?? theme.textTheme.bodyMedium,
                  ),
                ),
              ],
            ),
          );

    return _DropZone(
      key: ValueKey<String>('file-zone-${folder.id}-${file.id}'),
      zoneId: zoneId,
      grab: _grab,
      acceptsFile: true,
      axis: axis,
      // 拖整组时这一格也走统一的内容坐标判断。`DragTarget` 的 `onMove` 对
      // 「不接受」的 target 照样会回调（框架只挡 `onAccept`，不挡 `onMove`），
      // 所以光靠 `acceptsFolder` 挡不住它——指针压在文件格上时它会按格子的
      // 视觉上下半区给出落点，格子还在让位动画里滑，落点就一帧一个样。
      spotAt: (Offset global, Size size) =>
          (_dragging?.isFolder ?? false) ? _folderSpotAt(global) : null,
      onHover: (data, spot) => _setSpot(
        data.isFolder
            ? spot
            : _DropSpot(
                zoneId: spot.zoneId,
                folderId: folder.id,
                index: index + (spot.side == _DropSide.before ? 0 : 1),
                side: spot.side,
              ),
      ),
      onLeave: () => _clearSpot(zoneId),
      onDrop: _dropAtSpot,
      child: _ExpansionDraggable(
        data: payload,
        feedback: _buildFeedback(context, payload, _slotSize, feedbackContent),
        dragSlop: style.dragSlop,
        dragAnchorStrategy: _anchor,
        onDragStarted: () => _startDrag(
          payload,
          _DropSpot(
            zoneId: zoneId,
            folderId: folder.id,
            index: index,
            side: _DropSide.before,
          ),
          feedbackContent,
        ),
        onDragEnd: (DraggableDetails details) =>
            _onDraggableEnd(payload, details),
        child: _TapSurface(
          onTap: () => _onFileTap(file.id),
          radius: radius,
          child: tile,
        ),
      ),
    );
  }

  Widget _buildFilePlaceholder(
    BuildContext context,
    DragExpansionFolder folder,
    int index,
  ) {
    final DragExpansionStyle style = widget.style;
    const String zoneId = 'file-placeholder';
    return _DropZone(
      key: _placeholderKey,
      zoneId: zoneId,
      grab: _grab,
      acceptsFile: true,
      axis: style.viewMode == DragExpansionViewMode.grid
          ? Axis.horizontal
          : Axis.vertical,
      // 占位自己就是一个落点：指针停在它上面时落点不变，不会来回闪。
      // 拖整组时同样交给统一的内容坐标判断（占位本身不在哪一组里）。
      spotAt: (Offset global, Size size) =>
          (_dragging?.isFolder ?? false) ? _folderSpotAt(global) : null,
      onHover: (data, spot) => _setSpot(
        data.isFolder
            ? spot
            : _DropSpot(
                zoneId: zoneId,
                folderId: folder.id,
                index: index,
                side: spot.side,
              ),
      ),
      onLeave: () => _clearSpot(zoneId),
      onDrop: _dropAtSpot,
      child: style.placeholderBuilder?.call(context) ?? const SizedBox.expand(),
    );
  }

  Widget _buildFolderPlaceholder(
    BuildContext context,
    DragExpansionFolder folder,
    double height,
  ) {
    final DragExpansionStyle style = widget.style;
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final String zoneId = _dropSpot?.zoneId ?? 'folder-placeholder';
    return SizedBox(
      key: const ValueKey<String>('folder-placeholder'),
      width: double.infinity,
      height: height,
      child: _DropZone(
        key: _placeholderKey,
        zoneId: zoneId,
        grab: _grab,
        acceptsFile: true,
        // 必须接受分组：指针停在占位上松手时得有人接住 `onAccept`，否则
        // 只会走 `onDragEnd` 的取消分支，拖到最上面一松手顺序就不变。
        // 落点不靠它——`onHover` 对分组直接返回，落点由别的落点按内容坐标
        // 算好后保持。
        acceptsFolder: true,
        onHover: (data, s) {
          // 拖的是分组时，这块占位就是被拖走的那一组自己：停在上面不该改落点。
          // 之前会把它算成「落到本组末尾」，指针一起拖就落在自己身上，于是
          // 不管往哪儿拖都只剩最后一个位置可选。
          if (data.isFolder) return;
          _setSpot(_DropSpot(zoneId: zoneId, folderId: folder.id));
        },
        onLeave: () => _clearSpot(zoneId),
        onDrop: _dropAtSpot,
        child:
            style.placeholderBuilder?.call(context) ??
            Container(
              decoration: BoxDecoration(
                color: (style.dropIndicatorColor ?? scheme.primary).withAlpha(
                  20,
                ),
                borderRadius: BorderRadius.circular(style.radius),
              ),
            ),
      ),
    );
  }

  // ── 拖动浮层 ────────────────────────────────────────────────────────────

  /// 跟手浮层：和条目**同样大小**、叠在条目原来那一格上。
  ///
  /// 尺寸对齐是「不突然出现在指针处」的关键：浮层左上角由
  /// [_itemTopLeftAnchor] 锚在条目左上角，起拖那一帧正好盖住刚隐藏的条目，
  /// 只有阴影和 2% 缩放随时间起来，观感就是「把它拎起来」。
  Widget _buildFeedback(
    BuildContext context,
    _DragPayload data,
    Size size,
    Widget? content,
  ) {
    return ValueListenableBuilder<double>(
      valueListenable: _lift,
      builder: (BuildContext context, double lift, Widget? _) => _feedbackStack(
        context,
        data,
        size,
        lift,
        widget.style,
        _feedbackTitle(data),
        content: content,
      ),
    );
  }

  /// 浮层文字直接用 id——模型里没有 title，id 就是稳定又可读的身份。
  String _feedbackTitle(_DragPayload data) {
    if (data.isFolder) {
      return data.folderIds.isEmpty ? '' : data.folderIds.first;
    }
    if (data.count > 1) return '${data.count} 项';
    final String key = data.fileIds.isEmpty ? '' : data.fileIds.first;
    final int colon = key.indexOf(':');
    return colon < 0 ? key : key.substring(colon + 1);
  }

  // ── 落位 ────────────────────────────────────────────────────────────────

  void _dropAtSpot(_DragPayload data, DragTargetDetails<_DragPayload> details) {
    _dropPayload(data, details.offset);
  }

  /// 松手：算出新顺序，再从松手位置落位。
  ///
  /// [dropTop] 是浮层左上角（= `DragTargetDetails.offset`）。
  void _dropPayload(_DragPayload data, Offset dropTop) {
    final _DropSpot? spot = _dropSpot;
    if (spot == null || _dragging == null) {
      _endDrag();
      return;
    }

    // 先算出新顺序，但**不在这里交给父级**：分组的副本要飞到占位再落地
    // （见 [_finishFlight]）；文件则把落位起点交给行 / 格子自己（[_landFiles]）。
    final List<DragExpansionFolder> next = data.isFolder
        ? _foldersAfterDrop(data.folderIds, spot)
        : _filesAfterDrop(data.fileIds, spot);
    if (next.isEmpty) {
      _endDrag();
      return;
    }

    // 终点取当前占位的左上角：占位此时还在（数据没提交），RenderBox 是实的。
    // 拖到组件外松手时没有占位，就退化为「原地消失 + 立即落位」。
    final RenderBox? box =
        _placeholderKey.currentContext?.findRenderObject() as RenderBox?;
    final Offset? to = box != null && box.hasSize
        ? box.localToGlobal(Offset.zero)
        : null;

    if (!data.isFolder) {
      // 文件：k 个被拖项分别从松手位置滑进自己的槽位，一起跑一个 duration。
      // 之前是「一整叠副本飞到占位、然后 k 行同时凭空出现」，看上去只有最上面
      // 那张在动；和 `flutter_multi_select_reorder` 的落位对齐后每一项都有动画。
      _landFiles(data, spot, to, dropTop, next);
      return;
    }

    if (to == null || widget.style.duration <= Duration.zero) {
      _applyDrop(next);
      return;
    }

    _startFlight(
      data: data,
      size: Size(_fileWidth, widget.style.folderHeight),
      from: dropTop,
      to: to,
      next: next,
      content: _dragContent,
    );
  }

  /// 文件的落位：给每个被拖项算出「松手那一刻它的副本在哪」，交给行自己补间到
  /// 槽位。
  ///
  /// 偏移按**槽位几何**算，不去量 RenderBox：此刻列表里还没有这些行（它们在
  /// 占位底下被抽走了），量不到；而占位左上角 + 第几格是确定的。
  void _landFiles(
    _DragPayload data,
    _DropSpot spot,
    Offset? placeholderTop,
    Offset dropTop,
    List<DragExpansionFolder> next,
  ) {
    if (placeholderTop == null || widget.style.duration <= Duration.zero) {
      _applyDrop(next);
      return;
    }
    final Map<String, Offset> offsets = <String, Offset>{};
    final DragExpansionFolder? folder = _folderById(spot.folderId);
    if (folder != null) {
      final List<_FileSlot> slots = _slotsFor(folder);
      final int start = slots.indexWhere((_FileSlot s) => s.isPlaceholder);
      if (start >= 0) {
        final DragExpansionStyle style = widget.style;
        final bool grid = style.viewMode == DragExpansionViewMode.grid;
        final int cols = grid ? math.max(1, _columns) : 1;
        final double stepY = grid
            ? _cellHeight + style.gridMainAxisSpacing
            : style.fileHeight + style.fileSpacing;
        final double stepX = grid ? _cellWidth + style.gridCrossAxisSpacing : 0;
        final int col0 = start % cols;
        final int row0 = start ~/ cols;
        for (int i = 0; i < data.fileIds.length; i++) {
          final int at = start + i;
          final Offset slotTop = placeholderTop.translate(
            ((at % cols) - col0) * stepX,
            ((at ~/ cols) - row0) * stepY,
          );
          // 浮层是叠卡：第 i 张比最上面那张低 / 右 6px，起点跟着它自己的位置走。
          final Offset cardTop = dropTop.translate(i * 6.0, i * 6.0);
          offsets[data.fileIds[i]] = cardTop - slotTop;
        }
      }
    }
    _applyDrop(next, landing: offsets);
  }

  /// 手势结束时的兜底落位。
  ///
  /// 正常路径是落点接住（`DragTarget.onAcceptWithDetails` → [_dropPayload]），
  /// 那时拖动状态已经收掉，这里什么都不做。但 `DragTarget` 的接收要看**上一次
  /// move 时命中的那个 State**：网格里插入一格会把后面的格子挤到下一行、列表
  /// 里占位一动就换掉行 key，命中的那个 element 被重建（State 没了），松手时
  /// `didDrop` 发现 `!mounted` 直接返回 —— 拖动静默失败：占位消失、顺序回到原
  /// 样，看着就是「松手没动画 / 别的项瞬移」。所以这里按住同一份 payload 再补
  /// 一次：只要松手时指针还在组件内、且知道落点，就照落点落位。
  void _onDraggableEnd(_DragPayload payload, DraggableDetails details) {
    if (!mounted) return;
    // 已经落位（状态收掉）或分组副本正在飞：正常路径走过了。
    if (_dragging == null || _flightController != null) return;
    final RenderBox? box = context.findRenderObject() as RenderBox?;
    final Offset pointer = _grab.pointerOf(details.offset);
    final bool inside =
        box != null &&
        box.hasSize &&
        (Offset.zero & box.size).contains(box.globalToLocal(pointer));
    if (!inside) {
      // 松在组件外：当取消，别把条目扔到上一次的落点上。
      _endDrag();
      return;
    }
    _dropPayload(payload, details.offset);
  }

  DragExpansionFolder? _folderById(String? id) {
    if (id == null) return null;
    for (final DragExpansionFolder folder in _folders) {
      if (folder.id == id) return folder;
    }
    return null;
  }

  void _startFlight({
    required _DragPayload data,
    required Size size,
    required Offset from,
    required Offset to,
    required List<DragExpansionFolder> next,
    Widget? content,
  }) {
    _cancelFlight();
    final AnimationController controller = AnimationController(
      vsync: this,
      duration: widget.style.duration,
    );
    _flightController = controller;
    final OverlayEntry entry = OverlayEntry(
      builder: (BuildContext context) => _AnimatedFlight(
        controller: controller,
        from: from,
        to: to,
        size: size,
        curve: widget.style.curve,
        data: data,
        lift: _lift,
        style: widget.style,
        title: _feedbackTitle(data),
        content: content,
      ),
    );
    _flightEntry = entry;
    controller.addStatusListener((AnimationStatus status) {
      if (status == AnimationStatus.completed) _finishFlight(next);
    });
    final OverlayState? overlay = Overlay.maybeOf(context);
    if (overlay == null) {
      // 没有 Overlay（比如被塞进独立窗口）就别硬插：直接落位，别抛空指针。
      controller.dispose();
      _flightController = null;
      _flightEntry = null;
      _applyDrop(next);
      return;
    }
    overlay.insert(entry);
    controller.forward();
  }

  void _finishFlight(List<DragExpansionFolder> next) {
    if (!mounted) return;
    // 副本先留着（不再 _cancelFlight）：控制器到 1.0 这一帧，列表里条目还在原位
    // 被抽走、新位置也没画出来，全靠副本压在占位上顶着。撤副本的动作挪到落位
    // 那一帧（见 [_applyDrop]），两边同帧交接，条目才不会「消失一帧」。
    _applyDrop(next);
  }

  void _cancelFlight() {
    _flightEntry?.remove();
    _flightEntry = null;
    _flightController?.dispose();
    _flightController = null;
  }

  /// 计算落位后的文件夹列表（纯函数，不提交、不清状态）。
  List<DragExpansionFolder> _foldersAfterDrop(
    List<String> movingIds,
    _DropSpot spot,
  ) {
    final List<DragExpansionFolder> folders = List<DragExpansionFolder>.of(
      _folders,
    );
    final Set<String> moving = movingIds.toSet();
    final List<DragExpansionFolder> rest = <DragExpansionFolder>[
      for (final DragExpansionFolder f in folders)
        if (!moving.contains(f.id)) f,
    ];
    final List<DragExpansionFolder> picked = <DragExpansionFolder>[
      for (final DragExpansionFolder f in folders)
        if (moving.contains(f.id)) f,
    ];

    int insert = rest.length;
    final String? targetId = spot.folderId;
    if (targetId != null) {
      final int at = rest.indexWhere(
        (DragExpansionFolder f) => f.id == targetId,
      );
      if (at >= 0) {
        insert = at + (spot.side == _DropSide.before ? 0 : 1);
      } else if (moving.contains(targetId)) {
        // 落点就是被拖走的那一组自己（起拖时默认就是它）：保持原位。
        // 这里要是落到末尾，表现就是「分组永远只能拖到最后」。
        final int origin = folders.indexWhere(
          (DragExpansionFolder f) => moving.contains(f.id),
        );
        if (origin >= 0) insert = origin;
      }
    }
    for (final DragExpansionFolder f in picked) {
      rest.insert(insert++, f);
    }
    return rest;
  }

  /// 计算文件落位后的文件夹列表（纯函数，不提交、不清状态）。
  List<DragExpansionFolder> _filesAfterDrop(List<String> keys, _DropSpot spot) {
    if (keys.isEmpty) return const <DragExpansionFolder>[];
    final Map<String, List<DragExpansionFile>> grouped =
        <String, List<DragExpansionFile>>{};
    for (final DragExpansionFolder f in _folders) {
      grouped[f.id] = List<DragExpansionFile>.of(f.files);
    }

    final String target = spot.folderId ?? keys.first.split(':').first;
    final List<DragExpansionFile> targetBefore = _folders
        .firstWhere(
          (DragExpansionFolder f) => f.id == target,
          orElse: () => DragExpansionFolder(id: target),
        )
        .files;

    final List<DragExpansionFile> picked = <DragExpansionFile>[];
    final Set<String> movedFromTarget = <String>{};
    for (final String key in keys) {
      final ({DragExpansionFolder folder, DragExpansionFile file})? found =
          _findFileByKey(key);
      if (found == null) continue;
      grouped[found.folder.id]?.removeWhere(
        (DragExpansionFile f) => f.id == found.file.id,
      );
      if (found.folder.id == target) movedFromTarget.add(found.file.id);
      picked.add(found.file);
    }
    if (picked.isEmpty) return const <DragExpansionFolder>[];

    final List<DragExpansionFile> targetFiles = grouped.putIfAbsent(
      target,
      () => <DragExpansionFile>[],
    );
    int insert;
    if (spot.index < 0) {
      insert = targetFiles.length;
    } else {
      insert = spot.index;
      for (int i = 0; i < spot.index && i < targetBefore.length; i++) {
        if (movedFromTarget.contains(targetBefore[i].id)) insert--;
      }
      insert = insert.clamp(0, targetFiles.length);
    }
    targetFiles.insertAll(insert, picked);
    _expanded.add(target);

    final List<DragExpansionFolder> next = <DragExpansionFolder>[];
    for (final DragExpansionFolder f in _folders) {
      next.add(f.copyWith(files: grouped[f.id] ?? f.files));
    }
    return next;
  }

  /// 落位：把算好的新顺序立刻画出来，然后把结果交给父组件。
  ///
  /// 和之前「先等父级重建、再按新数据播动画」不同，这里分两步：
  ///
  /// 1. **同步**换成本地算出来的顺序（[`_settled`]）并清掉拖动状态。落位动画
  ///    从松手这一帧就开始，不依赖父组件什么时候重建。之前只等父级，中间那一帧
  ///    还是「旧顺序 + 被拖项抽走」——条目先回原位再滑到落点，看着就是闪一下；
  ///    父级要是晚一帧，落位起点还会算错，于是有时飞快有时慢吞吞。
  /// 2. 回调放到微任务里：`onChanged` 是从拖动手势的结束回调里一路同步触发的，
  ///    那个时刻框架可能还在 build 阶段，直接回调会让调用方立刻 markNeedsBuild，
  ///    报 "setState() called during build"。微任务在本次事件收尾后跑，早于下一
  ///    帧，父级基本能和下面这一帧同时换上新数据。
  ///
  /// 父级换数据时 [_settled] 就交班（见 `didUpdateWidget`），画面上没有变化。
  void _applyDrop(
    List<DragExpansionFolder> next, {
    Map<String, Offset> landing = const <String, Offset>{},
  }) {
    _liftController?.dispose();
    _liftController = null;
    // 抬起来的分组刚落位：拖动期间它是收起的一条（占位），落地后要把内容长回来。
    // 直接摊开会把下面的行一次顶掉一截，看着就是「别的项瞬移」；走展开动画，
    // 下面的行跟着一点点让开。先算好，setState 之后 `_dragging` 就没了。
    // 拖分组时所有组都收起了（见 `_buildRows`），落地要一起长回来，否则松手
    // 那一帧全列表「啪」一下摊开。
    final bool folderDrag = _dragging?.isFolder ?? false;
    final Set<String> replay = <String>{
      for (final DragExpansionFolder f in next)
        if (_expanded.contains(f.id) &&
            (folderDrag || (_dragging?.folderIds.contains(f.id) ?? false)))
          f.id,
    };
    // 落位偏移只给「新顺序那一帧」用：行 / 格子首次挂载时拿它当起点。这一帧
    // 过去就清掉，免得后续重建又按旧偏移起飞。
    setState(() {
      _landing = landing;
      // 下一帧 build 里按绝对位置差再补一份「整块挪动」的起点（[_dropShift]）：
      // 分组换顺序、整组落地摊开时，靠槽位差是算不出来的。
      _dropFrame = true;
      _dropShift = const <String, Offset>{};
      _settled = next;
      _dragging = null;
      _dropSpot = null;
      _dragContent = null;
    });
    for (final String id in replay) {
      _replayFold(id);
    }
    scheduleMicrotask(() {
      if (!mounted || _settled == null) return;
      _dropSent = true;
      widget.onChanged(next);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _lift.value = 0;
      // 落位这一帧过完，起点偏移就没用了：留着会让后面的重建又从旧位置起飞。
      _dropFrame = false;
      if (_landing.isNotEmpty || _dropShift.isNotEmpty) {
        setState(() {
          _landing = const <String, Offset>{};
          _dropShift = const <String, Offset>{};
        });
      }
      // 副本（分组才有）再顶一帧：新格子里那棵子树是这一帧才建出来的，
      // 缩略图之类可能要下一帧才画得出来。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _cancelFlight();
      });
    });
  }

  /// 让某个分组的展开进度从 0 再放一遍（落位后用）。
  void _replayFold(String id) {
    _folds.remove(id)?.dispose();
    final AnimationController controller = AnimationController(
      vsync: this,
      duration: widget.style.duration,
    );
    _folds[id] = controller;
    controller.addListener(_onFoldTick);
    controller.addStatusListener(
      (AnimationStatus status) => _onFoldStatus(id, status),
    );
    controller.forward();
  }
}

// ── 跟手浮层 / 落位飞行 ───────────────────────────────────────────────────

/// 自定义内容进浮层前统一关掉 Hero / 手势：同一个 tag 在列表和浮层同时出现
/// 会触发 Hero 冲突，浮层里的按钮也不该在拖动中接点击。
///
/// 再按 [radius] 裁一刀：浮层本身是圆角卡片，但节点内容是满宽的（列表行整条
/// 铺底色、网格格子铺满缩略图），四角会探到卡片圆角外面，看上去像「拖动时
/// 没有圆角」。裁在内容这一层，贴着卡片圆角，列表 / 网格 / 分组标题都一致。
Widget _wrapFeedbackContent(Widget content, double radius) => ClipRRect(
  borderRadius: BorderRadius.circular(radius),
  child: HeroMode(enabled: false, child: IgnorePointer(child: content)),
);

Widget _feedbackStack(
  BuildContext context,
  _DragPayload data,
  Size size,
  double lift,
  DragExpansionStyle style,
  String title, {
  Widget? content,
}) {
  final ThemeData theme = Theme.of(context);
  final ColorScheme scheme = theme.colorScheme;
  final int layers = math.min(math.max(data.count, 1), 3);
  const double step = 6;
  return Transform.scale(
    alignment: Alignment.topLeft,
    scale: 1 + 0.02 * lift,
    child: SizedBox(
      key: const ValueKey<String>('drag-feedback'),
      width: size.width + step * (layers - 1),
      height: size.height + step * (layers - 1),
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          for (int layer = layers - 1; layer >= 0; layer--)
            Positioned(
              left: layer * step,
              top: layer * step,
              width: size.width,
              height: size.height,
              child: _feedbackCard(
                context,
                data,
                title,
                lift,
                style,
                top: layer == 0,
                content: content,
              ),
            ),
          if (data.count > 1)
            Positioned(
              right: 2,
              bottom: 2,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: scheme.primary,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: scheme.surface, width: 1),
                ),
                child: Text(
                  '${data.count}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onPrimary,
                    fontWeight: FontWeight.w600,
                    height: 1.2,
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

Widget _feedbackCard(
  BuildContext context,
  _DragPayload data,
  String title,
  double lift,
  DragExpansionStyle style, {
  required bool top,
  Widget? content,
}) {
  final ThemeData theme = Theme.of(context);
  final ColorScheme scheme = theme.colorScheme;
  // 起手时和条目一模一样（无阴影），随后抬到 `feedbackElevation`；叠在下面的
  // 几张卡只给一半高度，避免整叠卡都像飘在空中。
  final double elevation =
      style.feedbackElevation * Curves.easeOut.transform(lift);
  // 有自定义内容就整块用它的样式（缩进 / 底色 / 角标都由调用方决定），
  // 没有才退回组件默认的「图标 + id」行。
  final Widget child =
      content ??
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          children: <Widget>[
            data.isFolder
                ? Icon(
                    Icons.folder_outlined,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  )
                : Icon(
                    Icons.insert_drive_file_outlined,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    style.fileTextStyle ??
                    theme.textTheme.bodyMedium ??
                    const TextStyle(),
              ),
            ),
          ],
        ),
      );
  return Material(
    elevation: top ? elevation : elevation * 0.4,
    color: style.fileColor ?? scheme.surfaceContainerHighest,
    borderRadius: BorderRadius.circular(style.radius),
    clipBehavior: Clip.antiAlias,
    child: child,
  );
}

/// 松手后的落位飞行：浮层副本从**松手位置**补间到**占位位置**，飞完这一层
/// 由 `_finishFlight` 摘掉并提交数据。
///
/// 关键在起点：用 `DragTargetDetails.offset`（跟手浮层的左上角），不是占位的
/// 位置——否则松手瞬间卡片会「瞬移」到落点再消失，等于没有落位动画。
class _AnimatedFlight extends StatefulWidget {
  const _AnimatedFlight({
    required this.controller,
    required this.from,
    required this.to,
    required this.size,
    required this.curve,
    required this.data,
    required this.lift,
    required this.style,
    required this.title,
    this.content,
  });

  final AnimationController controller;
  final Offset from;
  final Offset to;
  final Size size;
  final Curve curve;
  final _DragPayload data;

  /// 起手抬起的进度，飞行时按比例收回去（阴影 / 缩放复位）。
  final ValueNotifier<double> lift;
  final DragExpansionStyle style;
  final String title;

  /// 跟手浮层用过的同一份节点内容，飞行动画继续复用。
  final Widget? content;

  @override
  State<_AnimatedFlight> createState() => _AnimatedFlightState();
}

class _AnimatedFlightState extends State<_AnimatedFlight> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_tick);
    widget.lift.addListener(_tick);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_tick);
    widget.lift.removeListener(_tick);
    super.dispose();
  }

  void _tick() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final double t = widget.curve.transform(widget.controller.value);
    final Offset position = Offset.lerp(widget.from, widget.to, t) ?? widget.to;
    // 飞行越接近落点，抬起的效果收得越干净。
    final double finalLift = (1 - t) * widget.lift.value;
    return Positioned(
      left: position.dx,
      top: position.dy,
      child: IgnorePointer(
        child: SizedBox(
          key: const ValueKey<String>('drop-flight'),
          width: widget.size.width,
          height: widget.size.height,
          child: _feedbackStack(
            context,
            widget.data,
            widget.size,
            finalLift,
            widget.style,
            widget.title,
            content: widget.content,
          ),
        ),
      ),
    );
  }
}

// ── 行模型 ────────────────────────────────────────────────────────────────

/// 一行：ListView 的一个 item。
///
/// [height] 是实际布局高度（展开动画里会被裁短），[fullHeight] 是完整高度，
/// 两者之比就是 [progress]；[anchor] 是这一行在「文件夹展开区」里的目标位置，
/// 只有列表模式的文件行需要它来算让位补间。
sealed class _RowSpec {
  const _RowSpec();

  Key get key;
  double get fullHeight;
  double get height;
  double get progress;
  Offset get anchor;
  bool get animated;
}

class _HeaderRow extends _RowSpec {
  const _HeaderRow({
    required this.folder,
    required this.index,
    required this.height,
  });

  final DragExpansionFolder folder;
  final int index;

  @override
  final double height;
  @override
  double get fullHeight => height;
  @override
  double get progress => 1;
  @override
  Offset get anchor => Offset.zero;
  @override
  bool get animated => false;
  @override
  Key get key => ValueKey<String>('folder-row-${folder.id}');
}

class _FilesRow extends _RowSpec {
  const _FilesRow({
    required this.folder,
    required this.slots,
    required this.start,
    required this.count,
    required this.index,
    required this.fullHeight,
    required this.height,
    required this.anchor,
    required this.animated,
  });

  final DragExpansionFolder folder;

  /// 这个文件夹当前完整的槽位序列（含占位），落点换算要用。
  final List<_FileSlot> slots;

  /// 这一行第一个槽位在 [slots] 里的下标。
  final int start;

  /// 这一行有几个槽位（网格最后一行可能不满）。
  final int count;

  /// 这一行是本组展开区的第几行。
  final int index;

  @override
  final double fullHeight;
  @override
  final double height;
  @override
  final Offset anchor;

  /// 列表模式的行要「滑过去」，网格的格子自己在行内横向补间。
  @override
  final bool animated;

  @override
  double get progress => fullHeight <= 0 ? 0 : height / fullHeight;

  @override
  Key get key {
    if (animated) {
      final _FileSlot slot = slots[start];
      final String id = slot.file?.id ?? 'placeholder-$start';
      return ValueKey<String>('file-row-${folder.id}-$id');
    }
    return ValueKey<String>('grid-row-${folder.id}-$index');
  }
}

class _GapRow extends _RowSpec {
  const _GapRow({required this.folderId, required this.height});

  final String folderId;

  @override
  final double height;
  @override
  double get fullHeight => height;
  @override
  double get progress => 1;
  @override
  Offset get anchor => Offset.zero;
  @override
  bool get animated => false;
  @override
  Key get key => ValueKey<String>('group-gap-$folderId');
}

class _FolderPlaceholderRow extends _RowSpec {
  const _FolderPlaceholderRow({required this.folder, required this.height});

  final DragExpansionFolder folder;

  @override
  final double height;
  @override
  double get fullHeight => height;
  @override
  double get progress => 1;
  @override
  Offset get anchor => Offset.zero;
  @override
  bool get animated => false;
  @override
  Key get key => ValueKey<String>('folder-placeholder-row-${folder.id}');
}

/// 一个槽位：文件，或者落点占位。
@immutable
class _FileSlot {
  const _FileSlot.file(this.index, this.file) : isPlaceholder = false;

  const _FileSlot.placeholder(this.index) : file = null, isPlaceholder = true;

  /// 文件在原列表里的下标；占位时是「插入到第几个之前」。
  final int index;
  final DragExpansionFile? file;
  final bool isPlaceholder;
}

/// 一行里的格子：位置变了就从旧位置补间到新位置（网格的横向让位）。
///
/// 布局本身按**新位置**摆（Stack + Positioned），首帧用 [Transform.translate]
/// 把绘制拉回旧位置再滑到 0，所以看起来是「慢慢挪过去」。动画中途又变位置
/// 时从当前视觉位置续接，快速来回拖也不会跳。
class _AnimatedSlot extends StatefulWidget {
  const _AnimatedSlot({
    required super.key,
    required this.position,
    required this.width,
    required this.height,
    required this.duration,
    required this.curve,
    required this.child,
    this.dropOffset,
    this.shift,
  });

  /// 目标左上角（相对这一行的 Stack）。
  final Offset position;
  final double width;
  final double height;
  final Duration duration;
  final Curve curve;
  final Widget child;

  /// 落位起点，语义同 [_AnimatedRow.dropOffset]。
  final Offset? dropOffset;

  /// 换行 / 换行序导致 element 被重建时的起点（上一帧的绝对位置 - 这一帧的）。
  /// 只在首次挂载时消费；已经存在的格子不动它，免得打断正在跑的补间。
  final Offset? shift;

  @override
  State<_AnimatedSlot> createState() => _AnimatedSlotState();
}

// 动画跑完 controller 就销毁，下次位置变化再新建；同一 State 会累计多个
// ticker，所以要用支持多个的 TickerProviderStateMixin。
class _AnimatedSlotState extends State<_AnimatedSlot>
    with TickerProviderStateMixin {
  /// 起点 / 终点偏移，都是相对 [widget.position] 的。静止时都是 zero。
  Offset _from = Offset.zero;
  Offset _to = Offset.zero;
  AnimationController? _controller;

  @override
  void initState() {
    super.initState();
    // 刚落位的格子：先画在松手的位置，再滑回自己的槽位。没落位（比如换行重建）
    // 就从上一帧那个位置滑过来。
    _dropTo(widget.dropOffset ?? widget.shift, notify: false);
  }

  void _dropTo(Offset? from, {bool notify = true, Duration? duration}) {
    _controller?.dispose();
    _controller = null;
    _to = Offset.zero;
    _from = from ?? Offset.zero;
    if (_from == Offset.zero || widget.duration <= Duration.zero) {
      _from = Offset.zero;
      if (notify) _rebuild();
      return;
    }
    _run(duration);
    if (notify) _rebuild();
  }

  /// 接住半路动画时该给它多久：按原动画**剩下的比例**折算，速度才跟前半程
  /// 一致。不折算就会「后半程再跑一整段 250ms」——距离只剩十几像素也慢慢蹭，
  /// 看着像卡了一下。
  Duration? _remaining() {
    final AnimationController? running = _controller;
    if (running == null) return null;
    return widget.duration * (1 - running.value);
  }

  @override
  void didUpdateWidget(covariant _AnimatedSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    final Offset? drop = widget.dropOffset;
    if (drop != null && drop != oldWidget.dropOffset) {
      _dropTo(_dropStart(drop, oldWidget.position), duration: _remaining());
      return;
    }
    if (oldWidget.position == widget.position) return;
    // 起点 = 当前视觉位置 + (旧槽位 - 新槽位)，这样第一帧还画在旧位置。
    _from = _offset + (oldWidget.position - widget.position);
    _to = Offset.zero;
    _run();
    _rebuild();
  }

  void _run([Duration? duration]) {
    final Duration span = duration ?? widget.duration;
    final AnimationController? existing = _controller;
    if (existing == null) {
      _controller = AnimationController(vsync: this, duration: span)
        ..addListener(_rebuild)
        ..addStatusListener(_onStatus)
        ..forward();
      return;
    }
    // 被打断：从当前视觉位置重新起跑，不再从 0 重来。
    existing
      ..duration = span
      ..forward(from: 0);
  }

  void _onStatus(AnimationStatus status) {
    if (!status.isCompleted) return;
    _from = Offset.zero;
    _controller?.dispose();
    _controller = null;
    _rebuild();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  /// 落位起点：相对**新布局位置**要偏移多少（这一帧先画在那儿，再滑回槽位）。
  ///
  /// [drop] 是组件按「上一次 build 的绝对位置 - 这一次的」算出来的槽位差，适合
  /// 那些静止在布局位置上的格子 / 行。可它只在列表 build 时才刷新：某格被占位
  /// 挤走、动画跑了几帧之后列表才因为落位重建，这时的 [drop] 还停在几帧前的
  /// 位置，拿它当起点会把格子**拽回**几帧前再重滑一遍——看上去就是先往回跳
  /// 一下（像卡片翻了个面）。所以正跑着动画的（`_offset` 非零）一律接自己
  /// 当前的视觉位置：槽位差 + 已有位移，才是连续的那条线。
  Offset _dropStart(Offset drop, Offset oldSlot) {
    if (_offset == Offset.zero) return drop;
    return (oldSlot - widget.position) + _offset;
  }

  Offset get _offset {
    final AnimationController? controller = _controller;
    if (controller == null) return _from;
    return Offset.lerp(_from, _to, widget.curve.transform(controller.value)) ??
        _to;
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: widget.position.dx,
      top: widget.position.dy,
      width: widget.width,
      height: widget.height,
      child: Transform.translate(offset: _offset, child: widget.child),
    );
  }
}

/// 整行让位：条目换了槽位，就从旧槽位滑到新槽位。
///
/// 行本身由 `ListView` 按新顺序摆好，这里只贴一层 `Transform`——首帧画在
/// 旧位置，几帧内滑到位。和 [_AnimatedSlot] 是同一套思路，只是一个在
/// `Stack` 里动、一个跟着列表行动。
class _AnimatedRow extends StatefulWidget {
  const _AnimatedRow({
    required this.position,
    required this.duration,
    required this.curve,
    required this.child,
    this.dropOffset,
    this.shift,
  });

  /// 目标位置（文件夹展开区坐标）。
  final Offset position;
  final Duration duration;
  final Curve curve;
  final Widget child;

  /// 落位起点：相对 [position] 的偏移，非空表示这一行是刚落位的，从松手位置
  /// 滑回槽位（同 `flutter_multi_select_reorder` 的 `dropOffset`）。
  final Offset? dropOffset;

  /// 行被重建（比如跨组换位）时的起点，语义同 [_AnimatedSlot.shift]。
  final Offset? shift;

  @override
  State<_AnimatedRow> createState() => _AnimatedRowState();
}

class _AnimatedRowState extends State<_AnimatedRow>
    with TickerProviderStateMixin {
  Offset _from = Offset.zero;
  Offset _to = Offset.zero;
  AnimationController? _controller;

  @override
  void initState() {
    super.initState();
    // 刚落位的行：这一帧先画在松手的位置，再滑回槽位。
    _dropTo(widget.dropOffset ?? widget.shift, notify: false);
  }

  /// 从 [from] 起飞滑到槽位；null / 零偏移直接落位。
  void _dropTo(Offset? from, {bool notify = true, Duration? duration}) {
    _controller?.dispose();
    _controller = null;
    _to = Offset.zero;
    _from = from ?? Offset.zero;
    if (_from == Offset.zero || widget.duration <= Duration.zero) {
      _from = Offset.zero;
      if (notify) _rebuild();
      return;
    }
    _run(duration);
    if (notify) _rebuild();
  }

  /// 接住半路动画时该给它多久：按原动画**剩下的比例**折算，速度才跟前半程
  /// 一致。不折算就会「后半程再跑一整段 250ms」——距离只剩十几像素也慢慢蹭，
  /// 看着像卡了一下。
  Duration? _remaining() {
    final AnimationController? running = _controller;
    if (running == null) return null;
    return widget.duration * (1 - running.value);
  }

  @override
  void didUpdateWidget(covariant _AnimatedRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    final Offset? drop = widget.dropOffset;
    if (drop != null && drop != oldWidget.dropOffset) {
      _dropTo(_dropStart(drop, oldWidget.position), duration: _remaining());
      return;
    }
    if (oldWidget.position == widget.position) return;
    _from = _offset + (oldWidget.position - widget.position);
    _to = Offset.zero;
    _run();
    _rebuild();
  }

  void _run([Duration? duration]) {
    final Duration span = duration ?? widget.duration;
    final AnimationController? existing = _controller;
    if (existing == null) {
      _controller = AnimationController(vsync: this, duration: span)
        ..addListener(_rebuild)
        ..addStatusListener(_onStatus)
        ..forward();
      return;
    }
    // 被打断：从当前视觉位置重新起跑，不再从 0 重来。
    existing
      ..duration = span
      ..forward(from: 0);
  }

  void _onStatus(AnimationStatus status) {
    if (!status.isCompleted) return;
    _from = Offset.zero;
    _controller?.dispose();
    _controller = null;
    _rebuild();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  /// 落位起点：相对**新布局位置**要偏移多少（这一帧先画在那儿，再滑回槽位）。
  ///
  /// [drop] 是组件按「上一次 build 的绝对位置 - 这一次的」算出来的槽位差，适合
  /// 那些静止在布局位置上的格子 / 行。可它只在列表 build 时才刷新：某格被占位
  /// 挤走、动画跑了几帧之后列表才因为落位重建，这时的 [drop] 还停在几帧前的
  /// 位置，拿它当起点会把格子**拽回**几帧前再重滑一遍——看上去就是先往回跳
  /// 一下（像卡片翻了个面）。所以正跑着动画的（`_offset` 非零）一律接自己
  /// 当前的视觉位置：槽位差 + 已有位移，才是连续的那条线。
  Offset _dropStart(Offset drop, Offset oldSlot) {
    if (_offset == Offset.zero) return drop;
    return (oldSlot - widget.position) + _offset;
  }

  Offset get _offset {
    final AnimationController? controller = _controller;
    if (controller == null) return _from;
    return Offset.lerp(_from, _to, widget.curve.transform(controller.value)) ??
        _to;
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Transform.translate(offset: _offset, child: widget.child);
  }
}

/// 文件 / 标题的点击热区：一层透明 `Material` + `InkWell`。
///
/// 原来直接挂 `GestureDetector`：按下到抬起之间没有任何反馈，选中底色又是
/// 整块瞬间切过去，看着就是「啪一下变色」。换成 `InkWell` 之后按下先起一圈
/// 涟漪，底色再叠上来，手感才是「点到了这一格」。
///
/// 自己带一层 `Material`（透明），不指望外层有：这个组件可能被塞进任何容器，
/// 没有祖先 `Material` 时 `InkWell` 不画水波纹（也不报错），那等于白换。
/// 圆角跟着条目走，涟漪才不会被裁成方角。
class _TapSurface extends StatelessWidget {
  const _TapSurface({
    required this.onTap,
    required this.radius,
    required this.child,
  });

  final VoidCallback onTap;
  final BorderRadius radius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      // 这层 Material 只是给 InkWell 提供一块画布，别顺手把默认文字样式
      // （bodyMedium）塞进来：条目内容可能依赖外层的 DefaultTextStyle。
      textStyle: DefaultTextStyle.of(context).style,
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        mouseCursor: SystemMouseCursors.click,
        child: child,
      ),
    );
  }
}

/// 拖动期间把行保活。
///
/// `ListView` 会把滚出可视区的行回收掉；被拖的那一行如果正好被回收，
/// `Draggable` 的 State 跟着销毁，`onDragEnd` 就不会来，占位会一直卡着。
/// 只在拖动期间接管，松手后立刻释放。
class _RowKeepAlive extends StatefulWidget {
  const _RowKeepAlive({required this.alive, required this.child});

  final bool alive;
  final Widget child;

  @override
  State<_RowKeepAlive> createState() => _RowKeepAliveState();
}

class _RowKeepAliveState extends State<_RowKeepAlive>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => widget.alive;

  @override
  void didUpdateWidget(covariant _RowKeepAlive oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.alive != widget.alive) updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

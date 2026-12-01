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

  @override
  void initState() {
    super.initState();
    _rememberFolders(widget.folders);
  }

  @override
  void didUpdateWidget(covariant DragExpansionList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.folders, widget.folders)) {
      _rememberFolders(widget.folders);
      _endDrag();
      _selected.retainWhere((String key) => _findFileByKey(key) != null);
      _dropMissingFolds();
    }
  }

  @override
  void dispose() {
    for (final AnimationController controller in _folds.values) {
      controller.dispose();
    }
    _folds.clear();
    _liftController?.dispose();
    _lift.dispose();
    super.dispose();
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
      for (final DragExpansionFolder folder in widget.folders) folder.id,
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
    setState(() => _dropSpot = spot);
  }

  void _clearSpot(String zoneId) {
    if (_dropSpot?.zoneId != zoneId) return;
    setState(() => _dropSpot = null);
  }

  void _startDrag(_DragPayload data, _DropSpot spot) {
    _liftController?.dispose();
    _lift.value = 0;
    _liftController = AnimationController(
      vsync: this,
      // 和官方 `ReorderableListView` 的拾起动画、以及
      // 让位动画（`DragExpansionStyle.duration`）同一个量级。
      duration: widget.style.duration,
    )..addListener(_tickLift);
    _liftController!.forward();
    setState(() {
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
    _lift.value = 0;
    setState(() {
      _dragging = null;
      _dropSpot = null;
    });
  }

  bool _isDraggingFolder(String folderId) =>
      _dragging?.folderIds.contains(folderId) ?? false;

  _DragPayload _payloadForFile(String folderId, String fileId) {
    final String key = _DragPayload.fileKey(folderId, fileId);
    if (_selected.length > 1 && _selected.contains(key)) {
      // 按**点选顺序**收集（`_selected` 是插入有序的 LinkedHashSet），不要按
      // 文件夹 / 文件顺序扫一遍：那样整组拖走时组内次序会退回列表顺序，
      // 「先点的那一项落在最前面」在整组落位里就看不到——浮层、落位、以及
      // 拖完之后的组内换位都按点选顺序。
      final List<String> ids = <String>[
        for (final String k in _selected)
          if (_findFileByKey(k) != null) k,
      ];
      return _DragPayload(folderIds: const <String>[], fileIds: ids);
    }
    return _DragPayload(folderIds: const <String>[], fileIds: <String>[key]);
  }

  void _onFileTap(String folderId, String fileId) {
    final String key = _DragPayload.fileKey(folderId, fileId);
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
      if (!multi) {
        _selected
          ..clear()
          ..add(key);
      } else if (!_selected.remove(key)) {
        _selected.add(key);
      }
    });
  }

  /// Shift 点选：把「锚点到当前文件」这一段并进选区。
  ///
  /// 范围按**可见顺序**算（只算展开的文件夹），不会偷偷选中折叠文件夹里
  /// 看不见的文件。锚点留在原地，所以连续 Shift 点选是从同一起点伸缩。
  /// 带 Ctrl / Cmd 时是并集，否则替换成这一段。
  void _selectRange(String key, {required bool additive}) {
    final List<String> order = _visibleFileKeys();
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
    final int start = math.min(from, to);
    final int end = math.max(from, to);
    setState(() {
      if (!additive) _selected.clear();
      _selected.addAll(order.sublist(start, end + 1));
    });
  }

  /// 浮层左上角锚在条目左上角（而不是指针上），起拖时卡片不会瞬移到鼠标处。
  Offset _anchor(
    Draggable<Object> draggable,
    BuildContext context,
    Offset position,
  ) => _itemTopLeftAnchor(_grab, draggable, context, position);

  /// 当前看得见的文件（按渲染顺序）：折叠文件夹里的不算。
  List<String> _visibleFileKeys() {
    final List<String> keys = <String>[];
    for (final DragExpansionFolder folder in widget.folders) {
      if (!_isExpanded(folder.id)) continue;
      for (final DragExpansionFile file in folder.files) {
        keys.add(_DragPayload.fileKey(folder.id, file.id));
      }
    }
    return keys;
  }

  ({DragExpansionFolder folder, DragExpansionFile file})? _findFileByKey(
    String key,
  ) {
    for (final DragExpansionFolder folder in widget.folders) {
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
        if (!constraints.hasBoundedHeight) {
          // 外层没给高度（比如又套了一层 SingleChildScrollView）：
          // `ListView` 拿不到高度约束会报错，退回 Column，行为与旧版一致。
          return Padding(
            padding: widget.padding,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (final _RowSpec row in rows) _buildRow(context, row),
              ],
            ),
          );
        }
        return ListView.builder(
          controller: widget.controller,
          padding: widget.padding,
          itemCount: rows.length,
          // 行插入 / 移除时按 key 找回旧下标：让位动画的 State 跟着条目走。
          findChildIndexCallback: (Key key) => _rowIndex[key],
          itemBuilder: (BuildContext context, int index) =>
              _buildRow(context, rows[index]),
        );
      },
    );
  }

  // ── 行 ──────────────────────────────────────────────────────────────────

  /// 把当前状态拍平成行序列。顺序 = 标题、展开区（按槽位分行）、组间间隔。
  List<_RowSpec> _buildRows() {
    final DragExpansionStyle style = widget.style;
    final List<_RowSpec> rows = <_RowSpec>[];
    final Map<Key, int> index = <Key, int>{};

    void add(_RowSpec row) {
      index[row.key] = rows.length;
      rows.add(row);
    }

    for (int i = 0; i < widget.folders.length; i++) {
      final DragExpansionFolder folder = widget.folders[i];
      if (_isDraggingFolder(folder.id)) {
        // 被拖的组整块收成一块占位：高度 = 标题 + 展开区，和原来 Offstage
        // 收起之后补的那块一致。
        add(
          _FolderPlaceholderRow(folder: folder, height: _groupHeight(folder)),
        );
        add(_GapRow(folderId: folder.id, height: style.folderSpacing));
        continue;
      }
      add(_HeaderRow(folder: folder, index: i, height: style.folderHeight));
      if (_rowsVisible(folder.id)) {
        _addFileRows(folder, add);
      }
      add(_GapRow(folderId: folder.id, height: style.folderSpacing));
    }

    final double tail = _dragging?.isFolder == true ? style.folderHeight : 0;
    if (tail > 0) add(_TailRow(height: tail));

    _rowIndex = index;
    return rows;
  }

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
      _GapRow _ => const SizedBox.expand(),
      _FolderPlaceholderRow r => _buildFolderPlaceholder(
        context,
        r.folder,
        r.height,
      ),
      _TailRow _ => _buildTailDrop(context),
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
    // 让位动画：布局已经在新的槽位上，首帧把绘制拉回旧槽位再滑过去。
    if (row.animated) {
      body = _AnimatedRow(
        position: row.anchor,
        duration: widget.style.duration,
        curve: widget.style.curve,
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

  Widget _buildFilesRow(BuildContext context, _FilesRow row) {
    final DragExpansionFolder folder = row.folder;
    final DragExpansionStyle style = widget.style;
    // 落点 id 按槽位身份走（列表模式是文件 id），行被挪动时不会变；这一层
    // **不能加 key**：key 一变整棵子树重建，`DragTarget` 的 State 跟着丢，
    // 正悬停的落点就收不到松手事件。
    final String zoneId = row.animated
        ? 'file-area-${folder.id}-${row.slots[row.start].isPlaceholder ? 'placeholder-${row.start}' : row.slots[row.start].file!.id}'
        : 'file-area-${folder.id}-${row.index}';
    final Widget inner;

    if (style.viewMode == DragExpansionViewMode.grid) {
      final double stepX = _cellWidth + style.gridCrossAxisSpacing;
      inner = Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          for (int i = 0; i < row.count; i++)
            _AnimatedSlot(
              key: row.slots[row.start + i].isPlaceholder
                  ? const ValueKey<String>('file-placeholder')
                  : ValueKey<String>(
                      'file-slot-${folder.id}-${row.slots[row.start + i].file!.id}',
                    ),
              position: Offset(i * stepX, 0),
              width: _cellWidth,
              height: _cellHeight,
              duration: style.duration,
              curve: style.curve,
              child: RepaintBoundary(
                child: row.slots[row.start + i].isPlaceholder
                    ? _buildFilePlaceholder(
                        context,
                        folder,
                        row.slots[row.start + i].index,
                      )
                    : _buildFileTile(
                        context,
                        folder,
                        row.slots[row.start + i].index,
                        row.slots[row.start + i].file!,
                      ),
              ),
            ),
        ],
      );
    } else {
      final _FileSlot slot = row.slots[row.start];
      // 行高包含两行之间那段间隔，条目本身只占 `fileHeight`。
      final Widget tile = slot.isPlaceholder
          ? _buildFilePlaceholder(context, folder, slot.index)
          : _buildFileTile(context, folder, slot.index, slot.file!);
      inner = Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          height: style.fileHeight,
          width: double.infinity,
          // 和网格里那一格同名：外面按这个 key 找「落点占位」。
          child: slot.isPlaceholder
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
      spotAt: (Offset local, Size size) => _rowSpotAt(row, local, zoneId),
      onHover: (data, spot) => _setSpot(spot),
      onLeave: () => _clearSpot(zoneId),
      onDrop: _dropAtSpot,
      // `Stack` 在空白处不命中（hitTest 返回 false），`DragTarget` 也就拿不到
      // 事件。垫一层透明的 `ColoredBox` 把整行变成可命中。
      child: ColoredBox(color: const Color(0x00000000), child: inner),
    );
  }

  /// 指针落在这一行的哪个槽位。
  ///
  /// 列表模式一行一个槽位，上下半区决定插前还是插后（间隔里算插在后面）；
  /// 网格模式按横坐标算列，行末的空白 / 行距都归这一行的最后一格。
  _DropSpot _rowSpotAt(_FilesRow row, Offset local, String zoneId) {
    final DragExpansionStyle style = widget.style;
    if (style.viewMode == DragExpansionViewMode.grid) {
      final double stepX = _cellWidth + style.gridCrossAxisSpacing;
      final int col = (local.dx / stepX).floor().clamp(0, _columns - 1);
      // 列号**按几何算、不夹到本行槽位数**：最后一行没排满时，右边那块空白
      // 要让落点算成「本组末尾」，夹回去会变成插到最后一个文件前面。
      final int slot = row.start + col;
      final bool after =
          col >= row.count || local.dx - col * stepX >= _cellWidth / 2;
      return _spotAtSlot(row.folder, row.slots, slot, after, zoneId);
    }
    final bool after = local.dy >= row.fullHeight / 2;
    return _spotAtSlot(row.folder, row.slots, row.start, after, zoneId);
  }

  // ── 槽位几何 ────────────────────────────────────────────────────────────

  /// 一个文件格子的尺寸：列表是「满宽 × 行高」，网格是「格宽 × 格高」。
  Size get _slotSize => widget.style.viewMode == DragExpansionViewMode.grid
      ? Size(_cellWidth, _cellHeight)
      : Size(_fileWidth, widget.style.fileHeight);

  /// [count] 个槽位占的高度。
  double _slotsHeight(int count) {
    if (count <= 0) return 0;
    final DragExpansionStyle style = widget.style;
    if (style.viewMode == DragExpansionViewMode.list) {
      // 行高 × 行数，相邻两行之间再补间隔（末尾不留）。
      return count * style.fileHeight + (count - 1) * style.fileSpacing;
    }
    final int rows = (count / _columns).ceil();
    return rows * _cellHeight +
        math.max(0, rows - 1) * style.gridMainAxisSpacing;
  }

  /// 展开区的内容高度。
  ///
  /// 按**槽位**数算而不是文件数：把一个文件拖进来时槽位比文件多一格，高度
  /// 必须跟着长，否则末尾那格画到区域外面，被下一个文件夹整块盖住——看起来
  /// 就是「拖到组末尾占位消失了」。空文件夹的高度是 0，不再留空白占位。
  double _contentHeight(DragExpansionFolder folder) =>
      _slotsHeight(_slotsFor(folder).length);

  double _fileAreaHeight(DragExpansionFolder folder) {
    if (!_isExpanded(folder.id)) return 0;
    return _contentHeight(folder);
  }

  /// 整组（标题 + 展开区）的高度，也是整组拖动时占位的高度。
  ///
  /// **不含** [DragExpansionStyle.folderSpacing]：每组后面那个间隔是单独的一行，
  /// 被拖的那组换成占位之后它还在，算进来占位会比原位高一块。
  double _groupHeight(DragExpansionFolder folder) {
    return widget.style.folderHeight + _fileAreaHeight(folder);
  }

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

    final Widget tile = Container(
      key: ValueKey<String>('folder-${folder.id}'),
      height: style.folderHeight,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: style.folderColor ?? scheme.surfaceContainerHighest,
        borderRadius: radius,
        border: _dropSpot?.folderId == folder.id && _dragging?.isFolder == false
            ? Border.all(color: style.dropIndicatorColor ?? scheme.primary)
            : null,
      ),
      child: Row(
        children: <Widget>[
          folder.leading ??
              Icon(
                Icons.folder_outlined,
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              folder.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style.folderTextStyle ?? theme.textTheme.titleSmall,
            ),
          ),
          Text(
            '${folder.files.length}',
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 4),
          Icon(
            _isExpanded(folder.id) ? Icons.expand_less : Icons.expand_more,
            size: 18,
            color: scheme.onSurfaceVariant,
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
      onHover: (data, spot) => _setSpot(
        _DropSpot(
          zoneId: spot.zoneId,
          folderId: folder.id,
          index: -1,
          side: spot.side,
        ),
      ),
      onLeave: () => _clearSpot(zoneId),
      onDrop: _dropAtSpot,
      child: _ExpansionDraggable(
        data: payload,
        feedback: _buildFeedback(
          context,
          payload,
          Size(_fileWidth, style.folderHeight),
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
        ),
        onDragEnd: (_) => _endDrag(),
        child: GestureDetector(
          onTap: () => _toggle(folder.id),
          child: MouseRegion(cursor: SystemMouseCursors.grab, child: tile),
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
    final int at = wantsPlaceholder ? spot!.index : -1;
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
    final bool selected = _selected.contains(
      _DragPayload.fileKey(folder.id, file.id),
    );
    final _DragPayload payload = _payloadForFile(folder.id, file.id);
    final Axis axis = style.viewMode == DragExpansionViewMode.grid
        ? Axis.horizontal
        : Axis.vertical;

    final Widget tile = Container(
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
            ? Border.all(color: style.dropIndicatorColor ?? scheme.primary)
            : null,
      ),
      child: Row(
        children: <Widget>[
          file.leading ??
              Icon(
                Icons.insert_drive_file_outlined,
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              file.title,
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
      onHover: (data, spot) => _setSpot(
        _DropSpot(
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
        feedback: _buildFeedback(context, payload, _slotSize),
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
        ),
        onDragEnd: (_) => _endDrag(),
        child: GestureDetector(
          onTap: () => _onFileTap(folder.id, file.id),
          child: MouseRegion(cursor: SystemMouseCursors.grab, child: tile),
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
      key: const ValueKey<String>('file-placeholder-inner'),
      zoneId: zoneId,
      grab: _grab,
      acceptsFile: true,
      axis: style.viewMode == DragExpansionViewMode.grid
          ? Axis.horizontal
          : Axis.vertical,
      // 占位自己就是一个落点：指针停在它上面时落点不变，不会来回闪。
      onHover: (data, spot) => _setSpot(
        _DropSpot(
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
        key: const ValueKey<String>('folder-placeholder-inner'),
        zoneId: zoneId,
        grab: _grab,
        acceptsFolder: true,
        onHover: (data, s) => _setSpot(
          _DropSpot(zoneId: zoneId, folderId: folder.id, side: s.side),
        ),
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

  Widget _buildTailDrop(BuildContext context) {
    final DragExpansionStyle style = widget.style;
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    const String zoneId = 'folder-tail';
    return _DropZone(
      key: const ValueKey<String>('folder-tail-inner'),
      zoneId: zoneId,
      grab: _grab,
      acceptsFolder: true,
      onHover: (data, s) =>
          _setSpot(const _DropSpot(zoneId: zoneId, folderId: null)),
      onLeave: () => _clearSpot(zoneId),
      onDrop: _dropAtSpot,
      child: Container(
        decoration: BoxDecoration(
          color: (style.dropIndicatorColor ?? scheme.primary).withAlpha(20),
          borderRadius: BorderRadius.circular(style.radius),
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
  Widget _buildFeedback(BuildContext context, _DragPayload data, Size size) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final int layers = math.min(math.max(data.count, 1), 3);
    const double step = 6;
    final String title = _feedbackTitle(data);

    return ValueListenableBuilder<double>(
      valueListenable: _lift,
      builder: (BuildContext context, double lift, Widget? _) {
        return Transform.scale(
          // 从抓取点（左上角）长一点点，不会把卡片整体推开。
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
                    child: _buildFeedbackCard(
                      context,
                      data,
                      title,
                      lift,
                      top: layer == 0,
                    ),
                  ),
                if (data.count > 1)
                  Positioned(
                    right: 2,
                    bottom: 2,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1,
                      ),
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
      },
    );
  }

  Widget _buildFeedbackCard(
    BuildContext context,
    _DragPayload data,
    String title,
    double lift, {
    required bool top,
  }) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final DragExpansionStyle style = widget.style;
    // 起手时和条目一模一样（无阴影），随后抬到 `feedbackElevation`；叠在下面的
    // 几张卡只给一半高度，避免整叠卡都像飘在空中。
    final double elevation =
        style.feedbackElevation * Curves.easeOut.transform(lift);
    return Material(
      elevation: top ? elevation : elevation * 0.4,
      color: style.fileColor ?? scheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(style.radius),
      clipBehavior: Clip.antiAlias,
      child: Container(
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
      ),
    );
  }

  String _feedbackTitle(_DragPayload data) {
    if (data.isFolder) {
      final String id = data.folderIds.first;
      return widget.folders
          .firstWhere(
            (DragExpansionFolder f) => f.id == id,
            orElse: () => DragExpansionFolder(id: id, title: id),
          )
          .title;
    }
    final Map<String, DragExpansionFile> byKey = <String, DragExpansionFile>{};
    for (final DragExpansionFolder f in widget.folders) {
      for (final DragExpansionFile file in f.files) {
        byKey[_DragPayload.fileKey(f.id, file.id)] = file;
      }
    }
    return byKey[data.fileIds.first]?.title ?? '${data.count} 项';
  }

  // ── 落位 ────────────────────────────────────────────────────────────────

  void _dropAtSpot(_DragPayload data) {
    final _DropSpot? spot = _dropSpot;
    if (spot == null) {
      _endDrag();
      return;
    }
    if (data.isFolder) {
      _dropFolders(data.folderIds, spot);
    } else {
      _dropFiles(data.fileIds, spot);
    }
    // 落位后立刻收掉浮层 / 拾起动画；落点占位和落定的条目在同一格，
    // 视觉上直接接上。
    _endDrag();
  }

  void _dropFolders(List<String> movingIds, _DropSpot spot) {
    final List<DragExpansionFolder> folders = List<DragExpansionFolder>.of(
      widget.folders,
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
    if (spot.folderId != null) {
      final int at = rest.indexWhere(
        (DragExpansionFolder f) => f.id == spot.folderId,
      );
      if (at >= 0) insert = at + (spot.side == _DropSide.before ? 0 : 1);
    }
    for (final DragExpansionFolder f in picked) {
      rest.insert(insert++, f);
    }
    widget.onChanged(rest);
  }

  void _dropFiles(List<String> keys, _DropSpot spot) {
    final Map<String, List<DragExpansionFile>> grouped =
        <String, List<DragExpansionFile>>{};
    for (final DragExpansionFolder f in widget.folders) {
      grouped[f.id] = List<DragExpansionFile>.of(f.files);
    }

    final String target = spot.folderId ?? keys.first.split(':').first;
    final List<DragExpansionFile> targetBefore = widget.folders
        .firstWhere(
          (DragExpansionFolder f) => f.id == target,
          orElse: () => DragExpansionFolder(id: target, title: target),
        )
        .files;

    final List<DragExpansionFile> picked = <DragExpansionFile>[];
    final Set<String> movedFromTarget = <String>{};
    for (final String key in keys) {
      final ({DragExpansionFolder folder, DragExpansionFile file})? found =
          _findFileByKey(key);
      if (found == null) continue;
      grouped[found.folder.id]!.removeWhere(
        (DragExpansionFile f) => f.id == found.file.id,
      );
      if (found.folder.id == target) movedFromTarget.add(found.file.id);
      picked.add(found.file);
    }
    if (picked.isEmpty) return;

    final List<DragExpansionFile> targetFiles = grouped.putIfAbsent(
      target,
      () => <DragExpansionFile>[],
    );
    int insert;
    if (spot.index < 0) {
      insert = targetFiles.length;
    } else {
      // `spot.index` 是**原数组**里的下标，而被拖的文件已经从数组里拿走了：
      // 落点后面的被拖项每有一个，实际插入位置就要往前挪一格。这样落定的
      // 位置才和拖动时占位显示的那一格一致。
      insert = spot.index;
      for (int i = 0; i < spot.index && i < targetBefore.length; i++) {
        if (movedFromTarget.contains(targetBefore[i].id)) insert--;
      }
      insert = insert.clamp(0, targetFiles.length);
    }
    targetFiles.insertAll(insert, picked);
    _expanded.add(target);

    final List<DragExpansionFolder> next = <DragExpansionFolder>[];
    for (final DragExpansionFolder f in widget.folders) {
      next.add(f.copyWith(files: grouped[f.id] ?? f.files));
    }
    widget.onChanged(next);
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
      final String id = slot.isPlaceholder
          ? 'placeholder-$start'
          : slot.file!.id;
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

class _TailRow extends _RowSpec {
  const _TailRow({required this.height});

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
  Key get key => const ValueKey<String>('folder-tail');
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
  });

  /// 目标左上角（相对这一行的 Stack）。
  final Offset position;
  final double width;
  final double height;
  final Duration duration;
  final Curve curve;
  final Widget child;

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
  void didUpdateWidget(covariant _AnimatedSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.position == widget.position) return;
    // 起点 = 当前视觉位置 + (旧槽位 - 新槽位)，这样第一帧还画在旧位置。
    _from = _offset + (oldWidget.position - widget.position);
    _to = Offset.zero;
    if (widget.duration <= Duration.zero) {
      _controller?.dispose();
      _controller = null;
      _from = Offset.zero;
      return;
    }
    _run();
    _rebuild();
  }

  void _run() {
    final AnimationController? existing = _controller;
    if (existing == null) {
      _controller = AnimationController(vsync: this, duration: widget.duration)
        ..addListener(_rebuild)
        ..addStatusListener(_onStatus)
        ..forward();
      return;
    }
    // 被打断：从当前视觉位置重新起跑，不再从 0 重来。
    existing
      ..duration = widget.duration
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

  Offset get _offset {
    final AnimationController? controller = _controller;
    if (controller == null) return _from;
    return Offset.lerp(_from, _to, widget.curve.transform(controller.value))!;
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
  });

  /// 目标位置（文件夹展开区坐标）。
  final Offset position;
  final Duration duration;
  final Curve curve;
  final Widget child;

  @override
  State<_AnimatedRow> createState() => _AnimatedRowState();
}

class _AnimatedRowState extends State<_AnimatedRow>
    with TickerProviderStateMixin {
  Offset _from = Offset.zero;
  Offset _to = Offset.zero;
  AnimationController? _controller;

  @override
  void didUpdateWidget(covariant _AnimatedRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.position == widget.position) return;
    _from = _offset + (oldWidget.position - widget.position);
    _to = Offset.zero;
    if (widget.duration <= Duration.zero) {
      _controller?.dispose();
      _controller = null;
      _from = Offset.zero;
      return;
    }
    _run();
    _rebuild();
  }

  void _run() {
    final AnimationController? existing = _controller;
    if (existing == null) {
      _controller = AnimationController(vsync: this, duration: widget.duration)
        ..addListener(_rebuild)
        ..addStatusListener(_onStatus)
        ..forward();
      return;
    }
    existing
      ..duration = widget.duration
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

  Offset get _offset {
    final AnimationController? controller = _controller;
    if (controller == null) return _from;
    return Offset.lerp(_from, _to, widget.curve.transform(controller.value))!;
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

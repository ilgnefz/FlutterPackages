part of '../flutter_drag_expansion.dart';

/// 两级拖动列表。
///
/// 文件夹标题 + 展开后的文件都直接构建在树里；拖动时被拖的文件**整格从布局
/// 里拿掉**，落点插一块同高的占位，其余条目靠 [_AnimatedSlot] 的位移补间
/// 走过去（不是瞬移）。展开 / 收起用 `AnimatedSize`。
class DragExpansionList extends StatefulWidget {
  const DragExpansionList({
    super.key,
    required this.folders,
    required this.onChanged,
    this.style = const DragExpansionStyle(),
  });

  final List<DragExpansionFolder> folders;
  final ValueChanged<List<DragExpansionFolder>> onChanged;
  final DragExpansionStyle style;

  @override
  State<DragExpansionList> createState() => _DragExpansionListState();
}

class _DragExpansionListState extends State<DragExpansionList>
    with TickerProviderStateMixin {
  final Set<String> _expanded = <String>{};
  final Set<String> _seenFolders = <String>{};
  final Set<String> _selected = <String>{};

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
    }
  }

  @override
  void dispose() {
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

  bool _isExpanded(String id) => _expanded.contains(id);

  void _toggle(String id) {
    setState(() {
      if (!_expanded.remove(id)) _expanded.add(id);
    });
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
            ? constraints.maxWidth
            : 600.0;
        // 文件格和文件夹条同宽：`indent` 是**内容**的左缩进（图标 / 文字往
        // 右让，做出层级感），不参与几何计算。早先把它从宽度里减掉，文件行
        // 就比父级窄一条、右边空出 32px，看着像没对齐。
        _fileWidth = math.max(1.0, width);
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
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (int i = 0; i < widget.folders.length; i++) ...<Widget>[
              _buildGroup(context, widget.folders[i], i),
              SizedBox(
                key: ValueKey<String>('group-gap-${widget.folders[i].id}'),
                height: style.folderSpacing,
              ),
            ],
            _buildTail(context),
          ],
        );
      },
    );
  }

  // ── 槽位几何 ────────────────────────────────────────────────────────────

  /// 一个文件格子的尺寸：列表是「满宽 × 行高」，网格是「格宽 × 格高」。
  Size get _slotSize => widget.style.viewMode == DragExpansionViewMode.grid
      ? Size(_cellWidth, _cellHeight)
      : Size(_fileWidth, widget.style.fileHeight);

  /// 第 [slot] 个槽位的左上角。列表是纵向堆叠，网格按行列换算。
  Offset _slotTopLeft(int slot) {
    final DragExpansionStyle style = widget.style;
    if (style.viewMode == DragExpansionViewMode.list) {
      return Offset(0, slot * (style.fileHeight + style.fileSpacing));
    }
    final int row = slot ~/ _columns;
    final int col = slot % _columns;
    return Offset(
      col * (_cellWidth + style.gridCrossAxisSpacing),
      row * (_cellHeight + style.gridMainAxisSpacing),
    );
  }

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
  /// **不含** [DragExpansionStyle.folderSpacing]：每组后面那个间隔是单独的
  /// `SizedBox`，被拖的那组换成占位之后它还在，算进来占位会比原位高一块。
  double _groupHeight(DragExpansionFolder folder) {
    return widget.style.folderHeight + _fileAreaHeight(folder);
  }

  // ── 文件夹 ──────────────────────────────────────────────────────────────

  Widget _buildGroup(
    BuildContext context,
    DragExpansionFolder folder,
    int folderIndex,
  ) {
    final bool dragged = _isDraggingFolder(folder.id);
    final bool folderSpot =
        _dragging?.isFolder == true &&
        _dropSpot?.folderId == folder.id &&
        _dropSpot!.side == _DropSide.before;

    return Column(
      key: ValueKey<String>('folder-group-${folder.id}'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (dragged && folderSpot) _buildFolderPlaceholder(context, folder),
        Offstage(
          key: ValueKey<String>('folder-offstage-${folder.id}'),
          offstage: dragged,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _buildFolderTile(context, folder, folderIndex),
              _buildFileArea(context, folder),
            ],
          ),
        ),
      ],
    );
  }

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

  // ── 文件区 ──────────────────────────────────────────────────────────────

  Widget _buildFileArea(BuildContext context, DragExpansionFolder folder) {
    final bool expanded = _isExpanded(folder.id);
    final DragExpansionStyle style = widget.style;
    return AnimatedSize(
      key: ValueKey<String>('file-area-${folder.id}'),
      duration: style.duration,
      curve: style.curve,
      alignment: Alignment.topCenter,
      // 拖动中新占一格时区域会长高，别把正在长出来的那格裁掉。
      clipBehavior: Clip.none,
      child: expanded
          ? _buildFileStack(context, folder)
          : const SizedBox(width: double.infinity),
    );
  }

  /// 文件区是一层 Stack：每个格子自己定位、自己补间。
  ///
  /// 用 Stack + 显式坐标而不是 Column / Wrap，是因为拖动时槽位会被「插一块
  /// 占位、拔掉被拖项」反复改：布局式排布只能瞬移，而这里每个格子都能从
  /// 旧坐标滑到新坐标。网格占位也因此天然是一格宽。
  Widget _buildFileStack(BuildContext context, DragExpansionFolder folder) {
    final List<_FileSlot> slots = _slotsFor(folder);
    final double height = _contentHeight(folder);
    if (slots.isEmpty) {
      // 没有文件的文件夹展开后就是空的：不画占位框，往这里放只能丢到标题上。
      return SizedBox(height: height);
    }

    final Size size = _slotSize;
    final DragExpansionStyle style = widget.style;
    final String areaZone = 'file-area-${folder.id}';
    return SizedBox(
      key: ValueKey<String>('file-stack-${folder.id}'),
      height: height,
      // 整块文件区也是一个落点（兜底）：格子之间的缝、最后一行没排满的空白
      // 都归它管，否则指针一进空隙就没人接，占位和拖动项会一起消失。
      child: _DropZone(
        key: ValueKey<String>('file-area-zone-${folder.id}'),
        zoneId: areaZone,
        grab: _grab,
        acceptsFile: true,
        spotAt: (Offset local, Size s) => _fileSpotAt(folder, local, s),
        onHover: (data, spot) => _setSpot(spot),
        onLeave: () => _clearSpot(areaZone),
        onDrop: _dropAtSpot,
        // `Stack` 在空白处不命中（hitTest 返回 false），`DragTarget` 也就拿不到
        // 事件。垫一层透明的 `ColoredBox` 把整块区域变成可命中。
        child: ColoredBox(
          color: const Color(0x00000000),
          child: Stack(
            clipBehavior: Clip.none,
            children: <Widget>[
              for (int i = 0; i < slots.length; i++)
                _AnimatedSlot(
                  key: slots[i].isPlaceholder
                      ? const ValueKey<String>('file-placeholder')
                      : ValueKey<String>(
                          'file-slot-${folder.id}-${slots[i].file!.id}',
                        ),
                  position: _slotTopLeft(i),
                  width: size.width,
                  height: size.height,
                  duration: style.duration,
                  curve: style.curve,
                  child: RepaintBoundary(
                    child: slots[i].isPlaceholder
                        ? _buildFilePlaceholder(context, folder, slots[i].index)
                        : _buildFileTile(
                            context,
                            folder,
                            slots[i].index,
                            slots[i].file!,
                          ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 指针落在文件区的哪一格：把坐标还原成槽位，行末空白 / 格子下方的空格
  /// 都算「这一组的末尾」。
  _DropSpot _fileSpotAt(DragExpansionFolder folder, Offset local, Size size) {
    final DragExpansionStyle style = widget.style;
    final String zoneId = 'file-area-${folder.id}';
    final List<_FileSlot> slots = _slotsFor(folder);
    if (slots.isEmpty) {
      return _DropSpot(zoneId: zoneId, folderId: folder.id, index: 0);
    }

    if (style.viewMode == DragExpansionViewMode.list) {
      final double step = style.fileHeight + style.fileSpacing;
      final double within = local.dy.clamp(
        0.0,
        math.max(0.0, size.height - 0.01),
      );
      final int slot = (within / step).floor().clamp(0, slots.length - 1);
      // 落在两行之间那道间隔里算「在该行后面」。
      final bool after = within - slot * step >= style.fileHeight / 2;
      return _spotAtSlot(folder, slots, slot, after, zoneId);
    }

    final double stepX = _cellWidth + style.gridCrossAxisSpacing;
    final double stepY = _cellHeight + style.gridMainAxisSpacing;
    // 行号只按几何算、不按槽位数夹：占位还没插进去时槽位少一格，按槽位算会把
    // 最后一行整个夹掉，落点又跑回上一行。
    final int col = (local.dx / stepX).floor().clamp(0, _columns - 1);
    final int row = math.max(0, (local.dy / stepY).floor());
    // 指针在这一格的右半边（含行末那块空白）就插到它后面。
    final bool after = local.dx - col * stepX >= _cellWidth / 2;
    return _spotAtSlot(folder, slots, row * _columns + col, after, zoneId);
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
  ) {
    final DragExpansionStyle style = widget.style;
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final String zoneId = _dropSpot?.zoneId ?? 'folder-placeholder';
    final double height = _groupHeight(folder);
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

  Widget _buildTail(BuildContext context) {
    final DragExpansionStyle style = widget.style;
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    const String zoneId = 'folder-tail';
    final bool active = _dragging?.isFolder == true;
    return SizedBox(
      key: const ValueKey<String>('folder-tail'),
      width: double.infinity,
      height: active ? style.folderHeight : 0,
      child: active
          ? _DropZone(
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
                  color: (style.dropIndicatorColor ?? scheme.primary).withAlpha(
                    20,
                  ),
                  borderRadius: BorderRadius.circular(style.radius),
                ),
              ),
            )
          : const SizedBox.shrink(),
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

/// 槽位容器：位置变了就从旧位置补间到新位置。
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

  /// 目标左上角（相对文件区 Stack）。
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

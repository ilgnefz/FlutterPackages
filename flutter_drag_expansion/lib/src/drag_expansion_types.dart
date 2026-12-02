part of '../flutter_drag_expansion.dart';

// ── 公开类型 ──────────────────────────────────────────────────────────────

/// 展开后可以被拖动的文件节点。
///
/// 模型里只有身份 [id] 和可选的显示内容 [builder]：拖动、选中、落点都按 id
/// 走，怎么画交给 builder；不传 builder 时默认画一行 id 文本。
@immutable
class DragExpansionFile {
  const DragExpansionFile({required this.id, this.builder});

  /// 唯一标识，拖动结果靠它定位元素。
  final String id;

  /// 自定义这一格的内容；不传就用组件默认的「文件图标 + id」。
  ///
  /// 选中状态由组件通过 [selection] 传进来，调用方自己决定怎么表现。
  final DragExpansionFileBuilder? builder;

  DragExpansionFile copyWith({String? id, DragExpansionFileBuilder? builder}) {
    return DragExpansionFile(
      id: id ?? this.id,
      builder: builder ?? this.builder,
    );
  }
}

/// 文件夹节点：标题可以点开，展开后的 [files] 支持拖动排序。
///
/// 模型里只有身份 [id]、可选的标题内容 [builder] 和 [files]；展开 / 收起
/// 图标统一由组件的 `DragExpansionStyle.expandIcon` 画，调用方不用管状态。
@immutable
class DragExpansionFolder {
  const DragExpansionFolder({
    required this.id,
    this.builder,
    this.files = const <DragExpansionFile>[],
    this.initiallyExpanded = false,
  });

  /// 唯一标识。组件内部所有状态（展开、选中、拖动、落点、折叠动画）都按它
  /// 记录，`onChanged` 回传的顺序也靠它定位——这是文件夹唯一必需的身份字段。
  final String id;

  /// 自定义标题行**内容**（图标、名字、改名按钮等）；不传就用默认行。
  ///
  /// 展开图标不在这里：由组件按 `DragExpansionStyle.expandIcon` 画在行尾，
  /// 换图标 / 隐藏都改 style 即可。
  final DragExpansionFolderBuilder? builder;

  final List<DragExpansionFile> files;

  /// 第一次挂载时是否展开；之后由组件内部记录展开状态。
  final bool initiallyExpanded;

  DragExpansionFolder copyWith({
    String? id,
    DragExpansionFolderBuilder? builder,
    List<DragExpansionFile>? files,
    bool? initiallyExpanded,
  }) {
    return DragExpansionFolder(
      id: id ?? this.id,
      builder: builder ?? this.builder,
      files: files ?? this.files,
      initiallyExpanded: initiallyExpanded ?? this.initiallyExpanded,
    );
  }
}

/// 自定义文件行的内容。
///
/// 挂在 [DragExpansionFile.builder] 上：这一格不再画组件自带的「图标 + id」，
/// 改成调用方给的东西——可以复用项目里列表 / 网格条目的样式，只把分组与拖动
/// 交给组件。拖动、点选、落点占位仍由组件负责，尺寸由
/// [DragExpansionStyle.fileHeight] / [DragExpansionStyle.gridMainAxisExtent]
/// 约束好，内容铺满即可。
///
/// - [selection]：选中状态，怎么画随你（传了 builder 后组件不再画底色 / 描边）。
typedef DragExpansionFileBuilder = Widget Function(
  BuildContext context,
  DragExpansionFileSelection selection,
);

/// 自定义文件夹标题行的**内容**（不含展开图标）。
///
/// 挂在 [DragExpansionFolder.builder] 上：图标、名字、改名按钮都在这里自己拼，
/// 展开 / 收起箭头仍由组件按 `DragExpansionStyle.expandIcon` 画在行尾，所以
/// 不需要把 `expanded` 传给你。展开 / 收起、拖动、落点由组件负责。
typedef DragExpansionFolderBuilder = Widget Function(BuildContext context);

/// 文件行的选中状态，交给 [DragExpansionFileBuilder] 决定怎么表现。
@immutable
class DragExpansionFileSelection {
  const DragExpansionFileSelection({this.selected = false, this.index});

  /// 是否被选中（普通点击、Ctrl / Cmd 加选、Shift 连选都算）。
  final bool selected;

  /// 在**点选顺序**里的位置（0 起）；未选中、或者只选中了一个时是 null。
  ///
  /// 只选中一个时序号没有区分作用，和项目里 `SelectedItem` 的约定一致：
  /// 那时画底色、不画角标。
  final int? index;

  static const DragExpansionFileSelection none = DragExpansionFileSelection();
}

/// 展开区里文件的排布方式。
enum DragExpansionViewMode {
  /// 一行一个文件。
  list,

  /// 网格；列数按 [DragExpansionStyle.gridMaxCellWidth] 自适应。
  grid,
}

/// 外观参数。数值默认按 4 的倍数走，跟仓库其它组件保持一致。
@immutable
class DragExpansionStyle {
  const DragExpansionStyle({
    this.radius = 8,
    this.folderHeight = 52,
    this.folderPadding = const EdgeInsets.symmetric(horizontal: 12),
    this.fileHeight = 44,
    this.indent = 32,
    this.expandIcon = Icons.expand_more,
    this.expandIconSize = 18,
    this.expandIconColor,
    this.folderSpacing = 8,
    this.fileSpacing = 0,
    this.duration = const Duration(milliseconds: 250),
    this.curve = Curves.easeInOut,
    this.dragSlop = 4,
    this.feedbackElevation = 6,
    this.placeholderBuilder,
    this.folderTextStyle,
    this.fileTextStyle,
    this.folderColor,
    this.fileColor,
    this.dropIndicatorColor,
    this.viewMode = DragExpansionViewMode.list,
    this.gridMaxCellWidth = 112,
    this.gridAspectRatio = 1,
    this.gridMainAxisExtent,
    this.gridMainAxisSpacing = 8,
    this.gridCrossAxisSpacing = 8,
  });

  /// 文件夹标题和文件区域的圆角。
  final double radius;

  /// 文件夹标题行高。
  final double folderHeight;

  /// 默认文件夹标题行的左右内边距，默认 `EdgeInsets.symmetric(horizontal: 12)`。
  ///
  /// 标题从左内边距起，展开图标贴右内边距；上下方向的 padding 给了也无效
  /// （行高由 [folderHeight] 定）。传了 `DragExpansionFolder.builder` 时内容归
  /// 调用方，但箭头仍由组件画在这一侧，所以左右边距照样生效。
  final EdgeInsetsGeometry folderPadding;

  /// 每个文件行高，也是文件占位的高度。
  final double fileHeight;

  /// 文件内容（图标 / 文字）往右缩进的距离，让「子项」有层级感。
  ///
  /// 缩进只作用于内容，不改变格子的宽度：文件行的底色、选中框仍和文件夹条
  /// 同宽，左右边缘都对齐。网格模式忽略它（格子本来就窄）。
  final double indent;

  /// 文件夹标题行右侧的展开 / 收起图标，默认 [Icons.expand_more]。
  ///
  /// 收起时朝下，展开时把这颗图标**旋转 180°** 朝上，不另画一颗。想换样子就换
  /// 这里（`Icons.keyboard_arrow_down`、`Icons.chevron_right` 都行）；传 `null`
  /// 直接不画——整行照样能点开 / 收起，只是没有箭头。
  final IconData? expandIcon;

  /// 展开图标的尺寸，默认 `18`。
  final double expandIconSize;

  /// 展开图标的颜色；不传用主题的 `onSurfaceVariant`。
  final Color? expandIconColor;

  /// 文件夹组之间的间距（标题 + 展开区算一组）。
  ///
  /// 尾巴上那块「拖到这里」的落点也用它当高度。多选包只有一级、没有这层概念；
  /// 那里 `MultiSelectReorder.list(spacing:)` 管的是条目之间，对应到本包的
  /// [fileSpacing]。
  final double folderSpacing;

  /// 列表模式下文件行之间的间距，默认 `0`（行紧挨着）。
  ///
  /// 只影响列表模式的纵向间隔；网格用 [gridMainAxisSpacing] /
  /// [gridCrossAxisSpacing]，语义和 `MultiSelectReorder.grid` 的同名参数一致。
  final double fileSpacing;

  /// 让位 / 落位 / 展开 / 拾起动画的时长，默认 `250ms`。
  ///
  /// 与 `MultiSelectStyle.duration` 同值同义：官方 `ReorderableListView` 的
  /// 让位动画也是 250ms。调长会更柔和，快速跨格拖动时的滞后感也会更明显。
  final Duration duration;

  /// 上面那些动画的曲线，默认 [Curves.easeInOut]。
  ///
  /// 对齐 `MultiSelectStyle.curve`：连续换落点时每次打断都从当前视觉位置重新
  /// 起跑，easeOut 起步太猛会一顿一顿地蹿，easeInOut 接续起来更像一条动画。
  final Curve curve;

  /// 鼠标 / 触控板按下后移动超过多少像素才算拖动，默认 `4`。
  ///
  /// 与 `MultiSelectStyle.dragSlop` 一致（Windows 自己的拖拽阈值
  /// `SM_CXDRAG` 也是 4）：再小的话点一下手抖就会变成拖动，把点击吃掉。
  /// 手指和笔不受它影响——那边仍是长按 500ms 进入拖动。
  final double dragSlop;

  /// 拖动浮层抬起后的阴影高度，默认 `6`。
  ///
  /// 起手那一帧是 0（和条目本身一模一样），随 [duration] 抬到这个值；多选时
  /// 叠在下面的几张卡按比例减半。与 `MultiSelectStyle.feedbackElevation`
  /// 同义同值。
  final double feedbackElevation;

  /// 落点上那块空白占位的自定义内容；不传就是纯空白。
  ///
  /// 高度由组件算好（文件占位 = [fileHeight]，整组文件夹占位 = 标题 + 展开区），
  /// 这里只画里面的东西，比如一圈虚线框。和
  /// `MultiSelectStyle.placeholderBuilder` 一个意思：只管「长什么样」，
  /// 不参与布局。
  final WidgetBuilder? placeholderBuilder;

  final TextStyle? folderTextStyle;
  final TextStyle? fileTextStyle;

  /// 文件夹标题背景；不传用主题的 `surfaceContainerHighest`。
  final Color? folderColor;

  /// 展开区域背景；不传用主题的 `surfaceContainerHighest`。
  final Color? fileColor;

  /// 占位描边 / 提示的强调色；不传用主题主色。
  final Color? dropIndicatorColor;

  /// 文件区的排布：列表还是网格。
  final DragExpansionViewMode viewMode;

  /// 网格自适应列数时，单个格子希望的最大宽度。
  final double gridMaxCellWidth;

  /// 网格格子宽高比（宽 / 高）；[gridMainAxisExtent] 不传时用它算高度。
  final double gridAspectRatio;

  /// 直接指定网格格子高度；传了就忽略 [gridAspectRatio]。
  final double? gridMainAxisExtent;

  /// 网格行距 / 列距。
  final double gridMainAxisSpacing;
  final double gridCrossAxisSpacing;
}

part of '../flutter_drag_expansion.dart';

// ── 公开类型 ──────────────────────────────────────────────────────────────

/// 展开后可以被拖动的文件节点。
@immutable
class DragExpansionFile {
  const DragExpansionFile({
    required this.id,
    required this.title,
    this.leading,
  });

  /// 唯一标识，拖动结果靠它定位元素。
  final String id;

  /// 显示的名字。
  final String title;

  /// 自定义左侧图标；不传时用文件图标。
  final Widget? leading;

  DragExpansionFile copyWith({String? id, String? title, Widget? leading}) {
    return DragExpansionFile(
      id: id ?? this.id,
      title: title ?? this.title,
      leading: leading ?? this.leading,
    );
  }
}

/// 文件夹节点：标题可以点开，展开后的 [files] 支持拖动排序。
@immutable
class DragExpansionFolder {
  const DragExpansionFolder({
    required this.id,
    required this.title,
    this.files = const <DragExpansionFile>[],
    this.leading,
    this.initiallyExpanded = false,
  });

  final String id;
  final String title;
  final List<DragExpansionFile> files;
  final Widget? leading;

  /// 第一次挂载时是否展开；之后由组件内部记录展开状态。
  final bool initiallyExpanded;

  DragExpansionFolder copyWith({
    String? id,
    String? title,
    List<DragExpansionFile>? files,
    Widget? leading,
    bool? initiallyExpanded,
  }) {
    return DragExpansionFolder(
      id: id ?? this.id,
      title: title ?? this.title,
      files: files ?? this.files,
      leading: leading ?? this.leading,
      initiallyExpanded: initiallyExpanded ?? this.initiallyExpanded,
    );
  }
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
    this.fileHeight = 44,
    this.indent = 32,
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

  /// 每个文件行高，也是文件占位的高度。
  final double fileHeight;

  /// 文件内容（图标 / 文字）往右缩进的距离，让「子项」有层级感。
  ///
  /// 缩进只作用于内容，不改变格子的宽度：文件行的底色、选中框仍和文件夹条
  /// 同宽，左右边缘都对齐。网格模式忽略它（格子本来就窄）。
  final double indent;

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

# flutter_drag_expansion

两级拖动列表：顶层是 ExpansionTile 风格的文件夹，展开后是文件列表或网格。

拖动自己实现（不依赖重排库）：用 `Draggable` + `DragTarget` 和一套混合手势
识别器——鼠标 / 触控板按下即拖，手指和笔长按 500ms 进入拖动。拖起来的条目
整格从布局里拿掉，跟手浮层就地抬起盖住原位（不从指针处「凭空出现」），落点插
一块同高的空白占位，其余条目用位移补间滑过去；松手后浮层从松手位置飞到占位，
飞完才提交数据。整个列表按行拍平
交给 `ListView.builder`，只构建看得见的那几十行；展开 / 收起按行逐格露出，同样有
高度动画。

## 特性

- Ctrl / Cmd 多选文件后按住其中一个拖动，整组一起搬走；选中底色和序号角标
  由组件自己画。
- 文件可以跨文件夹移动，也能拖到折叠的文件夹标题上移入并自动展开。
- 拖文件夹标题时，标题连同它展开的文件作为**整组**一起重排，不会和自己的文件分家。
- 展开区支持列表 / 网格切换，两种排布下都能多选、跨文件夹拖动。
- 跨文件夹时只搬被拖的文件；目标文件夹里其它文件的相对顺序保持不变。
- 上千条文件也只建看得见的几十行（逐行虚拟化），长列表拖动 / 滚动不卡。

## 用法

```dart
import 'package:flutter_drag_expansion/flutter_drag_expansion.dart';

List<DragExpansionFolder> folders = <DragExpansionFolder>[
  DragExpansionFolder(
    id: '文档',
    initiallyExpanded: true,
    files: <DragExpansionFile>[
      DragExpansionFile(id: 'README.md'),
      DragExpansionFile(id: '需求说明.md'),
    ],
  ),
];

DragExpansionList(
  folders: folders,
  onChanged: (List<DragExpansionFolder> next) => setState(() => folders = next),
)
```

数据是受控的：`onChanged` 回一份新的完整列表，调用方 `setState` 再传回来。
只有展开状态和选中状态由组件自己记住；`initiallyExpanded` 只决定第一次挂载时展不展开。

### 滚动

组件自己就是 `ListView`，**不要再在外面套 `SingleChildScrollView`**（那样高度
无界，会退化成一次性构建的 `Column`）。要挂滚动条或者从外面控制滚动位置，把
controller 传进来：

```dart
final ScrollController controller = ScrollController();

Scrollbar(
  controller: controller,
  child: DragExpansionList(
    controller: controller,
    padding: const EdgeInsets.only(right: 12, bottom: 12),
    folders: folders,
    onChanged: (next) => setState(() => folders = next),
  ),
)
```

### 列表 / 网格切换

```dart
DragExpansionList(
  folders: folders,
  onChanged: (next) => setState(() => folders = next),
  style: const DragExpansionStyle(
    viewMode: DragExpansionViewMode.grid,
    gridMaxCellWidth: 112,
    gridMainAxisExtent: 72,
    gridMainAxisSpacing: 8,
    gridCrossAxisSpacing: 8,
  ),
)
```

网格列数按容器宽度和 `gridMaxCellWidth` 自适应；`gridMainAxisExtent` 传了就直接用
它当格子高度，否则按 `gridAspectRatio`（宽 / 高）换算。
列表按下 / 上半区插到目标**前面**，下半区插到**后面**；网格按左 / 右半区。

### 文件夹：id 是身份，内容自己拼

`DragExpansionFolder` 只有 `id` 必需。组件内部的展开、选中、拖动、落点、折叠动画
全按 id 记；不传 `builder` 时默认标题行画 id + 展开图标，传了就自己拼内容：

```dart
DragExpansionFolder(
  id: group.id,
  builder: (context) => Row(
    children: [
      Icon(groupIcons[group.id] ?? Icons.folder_outlined),
      Text(renamed[group.id] ?? group.label),
      IconButton(icon: const Icon(Icons.edit), onPressed: () => rename(group)),
    ],
  ),
  files: ...,
)
```

展开箭头**始终由组件画在行尾**（`style.expandIcon` 换图标，`null` 隐藏），不占
builder 的内容；`folderPadding` 管整行左右边距。所以 builder 不需要 `expanded`，
自定义内容也不用操心箭头方向。

### 自定义条目

想保留自己列表 / 网格条目的样子（勾选框、改名前后对比、缩略图），给每个文件节点
传 `builder`——内容和它的数据写在一起，不用再在列表级 builder 里按 id 查表：

```dart
DragExpansionFolder(
  id: group.id,
  files: [
    for (final episode in group.episodes)
      DragExpansionFile(
        id: episode.file.id,
        builder: (context, selection) {
          final row = isGrid ? GridItem(episode) : ListItem(episode);
          // selection.selected 是「选中了没有」，selection.index 是点选顺序
          // （只选中一个时是 null，正好对应「画底色不画角标」）。
          return selection.selected
              ? SelectedItem(index: selection.index, child: row)
              : row;
        },
      ),
  ],
)
```

传了之后组件不再画默认的图标 + id、底色、缩进和选中描边——那些交给内容自己；
**跟手浮层和落位飞行也用同一份内容**（浮层里自动关掉 Hero 和手势，避免缩略图
tag 冲突、拖动中误触按钮）。分组、展开动画、拖动、落点占位、Ctrl / Shift 点选仍然
由组件负责（`selection` 就是点选的结果），格子尺寸也由 `fileHeight` /
`gridMainAxisExtent` 约束好，内容铺满即可。

## 拖动规则

| 操作 | 结果 |
|---|---|
| 点标题 | 展开 / 收起（带高度动画） |
| 拖动文件夹标题 | 标题 + 它展开的文件整组重排 |
| 拖动文件（列表的上 / 下半区，网格的左 / 右半区） | 插到目标前面 / 后面 |
| 拖到最后一格右边那块空白（这一行没排满） | 落到这一组的末尾，占位就出现在那块空白里 |
| 拖过格子之间的缝 | 落点沿用最近的那一格，占位不闪、不消失 |
| 拖到组与组之间的间隔 | 算落到上一组的末尾 |
| 拖到列表末尾（最后一行下面的空白、内边距里） | 落到最后一组的末尾 |
| 文件拖到另一个文件夹的标题上 | 移入该文件夹末尾，并自动展开 |
| 拖到折叠的文件夹标题上 | 移入并自动展开 |
| Ctrl / Cmd 点选多个文件后拖动 | 按原顺序整组搬走 |
| Shift 点选（可再叠 Ctrl / Cmd） | 从锚点到当前文件连成一段选中 |

鼠标 / 触控板移动超过 `dragSlop`（默认 4px，和 `MultiSelectStyle.dragSlop`
一样）才起拖，所以点标题时手抖不会变成拖动；手指和笔长按 500ms 起拖，父级列表
还能正常滚动。

## 占位

拖动时被拖项整格从布局里拿掉（不是 `Offstage` 占着一格），落点由一块同高的
空白顶上：列表是一行高，网格是**一格**宽高（不会撑成一整行），文件夹是「标题 +
展开区」的整组高度（不含组与组之间的 `folderSpacing`，那个间隔在被拖组后面单独
占着，加进来会凭空高一块）。起拖那一帧占位就落在自己原来那一格，所以不会先塌
一块再弹开。

展开区的高度按**槽位**数算而不是文件数：把一个文件拖进来会多占一格，区域就跟着
长一格（网格会多出一行），组末尾那格不会被下一个文件夹标题盖住。空文件夹展开后
是空的，不留占位块——要往里放东西，丢到标题上就行。

每个文件行本身也是一层落点：网格的格子之间有间距、最后一行还常常排不满，只把
「格子」当落点的话，指针一进这些空隙就谁都没命中，占位和正在拖的那一项会一起凭空
消失、松手也没反应。行这一层按坐标把空隙里的指针映射回本行最近的槽位，行距、行末
空白都算落到这一行最后一个之后。

组与组之间的间隔、列表末尾的空白（内容比视口短时最后一行下面那一大片、内边距里）
也各有一层落点，分别算落到上一组 / 最后一组的末尾——不然指针一离开最后一行，
就又是「谁都不接」。

真拖到了没人接的地方（窗口外、别的面板）松手也不会卡住：被拖项整格从布局里拿掉时，
承载手势识别器的 State 跟着销毁，`onDragEnd` 不会来，所以松手由全局指针路由兜底
收尾，条目回到原位。拖动过程中把指针移出组件也一样——占位不会跟着 leave 一起收掉，
而是停在最后一次有效落点上（和官方 `ReorderableListView` 一样），松手才消失。

占位框长什么样可以自己换：

```dart
DragExpansionStyle(
  placeholderBuilder: (context) => DecoratedBox(
    decoration: BoxDecoration(
      border: Border.all(color: Theme.of(context).colorScheme.primary),
      borderRadius: BorderRadius.circular(8),
    ),
  ),
)
```

## 动画

四处动画共用一个 `duration`（默认 250ms）和一个 `curve`（默认 `easeInOut`），
取值和 `MultiSelectStyle` 的同名参数一致——官方 `ReorderableListView` 的让位
动画也是 250ms。

- **拾起**：浮层和条目同尺寸，左上角锚在条目左上角，起手那一帧正好盖住刚被
  隐藏的条目；随后在 `duration` 里阴影 0→`feedbackElevation`（默认 6dp）、放大
  2%，观感是「把它拎起来」而不是「瞬移到鼠标上」。多选时按被拖项叠 3 层，
  右下角有数量角标。
- **落位**：松手时 Flutter 会撤掉跟手浮层，组件在那一刻用 overlay 放一份副本，
  以跟手浮层的左上角（不是指针位置）为起点补间到占位块；这期间占位保留、
  `onChanged` 不发，飞完才提交——所以卡片是「飞过去」而不是「跳过去」。起飞那一
  帧会停掉让位动画，避免和飞行叠成两段；提交后也不再补一次滑动。拖到组件外松手
  没有落点，仍是取消，不播动画。
- **让位**：列表模式一行就是一个列表项，换了槽位就在整行上贴一层
  `Transform.translate`，首帧画在旧位置再滑到新位置；网格模式行内是一层
  `Stack` + `Positioned`，格子横向补间。动画中途又换落点时都从当前视觉位置续接，
  快速来回拖也不会跳。跨行的移动（网格里从一行挪到另一行）是瞬移——那是换了
  列表项，没有可续接的中间状态。
- **展开 / 收起**：按行逐格露出，第 i 行只露出「目标高度盖过前 i 行之后的那一段」，
  求和恰好等于 `总高 × 进度`，观感仍是从区域底部把高度长出来，但不必把整组当成
  一个 widget 建出来。

## 样式

`DragExpansionStyle` 管外观、几何和动画，分这几组：

| 组 | 参数 |
|---|---|
| 尺寸 | `folderHeight` / `fileHeight`（文件夹条 / 文件行高）、`radius`、`indent`（内容缩进）、`folderPadding`（默认标题行左右内边距，默认各 12） |
| 展开图标 | `expandIcon`（默认 `expand_more`，展开时旋转 180°；传 `null` 隐藏）、`expandIconSize`、`expandIconColor` |
| 两级间距 | `folderSpacing`（文件夹组之间，默认 8）、`fileSpacing`（列表里文件行之间，默认 0） |
| 网格 | `viewMode`、`gridMaxCellWidth`、`gridAspectRatio`、`gridMainAxisExtent`、`gridMainAxisSpacing`、`gridCrossAxisSpacing` |
| 动画 | `duration`、`curve`、`feedbackElevation` |
| 交互 | `dragSlop` |
| 配色 / 文本 | `folderColor`、`fileColor`、`dropIndicatorColor`、`folderTextStyle`、`fileTextStyle` |
| 占位 | `placeholderBuilder` |

文件行和文件夹条**同宽、左右边缘都对齐**，`indent` 只把图标和文字往右让（层级感），
不改变格子宽度；网格模式忽略它。选中底色只画在文件上，多选时每个选中项描一圈
强调色边框。传了 `DragExpansionFile.builder` 时这些都不画，交给内容自己。

文件夹标题默认只画「id + 展开图标」，`folderPadding` 管左右内边距（默认各 12）；
不想要箭头就把 `expandIcon` 设成 `null`。标题行要图标、改名按钮就传
`DragExpansionFolder.builder`——它只提供内容，箭头仍由组件画在行尾。

组之间的间隔和文件之间的间隔分开管，是因为它们本来就不同级：`folderSpacing`
是「文件夹和文件夹之间」，`fileSpacing` 是「同一个文件夹里文件之间」。网格的两
个间距仍然走 `gridMainAxisSpacing` / `gridCrossAxisSpacing`——网格的格子是二维
排布，「行距」「列距」比「文件之间」更准确。

## 和多选包对齐的地方

两者是同一套交互模型，能对上的参数含义、默认值都一样：

| 本包 | `flutter_multi_select_reorder` |
|---|---|
| `fileSpacing`（列表） | `MultiSelectReorder.list(spacing:)` |
| `gridMainAxisSpacing` / `gridCrossAxisSpacing` | `MultiSelectReorder.grid(mainAxisSpacing:, crossAxisSpacing:)` |
| `duration` / `curve` | `MultiSelectStyle.duration` / `curve` |
| `dragSlop` | `MultiSelectStyle.dragSlop` |
| `feedbackElevation` | `MultiSelectStyle.feedbackElevation` |
| `placeholderBuilder` | `MultiSelectStyle.placeholderBuilder` |

不同的两处是有原因的：

- **几何参数在 `DragExpansionStyle` 而不是构造参数**：本包是两级树，`viewMode`
  在运行时切换，几何和外观得跟着一起走；`flutter_treeview` 的 `TreeViewStyle`
  也是这么放的。多选包只有一级、形态由 `.list` / `.grid` 构造器决定，所以几何
  留在构造参数里。
- **回调是 `onChanged(整份数据)` 而不是 `onReorder(oldIndex, newIndex)`**：多选包
  「不持有业务数据」，只回传下标；本包的数据是带展开状态的树，回到下标语义反而
  要求调用方自己维护树结构，所以直接回一份新树。

## 注意

- **`id` 必须唯一**：选中和重排都靠 id 找回原来的条目。
- 文件节点点击会切换选中状态（Ctrl / Cmd 加选、Shift 连选、普通点击选中当前一项）。
  Shift 的范围只算**看得见**的文件（折叠文件夹里的不会被偷偷选中），锚点留在原地，
  所以连续 Shift 点选是从同一起点伸缩。
  如果要自己接点击，可以把内容包一层 `GestureDetector`；用
  `DragExpansionFile.builder` 时内容里的按钮（删除、勾选框）会先赢下手势，不会
  连累这一格的选中。
- 没有自动滚动：列表很长时先手动滚到目标区域再拖。
- 高度无界（外层套了 `SingleChildScrollView` / `Column` 没约束高度）时退化成
  `Column` + 全部构建，行为和旧版一致；想拿到虚拟化，就别套外层滚动容器。

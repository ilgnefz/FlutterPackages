/// 两级拖动列表：顶层是 ExpansionTile 风格的文件夹，展开后是文件列表 / 网格。
///
/// 拖动自己实现（不依赖重排库）：鼠标按下即可拖、手指和笔长按 500ms 进入拖动；
/// 拖起来的条目从列表里抽走，落点留一块同高的空白占位，效果与官方
/// `ReorderableListView` 一致。展开 / 收起有高度动画。
///
/// 列表本身就是 `ListView`（按行拍平、逐行虚拟化），**不要再套一层
/// `SingleChildScrollView`**——那样高度无界，会退化成一次性构建的 `Column`。
///
/// Ctrl / Cmd 点选多个文件后可以整组拖动；文件可以跨文件夹移动，文件夹标题
/// 会连着它展开的文件一起重排。
///
/// ```dart
/// DragExpansionList(
///   controller: scrollController,
///   padding: const EdgeInsets.only(right: 12, bottom: 12),
///   folders: folders,
///   onChanged: (next) => setState(() => folders = next),
///   style: const DragExpansionStyle(
///     viewMode: DragExpansionViewMode.grid,
///   ),
/// )
/// ```
///
/// 数据是受控的：`onChanged` 回一份新的完整列表，调用方 `setState` 再传回来；
/// 只有展开状态和选中状态由组件自己记住（`initiallyExpanded` 只决定第一次挂载）。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

part 'src/drag_expansion_types.dart';
part 'src/drag_expansion_drag.dart';
part 'src/drag_expansion_list.dart';

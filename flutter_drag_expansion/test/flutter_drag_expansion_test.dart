import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_drag_expansion/flutter_drag_expansion.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

List<DragExpansionFolder> _initialFolders() {
  return <DragExpansionFolder>[
    DragExpansionFolder(
      id: 'a',
      title: '文件夹 A',
      initiallyExpanded: true,
      files: <DragExpansionFile>[
        DragExpansionFile(id: 'a1', title: 'a1.txt'),
        DragExpansionFile(id: 'a2', title: 'a2.txt'),
        DragExpansionFile(id: 'a3', title: 'a3.txt'),
      ],
    ),
    DragExpansionFolder(
      id: 'b',
      title: '文件夹 B',
      files: <DragExpansionFile>[DragExpansionFile(id: 'b1', title: 'b1.txt')],
    ),
  ];
}

class _Harness extends StatefulWidget {
  const _Harness({this.style = const DragExpansionStyle(), this.seed});

  final DragExpansionStyle style;
  final List<DragExpansionFolder>? seed;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  late List<DragExpansionFolder> folders = widget.seed ?? _initialFolders();
  int changes = 0;

  List<String> fileIdsOf(String folderId) {
    return folders
        .firstWhere((DragExpansionFolder folder) => folder.id == folderId)
        .files
        .map((DragExpansionFile file) => file.id)
        .toList();
  }

  List<String> get folderIds =>
      folders.map((DragExpansionFolder folder) => folder.id).toList();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: SizedBox.expand(
            child: DragExpansionList(
              folders: folders,
              style: widget.style,
              onChanged: (List<DragExpansionFolder> value) {
                setState(() {
                  folders = value;
                  changes++;
                });
              },
            ),
          ),
        ),
      ),
    );
  }
}

Finder _folder(String id) => find.byKey(ValueKey<String>('folder-$id'));
Finder _file(String folderId, String fileId) =>
    find.byKey(ValueKey<String>('file-$folderId-$fileId'));
Finder _placeholder() => find.byKey(const ValueKey<String>('file-placeholder'));
Finder _feedback() => find.byKey(const ValueKey<String>('drag-feedback'));

/// 目标行的上半区（插到前面）或下半区（插到后面）。
Offset _halfOf(WidgetTester tester, Finder finder, {required bool below}) {
  final Rect rect = tester.getRect(finder);
  return Offset(rect.center.dx, below ? rect.bottom - 4 : rect.top + 4);
}

/// 引擎的起拖阈值是 4px：按下后马上移 8px 就进入拖动。
Future<TestGesture> _beginDrag(
  WidgetTester tester,
  Finder from, {
  PointerDeviceKind kind = PointerDeviceKind.mouse,
}) async {
  final TestGesture gesture = await tester.startGesture(
    tester.getCenter(from),
    kind: kind,
  );
  await gesture.moveBy(const Offset(0, 8));
  // 让位动画跑完再量目标：否则取到的是 Transform 中途的视觉坐标。
  await tester.pumpAndSettle();
  return gesture;
}

/// 起拖之后才量目标坐标：起拖会让目标行上移一格，提前量会落到下一行。
Future<void> _dragToFinder(
  WidgetTester tester,
  Finder from,
  Finder target, {
  Offset Function(Rect rect)? point,
}) async {
  final TestGesture gesture = await _beginDrag(tester, from);
  final Rect rect = tester.getRect(target);
  await gesture.moveTo(point?.call(rect) ?? rect.center);
  await tester.pump(const Duration(milliseconds: 30));
  await gesture.up();
  await tester.pumpAndSettle();
}

Future<void> _dragOnFile(
  WidgetTester tester,
  Finder from,
  Finder target, {
  bool below = false,
}) {
  return _dragToFinder(
    tester,
    from,
    target,
    point: (Rect rect) =>
        Offset(rect.center.dx, below ? rect.bottom - 4 : rect.top + 4),
  );
}

void main() {
  testWidgets('文件夹默认折叠，点标题展开 / 收起', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());

    expect(find.text('a1.txt'), findsOneWidget);
    expect(find.text('b1.txt'), findsNothing);

    await tester.tap(_folder('b'));
    await tester.pumpAndSettle();
    expect(find.text('b1.txt'), findsOneWidget);

    await tester.tap(_folder('b'));
    await tester.pumpAndSettle();
    expect(find.text('b1.txt'), findsNothing);
  });

  testWidgets('拖动文件排序', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());

    await _dragOnFile(tester, _file('a', 'a2'), _file('a', 'a1'));

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.changes, 1);
    expect(state.fileIdsOf('a'), <String>['a2', 'a1', 'a3']);
  });

  testWidgets('拖到文件行下半区：插到它后面', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());

    await _dragOnFile(tester, _file('a', 'a1'), _file('a', 'a3'), below: true);

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.fileIdsOf('a'), <String>['a2', 'a3', 'a1']);
  });

  testWidgets('文件可以拖进另一个文件夹', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());
    await tester.tap(_folder('b'));
    await tester.pumpAndSettle();

    await _dragToFinder(
      tester,
      _file('a', 'a1'),
      _file('b', 'b1'),
      point: (Rect rect) => Offset(rect.center.dx, rect.top + 4),
    );

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.fileIdsOf('a'), <String>['a2', 'a3']);
    expect(state.fileIdsOf('b'), <String>['a1', 'b1']);
  });

  testWidgets('拖到折叠的文件夹标题上：移入并自动展开', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());

    await _dragToFinder(tester, _file('a', 'a1'), _folder('b'));

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.fileIdsOf('a'), <String>['a2', 'a3']);
    expect(state.fileIdsOf('b'), <String>['b1', 'a1']);
    expect(find.text('a1.txt'), findsOneWidget);
    expect(find.text('b1.txt'), findsOneWidget);
  });

  testWidgets('拖文件夹标题会连它的文件一起走', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());

    await _dragOnFile(tester, _folder('b'), _folder('a'));

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.folderIds, <String>['b', 'a']);
    expect(state.fileIdsOf('a'), <String>['a1', 'a2', 'a3']);
    expect(state.fileIdsOf('b'), <String>['b1']);
  });

  testWidgets('多选按点选顺序成组：先点的那一项落在最前面', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());

    // 故意反着点：先选 a3，再 Ctrl 加选 a1。点选顺序 a3 → a1，列表顺序 a1 → a3。
    await tester.tap(_file('a', 'a3'));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(_file('a', 'a1'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    // 按住 a3 拖到 a2 下面：整组按点选顺序落成 a3、a1（曾经按列表顺序成 a1、a3）。
    await _dragOnFile(tester, _file('a', 'a3'), _file('a', 'a2'), below: true);

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.fileIdsOf('a'), <String>['a2', 'a3', 'a1']);
  });

  testWidgets('多选的文件会作为整组一起搬走', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());

    await tester.tap(_file('a', 'a2'));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(_file('a', 'a3'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    // 选中的是 a2、a3；按下 a2 拖动时两个一起走，落到 a1 前面。
    await _dragOnFile(tester, _file('a', 'a2'), _file('a', 'a1'));

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.fileIdsOf('a'), <String>['a2', 'a3', 'a1']);
  });

  testWidgets('拖动时留一块同高的空白占位，松手后消失', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());

    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a1'));
    await gesture.moveTo(_halfOf(tester, _file('a', 'a3'), below: true));
    await tester.pump(const Duration(milliseconds: 30));

    expect(_placeholder(), findsOneWidget);
    expect(tester.getSize(_placeholder()).height, 44);

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    // 落位动画播完才提交数据。
    expect(state.changes, 0);

    await gesture.up();
    await tester.pumpAndSettle();
    expect(_placeholder(), findsNothing);
    expect(state.changes, 1);
  });

  testWidgets('网格模式的占位只占一格，不会撑成一整行', (WidgetTester tester) async {
    await tester.pumpWidget(
      const _Harness(
        style: DragExpansionStyle(
          viewMode: DragExpansionViewMode.grid,
          gridMaxCellWidth: 400,
          gridMainAxisExtent: 80,
        ),
      ),
    );

    final Size cell = tester.getSize(_file('a', 'a2'));
    final Offset a2Before = tester.getTopLeft(_file('a', 'a2'));

    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(_file('a', 'a1')),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, 30));
    await tester.pumpAndSettle();
    await gesture.moveTo(
      Offset(
        tester.getRect(_file('a', 'a3')).right - 4,
        tester.getRect(_file('a', 'a3')).center.dy,
      ),
    );
    await tester.pumpAndSettle();

    final Size placeholder = tester.getSize(_placeholder());
    expect(placeholder.width, closeTo(cell.width, 0.5));
    expect(placeholder.height, closeTo(cell.height, 0.5));

    // 占位在 a3 后面：a2 不该被挤到下一行，而是横着挪一格。
    final Offset a2After = tester.getTopLeft(_file('a', 'a2'));
    expect(a2After.dy, a2Before.dy);
    expect((a2Before.dx - a2After.dx).abs(), closeTo(cell.width + 8, 0.5));

    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('起拖时浮层盖在条目原来那一格，而不是瞬移到指针处', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());

    final Rect before = tester.getRect(_file('a', 'a2'));
    final TestGesture gesture = await tester.startGesture(
      before.center,
      kind: PointerDeviceKind.mouse,
    );
    // 越过起拖阈值；这期间指针已经离开条目，浮层不该跟着左上角乱跑。
    await gesture.moveBy(const Offset(0, 40));
    await tester.pumpAndSettle();
    expect(_feedback(), findsOneWidget);

    // 指针回到按下点：浮层应该正好落回条目原来的位置。
    await gesture.moveTo(before.center);
    await tester.pumpAndSettle();
    final Rect feedback = tester.getRect(_feedback());
    expect(feedback.left, closeTo(before.left, 1));
    expect(feedback.top, closeTo(before.top, 1));

    await gesture.up();
    await tester.pumpAndSettle();
    expect(_feedback(), findsNothing);
  });

  testWidgets('落点变化时其它条目是滑过去的，不是瞬移', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());

    final double startY = tester.getTopLeft(_file('a', 'a2')).dy;
    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(_file('a', 'a1')),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, 30));
    await tester.pumpAndSettle();
    // 起拖时占位就落在 a1 原位，其它条目不动。
    expect(tester.getTopLeft(_file('a', 'a2')).dy, startY);

    final Rect a3 = tester.getRect(_file('a', 'a3'));
    await gesture.moveTo(Offset(a3.center.dx, a3.bottom - 4));
    await tester.pump(); // 这一帧刚换槽位，视觉上还在老位置
    final double justMoved = tester.getTopLeft(_file('a', 'a2')).dy;
    await tester.pump(const Duration(milliseconds: 60));
    final double midway = tester.getTopLeft(_file('a', 'a2')).dy;
    await tester.pumpAndSettle();
    final double ended = tester.getTopLeft(_file('a', 'a2')).dy;

    expect(justMoved, closeTo(startY, 0.5));
    expect(midway, greaterThan(ended));
    expect(midway, lessThan(justMoved));
    expect(ended, closeTo(startY - 44, 0.5));

    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('列表模式：文件行和文件夹条同宽，左右边缘都对齐', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());

    final Rect folder = tester.getRect(_folder('a'));
    final Rect file = tester.getRect(_file('a', 'a1'));
    expect(file.width, folder.width);
    expect(file.left, folder.left);
    expect(file.right, folder.right);

    // 层级感靠内容缩进：底色 / 选中框仍是满宽，只有图标和文字往右让。
    final Rect text = tester.getRect(find.text('a1.txt'));
    expect(text.left - file.left, greaterThanOrEqualTo(32));
  });

  testWidgets('网格模式：格子铺满整行，右边不留空档', (WidgetTester tester) async {
    await tester.pumpWidget(
      const _Harness(
        style: DragExpansionStyle(
          viewMode: DragExpansionViewMode.grid,
          gridMaxCellWidth: 200,
          gridMainAxisExtent: 80,
        ),
      ),
    );

    final double width = tester.getSize(find.byType(DragExpansionList)).width;
    final Rect cell = tester.getRect(_file('a', 'a1'));
    // 200 + 8 间距 → 每行 4 格（测试画布 800 减左右 16 的边距 = 768）。
    expect(cell.width * 4 + 8 * 3, moreOrLessEquals(width));
  });

  testWidgets('网格模式：最后一行没排满时，丢在右边空白也算落到组末尾', (WidgetTester tester) async {
    await tester.pumpWidget(
      const _Harness(
        style: DragExpansionStyle(
          viewMode: DragExpansionViewMode.grid,
          gridMaxCellWidth: 400,
          gridMainAxisExtent: 72,
        ),
      ),
    );

    // a 有 3 个文件、每行 2 格：a3 独占第二行左边，右边是一块空白。
    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a1'));
    final Rect a3 = tester.getRect(_file('a', 'a3'));
    await gesture.moveTo(Offset(a3.right + 100, a3.center.dy));
    await tester.pumpAndSettle();

    // 早先这块空白没有任何落点，拖的东西会凭空消失、松手也没反应。
    expect(_placeholder(), findsOneWidget);
    expect(tester.getRect(_placeholder()).top, a3.top);

    await gesture.up();
    await tester.pumpAndSettle();
    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.fileIdsOf('a'), <String>['a2', 'a3', 'a1']);
  });

  testWidgets('网格模式：两列之间的缝不会把落点弄丢', (WidgetTester tester) async {
    await tester.pumpWidget(
      const _Harness(
        style: DragExpansionStyle(
          viewMode: DragExpansionViewMode.grid,
          gridMaxCellWidth: 400,
          gridMainAxisExtent: 72,
        ),
      ),
    );

    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a1'));
    final Rect a2 = tester.getRect(_file('a', 'a2'));
    // 第一行两格之间那 8px 的间距：指针落在缝里也要有落点。
    await gesture.moveTo(Offset(a2.left - 4, a2.center.dy));
    await tester.pumpAndSettle();

    expect(_placeholder(), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('列表模式：行间隔可调，落点和高度都跟着走', (WidgetTester tester) async {
    await tester.pumpWidget(
      const _Harness(style: DragExpansionStyle(fileSpacing: 10)),
    );

    final Rect a1 = tester.getRect(_file('a', 'a1'));
    final Rect a2 = tester.getRect(_file('a', 'a2'));
    expect(a2.top - a1.bottom, 10);
    // 3 行 + 2 个间隔（末尾不留）：条目按这个几何摆，落点也按它算。
    final Rect a3 = tester.getRect(_file('a', 'a3'));
    expect(a3.bottom - a1.top, 3 * 44 + 2 * 10);

    // 指针停在两行之间的间隔里：算落到上一行后面，不是「谁都没命中」。
    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a1'));
    await gesture.moveTo(Offset(a2.center.dx, a2.bottom + 5));
    await tester.pumpAndSettle();
    expect(_placeholder(), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.fileIdsOf('a'), <String>['a2', 'a1', 'a3']);
  });

  testWidgets('文件夹之间的间隔可调，整组占位不把间隔算进去', (WidgetTester tester) async {
    await tester.pumpWidget(
      const _Harness(style: DragExpansionStyle(folderSpacing: 16)),
    );
    await tester.tap(_folder('b'));
    await tester.pumpAndSettle();

    final double areaBottom = tester.getRect(_file('a', 'a3')).bottom;
    expect(tester.getRect(_folder('b')).top - areaBottom, 16);

    // 拖 A：占位 = 标题 + 展开区；后面那个间隔仍在，不该再加一遍。
    final TestGesture gesture = await tester.startGesture(
      Offset(
        tester.getRect(_folder('a')).center.dx,
        tester.getRect(_folder('a')).top + 4,
      ),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, 8));
    await tester.pumpAndSettle();
    expect(
      tester
          .getSize(find.byKey(const ValueKey<String>('folder-placeholder')))
          .height,
      52 + 132,
    );

    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('网格模式：行列间距可调', (WidgetTester tester) async {
    await tester.pumpWidget(
      const _Harness(
        style: DragExpansionStyle(
          viewMode: DragExpansionViewMode.grid,
          gridMaxCellWidth: 400,
          gridMainAxisExtent: 80,
          gridMainAxisSpacing: 10,
          gridCrossAxisSpacing: 12,
        ),
      ),
    );

    final Rect a1 = tester.getRect(_file('a', 'a1'));
    final Rect a2 = tester.getRect(_file('a', 'a2'));
    final Rect a3 = tester.getRect(_file('a', 'a3'));
    // 两列：第 2 格在第一格右边，第 3 格换行。
    expect(a2.left - a1.right, 12);
    expect(a3.top - a1.top, 80 + 10);
    expect(a3.top - a1.bottom, 10);
  });

  testWidgets('网格模式：同一行的文件纵坐标相同', (WidgetTester tester) async {
    await tester.pumpWidget(
      const _Harness(
        style: DragExpansionStyle(
          viewMode: DragExpansionViewMode.grid,
          gridMaxCellWidth: 400,
          gridMainAxisExtent: 80,
        ),
      ),
    );

    final Offset first = tester.getTopLeft(_file('a', 'a1'));
    final Offset second = tester.getTopLeft(_file('a', 'a2'));
    final Offset third = tester.getTopLeft(_file('a', 'a3'));

    expect(second.dx, greaterThan(first.dx));
    expect(second.dy, first.dy);
    expect(third.dy, greaterThan(first.dy));
  });

  testWidgets('网格模式下仍可把文件拖进另一个文件夹', (WidgetTester tester) async {
    await tester.pumpWidget(
      const _Harness(
        style: DragExpansionStyle(
          viewMode: DragExpansionViewMode.grid,
          gridMaxCellWidth: 400,
          gridMainAxisExtent: 80,
        ),
      ),
    );
    await tester.tap(_folder('b'));
    await tester.pumpAndSettle();

    await _dragToFinder(
      tester,
      _file('a', 'a1'),
      _file('b', 'b1'),
      point: (Rect rect) => Offset(rect.left + 4, rect.center.dy),
    );

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.fileIdsOf('a'), <String>['a2', 'a3']);
    expect(state.fileIdsOf('b'), <String>['a1', 'b1']);
  });

  testWidgets('展开 / 收起有高度动画，不是瞬间出现', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());
    // 先把 A 收起来：B 会顶上去，用 B 的位置量展开区的高度。
    await tester.tap(_folder('a'));
    await tester.pumpAndSettle();
    final double collapsed = tester.getTopLeft(_folder('b')).dy;

    // 展开：动画中途 B 应该已经被推下去一点，但还没到最终位置。
    await tester.tap(_folder('a'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    final double mid = tester.getTopLeft(_folder('b')).dy;
    await tester.pumpAndSettle();
    final double full = tester.getTopLeft(_folder('b')).dy;
    expect(mid, greaterThan(collapsed));
    expect(mid, lessThan(full));
    expect(full - collapsed, 132); // 3 个文件 × 44
  });

  testWidgets('展开下方文件夹后再展开上方，文件仍跟着自己的父文件夹', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());
    await tester.tap(_folder('a')); // 收起 A
    await tester.pumpAndSettle();
    await tester.tap(_folder('b')); // 展开 B
    await tester.pumpAndSettle();

    final double bHeaderY = tester.getTopLeft(_folder('b')).dy;
    expect(tester.getTopLeft(_file('b', 'b1')).dy, greaterThan(bHeaderY));

    // 展开上方的 A：B 整体下移，但它的文件仍紧跟 B，不会跑到 A 下面。
    await tester.tap(_folder('a'));
    await tester.pumpAndSettle();
    final double bHeaderY2 = tester.getTopLeft(_folder('b')).dy;
    final double b1Y = tester.getTopLeft(_file('b', 'b1')).dy;
    expect(bHeaderY2, greaterThan(bHeaderY));
    expect(b1Y, greaterThan(bHeaderY2));
    expect(b1Y - bHeaderY2, lessThan(80)); // B 标题下面第一行的位置
  });

  testWidgets('跨文件夹拖动只移动被拖的文件，目标其它文件顺序不变', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());
    await tester.tap(_folder('b'));
    await tester.pumpAndSettle();

    await _dragToFinder(
      tester,
      _file('a', 'a1'),
      _file('b', 'b1'),
      point: (Rect rect) => Offset(rect.center.dx, rect.top + 4),
    );

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.fileIdsOf('b'), <String>['a1', 'b1']);
  });

  testWidgets('多选跨文件夹：选中的文件整组搬走且保持相对顺序', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());
    await tester.tap(_folder('b'));
    await tester.pumpAndSettle();

    await tester.tap(_file('a', 'a2'));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(_file('a', 'a3'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    await _dragToFinder(
      tester,
      _file('a', 'a2'),
      _file('b', 'b1'),
      point: (Rect rect) => Offset(rect.center.dx, rect.top + 4),
    );

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.fileIdsOf('a'), <String>['a1']);
    expect(state.fileIdsOf('b'), <String>['a2', 'a3', 'b1']);
  });

  testWidgets('拖到组末尾：占位留在组内，不会被下一个文件夹盖住', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());
    await tester.tap(_folder('b')); // 展开 B，让 A 下面有个邻居
    await tester.pumpAndSettle();

    final TestGesture gesture = await _beginDrag(tester, _file('b', 'b1'));
    await gesture.moveTo(_halfOf(tester, _file('a', 'a3'), below: true));
    await tester.pumpAndSettle();

    // 拖进来多占一格：占位要落在 a3 下面、B 标题上面，不能被 B 盖住。
    final Rect last = tester.getRect(_file('a', 'a3'));
    final Rect placeholder = tester.getRect(_placeholder());
    expect(placeholder.height, 44);
    expect(placeholder.top, closeTo(last.bottom, 0.5));
    expect(
      placeholder.bottom,
      lessThanOrEqualTo(tester.getRect(_folder('b')).top + 0.5),
    );

    await gesture.up();
    await tester.pumpAndSettle();
    expect(_placeholder(), findsNothing);

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.fileIdsOf('a'), <String>['a1', 'a2', 'a3', 'b1']);
    expect(state.fileIdsOf('b'), isEmpty);
  });

  testWidgets('空文件夹展开后不留空白占位', (WidgetTester tester) async {
    await tester.pumpWidget(
      const _Harness(
        seed: <DragExpansionFolder>[
          DragExpansionFolder(id: 'a', title: '文件夹 A', initiallyExpanded: true),
          DragExpansionFolder(id: 'empty', title: '空目录'),
        ],
      ),
    );

    await tester.tap(_folder('empty'));
    await tester.pumpAndSettle();

    // 展开后不该多出任何行：标题下面紧接着就是组间间隔。
    expect(
      tester.getRect(find.byKey(const ValueKey<String>('group-gap-empty'))).top,
      tester.getRect(_folder('empty')).bottom,
    );
    expect(find.text('拖到这里'), findsNothing);
    expect(_placeholder(), findsNothing);
  });

  testWidgets('Shift 点选：锚点到当前文件连成一片', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());

    await tester.tap(_file('a', 'a1'));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tap(_file('a', 'a3'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();

    // a1 → a3 一整段都被选中，按下其中任何一个都是整组走。
    await _dragToFinder(tester, _file('a', 'a2'), _folder('b'));

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.fileIdsOf('a'), isEmpty);
    expect(state.fileIdsOf('b'), <String>['b1', 'a1', 'a2', 'a3']);
  });

  testWidgets('Shift 从后往前点也是同一段，且不碰折叠文件夹里的文件', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());

    // 从 a3 开始，Shift 点 a1：范围还是 a1..a3，B（折叠）里的 b1 不该被卷进来。
    await tester.tap(_file('a', 'a3'));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tap(_file('a', 'a1'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();

    await _dragToFinder(tester, _file('a', 'a1'), _folder('b'));

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.fileIdsOf('b'), <String>['b1', 'a1', 'a2', 'a3']);
  });

  testWidgets('上千条文件只建看得见的那几十行', (WidgetTester tester) async {
    final List<DragExpansionFolder> seed = <DragExpansionFolder>[
      DragExpansionFolder(
        id: 'big',
        title: '大目录',
        initiallyExpanded: true,
        files: <DragExpansionFile>[
          for (int i = 0; i < 2000; i++)
            DragExpansionFile(id: 'f$i', title: 'f$i.txt'),
        ],
      ),
    ];
    await tester.pumpWidget(_Harness(seed: seed));

    int built = tester
        .widgetList(
          find.byWidgetPredicate(
            (Widget widget) =>
                widget.key is ValueKey<String> &&
                (widget.key! as ValueKey<String>).value.startsWith(
                  'file-row-big-',
                ),
          ),
        )
        .length;
    // 2000 条全建出来会明显超过这个数（视口约 570 高、一行 44）。
    expect(built, lessThan(60));
    expect(find.text('f1999.txt'), findsNothing);

    await tester.scrollUntilVisible(_file('big', 'f1999'), 2000);
    await tester.pumpAndSettle();
    expect(find.text('f1999.txt'), findsOneWidget);
    // 滚过去之后前面那些行早被回收了。
    expect(find.text('f0.txt'), findsNothing);
  });

  testWidgets('滚动之后拖动，落点仍然对得上', (WidgetTester tester) async {
    final List<DragExpansionFolder> seed = <DragExpansionFolder>[
      DragExpansionFolder(
        id: 'big',
        title: '大目录',
        initiallyExpanded: true,
        files: <DragExpansionFile>[
          for (int i = 0; i < 100; i++)
            DragExpansionFile(id: 'f$i', title: 'f$i.txt'),
        ],
      ),
    ];
    await tester.pumpWidget(_Harness(seed: seed));
    await tester.scrollUntilVisible(_file('big', 'f23'), 200);
    await tester.pumpAndSettle();

    // 把 f23 拖到 f25 上半区：滚动之后行坐标要按列表坐标算，不能按屏幕算。
    await _dragOnFile(tester, _file('big', 'f23'), _file('big', 'f25'));

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    final List<String> ids = state.fileIdsOf('big');
    expect(ids.indexOf('f23'), ids.indexOf('f25') - 1);
    expect(ids.length, 100);
  });

  testWidgets('外层高度无界时退化成 Column，内容照样全画出来', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: DragExpansionList(
              folders: _initialFolders(),
              onChanged: (List<DragExpansionFolder> _) {},
            ),
          ),
        ),
      ),
    );

    // ListView 拿不到高度约束时会报错，这里应该走 Column 兜底。
    expect(find.byType(ListView), findsNothing);
    expect(find.text('a1.txt'), findsOneWidget);
    expect(find.text('a3.txt'), findsOneWidget);
  });
}

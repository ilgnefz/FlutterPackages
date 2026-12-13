import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_drag_expansion/flutter_drag_expansion.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

List<DragExpansionFolder> _initialFolders() {
  return <DragExpansionFolder>[
    DragExpansionFolder(
      id: 'a',
      initiallyExpanded: true,
      files: <DragExpansionFile>[
        DragExpansionFile(id: 'a1'),
        DragExpansionFile(id: 'a2'),
        DragExpansionFile(id: 'a3'),
      ],
    ),
    DragExpansionFolder(
      id: 'b',
      files: <DragExpansionFile>[DragExpansionFile(id: 'b1')],
    ),
  ];
}

class _Harness extends StatefulWidget {
  const _Harness({
    this.style = const DragExpansionStyle(),
    this.seed,
    this.fileContent,
    this.folderContent,
    this.height,
  });

  final DragExpansionStyle style;
  final List<DragExpansionFolder>? seed;

  /// 测试专用：按 id 给每个节点套内容 builder，模拟真实调用方的 colocation。
  final Widget Function(
    BuildContext context,
    String fileId,
    DragExpansionFileSelection selection,
  )?
  fileContent;
  final Widget Function(BuildContext context, String folderId)? folderContent;

  /// 给列表一个固定高度，让外层的空白留在列表**之外**——拖出组件的用例要用。
  final double? height;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  late List<DragExpansionFolder> folders = widget.seed ?? _initialFolders();
  int changes = 0;

  void setFolders(List<DragExpansionFolder> next) {
    setState(() {
      folders = next;
    });
  }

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
    final Widget list = DragExpansionList(
      folders: <DragExpansionFolder>[
        for (final DragExpansionFolder folder in folders)
          folder.copyWith(
            builder: widget.folderContent == null
                ? null
                : (BuildContext context) =>
                      widget.folderContent!(context, folder.id),
            files: <DragExpansionFile>[
              for (final DragExpansionFile file in folder.files)
                file.copyWith(
                  builder: widget.fileContent == null
                      ? null
                      : (
                          BuildContext context,
                          DragExpansionFileSelection selection,
                        ) => widget.fileContent!(context, file.id, selection),
                ),
            ],
          ),
      ],
      style: widget.style,
      onChanged: (List<DragExpansionFolder> value) {
        setState(() {
          folders = value;
          changes++;
        });
      },
    );
    return MaterialApp(
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: widget.height == null
              ? SizedBox.expand(child: list)
              : Column(
                  children: <Widget>[
                    SizedBox(height: widget.height, child: list),
                    const Expanded(child: SizedBox.expand()),
                  ],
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

    expect(find.text('a1'), findsOneWidget);
    expect(find.text('b1'), findsNothing);

    await tester.tap(_folder('b'));
    await tester.pumpAndSettle();
    expect(find.text('b1'), findsOneWidget);

    await tester.tap(_folder('b'));
    await tester.pumpAndSettle();
    expect(find.text('b1'), findsNothing);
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
    expect(find.text('a1'), findsOneWidget);
    expect(find.text('b1'), findsOneWidget);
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

  testWidgets('松手后条目从松手位置滑进落点，不再等动画才提交', (WidgetTester tester) async {
    await tester.pumpWidget(
      const _Harness(
        style: DragExpansionStyle(duration: Duration(milliseconds: 250)),
      ),
    );

    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a1'));
    final Offset target = _halfOf(tester, _file('a', 'a3'), below: true);
    await gesture.moveTo(target);
    await tester.pump(const Duration(milliseconds: 30));
    // `details.offset` 是浮层左上角（指针 − 抓取锚点），落位起点拿它当基准。
    final Offset feedbackTop = tester.getRect(_feedback()).topLeft;
    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );

    await gesture.up();
    await tester.pump(); // 松手这一帧：占位还在，提交排在这一帧末尾
    await tester.pump(const Duration(milliseconds: 16)); // 落位动画第一帧

    expect(state.changes, 1, reason: '文件落位不等动画，松手就把新顺序交出去');
    expect(_placeholder(), findsNothing);
    final Rect start = tester.getRect(_file('a', 'a1'));
    expect(
      (start.topLeft - feedbackTop).distance,
      lessThan(20),
      reason: '第一帧应该还画在松手时浮层的位置，而不是直接出现在槽位里',
    );

    await tester.pump(const Duration(milliseconds: 100));
    final Rect mid = tester.getRect(_file('a', 'a1'));
    expect(
      (mid.topLeft - start.topLeft).distance,
      greaterThan(1),
      reason: '正在朝槽位滑',
    );

    await tester.pumpAndSettle();
    final Rect landed = tester.getRect(_file('a', 'a1'));
    expect(
      (landed.topLeft - start.topLeft).distance,
      greaterThan(1),
      reason: '最后落在槽位上',
    );
    expect(state.fileIdsOf('a'), <String>['a2', 'a3', 'a1']);
  });

  testWidgets('浮层和落位都复用节点 builder 的内容，不退化成 id 文本', (WidgetTester tester) async {
    await tester.pumpWidget(
      _Harness(
        fileContent: (
          BuildContext context,
          String fileId,
          DragExpansionFileSelection selection,
        ) => Center(child: Text('卡片-$fileId')),
      ),
    );

    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a2'));
    expect(
      find.descendant(of: _feedback(), matching: find.text('卡片-a2')),
      findsOneWidget,
      reason: '跟手浮层应该和列表里那一格长一样',
    );

    await gesture.moveTo(_halfOf(tester, _file('a', 'a3'), below: true));
    await tester.pump(const Duration(milliseconds: 30));
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(
      find.descendant(of: _file('a', 'a2'), matching: find.text('卡片-a2')),
      findsOneWidget,
      reason: '落位途中内容还是自己的，不会中途变回 id',
    );
    expect(find.text('a2'), findsNothing);
    await tester.pumpAndSettle();
  });

  testWidgets('松手后别的行不再补一次让位滑动', (WidgetTester tester) async {
    await tester.pumpWidget(
      const _Harness(
        style: DragExpansionStyle(duration: Duration(milliseconds: 250)),
      ),
    );

    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a1'));
    // 拖到 A 组末尾；此时 a2 正在从旧位置往新位置滑。
    await gesture.moveTo(_halfOf(tester, _file('a', 'a3'), below: true));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.up();

    await tester.pump();
    await tester.pumpAndSettle();
    final Rect settled = tester.getRect(_file('a', 'a2'));
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      tester.getRect(_file('a', 'a2')).topLeft,
      settled.topLeft,
      reason: '落位结束后别的行应该已经停住，不该再滑',
    );
  });

  testWidgets('落位交接不空帧：占位撤掉的那一帧条目已经在格子里', (WidgetTester tester) async {
    await tester.pumpWidget(
      const _Harness(
        style: DragExpansionStyle(duration: Duration(milliseconds: 250)),
      ),
    );

    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a1'));
    await gesture.moveTo(_halfOf(tester, _file('a', 'a3'), below: true));
    await tester.pump(const Duration(milliseconds: 30));
    await gesture.up();
    await tester.pump();

    // 占位换成真正条目的那一帧，条目必须已经画出来，否则会「消失一帧」。
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final bool placeholder = _placeholder().evaluate().isNotEmpty;
      final bool tile = _file('a', 'a1').evaluate().isNotEmpty;
      expect(placeholder || tile, isTrue, reason: '第 ${i + 1} 帧条目整帧消失了');
    }

    await tester.pumpAndSettle();
    expect(_placeholder(), findsNothing);
    expect(_file('a', 'a1'), findsOneWidget);
  });

  testWidgets('原地放回之后再拖，让位动画还在（落位标志不会卡住）', (WidgetTester tester) async {
    await tester.pumpWidget(
      const _Harness(
        style: DragExpansionStyle(duration: Duration(milliseconds: 250)),
      ),
    );
    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );

    // 原地放下：结构没变，父级虽然回调了，但拿到的列表和之前一样。
    final Rect home = tester.getRect(_file('a', 'a2'));
    final TestGesture first = await _beginDrag(tester, _file('a', 'a2'));
    await first.moveTo(home.center);
    await tester.pump(const Duration(milliseconds: 30));
    await first.up();
    await tester.pumpAndSettle();
    expect(state.fileIdsOf('a'), <String>['a1', 'a2', 'a3']);

    // 再拖一次：a3 应该滑着让位，而不是瞬间跳到目标位置。
    final TestGesture second = await _beginDrag(tester, _file('a', 'a2'));
    await second.moveTo(_halfOf(tester, _file('a', 'a3'), below: true));
    await tester.pump(const Duration(milliseconds: 16));
    final Rect early = tester.getRect(_file('a', 'a3'));
    await tester.pump(const Duration(milliseconds: 80));
    final Rect late = tester.getRect(_file('a', 'a3'));
    expect(
      late.topLeft,
      isNot(early.topLeft),
      reason: '落位标志要是卡在 true，让位就会变成瞬移',
    );
    await second.up();
    await tester.pumpAndSettle();
  });

  testWidgets('拖动文件夹时它自己收起，占位只剩标题条', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());
    // 先展开 b，拖动时应该自动收起。
    await tester.tap(_folder('b'));
    await tester.pumpAndSettle();
    expect(_file('b', 'b1'), findsOneWidget);

    final TestGesture gesture = await _beginDrag(tester, _folder('b'));
    await tester.pump(const Duration(milliseconds: 30));
    expect(_file('b', 'b1'), findsNothing, reason: '被拖的组应该收起');
    final Rect holder = tester.getRect(
      find.byKey(const ValueKey<String>('folder-placeholder')),
    );
    expect(holder.height, 52, reason: '占位只剩标题条的高度');

    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('拖动文件夹：落在别组的内容区也能定位，不会只剩末尾', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());
    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );

    // 指针压在 a 的标题条上半截 → 插到 a 前面。
    final TestGesture first = await _beginDrag(tester, _folder('b'));
    final Rect head = tester.getRect(_folder('a'));
    await first.moveTo(Offset(head.center.dx, head.top + 4));
    await tester.pump(const Duration(milliseconds: 30));
    await first.up();
    await tester.pumpAndSettle();
    expect(state.folderIds, <String>['b', 'a']);

    // 再压 a 标题条的下半截 → 落到 a 后面。拖分组时各组都收起成标题条，
    // 落点只看「指针在这个标题条的哪一半」，不再有「内容区」那一层。
    final TestGesture second = await _beginDrag(tester, _folder('b'));
    final Rect row2 = tester.getRect(_folder('a'));
    await second.moveTo(Offset(row2.center.dx, row2.bottom - 4));
    await tester.pump(const Duration(milliseconds: 30));
    await second.up();
    await tester.pumpAndSettle();
    expect(state.folderIds, <String>['a', 'b']);
  });

  testWidgets('拖动文件夹原地松手：保持原位，不会掉到末尾', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());
    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );

    final Rect home = tester.getRect(_folder('a'));
    final TestGesture gesture = await _beginDrag(tester, _folder('a'));
    await gesture.moveTo(home.center);
    await tester.pump(const Duration(milliseconds: 30));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(state.folderIds, <String>['a', 'b']);
  });

  testWidgets('拖出列表之后，占位停在最后一次落点，不会整块塌掉', (WidgetTester tester) async {
    // 列表只占上半屏，下半屏是**组件之外**的空白：指针过去之后一个落点都
    // 命中不到，旧实现在这里会把占位清成 null，被拖项又已经抽走，整组塌一格。
    await tester.pumpWidget(const _Harness(height: 200));

    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a2'));
    await gesture.moveTo(_halfOf(tester, _file('a', 'a3'), below: true));
    await tester.pump(const Duration(milliseconds: 30));
    expect(_placeholder(), findsOneWidget);
    final Rect inside = tester.getRect(_placeholder());

    // 拖到列表下方（还在窗口里，但已经不在列表上）。
    await gesture.moveTo(const Offset(400, 500));
    await tester.pump(const Duration(milliseconds: 30));

    expect(_placeholder(), findsOneWidget);
    expect(tester.getRect(_placeholder()), inside);

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    await gesture.up();
    await tester.pumpAndSettle();

    // 松手在列表外 = 取消：占位收掉，顺序不动，条目回到原位。
    expect(_placeholder(), findsNothing);
    expect(state.changes, 0);
    expect(state.fileIdsOf('a'), <String>['a1', 'a2', 'a3']);
    expect(_file('a', 'a2'), findsOneWidget);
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

  testWidgets('网格向前拖：占位画在最底下，不会盖住正在让位的邻居', (WidgetTester tester) async {
    // 同一行的格子按槽位下标从前往后排（后画的在上面）。向前拖时占位落在
    // 较高的下标上，被挤走的邻居还停在占位那一格没滑完——占位排在它后面，
    // 就会把那格缩略图整块遮成一块空白。
    await tester.pumpWidget(
      const _Harness(
        style: DragExpansionStyle(
          viewMode: DragExpansionViewMode.grid,
          gridMaxCellWidth: 400,
          gridMainAxisExtent: 80,
        ),
      ),
    );

    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a1'));
    final Rect a2 = tester.getRect(_file('a', 'a2'));
    await gesture.moveTo(Offset(a2.right - 4, a2.center.dy));
    // 只跑一帧：a2 正从占位那一格往左滑，这一帧它和占位是重叠的。
    await tester.pump(const Duration(milliseconds: 16));

    Stack? rowStack;
    tester.element(_placeholder()).visitAncestorElements((Element ancestor) {
      if (ancestor.widget case final Stack stack) {
        rowStack = stack;
        return false;
      }
      return true;
    });
    expect(rowStack, isNotNull, reason: '网格行应该是一个 Stack');
    expect(
      rowStack!.children.first.key,
      const ValueKey<String>('file-placeholder'),
      reason: '占位必须第一个画，让位的格子才会从它上面滑过去',
    );

    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('网格松手：落点被换行重建也不会把这次拖动吞掉', (WidgetTester tester) async {
    // 网格里插一格会把后面的格子挤到下一行，命中过的 `DragTarget` 的 State 跟着
    // 重建；松手时它 `!mounted`，`didDrop` 直接返回，拖动就静默失败——占位消失、
    // 顺序回到原样，看着像「松手没动画」。这里松手前故意不等让位动画跑完。
    await tester.pumpWidget(
      const _Harness(
        style: DragExpansionStyle(
          viewMode: DragExpansionViewMode.grid,
          gridMaxCellWidth: 400,
          gridMainAxisExtent: 80,
        ),
      ),
    );

    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a1'));
    final Rect target = tester.getRect(_file('a', 'a3'));
    await gesture.moveTo(Offset(target.right - 4, target.center.dy));
    // 只跑一帧：格子还在往新位置滑，命中的 DragTarget 刚被重建过。
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.up();
    await tester.pumpAndSettle();

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.fileIdsOf('a'), <String>[
      'a2',
      'a3',
      'a1',
    ], reason: '松手要按最后一次落点落位，不能因为落点被重建就丢掉');
  });

  testWidgets('网格换行：被挤到下一行的格子是滑过去的，不是瞬移', (WidgetTester tester) async {
    await tester.pumpWidget(
      _Harness(
        seed: <DragExpansionFolder>[
          DragExpansionFolder(
            id: 'a',
            initiallyExpanded: true,
            files: <DragExpansionFile>[
              for (int i = 1; i <= 7; i++) DragExpansionFile(id: 'a$i'),
            ],
          ),
        ],
        style: const DragExpansionStyle(
          duration: Duration(milliseconds: 250),
          viewMode: DragExpansionViewMode.grid,
          gridMaxCellWidth: 200,
          gridMainAxisExtent: 100,
        ),
      ),
    );

    // 四列：拖 a1 到组末尾时，a5 会被从第二行第一格挤到第一行末尾——换了一行的
    // `Stack`，element 只能重建，得靠「上一帧的绝对位置」当起点才不会瞬移。
    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a1'));
    final Offset before = tester.getTopLeft(_file('a', 'a5'));
    final Rect target = tester.getRect(_file('a', 'a7'));
    await gesture.moveTo(Offset(target.center.dx, target.bottom - 4));

    final Offset first = tester.getTopLeft(_file('a', 'a5'));
    expect(
      (first - before).distance,
      lessThan(20),
      reason: '换行到另一行的 Stack 里：第一帧该还画在旧位置，不能瞬间跳过去',
    );
    // 先建这一帧（新的 element 在这一帧才挂上、动画从 0 开始），再往前推 120ms。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final Offset mid = tester.getTopLeft(_file('a', 'a5'));
    expect((mid - before).distance, greaterThan(100), reason: '正在朝新位置滑过去');

    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('网格交换：松手时邻居正在让位，不能先倒回去再重滑一遍', (WidgetTester tester) async {
    await tester.pumpWidget(
      _Harness(
        seed: <DragExpansionFolder>[
          DragExpansionFolder(
            id: 'a',
            initiallyExpanded: true,
            files: <DragExpansionFile>[
              for (int i = 1; i <= 5; i++) DragExpansionFile(id: 'a$i'),
            ],
          ),
        ],
        style: const DragExpansionStyle(
          duration: Duration(milliseconds: 250),
          viewMode: DragExpansionViewMode.grid,
          gridMaxCellWidth: 200,
          gridMainAxisExtent: 100,
        ),
      ),
    );

    final double slot0 = tester.getTopLeft(_file('a', 'a1')).dx;
    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a1'));
    final Rect a3 = tester.getRect(_file('a', 'a3'));
    await gesture.moveTo(Offset(a3.left + 10, a3.center.dy));
    // 让 a2 往左让位了半路就松手：落位那一帧它还在半路上。
    for (int i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final double mid = tester.getTopLeft(_file('a', 'a2')).dx;
    final double target = slot0;

    await gesture.up();

    // 逐帧量：a2 只该继续往左，不能先被拽回右边（那一下看着就像卡片翻了个面）。
    double last = mid;
    for (int i = 0; i < 24; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final double now = tester.getTopLeft(_file('a', 'a2')).dx;
      expect(
        now,
        lessThanOrEqualTo(last + 0.5),
        reason: '第 $i 帧倒回去了：$last → $now',
      );
      last = now;
    }
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(_file('a', 'a2')).dx, closeTo(target, 1));
  });

  testWidgets('拖分组：占位跟着落点走，下面的分组当场让位', (WidgetTester tester) async {
    await tester.pumpWidget(
      const _Harness(
        style: DragExpansionStyle(duration: Duration(milliseconds: 250)),
      ),
    );

    final double aTop = tester.getTopLeft(_folder('a')).dy;
    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(_folder('a')),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, 8));
    await tester.pumpAndSettle();
    final Rect b = tester.getRect(_folder('b'));
    // 拖到 b 的下半区：占位要挪到 b 后面，b 当场升到第一个位置。
    // 旧的实现把占位钉在原位，指针扫过去什么都不动，看起来像「占位永远在最后」。
    await gesture.moveTo(Offset(b.center.dx, b.bottom - 4));
    await tester.pumpAndSettle();

    expect(
      tester.getTopLeft(_folder('b')).dy,
      closeTo(aTop, 1),
      reason: '占位挪到 b 后面之后，b 应该顶到原来 a 的位置',
    );

    final double landed = tester.getTopLeft(_folder('b')).dy;
    await gesture.up();
    // 分组松手后先有一段「副本飞到落点」的飞行，落位动画在飞行结束才开始。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    await tester.pump();
    expect(
      tester.getTopLeft(_folder('b')).dy,
      closeTo(landed, 1),
      reason: '落位那一帧不能把已经让好的位置再跳一下',
    );

    await tester.pumpAndSettle();
    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.folderIds, <String>['b', 'a']);
  });

  testWidgets('四个分组：占位停在第 3 个后面，不是永远吊在末尾', (WidgetTester tester) async {
    // 用户报的场景：4 个分组，拖第 1 个往下走，占位永远显示在第 5 个位置。
    // 占位必须按落点插到中间，末尾再多一条空档就是那个「第 5 个」。
    await tester.pumpWidget(
      _Harness(
        seed: <DragExpansionFolder>[
          for (final String id in <String>['a', 'b', 'c', 'd'])
            DragExpansionFolder(
              id: id,
              initiallyExpanded: true,
              files: <DragExpansionFile>[DragExpansionFile(id: '${id}1')],
            ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(_folder('a')),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, 8));
    await tester.pumpAndSettle();
    final Rect c = tester.getRect(_folder('c'));
    // 拖到 c 的下半区：占位该落在 c 之后、d 之前。
    await gesture.moveTo(Offset(c.center.dx, c.bottom - 4));
    await tester.pumpAndSettle();

    final double placeholder = tester
        .getTopLeft(
          find.byKey(const ValueKey<String>('folder-placeholder-row-a')),
        )
        .dy;
    expect(
      placeholder,
      greaterThan(tester.getTopLeft(_folder('c')).dy),
      reason: '占位应该在 c 下面',
    );
    expect(
      placeholder,
      lessThan(tester.getTopLeft(_folder('d')).dy),
      reason: '占位应该在 d 上面，而不是吊在最后一组之后',
    );

    await gesture.up();
    await tester.pumpAndSettle();
    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.folderIds, <String>['b', 'c', 'a', 'd']);
  });

  testWidgets('拖分组：占位插在落点那一组的前面，不是永远在末尾', (WidgetTester tester) async {
    await tester.pumpWidget(
      const _Harness(
        style: DragExpansionStyle(duration: Duration(milliseconds: 250)),
      ),
    );

    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(_folder('b')),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, 8));
    await tester.pumpAndSettle();
    final Rect a = tester.getRect(_folder('a'));
    // 拖到 a 的上半区：落在 a 之前，也就是原位（b 本来就在 a 后面）。
    await gesture.moveTo(Offset(a.center.dx, a.top + 4));
    await tester.pumpAndSettle();
    await gesture.up();
    await tester.pumpAndSettle();

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.folderIds, <String>['b', 'a'], reason: '拖到第一组前面就该排第一');
  });

  testWidgets('拖分组：指针在同一组里挪，落点不改判，占位不会来回跳', (WidgetTester tester) async {
    // 用户报的场景：拖分组时别的项来回摆、找不到最终位置。
    // 落点曾经按「指针在本行的上下半区」算，而行的位置正被让位动画拖着走：
    // 指针一动不动，动画每帧都在改行的局部坐标，落点于是翻来翻去，占位
    // 跟着在组前 / 组后之间反复横跳。现在按「最终布局 + 本组标题中线」判，
    // 同一组内移动必须给出同一个落点。
    await tester.pumpWidget(
      _Harness(
        seed: <DragExpansionFolder>[
          for (final String id in <String>['a', 'b', 'c', 'd'])
            DragExpansionFolder(
              id: id,
              initiallyExpanded: true,
              files: <DragExpansionFile>[DragExpansionFile(id: '${id}1')],
            ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(_folder('a')),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, 8));
    await tester.pumpAndSettle();

    // 停在 c 标题条的下半截：落到 c 之后。
    final Rect c = tester.getRect(_folder('c'));
    await gesture.moveTo(Offset(c.center.dx, c.bottom - 4));
    await tester.pumpAndSettle();
    final Finder holder = find.byKey(
      const ValueKey<String>('folder-placeholder-row-a'),
    );
    final double settled = tester.getTopLeft(holder).dy;

    // 指针在 c 标题条的下半截里往下挪几像素：还是「c 之后」，占位一格都不该动。
    await gesture.moveTo(Offset(c.center.dx, c.bottom - 8));
    final List<double> tops = <double>[];
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      tops.add(tester.getTopLeft(holder).dy);
    }
    expect(
      tops.every((double v) => (v - settled).abs() < 0.5),
      isTrue,
      reason: '落点没变，占位就不该动：$tops（settled=$settled）',
    );

    await gesture.up();
    await tester.pumpAndSettle();
    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.folderIds, <String>['b', 'c', 'a', 'd']);
  });

  testWidgets('落位那一帧就按新顺序画，不会先闪回旧顺序', (WidgetTester tester) async {
    await tester.pumpWidget(
      const _Harness(
        style: DragExpansionStyle(duration: Duration(milliseconds: 250)),
      ),
    );

    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a1'));
    await gesture.moveTo(_halfOf(tester, _file('a', 'a3'), below: true));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.up();
    // 只跑一帧：这一帧必须已经是新顺序 + 落位起点，不能还是「旧顺序」。
    await tester.pump();

    final double a1Top = tester.getTopLeft(_file('a', 'a1')).dy;
    final double a2Top = tester.getTopLeft(_file('a', 'a2')).dy;
    expect(a2Top, lessThan(a1Top), reason: 'a1 已经排到 a2 后面');
    expect(
      tester.getTopLeft(_file('a', 'a3')).dy,
      lessThan(a1Top),
      reason: 'a3 也在 a1 前面',
    );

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
    final Rect text = tester.getRect(find.text('a1'));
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

    // 拖 A：被拖的组收起，占位只剩标题条；后面那个间隔仍在，不该再加一遍。
    final TestGesture gesture = await tester.startGesture(
      Offset(
        tester.getRect(_folder('a')).center.dx,
        tester.getRect(_folder('a')).top + 4,
      ),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, 8));
    await tester.pumpAndSettle();
    final Rect holder = tester.getRect(
      find.byKey(const ValueKey<String>('folder-placeholder')),
    );
    expect(holder.height, 52);
    // 占位和下一组之间仍然只隔一个 folderSpacing（间隙行没被算两遍）。
    expect(tester.getRect(_folder('b')).top - holder.bottom, 16);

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
          DragExpansionFolder(id: 'a', initiallyExpanded: true),
          DragExpansionFolder(id: 'empty'),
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
    // 落位顺序 = 序号顺序 = 手势走过的顺序（锚点 a3 是 1 号），见 [_selectRange]。
    expect(state.fileIdsOf('b'), <String>['b1', 'a3', 'a2', 'a1']);
  });

  testWidgets('Shift 反向连选：序号从锚点那头数起', (WidgetTester tester) async {
    final Map<String, DragExpansionFileSelection> seen =
        <String, DragExpansionFileSelection>{};
    await tester.pumpWidget(
      _Harness(
        seed: <DragExpansionFolder>[
          DragExpansionFolder(
            id: 'a',
            initiallyExpanded: true,
            files: <DragExpansionFile>[
              for (int i = 1; i <= 6; i++) DragExpansionFile(id: 'a$i'),
            ],
          ),
        ],
        fileContent:
            (
              BuildContext context,
              String fileId,
              DragExpansionFileSelection selection,
            ) {
              seen[fileId] = selection;
              return Text('custom-$fileId');
            },
      ),
    );

    // 先点第 6 个，Shift 点第 4 个：6 是 1 号，5 是 2 号，4 是 3 号。
    await tester.tap(_file('a', 'a6'));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tap(_file('a', 'a4'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();

    expect(seen['a6']!.index, 0);
    expect(seen['a5']!.index, 1);
    expect(seen['a4']!.index, 2);
    expect(seen['a3']!.selected, isFalse);

    // 正着连选也是从锚点数起：3 → 5 是 3、4、5。
    await tester.tap(_file('a', 'a3'));
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tap(_file('a', 'a5'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(seen['a3']!.index, 0);
    expect(seen['a4']!.index, 1);
    expect(seen['a5']!.index, 2);
  });

  testWidgets('上千条文件只建看得见的那几十行', (WidgetTester tester) async {
    final List<DragExpansionFolder> seed = <DragExpansionFolder>[
      DragExpansionFolder(
        id: 'big',
        initiallyExpanded: true,
        files: <DragExpansionFile>[
          for (int i = 0; i < 2000; i++) DragExpansionFile(id: 'f$i'),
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
    expect(find.text('f1999'), findsNothing);

    await tester.scrollUntilVisible(_file('big', 'f1999'), 2000);
    await tester.pumpAndSettle();
    expect(find.text('f1999'), findsOneWidget);
    // 滚过去之后前面那些行早被回收了。
    expect(find.text('f0'), findsNothing);
  });

  testWidgets('滚动之后拖动，落点仍然对得上', (WidgetTester tester) async {
    final List<DragExpansionFolder> seed = <DragExpansionFolder>[
      DragExpansionFolder(
        id: 'big',
        initiallyExpanded: true,
        files: <DragExpansionFile>[
          for (int i = 0; i < 100; i++) DragExpansionFile(id: 'f$i'),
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

  testWidgets('拖到列表末尾的空白处：占位不消失，松手落到最后一组末尾', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());
    await tester.tap(_folder('b'));
    await tester.pumpAndSettle();

    // B 只有一条，展开后列表内容仍比视口短：下面一大片空白没有任何行。
    final Rect list = tester.getRect(find.byType(ListView));

    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a1'));
    await gesture.moveTo(Offset(list.center.dx, list.bottom - 16));
    await tester.pumpAndSettle();

    // 空白处也得有人接：占位不能凭空消失。
    expect(_placeholder(), findsOneWidget);
    expect(_file('a', 'a1'), findsNothing);
    expect(
      tester.getRect(_placeholder()).top,
      closeTo(tester.getRect(_file('b', 'b1')).bottom, 0.5),
    );

    await gesture.up();
    await tester.pumpAndSettle();
    expect(_placeholder(), findsNothing);

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.fileIdsOf('a'), <String>['a2', 'a3']);
    expect(state.fileIdsOf('b'), <String>['b1', 'a1']);
  });

  testWidgets('拖到组与组之间的间隔：算落到上一组末尾', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());
    await tester.tap(_folder('b'));
    await tester.pumpAndSettle();

    // gap-a 是 A 组后面那道间隔：拖过去不该让占位消失。
    final Rect gap = tester.getRect(
      find.byKey(const ValueKey<String>('group-gap-a')),
    );
    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a1'));
    await gesture.moveTo(gap.center);
    await tester.pumpAndSettle();
    expect(_placeholder(), findsOneWidget);

    await gesture.up();
    await tester.pumpAndSettle();

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.fileIdsOf('a'), <String>['a2', 'a3', 'a1']);
  });

  testWidgets('拖动中父组件重建（同内容新列表）：占位不丢，仍可跨组落下', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());
    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a1'));
    expect(_placeholder(), findsOneWidget);

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    // ConsumerWidget 每次 build 都会造一份新 List：引用变了，内容没变。
    state.setFolders(List<DragExpansionFolder>.of(state.folders));
    await tester.pumpAndSettle();

    expect(_placeholder(), findsOneWidget);

    await gesture.moveTo(tester.getCenter(_folder('b')));
    await tester.pumpAndSettle();
    expect(_feedback(), findsOneWidget, reason: '移动后浮层应该还在');
    // 悬到折叠的 B 组上会自动展开，文件占位应该出现在它的展开区里。
    expect(_placeholder(), findsOneWidget);
    expect(find.text('b1'), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(state.fileIdsOf('b'), contains('a1'));
  });

  testWidgets('文件夹只有 id 也是完整节点：builder 改名不打断拖动', (WidgetTester tester) async {
    // 模型里没有 title：id 是身份，标题内容由节点 builder 自己拼。
    final List<DragExpansionFolder> seed = <DragExpansionFolder>[
      DragExpansionFolder(
        id: 'a',
        initiallyExpanded: true,
        files: <DragExpansionFile>[
          DragExpansionFile(id: 'a1'),
          DragExpansionFile(id: 'a2'),
        ],
      ),
      DragExpansionFolder(id: 'b'),
    ];
    final List<String> seenIds = <String>[];
    await tester.pumpWidget(
      _Harness(
        seed: seed,
        folderContent: (BuildContext context, String folderId) {
          seenIds.add(folderId);
          return SizedBox(height: 52, child: Text('自定义:$folderId'));
        },
      ),
    );

    expect(seenIds, contains('a'));
    expect(seenIds, contains('b'));
    expect(find.text('自定义:a'), findsWidgets);

    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a1'));
    expect(_placeholder(), findsOneWidget);
    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    // builder 换一份（等价于运行时改显示名），结构没变就不该打断拖动。
    state.setFolders(<DragExpansionFolder>[
      seed[0].copyWith(builder: (BuildContext context) => const Text('运行时改名')),
      seed[1],
    ]);
    await tester.pumpAndSettle();
    expect(_placeholder(), findsOneWidget, reason: '改名不算结构变化，不该打断拖动');

    await gesture.up();
    await tester.pumpAndSettle();
    expect(_placeholder(), findsNothing);
  });

  testWidgets('拖到列表外松手：拖动状态收干净，条目不会消失', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());
    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a1'));

    // 移到视口外面：没有任何落点会接这次拖动。识别器随行销毁，`onDragEnd`
    // 不会来——不兜底的话被拖的条目就永久消失了。
    await gesture.moveTo(const Offset(-40, -40));
    await tester.pumpAndSettle();

    await gesture.up();
    await tester.pumpAndSettle();

    expect(_placeholder(), findsNothing);
    expect(_file('a', 'a1'), findsOneWidget);
    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.fileIdsOf('a'), <String>['a1', 'a2', 'a3']);
  });

  testWidgets('拖动进行中外部换数据：didUpdateWidget 收尾不报 build 期异常', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const _Harness());
    final TestGesture gesture = await _beginDrag(tester, _file('a', 'a1'));

    // 浮层已经起来（_lift 激活、_dragging 非空）。此时外部 provider 更新，把
    // 一份**结构真的变了**的列表塞回来，触发 didUpdateWidget → _endDrag。
    // 旧实现里 _endDrag 会同步把 `_lift.value` 归零，通知 ValueListenableBuilder
    // 在 build 阶段 markNeedsBuild，抛错。同内容或只改标题的新列表都不该打断
    // 拖动（id 才是身份，另两条测试覆盖）。
    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    final List<DragExpansionFolder> changed = _initialFolders();
    state.setFolders(<DragExpansionFolder>[
      changed[0].copyWith(
        files: <DragExpansionFile>[
          changed[0].files[2],
          changed[0].files[1],
          changed[0].files[0],
        ],
      ),
      changed[1],
    ]);
    await tester.pumpAndSettle();

    // 拖动状态收干净、条目没消失、全程没抛 build 期异常（浮层由 Draggable 的
    // Overlay 持有，得等手势真正结束才会撤，这里不断言它）。
    expect(_file('a', 'a1'), findsOneWidget);

    await gesture.up();
    await tester.pumpAndSettle();
    expect(_feedback(), findsNothing);
  });

  testWidgets('节点 builder 自定义文件行：内容替换默认行，高度仍由组件约束', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _Harness(
        fileContent: (
          BuildContext context,
          String fileId,
          DragExpansionFileSelection selection,
        ) => Center(child: Text('custom-$fileId')),
      ),
    );

    expect(find.text('custom-a1'), findsOneWidget);
    expect(find.text('a1'), findsNothing);
    expect(tester.getRect(_file('a', 'a1')).height, 44);
    expect(
      tester.getRect(_file('a', 'a1')).width,
      tester.getRect(_folder('a')).width,
    );
  });

  testWidgets('节点 builder 自定义文件行：拖动照常生效', (WidgetTester tester) async {
    await tester.pumpWidget(
      _Harness(
        fileContent: (
          BuildContext context,
          String fileId,
          DragExpansionFileSelection selection,
        ) => Center(child: Text('custom-$fileId')),
      ),
    );

    await _dragOnFile(tester, _file('a', 'a2'), _file('a', 'a1'));

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.fileIdsOf('a'), <String>['a2', 'a1', 'a3']);
  });

  testWidgets('节点 builder 自定义文件行：选中状态按点选顺序给出', (WidgetTester tester) async {
    final Map<String, DragExpansionFileSelection> seen =
        <String, DragExpansionFileSelection>{};
    await tester.pumpWidget(
      _Harness(
        fileContent:
            (
              BuildContext context,
              String fileId,
              DragExpansionFileSelection selection,
            ) {
              seen[fileId] = selection;
              return Text('custom-$fileId');
            },
      ),
    );

    // 只选中一个：给「选中了」但不给序号，调用方画底色、不画角标。
    await tester.tap(_file('a', 'a2'));
    await tester.pumpAndSettle();
    expect(seen['a2']!.selected, isTrue);
    expect(seen['a2']!.index, isNull);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(_file('a', 'a3'));
    await tester.tap(_file('a', 'a1'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    // 点选顺序 a2 → a3 → a1。
    expect(seen['a2']!.index, 0);
    expect(seen['a3']!.index, 1);
    expect(seen['a1']!.index, 2);
  });

  testWidgets('再点一次已选中的文件就取消选中', (WidgetTester tester) async {
    await tester.pumpWidget(
      _Harness(
        fileContent:
            (
              BuildContext context,
              String fileId,
              DragExpansionFileSelection selection,
            ) => Text('custom-$fileId-${selection.selected ? 'on' : 'off'}'),
      ),
    );

    await tester.tap(_file('a', 'a2'));
    await tester.pumpAndSettle();
    expect(find.text('custom-a2-on'), findsOneWidget);

    // 它本来就是唯一选中项，再点一次就是「点掉」——选中状态得能点回来。
    await tester.tap(_file('a', 'a2'));
    await tester.pumpAndSettle();
    expect(find.text('custom-a2-off'), findsOneWidget);

    // 多选时单击其中一项仍然是「收敛到这一项」，不是取消选中。
    await tester.tap(_file('a', 'a1'));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(_file('a', 'a3'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    await tester.tap(_file('a', 'a1'));
    await tester.pumpAndSettle();
    expect(find.text('custom-a1-on'), findsOneWidget);
    expect(find.text('custom-a3-off'), findsOneWidget);
  });

  testWidgets('跨文件夹拖完之后，被拖的文件仍然是选中的', (WidgetTester tester) async {
    await tester.pumpWidget(
      _Harness(
        fileContent: (
          BuildContext context,
          String fileId,
          DragExpansionFileSelection selection,
        ) => Text('custom-$fileId-${selection.selected ? 'on' : 'off'}'),
      ),
    );

    await tester.tap(_file('a', 'a1'));
    await tester.pumpAndSettle();
    expect(find.text('custom-a1-on'), findsOneWidget);

    // 拖进 b：选中只记文件 id，换组之后还得跟着这个文件走，
    // 不能因为 `folderId:fileId` 换了分组就整片清掉。
    await _dragToFinder(tester, _file('a', 'a1'), _folder('b'));
    expect(find.text('custom-a1-on'), findsOneWidget);
    expect(
      tester.state<_HarnessState>(find.byType(_Harness)).fileIdsOf('b'),
      contains('a1'),
    );
  });

  testWidgets('分组 id 重新算过（同一批文件换了文件夹 id）也保住选中', (WidgetTester tester) async {
    await tester.pumpWidget(
      _Harness(
        fileContent: (
          BuildContext context,
          String fileId,
          DragExpansionFileSelection selection,
        ) => Text('custom-$fileId-${selection.selected ? 'on' : 'off'}'),
      ),
    );

    await tester.tap(_file('a', 'a1'));
    await tester.pumpAndSettle();
    expect(find.text('custom-a1-on'), findsOneWidget);

    // 调用方重新解析后分组 id 变了（影视视图按文件名算出来的 id 就会这样）
    // ——文件还在，只是换了个文件夹 id，选中不该丢。
    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    state.setFolders(<DragExpansionFolder>[
      DragExpansionFolder(
        id: 'a2',
        initiallyExpanded: true,
        files: const <DragExpansionFile>[
          DragExpansionFile(id: 'a1'),
          DragExpansionFile(id: 'a2'),
          DragExpansionFile(id: 'a3'),
        ],
      ),
      DragExpansionFolder(
        id: 'b',
        files: const <DragExpansionFile>[DragExpansionFile(id: 'b1')],
      ),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('custom-a1-on'), findsOneWidget);
  });

  testWidgets('文件真的没了才会丢掉选中', (WidgetTester tester) async {
    await tester.pumpWidget(
      _Harness(
        fileContent: (
          BuildContext context,
          String fileId,
          DragExpansionFileSelection selection,
        ) => Text('custom-$fileId-${selection.selected ? 'on' : 'off'}'),
      ),
    );

    // 选两个，然后让 a1 从数据里消失：只剩 a2 还是选中的。
    await tester.tap(_file('a', 'a1'));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(_file('a', 'a2'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('custom-a1-on'), findsOneWidget);
    expect(find.text('custom-a2-on'), findsOneWidget);

    tester.state<_HarnessState>(find.byType(_Harness)).setFolders(
      <DragExpansionFolder>[
        DragExpansionFolder(
          id: 'a',
          initiallyExpanded: true,
          files: const <DragExpansionFile>[
            DragExpansionFile(id: 'a2'),
            DragExpansionFile(id: 'a3'),
          ],
        ),
      ],
    );
    await tester.pumpAndSettle();

    expect(find.text('custom-a1-on'), findsNothing);
    expect(find.text('custom-a2-on'), findsOneWidget);
  });

  testWidgets('节点 builder 自定义标题内容：展开箭头仍由组件画，拖动照常', (WidgetTester tester) async {
    await tester.pumpWidget(
      _Harness(
        folderContent: (BuildContext context, String folderId) =>
            SizedBox(height: 52, child: Text('head-$folderId')),
      ),
    );

    // 默认 id 标题不再画，换成自定义内容；箭头仍挂在行尾。
    expect(find.text('head-a'), findsOneWidget);
    expect(find.text('a'), findsNothing);
    expect(find.byIcon(Icons.expand_more), findsWidgets);

    // 拖标题整组重排照常生效。
    await _dragOnFile(tester, _folder('b'), _folder('a'));
    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.folderIds, <String>['b', 'a']);
  });

  testWidgets('默认标题行只有标题和箭头：不画文件数，展开时箭头转半圈', (WidgetTester tester) async {
    await tester.pumpWidget(const _Harness());

    // A 有 3 个文件，标题行上不再显示数量。
    expect(find.text('3'), findsNothing);
    // 两个文件夹各一颗箭头（默认 expand_more）。
    expect(find.byIcon(Icons.expand_more), findsNWidgets(2));
    // A 一开始就是展开的：同一颗箭头转了 0.5 圈，而不是换成 expand_less。
    final AnimatedRotation arrow = tester.widget<AnimatedRotation>(
      find.descendant(
        of: _folder('a'),
        matching: find.byType(AnimatedRotation),
      ),
    );
    expect(arrow.turns, 0.5);
  });

  testWidgets('folderPadding 同时调标题行的左右边距', (WidgetTester tester) async {
    await tester.pumpWidget(
      const _Harness(
        style: DragExpansionStyle(
          folderPadding: EdgeInsets.symmetric(horizontal: 24),
        ),
      ),
    );

    final Rect row = tester.getRect(_folder('a'));
    final Rect title = tester.getRect(
      find.descendant(of: _folder('a'), matching: find.text('a')),
    );
    final Rect arrow = tester.getRect(
      find.descendant(
        of: _folder('a'),
        matching: find.byIcon(Icons.expand_more),
      ),
    );
    expect(title.left, closeTo(row.left + 24, 1));
    expect(row.right - arrow.right, closeTo(24, 1));
  });

  testWidgets('expandIcon 可换图标，设 null 直接隐藏（整行仍可点开）', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const _Harness(
        style: DragExpansionStyle(expandIcon: Icons.chevron_right),
      ),
    );
    expect(find.byIcon(Icons.chevron_right), findsNWidgets(2));
    expect(find.byIcon(Icons.expand_more), findsNothing);

    await tester.pumpWidget(
      const _Harness(style: DragExpansionStyle(expandIcon: null)),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.chevron_right), findsNothing);
    expect(find.byIcon(Icons.expand_more), findsNothing);
    // 没有箭头也照样点标题展开。
    await tester.tap(_folder('b'));
    await tester.pumpAndSettle();
    expect(find.text('b1'), findsOneWidget);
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
    expect(find.text('a1'), findsOneWidget);
    expect(find.text('a3'), findsOneWidget);
  });

  testWidgets('从后往前拖分组：占位单调上移，不会在两格之间来回跳', (WidgetTester tester) async {
    // 用户报的场景：把分组从最后拖到最前，其它项闪来闪出。
    // 根因是落点按「行 / 格子的视觉位置」判，让位动画期间行还在滑，指针不动
    // 落点也在翻——占位就在两格里来回弹。现在按内容坐标查参考布局，单帧内
    // 指针走多远占位就单调走多远。
    await tester.pumpWidget(
      _Harness(
        seed: <DragExpansionFolder>[
          for (final String id in <String>['a', 'b', 'c', 'd'])
            DragExpansionFolder(
              id: id,
              initiallyExpanded: true,
              files: <DragExpansionFile>[DragExpansionFile(id: '${id}1')],
            ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final Offset start = tester.getCenter(_folder('d'));
    final TestGesture gesture = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, -8));
    await tester.pumpAndSettle();

    final Finder holder = find.byKey(
      const ValueKey<String>('folder-placeholder-row-d'),
    );
    final double dx = tester.getCenter(_folder('a')).dx;
    // 停在第一组上方一点，但**别越出列表**：松在组件外会被当成取消。
    final double floor = tester.getTopLeft(_folder('a')).dy + 12;
    // 一格一格往上挪，每帧记一次占位的顶。允许有动画没跑完的中间值，但
    // **不许回退**：从后往前拖动时占位只会越走越靠上。
    final List<double> tops = <double>[];
    double y = start.dy;
    while (y - 5 >= floor) {
      y -= 5;
      await gesture.moveTo(Offset(dx, y));
      await tester.pump(const Duration(milliseconds: 16));
      tops.add(tester.getTopLeft(holder).dy);
    }
    await gesture.up();
    await tester.pumpAndSettle();

    for (int i = 1; i < tops.length; i++) {
      // 10px 容差给补间：占位从 A 滑到 B 的中途会比当前格低一些，但不会
      // 反向跑到下面那一格去（那正是「闪」）。
      expect(
        tops[i],
        lessThanOrEqualTo(tops[i - 1] + 10),
        reason: '第 $i 帧占位从 ${tops[i - 1]} 跳到了 ${tops[i]}，说明落点又翻回去了',
      );
    }
    expect(tops.last, lessThan(tester.getTopLeft(_folder('a')).dy + 40));

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.folderIds, <String>['d', 'a', 'b', 'c']);
  });

  testWidgets('从前往后拖分组：一格一格挪，不会一次跳过中间那一组', (WidgetTester tester) async {
    // 用户报的场景：把第 1 组往下拖一点，第 2、3 组一起移上去，占位直接到了
    // 第 3 个位置。根因有两层：
    //
    // - 指针压在占位身上时没被当成「当前落点」——占位占的那段高度按参考坐标
    //   算正好顶在下一组开头，指针还压在占位上，落点已经翻到下一组后面了。
    // - 别的组还摊着几十行文件，「放到这一组后面」意味着占位要跳过整组的高
    //   度：指针只挪了十几像素，占位却从第 1 个位置蹦到第 3 个位置附近。
    // 现在拖分组时所有组都收起成标题条，指针走一格占位就挪一格。
    await tester.pumpWidget(
      _Harness(
        // 和 once_power 的影视视图一致：标题 32 高、组间不留缝。
        style: const DragExpansionStyle(folderHeight: 32, folderSpacing: 0),
        seed: <DragExpansionFolder>[
          for (final String id in <String>['a', 'b', 'c', 'd'])
            DragExpansionFolder(
              id: id,
              initiallyExpanded: true,
              files: <DragExpansionFile>[
                for (int k = 0; k < 3; k++) DragExpansionFile(id: '$id$k'),
              ],
            ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final Offset start = tester.getCenter(_folder('a'));
    final TestGesture gesture = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    // 引擎的起拖阈值 4px；走 8px 刚好把拖动拉起来，指针还在原槽位里。
    await gesture.moveBy(const Offset(0, 8));
    await tester.pumpAndSettle();

    final Finder holder = find.byKey(
      const ValueKey<String>('folder-placeholder-row-a'),
    );
    // 占位现在排在第几：数一下有几个组在它上面。
    int slot() {
      final double top = tester.getTopLeft(holder).dy;
      int n = 0;
      for (final String id in <String>['b', 'c', 'd']) {
        if (tester.getTopLeft(_folder(id)).dy < top - 1) n++;
      }
      return n;
    }

    expect(slot(), 0);
    int prev = slot();
    final List<int> seen = <int>[prev];
    double pointer = start.dy + 8;
    // 一格一格往下扫（5px 一步，比一组标题矮得多）。
    for (int i = 0; i < 16; i++) {
      final Rect before = tester.getRect(holder);
      final double wasAt = pointer;
      await gesture.moveBy(const Offset(0, 5));
      pointer += 5;
      await tester.pumpAndSettle();
      final Rect after = tester.getRect(holder);
      final int now = slot();
      // 指针一直压在占位上（挪之前、挪之后都在）→ 占位不许自己挪。
      // 这就是这次「一次跳两格」的病根：占位还在指针底下，落点已经翻到下一组。
      if (wasAt > before.top && wasAt < before.bottom) {
        expect(
          now,
          prev,
          reason:
              '指针还压在占位上（y=$pointer），落点却从第 ${prev + 1} 个'
              '跳到第 ${now + 1} 个（占位 ${before.top}~${before.bottom}）',
        );
      }
      expect(after.top, lessThanOrEqualTo(pointer + 40));
      expect(
        (now - prev).abs(),
        lessThanOrEqualTo(1),
        reason: '一帧之内让了 ${(now - prev).abs()} 位',
      );
      prev = now;
      seen.add(now);
    }
    await gesture.up();
    await tester.pumpAndSettle();

    // 往下走 80px ≈ 两组半，按顺序经过 1、2，不会跳着走。
    expect(seen, containsAllInOrder(<int>[0, 1, 2]));

    final _HarnessState state = tester.state<_HarnessState>(
      find.byType(_Harness),
    );
    expect(state.folderIds, <String>['b', 'c', 'a', 'd']);
  });
}

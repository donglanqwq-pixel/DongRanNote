import 'dart:ui';

import '../core/models.dart';

const builtinSnowNightTemplateId = 'builtin-template-snow-night';
const builtinSnowNightAsset = 'assets/templates/snow-night.jpg';

/// In-memory examples. The editor's normal template insertion owns cloning and
/// persistence; browsing this collection never writes to the user's catalog.
List<Notebook> createBuiltinTemplateExamples() => [
  _template('cornell', '康奈尔笔记', (b) {
    b.heading();
    b.label('线索', 18, 62);
    b.label('笔记', 173, 62);
    b.vertical(161, 52, 677);
    b.rules(112, 20, left: 173);
    b.rule(677);
    b.label('总结', 18, 687);
    b.rules(737, 4);
  }),
  _template('weekly', '周计划', (b) {
    b.heading();
    b.vertical(297.5, 52, 824);
    for (var i = 0; i < 8; i++) {
      final x = i.isEven ? 18.0 : 309.0;
      final y = 52.0 + 193 * (i ~/ 2);
      if (i > 0 && i.isEven) b.rule(y);
      b.label(i == 7 ? '本周重点' : _days[i], x, y + 10);
      b.rules(y + 62, 5, left: x, right: x + 267);
    }
  }),
  _template('compare', '分栏比较', (b) {
    b.vertical(297.5, 18, 678);
    b.rule(55);
    for (final x in [18.0, 309.0]) {
      b.rules(87, 21, left: x, right: x + 267);
    }
    b.rule(678);
    b.label('结论', 18, 688);
    b.rules(737, 4);
  }),
  Notebook(
    id: builtinSnowNightTemplateId,
    title: '雪夜',
    kind: NotebookKind.template,
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
    pages: [
      NotePage(
        id: 'builtin-page-snow-night',
        label: '雪夜',
        width: 960,
        height: 540,
      ),
    ],
  ),
  _template('daily', '日计划', (b) {
    b.heading();
    b.vertical(365, 52, 824);
    b.label('日程', 18, 63);
    b.label('待办', 378, 63);
    for (var i = 0; i < 18; i++) {
      final y = 96.0 + i * 41;
      b.label('${(i + 6).toString().padLeft(2, '0')}:00', 18, y);
      b.rule(y + 21, left: 71, right: 353, light: true);
      b.check(378, y + 3);
      b.rule(y + 21, left: 401, light: true);
    }
  }),
  _template('month', '月历', (b) {
    b.heading();
    const cell = 559 / 7;
    for (var i = 0; i < 7; i++) {
      final x = 18 + cell * i;
      b.label(_days[i], x + 25, 61, width: 48);
      if (i > 0) b.vertical(x, 90, 750);
    }
    for (var i = 0; i <= 6; i++) {
      b.rule(90 + i * 110.0);
    }
    b.label('备注', 18, 760);
    b.rule(815, light: true);
  }),
  _template('tasks', '待办清单', (b) {
    b.heading();
    for (var i = 0; i < 22; i++) {
      final y = 65.0 + 35 * i;
      b.check(18, y);
      b.rule(y + 18, left: 44, light: true);
    }
  }),
  _template('review', '错题整理', (b) {
    b.heading();
    b.label('题目', 18, 63);
    b.rule(292);
    b.label('解题过程', 18, 302);
    b.rules(356, 11);
    b.rule(669);
    b.label('错因', 18, 680);
    b.label('要点', 309, 680);
    b.vertical(297.5, 669, 824);
  }),
  _template('words', '单词本', (b) {
    b.label('单词', 18, 22);
    b.label('释义', 190, 22);
    b.label('例句', 350, 22);
    b.rule(52);
    b.vertical(178, 18, 824);
    b.vertical(338, 18, 824);
    b.rules(107, 14, step: 55);
  }),
  _template('meeting', '会议记录', (b) {
    b.heading();
    b.label('参会人', 18, 65);
    b.rule(98);
    b.label('议题与决议', 18, 110);
    b.rules(165, 15);
    b.rule(583);
    b.label('行动项', 18, 594);
    b.label('负责人', 361, 594);
    b.label('期限', 486, 594);
    b.vertical(349, 583, 824);
    b.vertical(474, 583, 824);
    b.rules(626, 6, step: 39);
  }),
  _template('storyboard', '分镜', (b) {
    for (var i = 0; i < 8; i++) {
      final x = i.isEven ? 18.0 : 307.0;
      final y = 18.0 + (i ~/ 2) * 205;
      b.frame(x, y, 270, 270 * 9 / 16);
      b.rule(y + 190, left: x, right: x + 270, light: true);
    }
  }),
  _template('music', '五线谱', (b) {
    for (var i = 0; i < 12; i++) {
      b.rules(50.0 + 67 * i, 5, step: 8, light: false);
    }
  }),
];

const _days = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

Notebook _template(
  String key,
  String title,
  void Function(_PageBuilder) compose,
) {
  final builder = _PageBuilder(key);
  compose(builder);
  return Notebook(
    id: 'builtin-template-$key',
    title: title,
    kind: NotebookKind.template,
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
    pages: [
      NotePage(id: 'builtin-page-$key', label: title, objects: builder.objects),
    ],
  );
}

class _PageBuilder {
  _PageBuilder(this.key);
  final String key;
  final objects = <NoteObject>[];
  String get _id => 'builtin-$key-${objects.length}';

  // A4, with an 18 pt outer margin. Guides are ordinary locked vectors,
  // so copying, export and undo use the same paths as user templates.
  void heading() {
    label('日期', 440, 23);
    rule(52);
  }

  void label(String text, double x, double y, {double width = 86}) {
    objects.add(
      NoteObject(
        id: _id,
        type: ObjectType.text,
        locked: true,
        position: Offset(x, y),
        width: width,
        height: 25,
        text: text,
        fontSize: 14,
        bold: true,
        color: 0xff465d71,
      ),
    );
  }

  void rules(
    double first,
    int count, {
    double left = 18,
    double right = 577,
    double step = 28,
    bool light = true,
  }) {
    for (var i = 0; i < count; i++) {
      rule(first + i * step, left: left, right: right, light: light);
    }
  }

  void rule(
    double y, {
    double left = 18,
    double right = 577,
    bool light = false,
  }) =>
      frame(left, y, right - left, .55, fill: light ? 0xffbac7d2 : 0xff748da2);

  void vertical(double x, double top, double bottom) =>
      frame(x, top, .55, bottom - top, fill: 0xff748da2);

  void check(double x, double y) => frame(x, y, 14, 14);

  void frame(double x, double y, double width, double height, {int? fill}) {
    objects.add(
      NoteObject(
        id: _id,
        type: ObjectType.shape,
        locked: true,
        position: Offset(x, y),
        width: width,
        height: height,
        shape: ShapeKind.rectangle,
        strokeWidth: fill == null ? 1 : .15,
        color: fill ?? 0xff748da2,
        fillColor: fill,
      ),
    );
  }
}

import 'package:material_ui/material_ui.dart';

/// The number describes the gap beside the current paper. Automatic spacing
/// can differ between adjoining Markdown sheets and other pages of the book.
class PageGapControl extends StatefulWidget {
  const PageGapControl({
    super.key,
    required this.gap,
    required this.automaticGap,
    required this.onChanged,
  });

  final double? gap;
  final double automaticGap;
  final ValueChanged<double?> onChanged;

  @override
  State<PageGapControl> createState() => _PageGapControlState();
}

class _PageGapControlState extends State<PageGapControl> {
  double get _gap => widget.gap ?? widget.automaticGap;
  String _label(double value) =>
      value.toString().replaceFirst(RegExp(r'\.0$'), '');
  late final _number = TextEditingController(text: _label(_gap));
  double? _drag;

  @override
  void didUpdateWidget(PageGapControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.gap != widget.gap ||
        oldWidget.automaticGap != widget.automaticGap) {
      _number.text = _label(_gap);
    }
  }

  @override
  void dispose() {
    _number.dispose();
    super.dispose();
  }

  void _submit(String text) {
    final value = double.tryParse(text.trim());
    if (value == null || !value.isFinite) {
      _number.text = _label(_gap);
      return;
    }
    final gap = value.clamp(0.0, 120.0);
    _number.text = _label(gap);
    widget.onChanged(gap);
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      LayoutBuilder(
        builder: (context, constraints) {
          final em = MediaQuery.textScalerOf(context).scale(16);
          final field = (em * 4.2).clamp(84.0, 112.0);
          final width = constraints.maxWidth;
          // Keep the same input mounted when the second column opens.
          final wrap = width < 6 * em + field + 20;
          return Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: wrap ? width : width - field - 8,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '页间距',
                        style: Theme.of(context).textTheme.bodyLarge,
                      ),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(44, 44),
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        backgroundColor: widget.gap == null
                            ? Theme.of(context).colorScheme.primary
                                  .withValues(alpha: .12)
                            : null,
                      ),
                      onPressed: () {
                        FocusScope.of(context).unfocus();
                        _number.text = _label(widget.automaticGap);
                        widget.onChanged(null);
                      },
                      child: Semantics(
                        selected: widget.gap == null,
                        child: const Text('自动'),
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(
                width: wrap ? width : field,
                child: Semantics(
                  label: '页间距数值',
                  child: TextField(
                    key: const ValueKey('page-gap-input'),
                    controller: _number,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    textInputAction: TextInputAction.done,
                    textAlign: TextAlign.center,
                    onSubmitted: _submit,
                    decoration: const InputDecoration(
                      suffixText: 'pt',
                      isDense: true,
                      constraints: BoxConstraints(minHeight: 44),
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 10,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
      Semantics(
        label: '页间距滑块',
        child: Slider(
          key: const ValueKey('page-gap-slider'),
          value: _drag ?? _gap,
          max: 120,
          semanticFormatterCallback: (value) => '${_label(value)} pt',
          onChanged: (value) => setState(() {
            _drag = value.roundToDouble();
            _number.text = _label(_drag!);
          }),
          onChangeEnd: (value) {
            setState(() => _drag = null);
            widget.onChanged(value.roundToDouble());
          },
        ),
      ),
    ],
  );
}

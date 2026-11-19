/// 工坊三页签共用小件（creation-workshop-plan §5.2，2026-11-16）。
library;

import 'package:flutter/material.dart';

/// 标签 + 下拉框一行（时长/尺寸/数量等离散参数）。
Widget paramDropdown<T>({
  required String label,
  required List<T> values,
  required T value,
  required ValueChanged<T> onChanged,
  String Function(T)? labelOf,
  bool enabled = true,
}) {
  return Row(
    children: [
      SizedBox(
        width: 56,
        child: Text(label, style: const TextStyle(fontSize: 12.5)),
      ),
      DropdownButton<T>(
        value: values.contains(value) ? value : values.first,
        items: [
          for (final v in values)
            DropdownMenuItem(value: v, child: Text(labelOf?.call(v) ?? '$v')),
        ],
        onChanged: enabled
            ? (T? v) {
                if (v != null) onChanged(v);
              }
            : null,
      ),
    ],
  );
}

/// seed 锁定行：🔒 开关 + 数值框（锁定=复现/批量家族；不锁=每次随机）。
/// 控制器常驻 + 非聚焦时外部同步（回放/批量回填不打断输入光标）。
class SeedLockRow extends StatefulWidget {
  const SeedLockRow({
    super.key,
    required this.locked,
    required this.seed,
    required this.onLockChanged,
    required this.onSeedChanged,
  });

  final bool locked;
  final int seed;
  final ValueChanged<bool> onLockChanged;
  final ValueChanged<int> onSeedChanged;

  @override
  State<SeedLockRow> createState() => _SeedLockRowState();
}

class _SeedLockRowState extends State<SeedLockRow> {
  final TextEditingController _ctrl = TextEditingController();
  final FocusNode _focus = FocusNode();
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _ctrl.text = '${widget.seed}';
    _focus.addListener(() => setState(() => _focused = _focus.hasFocus));
  }

  @override
  void didUpdateWidget(covariant SeedLockRow old) {
    super.didUpdateWidget(old);
    if (!_focused && widget.seed != old.seed) {
      _ctrl.text = '${widget.seed}';
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const SizedBox(
            width: 56,
            child: Text('seed', style: TextStyle(fontSize: 12.5))),
        IconButton(
          visualDensity: VisualDensity.compact,
          iconSize: 18,
          tooltip: widget.locked ? '已锁定（点击随机）' : '未锁定（点击锁定复现）',
          icon: Icon(widget.locked ? Icons.lock : Icons.lock_open),
          onPressed: () => widget.onLockChanged(!widget.locked),
        ),
        SizedBox(
          width: 110,
          child: TextField(
            enabled: widget.locked,
            keyboardType: TextInputType.number,
            controller: _ctrl,
            focusNode: _focus,
            onChanged: (v) => widget.onSeedChanged(int.tryParse(v.trim()) ?? 0),
            style: const TextStyle(fontSize: 12.5),
            decoration: const InputDecoration(isDense: true, isCollapsed: true),
          ),
        ),
      ],
    );
  }
}

/// 页签小标题。
Widget sectionLabel(String text) => Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 4),
      child: Text(text,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
    );

/// 文本字段包装（统一密度与标签）。
Widget labeledField({required String label, required Widget child}) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 12.5)),
        const SizedBox(height: 4),
        child,
      ],
    ),
  );
}

/// 草稿文本域：controller 常驻 + 非聚焦时随外部值同步——回放/采用扩写
/// 回填不打断正在输入的光标（直接受控 TextField 每击键重建必丢焦点）。
class DraftTextField extends StatefulWidget {
  const DraftTextField({
    super.key,
    required this.value,
    required this.onChanged,
    this.maxLines = 3,
    this.minLines,
    this.hintText,
  });

  final String value;
  final ValueChanged<String> onChanged;
  final int maxLines;
  final int? minLines;
  final String? hintText;

  @override
  State<DraftTextField> createState() => _DraftTextFieldState();
}

class _DraftTextFieldState extends State<DraftTextField> {
  final TextEditingController _ctrl = TextEditingController();
  final FocusNode _focus = FocusNode();
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _ctrl.text = widget.value;
    _focus.addListener(() => setState(() => _focused = _focus.hasFocus));
  }

  @override
  void didUpdateWidget(covariant DraftTextField old) {
    super.didUpdateWidget(old);
    if (!_focused && widget.value != old.value) {
      _ctrl.text = widget.value;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _ctrl,
      focusNode: _focus,
      maxLines: widget.maxLines,
      minLines: widget.minLines,
      onChanged: widget.onChanged,
      style: const TextStyle(fontSize: 13, height: 1.5),
      decoration: InputDecoration(
        hintText: widget.hintText,
        isDense: true,
        border: const OutlineInputBorder(),
      ),
    );
  }
}

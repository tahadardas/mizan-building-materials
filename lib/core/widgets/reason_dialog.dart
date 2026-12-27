import 'package:flutter/material.dart';

/// The reasons offered when something posted is corrected.
const correctionReasons = [
  'تصحيح السعر',
  'تصحيح الكمية',
  'تصحيح الطرف',
  'تصحيح التاريخ',
  'تصحيح العملة',
  'تصحيح الخصم',
  'تصحيح أجور النقل',
  'تصحيح طريقة الدفع',
  'تصحيح خطأ إدخال',
];

const _other = 'سبب آخر';

/// Asks why; null when the user turns back.
Future<String?> askReason(
  BuildContext context, {
  String title = 'سبب التصحيح',
  String? message,
}) => showDialog<String>(
  context: context,
  builder: (_) => _ReasonDialog(title, message),
);

class _ReasonDialog extends StatefulWidget {
  const _ReasonDialog(this.title, this.message);
  final String title;
  final String? message;

  @override
  State<_ReasonDialog> createState() => _ReasonDialogState();
}

class _ReasonDialogState extends State<_ReasonDialog> {
  String? _picked;
  String? _error;
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _done() {
    final reason = _picked == _other ? _text.text.trim() : _picked;
    if (reason == null || reason.isEmpty) {
      setState(
        () => _error = _picked == _other ? 'اكتب السبب' : 'اختر سبباً',
      );
      return;
    }
    Navigator.pop(context, reason);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SizedBox(
      width: 460,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.message != null) ...[
              Text(widget.message!),
              const SizedBox(height: 12),
            ],
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final r in [...correctionReasons, _other])
                  ChoiceChip(
                    label: Text(r),
                    selected: _picked == r,
                    onSelected: (_) => setState(() {
                      _picked = r;
                      _error = null;
                    }),
                  ),
              ],
            ),
            if (_picked == _other) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _text,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'السبب'),
                onSubmitted: (_) => _done(),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('رجوع'),
      ),
      FilledButton(onPressed: _done, child: const Text('متابعة')),
    ],
  );
}

/// The same choice inside a form: what is picked or typed lands in [reason].
class ReasonField extends StatefulWidget {
  const ReasonField(this.reason, {super.key});
  final TextEditingController reason;

  @override
  State<ReasonField> createState() => _ReasonFieldState();
}

class _ReasonFieldState extends State<ReasonField> {
  String? _picked;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      DropdownButtonFormField<String>(
        initialValue: _picked,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'سبب التصحيح'),
        items: [
          for (final r in [...correctionReasons, _other])
            DropdownMenuItem(value: r, child: Text(r)),
        ],
        onChanged: (v) => setState(() {
          _picked = v;
          widget.reason.text = v == null || v == _other ? '' : v;
        }),
      ),
      if (_picked == _other)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: TextField(
            controller: widget.reason,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'اكتب السبب'),
          ),
        ),
    ],
  );
}

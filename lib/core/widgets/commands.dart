import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Every command of the program once: what it is called and which keys run it.
/// Buttons, context menus and shortcuts name a command from here, so the same
/// keys always mean the same thing. Holding a key never repeats a command.
enum Cmd {
  newDoc('جديد', 'Ctrl+N'),
  save('حفظ', 'Ctrl+S'),
  print('طباعة', 'Ctrl+P'),
  edit('تعديل', 'Ctrl+E'),
  open('فتح', 'Enter'),
  copyRow('نسخ السطر', 'Ctrl+C'),
  search('بحث', 'Ctrl+F'),
  addLine('إضافة بند', 'Insert'),
  removeLine('حذف البند', 'Ctrl+Delete'),
  close('إغلاق', 'Esc'),
  sales('المبيعات', 'F1'),
  purchases('المشتريات', 'F2'),
  receipt('قبض', 'F3'),
  payment('صرف', 'F4'),
  products('المواد', 'F5'),
  accounts('الزبائن والموردون', 'F6'),
  workers('العمال', 'F7'),
  equipment('الآليات', 'F8'),
  treasury('الصندوق', 'F9');

  const Cmd(this.label, this.keys);
  final String label, keys;
  String get hint => '$label ($keys)';
}

/// A key that acts once per press (no auto-repeat).
SingleActivator once(
  LogicalKeyboardKey key, {
  bool control = false,
  bool shift = false,
}) =>
    SingleActivator(key, control: control, shift: shift, includeRepeats: false);

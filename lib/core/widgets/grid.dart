import 'dart:math' as math;
import '../permissions/permissions.dart';
import 'commands.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../app/actions.dart';
import '../../app/theme.dart';
import '../../app/view_prefs.dart';
import '../database/app_database.dart';
import '../fixed.dart';
import '../money_ink.dart';
import 'common.dart';
import 'grid_dialogs.dart';
import 'grid_layout.dart';
import 'grid_model.dart';

export 'grid_layout.dart' show GridStore;
export 'grid_model.dart' show GridModel, GridColumn, ColKind;

part 'grid_state.dart';
part 'grid_tools.dart';

enum CT { text, money, qty, date, int_, status, bool_ }

class Col {
  const Col(
    this.title,
    this.key, {
    this.flex = 1,
    this.type = CT.text,
    this.curKey,
    this.fmt,
    this.width,
  });
  final String title, key;
  final int flex;
  final CT type;
  final String? curKey;
  final String Function(DRow)? fmt;
  final double? width;

  String text(DRow r) {
    if (fmt != null) return fmt!(r);
    final v = r[key];
    if (v == null) return '';
    switch (type) {
      case CT.money:
        return fmtMoney(
          v as int,
          curKey == null ? null : r[curKey!] as String?,
        );
      case CT.qty:
        return Fx.qty(v as int);
      case CT.status:
        return statusLabel('$v');
      case CT.bool_:
        return v == 1 ? 'نعم' : 'لا';
      default:
        return '$v';
    }
  }

  bool get numeric => type == CT.money || type == CT.qty || type == CT.int_;
}

/// The sums of the columns [total] already sums, over [rows] only. Nothing is
/// added across currencies, and a column with an unreadable figure stays empty.
DRow filteredTotals(List<Col> cols, DRow total, List<DRow> rows) {
  final currency = cols
      .where((c) => c.title == 'العملة' || c.key == 'currency_code')
      .firstOrNull;
  final mixed =
      currency != null &&
      {for (final r in rows) '${r[currency.key]}'}.length > 1;
  final out = <String, Object?>{'_strong': true};
  var labelled = false;
  for (final c in cols) {
    if ('${total[c.key] ?? ''}'.isEmpty) continue;
    final cells = [for (final r in rows) r[c.key]];
    if (cells.every((v) => v == null || v is int)) {
      if (c.type != CT.money && c.type != CT.qty) continue;
      out[c.key] = mixed && c.type == CT.money
          ? null
          : cells.fold<int>(0, (a, v) => a + ((v as int?) ?? 0));
      continue;
    }
    var sum = 0, places = 0, any = false, bad = false;
    for (final v in cells) {
      final t = stripBidi('${v ?? ''}').trim();
      if (t.isEmpty) continue;
      final n = Fx.tryParse(t.replaceAll(',', ''), Fx.mScale);
      if (n == null) {
        bad = true;
        break;
      }
      final dot = t.indexOf('.');
      if (dot >= 0 && t.length - dot - 1 > places) places = t.length - dot - 1;
      sum += n;
      any = true;
    }
    // the total's own words ("الإجمالي") are not a figure to add up
    if (bad || !any) continue;
    out[c.key] = mixed
        ? 'عملات مختلفة'
        : Fx.fmt(sum, Fx.mScale, decimals: places);
  }
  for (final c in cols) {
    if (!labelled && !out.containsKey(c.key)) {
      out[c.key] = 'مجموع المصفّى';
      labelled = true;
    }
  }
  return out;
}

class MenuAct {
  const MenuAct(this.label, this.run, {this.icon, this.when, this.cmd});

  /// The command this action is; its shortcut runs exactly this action.
  final Cmd? cmd;
  final String label;
  final void Function(DRow r) run;
  final IconData? icon;
  final bool Function(DRow r)? when;
}

/// A list fetched by a query: sorting and filtering then happen in the database
/// over every record, not over the page in hand.
class GridHost extends InheritedWidget {
  const GridHost({
    super.key,
    required this.model,
    required this.changed,
    required this.all,
    this.ready = true,
    required super.child,
  });

  /// False until the table has said how to read its columns.
  final bool ready;
  final GridModel model;

  /// The model was changed; [columns] says how to read it.
  final void Function(Map<String, GridColumn> columns) changed;

  /// Every record that passes, without paging.
  final Future<List<DRow>> Function() all;

  static GridHost? of(BuildContext c) =>
      c.dependOnInheritedWidgetOfExactType<GridHost>();

  @override
  bool updateShouldNotify(GridHost old) => true;
}

/// What a table is showing now: for printing exactly that.
typedef GridShown = ({List<Col> cols, List<DRow> rows, bool filtering});

class GridController {
  GridShown Function()? _view;
  GridShown? get view => _view?.call();
}

class DataGrid extends StatefulWidget {
  const DataGrid({
    super.key,
    required this.cols,
    required this.rows,
    this.onOpen,
    this.menu = const [],
    this.empty = 'لا توجد بيانات',
    this.footer,
    this.dense = false,
    this.rowColor,
    this.textColor,
    this.ruled = false,
    this.controller,
    this.copyModule,
    this.copyNeeds = const {},
    this.detail,
  });

  /// Draws a row marked `_line`: a sub-line of the record above it, carrying
  /// that record's fields so that opening it opens the record.
  final Widget Function(DRow r)? detail;
  final Color? Function(DRow r)? rowColor;

  /// The colour of a row's writing, when it says what kind of record it is.
  final Color? Function(DRow r)? textColor;

  /// Lines between the columns, as in a ledger. A row marked `_strong` is a
  /// previous-balance or total line.
  final bool ruled;

  /// Access scope of the data shown; copying re-checks the LIVE session
  /// against it through [copyAuthorizer] (hiding a menu item is not security).
  final GridController? controller;
  final String? copyModule;
  final Set<String> copyNeeds;
  static Future<void> Function(String? module, Set<String> needs)?
  copyAuthorizer;
  final List<Col> cols;
  final List<DRow> rows;
  final void Function(DRow r)? onOpen;
  final List<MenuAct> menu;
  final String empty;
  final DRow? footer;
  final bool dense;

  @override
  State<DataGrid> createState() => _DataGridState();
}

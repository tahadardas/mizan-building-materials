part of 'invoice_dialog.dart';

/// Carrying the goods: by us, by a contractor, or charged to the customer.
extension _Transport on _S {
  /// What the collapsed section still says.
  String get _transportSummary {
    final mode = widget.docType == 'sale' ? transportMode : freightMode;
    if (_S.transportOpen) return 'النقل';
    if (mode == 'none' || mode == 'included') {
      return mode == 'none' ? 'النقل: بدون' : 'النقل: مشمول بالسعر';
    }
    final fee = transport.text.trim();
    return 'النقل: ${fee.isEmpty ? 'بلا أجرة بعد' : '$fee $cur'}';
  }

  List<Widget> _transportFields() {
    final isPurchase = widget.docType == 'purchase';
    return [
      if (widget.docType == 'sale') ...[
        SizedBox(
          width: 190,
          child: DD(
            label: 'النقل للزبون',
            options: const [
              Opt('none', 'بدون نقل'),
              Opt('included', 'مشمول بالسعر'),
              Opt('separate', 'أجرة منفصلة'),
            ],
            value: transportMode,
            onChanged: (v) => _update(() => transportMode = v as String),
          ),
        ),
        if (transportMode == 'separate')
          SizedBox(
            width: 120,
            child: TF(
              transport,
              'أجرة النقل',
              num: true,
              onChanged: (_) => _update(() {}),
            ),
          ),
      ],
      if (isPurchase && !isReturn) ...[
        SizedBox(
          width: 190,
          child: DD(
            label: 'نقل المشتريات',
            options: const [
              Opt('none', 'بدون'),
              Opt('own', 'تريلا المركز'),
              Opt('external', 'متعهد خارجي'),
            ],
            value: freightMode,
            onChanged: (v) {
              _update(() => freightMode = v as String);
              _loadReceived();
            },
          ),
        ),
        if (freightMode != 'none')
          SizedBox(
            width: 120,
            child: TF(
              transport,
              'أجرة النقل',
              num: true,
              onChanged: (_) => _update(() {}),
            ),
          ),
        if (freightMode == 'own') ...[
          SizedBox(
            width: 150,
            child: DD(
              label: 'الآلية',
              options: equips,
              value: equipId,
              onChanged: (v) => _onTruck(v as int?),
            ),
          ),
          OutlinedButton(
            onPressed: _fillFromTrips,
            child: const Text('احتساب من النقلات'),
          ),
          SizedBox(
            width: 180,
            child: Picker(
              label: 'السائق',
              options: drivers,
              value: driverId,
              noResults: 'غير موجود: أضفه بزر «سائق جديد»',
              onChanged: (o) => _onDriver(o?.id as int?),
            ),
          ),
          TextButton.icon(style: Act.add.quiet, 
            onPressed: _newDriver,
            icon: const Icon(Icons.person_add_alt),
            label: const Text('سائق جديد'),
          ),
          if (driverId != null) ...[
            SizedBox(
              width: 110,
              child: TF(
                driverTrips,
                'عدد النقلات',
                num: true,
                onChanged: (_) => _update(() {}),
              ),
            ),
            if (driverByTrip || driverRate.text.isNotEmpty) ...[
              SizedBox(
                width: 170,
                child: TF(driverArea, 'المنطقة', onChanged: _onArea),
              ),
              SizedBox(
                width: 140,
                child: TF(
                  driverRate,
                  'أجرة النقلة',
                  num: true,
                  onChanged: (_) => _update(() {}),
                ),
              ),
              SizedBox(
                width: 110,
                child: DD(
                  label: 'عملة الأجرة',
                  options: [
                    for (final c in currencies)
                      Opt(c['code'] as String, '${c['code']}'),
                  ],
                  value: driverCur ?? cur,
                  onChanged: (v) => _update(() => driverCur = v as String),
                ),
              ),
              Text(
                'للسائق: ${Fx.fmt((int.tryParse(driverTrips.text.trim()) ?? 0) * moneyOf(driverRate), Fx.mScale, trim: true)} ${driverCur ?? cur}',
              ),
              for (final a in areas)
                ActionChip(
                  label: Text(
                    '${a['a']} · ${Fx.fmt(a['r'] as int, Fx.mScale, trim: true)} ${a['c']}',
                  ),
                  onPressed: () => _useArea(a),
                ),
            ] else
              const Text('ليس أجره بالنقلة: تُعدّ نقلاته فقط'),
          ],
        ],
        if (freightMode == 'external') ...[
          SizedBox(
            width: 180,
            child: Picker(
              label: 'الناقل',
              options: carriers,
              value: carrierId,
              onChanged: (o) => carrierId = o?.id as int?,
            ),
          ),
          SizedBox(
            width: 120,
            child: TF(freightPaid, 'المدفوع للناقل', num: true),
          ),
        ],
        if (freightMode != 'none')
          SizedBox(
            width: 150,
            child: DD(
              label: 'توزيع النقل',
              options: const [
                Opt('value', 'حسب القيمة'),
                Opt('qty', 'حسب الكمية'),
              ],
              value: alloc,
              onChanged: (v) => _update(() => alloc = v as String),
            ),
          ),
      ],
    ];
  }
}

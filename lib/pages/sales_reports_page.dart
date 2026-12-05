// Flutter 3.50 deprecates the umbrella import; keep it until the stable
// Material UI package migration is complete for this app.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../widgets/pos_responsive.dart';

import '../data/app_database.dart';
import '../data/sales_report_repository.dart';
import '../data/auth_repository.dart';

class SalesReportsPage extends StatefulWidget {
  const SalesReportsPage({super.key, required this.actor});
  final AuthSession actor;
  @override
  State<SalesReportsPage> createState() => _SalesReportsPageState();
}

class _SalesReportsPageState extends State<SalesReportsPage> {
  final repository = SalesReportRepository(AppDatabase.instance);
  late DateTime startDate;
  late DateTime endDate;
  late Future<Map<String, Object?>> reportFuture;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    startDate = DateTime(now.year, now.month, now.day);
    endDate = startDate;
    reportFuture = _load();
  }

  Future<Map<String, Object?>> _load() => repository.getReport(actor: widget.actor, startDate: startDate, endDate: endDate);

  Future<void> _refresh() async {
    final next = _load();
    setState(() => reportFuture = next);
    await next;
  }

  Future<void> _chooseDate({required bool isStart}) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: isStart ? startDate : endDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 1)),
      helpText: isStart ? 'Select report start date' : 'Select report end date',
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (isStart) {
        startDate = DateTime(picked.year, picked.month, picked.day);
        if (endDate.isBefore(startDate)) endDate = startDate;
      } else {
        endDate = DateTime(picked.year, picked.month, picked.day);
        if (endDate.isBefore(startDate)) startDate = endDate;
      }
      reportFuture = _load();
    });
  }

  static String _money(Object? value) {
    final paise = (value as num?)?.toInt() ?? 0;
    return '₹${(paise / 100).toStringAsFixed(2)}';
  }

  static String _date(DateTime value) =>
      '${value.day.toString().padLeft(2, '0')}/${value.month.toString().padLeft(2, '0')}/${value.year}';

  @override
  Widget build(BuildContext context) {
    if (!widget.actor.can(PosPermission.viewSalesAmounts)) {
      return const Center(child: Padding(padding: EdgeInsets.all(24), child: Text('Access restricted. Only the owner or staff explicitly granted sales-amount access can view financial reports.')));
    }
    return FutureBuilder<Map<String, Object?>>(
      future: reportFuture,
      builder: (context, snapshot) {
        final data = snapshot.data;
        final methods = (data?['payment_methods'] as List<Map<String, Object?>>?) ?? [];
        return RefreshIndicator(
          onRefresh: _refresh,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(20),
            children: [
              Text('Sales reports', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text('Payment collections and refunds • This device only', style: Theme.of(context).textTheme.bodyMedium),
              const SizedBox(height: 18),
              Card(child: Padding(
                padding: const EdgeInsets.all(16),
                child: Wrap(
                  spacing: 12, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    OutlinedButton.icon(onPressed: () => _chooseDate(isStart: true), icon: const Icon(Icons.calendar_today), label: Text('From: ${_date(startDate)}')),
                    OutlinedButton.icon(onPressed: () => _chooseDate(isStart: false), icon: const Icon(Icons.event), label: Text('To: ${_date(endDate)}')),
                    IconButton(tooltip: 'Refresh report', onPressed: _refresh, icon: const Icon(Icons.refresh)),
                  ],
                ),
              )),
              const SizedBox(height: 16),
              if (snapshot.hasError)
                Card(child: Padding(padding: const EdgeInsets.all(16), child: Text('Could not load report: ${snapshot.error}'))),
              if (snapshot.connectionState == ConnectionState.waiting && data == null)
                const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
              if (data != null) ...[
                LayoutBuilder(builder: (context, constraints) {
                  final columns = PosResponsive.gridColumns(constraints, phone: 1, tablet: 2, wide: 3);
                  return GridView.count(
                    crossAxisCount: columns, shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    crossAxisSpacing: 12, mainAxisSpacing: 12,
                    childAspectRatio: columns == 1 ? 3.2 : 1.65,
                    children: [
                      _ReportMetric(title: 'Net collections', value: _money(data['net_paise']), icon: Icons.account_balance_wallet),
                      _ReportMetric(title: 'Captured payments', value: _money(data['captured_paise']), icon: Icons.payments_outlined),
                      _ReportMetric(title: 'Refunded', value: _money(data['refunded_paise']), icon: Icons.currency_exchange),
                      _ReportMetric(title: 'Orders', value: '${data['order_count']}', icon: Icons.receipt_long),
                      _ReportMetric(title: 'Cancelled orders', value: '${data['cancelled_count']}', icon: Icons.cancel_outlined),
                    ],
                  );
                }),
                const SizedBox(height: 22),
                Text('Payment method breakdown', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                Card(child: methods.isEmpty
                  ? const Padding(padding: EdgeInsets.all(18), child: Text('No payment activity in this date range.'))
                  : Column(children: [
                      for (var i = 0; i < methods.length; i++) ...[
                        if (i > 0) const Divider(height: 1),
                        ListTile(
                          title: Text((methods[i]['payment_method'] as String).toUpperCase()),
                          subtitle: Text('Captured ${_money(methods[i]['captured_paise'])}  •  Refunded ${_money(methods[i]['refunded_paise'])}'),
                          trailing: Text(_money(methods[i]['net_paise']), style: const TextStyle(fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ])),
                const SizedBox(height: 12),
                Text('Net collections = captured payments during the selected dates minus refunds processed during those dates. Refunds are recorded locally; this report does not confirm bank, UPI or card settlement. Figures are not consolidated across terminals until LAN synchronization is implemented.',
                  style: Theme.of(context).textTheme.bodySmall),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _ReportMetric extends StatelessWidget {
  const _ReportMetric({required this.title, required this.value, required this.icon});
  final String title;
  final String value;
  final IconData icon;
  @override
  Widget build(BuildContext context) => Card(child: Padding(
    padding: const EdgeInsets.all(16),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
      Row(children: [Icon(icon, color: Theme.of(context).colorScheme.primary), const SizedBox(width: 8), Expanded(child: Text(title))]),
      Text(value, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
    ]),
  ));
}

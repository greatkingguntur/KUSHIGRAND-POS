// Flutter 3.50 deprecates the umbrella import; keep it until the stable
// Material UI package migration is complete for this app.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'data/app_database.dart';
import 'data/auth_repository.dart';
import 'pages/menu_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppDatabase.instance.database;
  runApp(const KushiGrandPosApp());
}

class KushiGrandPosApp extends StatelessWidget {
  const KushiGrandPosApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'KUSHIGRAND POS',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF176B55)),
        scaffoldBackgroundColor: const Color(0xFFF7F8F7),
      ),
      home: const AuthGate(),
    );
  }
}

class AuthGate extends StatefulWidget {
  const AuthGate({super.key});
  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  final auth = AuthRepository(AppDatabase.instance);
  final name = TextEditingController();
  final pin = TextEditingController();
  bool loading = true;
  bool submitting = false;
  bool setup = false;
  String? error;
  AuthSession? session;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final needsSetup = await auth.needsOwnerSetup();
      if (mounted) setState(() { setup = needsSetup; loading = false; });
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); loading = false; });
    }
  }

  Future<void> _submit() async {
    if (name.text.trim().isEmpty || !RegExp(r'^\d{4,8}

  @override
  State<PosShell> createState() => _PosShellState();
}

class _PosShellState extends State<PosShell> {
  int selectedIndex = 0;

  static const destinations = <NavigationDestination>[
    NavigationDestination(icon: Icon(Icons.space_dashboard_outlined), selectedIcon: Icon(Icons.space_dashboard), label: 'Dashboard'),
    NavigationDestination(icon: Icon(Icons.point_of_sale_outlined), selectedIcon: Icon(Icons.point_of_sale), label: 'Billing'),
    NavigationDestination(icon: Icon(Icons.restaurant_menu_outlined), selectedIcon: Icon(Icons.restaurant_menu), label: 'Menu'),
    NavigationDestination(icon: Icon(Icons.receipt_long_outlined), selectedIcon: Icon(Icons.receipt_long), label: 'Orders'),
    NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Settings'),
  ];

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 700;
    return Scaffold(
      appBar: AppBar(
        title: const Row(children: [
          Icon(Icons.restaurant, size: 25),
          SizedBox(width: 10),
          Text('KUSHIGRAND POS', style: TextStyle(fontWeight: FontWeight.w800)),
        ]),
        actions: [
          const Tooltip(
            message: 'Local-first foundation. Synchronization is not implemented yet.',
            child: Chip(
              avatar: Icon(Icons.cloud_off, size: 16, color: Color(0xFF176B55)),
              label: Text('Local mode'),
              visualDensity: VisualDensity.compact,
              side: BorderSide.none,
              backgroundColor: Color(0xFFEAF4EF),
            ),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: Row(children: [
        if (wide) NavigationRail(
          selectedIndex: selectedIndex,
          onDestinationSelected: (value) => setState(() => selectedIndex = value),
          labelType: NavigationRailLabelType.all,
          destinations: destinations.map((item) => NavigationRailDestination(
            icon: item.icon, selectedIcon: item.selectedIcon, label: Text(item.label),
          )).toList(),
        ),
        if (wide) const VerticalDivider(width: 1),
        Expanded(child: switch (selectedIndex) {
          0 => const DashboardPage(),
          2 => MenuPage(actor: widget.session),
          _ => FeaturePlaceholder(title: destinations[selectedIndex].label),
        }),
      ]),
      bottomNavigationBar: wide ? null : NavigationBar(
        selectedIndex: selectedIndex,
        onDestinationSelected: (value) => setState(() => selectedIndex = value),
        destinations: destinations,
      ),
    );
  }
}

class DashboardPage extends StatelessWidget {
  const DashboardPage({super.key});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final padding = constraints.maxWidth >= 900 ? 32.0 : 20.0;
      return SingleChildScrollView(
        padding: EdgeInsets.all(padding),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1200),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Restaurant overview', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
              const SizedBox(height: 6),
              Text('Your restaurant workspace starts here.', style: Theme.of(context).textTheme.bodyLarge),
              const SizedBox(height: 20),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(color: const Color(0xFFEAF4EF), borderRadius: BorderRadius.circular(16)),
                child: const Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(Icons.check_circle_outline, color: Color(0xFF176B55)),
                  SizedBox(width: 12),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Project foundation created', style: TextStyle(fontWeight: FontWeight.bold)),
                    SizedBox(height: 4),
                    Text('This is the initial app shell. Sales, orders and synchronization are not shown as working until implemented.'),
                  ])),
                ]),
              ),
              const SizedBox(height: 20),
              GridView.count(
                crossAxisCount: constraints.maxWidth >= 850 ? 4 : constraints.maxWidth >= 520 ? 2 : 1,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisSpacing: 14,
                mainAxisSpacing: 14,
                childAspectRatio: constraints.maxWidth < 520 ? 3.2 : 1.8,
                children: const [
                  MetricCard(title: 'Today’s sales', icon: Icons.currency_rupee, helper: 'Sales reporting not connected'),
                  MetricCard(title: 'Orders', icon: Icons.receipt_long, helper: 'Order workflow not enabled'),
                  MetricCard(title: 'Active tables', icon: Icons.table_restaurant, helper: 'Table management not enabled'),
                  MetricCard(title: 'Pending KOTs', icon: Icons.soup_kitchen_outlined, helper: 'Kitchen workflow not enabled'),
                ],
              ),
              const SizedBox(height: 22),
              Card(child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Build milestones', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 14),
                  const Milestone(label: 'Flutter application shell', complete: true),
                  const Milestone(label: 'SQLite schema and persistence layer'),
                  const Milestone(label: 'Menu and item management'),
                  const Milestone(label: 'Cart, GST calculations and billing'),
                  const Milestone(label: 'KOT and order lifecycle'),
                  const Milestone(label: 'Offline-safe LAN synchronization'),
                ]),
              )),
            ]),
          ),
        ),
      );
    });
  }
}

class MetricCard extends StatelessWidget {
  const MetricCard({super.key, required this.title, required this.icon, required this.helper});
  final String title;
  final IconData icon;
  final String helper;

  @override
  Widget build(BuildContext context) => Card(child: Padding(
    padding: const EdgeInsets.all(16),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
      Row(children: [Icon(icon, color: Theme.of(context).colorScheme.primary), const SizedBox(width: 8), Expanded(child: Text(title))]),
      Text('—', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
      Text(helper, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.black54)),
    ]),
  ));
}

class Milestone extends StatelessWidget {
  const Milestone({super.key, required this.label, this.complete = false});
  final String label;
  final bool complete;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Row(children: [
      Icon(complete ? Icons.check_circle : Icons.radio_button_unchecked, size: 20, color: complete ? const Color(0xFF176B55) : Colors.black38),
      const SizedBox(width: 10),
      Expanded(child: Text(label)),
      if (complete) const Text('Done', style: TextStyle(color: Color(0xFF176B55), fontWeight: FontWeight.w600, fontSize: 12)),
    ]),
  );
}

class FeaturePlaceholder extends StatelessWidget {
  const FeaturePlaceholder({super.key, required this.title});
  final String title;

  @override
  Widget build(BuildContext context) => Center(child: Padding(
    padding: const EdgeInsets.all(24),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      const Icon(Icons.construction_outlined, size: 48),
      const SizedBox(height: 16),
      Text(title, style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 8),
      const Text('This module will be enabled after its data model and workflows are implemented and tested.', textAlign: TextAlign.center),
    ]),
  ));
}
).hasMatch(pin.text)) {
      setState(() => error = 'Enter a name and a 4–8 digit PIN.');
      return;
    }
    setState(() { submitting = true; error = null; });
    try {
      if (setup) {
        await auth.bootstrapOwner(displayName: name.text, pin: pin.text);
      }
      final signedIn = await auth.signIn(displayName: name.text, pin: pin.text);
      if (mounted) setState(() { session = signedIn; submitting = false; });
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); submitting = false; });
    }
  }

  @override
  void dispose() {
    name.dispose();
    pin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (session != null) return PosShell(session: session!);
    if (loading) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    return Scaffold(
      body: Center(child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Card(child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Icon(Icons.restaurant, size: 42),
              const SizedBox(height: 12),
              Text(setup ? 'Set up restaurant owner' : 'Staff sign in',
                style: Theme.of(context).textTheme.headlineSmall, textAlign: TextAlign.center),
              const SizedBox(height: 20),
              TextField(controller: name, textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Name')),
              const SizedBox(height: 12),
              TextField(controller: pin, obscureText: true, keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'PIN (4–8 digits)')),
              if (error != null) Padding(padding: const EdgeInsets.only(top: 12),
                child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
              const SizedBox(height: 20),
              FilledButton(onPressed: submitting ? null : _submit,
                child: submitting ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(setup ? 'Create owner account' : 'Sign in')),
            ]),
          )),
        ),
      )),
    );
  }
}

class PosShell extends StatefulWidget {
  const PosShell({super.key, required this.session});
  final AuthSession session;

  @override
  State<PosShell> createState() => _PosShellState();
}

class _PosShellState extends State<PosShell> {
  int selectedIndex = 0;

  static const destinations = <NavigationDestination>[
    NavigationDestination(icon: Icon(Icons.space_dashboard_outlined), selectedIcon: Icon(Icons.space_dashboard), label: 'Dashboard'),
    NavigationDestination(icon: Icon(Icons.point_of_sale_outlined), selectedIcon: Icon(Icons.point_of_sale), label: 'Billing'),
    NavigationDestination(icon: Icon(Icons.restaurant_menu_outlined), selectedIcon: Icon(Icons.restaurant_menu), label: 'Menu'),
    NavigationDestination(icon: Icon(Icons.receipt_long_outlined), selectedIcon: Icon(Icons.receipt_long), label: 'Orders'),
    NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Settings'),
  ];

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 700;
    return Scaffold(
      appBar: AppBar(
        title: const Row(children: [
          Icon(Icons.restaurant, size: 25),
          SizedBox(width: 10),
          Text('KUSHIGRAND POS', style: TextStyle(fontWeight: FontWeight.w800)),
        ]),
        actions: [
          const Tooltip(
            message: 'Local-first foundation. Synchronization is not implemented yet.',
            child: Chip(
              avatar: Icon(Icons.cloud_off, size: 16, color: Color(0xFF176B55)),
              label: Text('Local mode'),
              visualDensity: VisualDensity.compact,
              side: BorderSide.none,
              backgroundColor: Color(0xFFEAF4EF),
            ),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: Row(children: [
        if (wide) NavigationRail(
          selectedIndex: selectedIndex,
          onDestinationSelected: (value) => setState(() => selectedIndex = value),
          labelType: NavigationRailLabelType.all,
          destinations: destinations.map((item) => NavigationRailDestination(
            icon: item.icon, selectedIcon: item.selectedIcon, label: Text(item.label),
          )).toList(),
        ),
        if (wide) const VerticalDivider(width: 1),
        Expanded(child: switch (selectedIndex) {
          0 => const DashboardPage(),
          2 => const MenuPage(),
          _ => FeaturePlaceholder(title: destinations[selectedIndex].label),
        }),
      ]),
      bottomNavigationBar: wide ? null : NavigationBar(
        selectedIndex: selectedIndex,
        onDestinationSelected: (value) => setState(() => selectedIndex = value),
        destinations: destinations,
      ),
    );
  }
}

class DashboardPage extends StatelessWidget {
  const DashboardPage({super.key});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final padding = constraints.maxWidth >= 900 ? 32.0 : 20.0;
      return SingleChildScrollView(
        padding: EdgeInsets.all(padding),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1200),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Restaurant overview', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
              const SizedBox(height: 6),
              Text('Your restaurant workspace starts here.', style: Theme.of(context).textTheme.bodyLarge),
              const SizedBox(height: 20),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(color: const Color(0xFFEAF4EF), borderRadius: BorderRadius.circular(16)),
                child: const Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(Icons.check_circle_outline, color: Color(0xFF176B55)),
                  SizedBox(width: 12),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Project foundation created', style: TextStyle(fontWeight: FontWeight.bold)),
                    SizedBox(height: 4),
                    Text('This is the initial app shell. Sales, orders and synchronization are not shown as working until implemented.'),
                  ])),
                ]),
              ),
              const SizedBox(height: 20),
              GridView.count(
                crossAxisCount: constraints.maxWidth >= 850 ? 4 : constraints.maxWidth >= 520 ? 2 : 1,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisSpacing: 14,
                mainAxisSpacing: 14,
                childAspectRatio: constraints.maxWidth < 520 ? 3.2 : 1.8,
                children: const [
                  MetricCard(title: 'Today’s sales', icon: Icons.currency_rupee, helper: 'Sales reporting not connected'),
                  MetricCard(title: 'Orders', icon: Icons.receipt_long, helper: 'Order workflow not enabled'),
                  MetricCard(title: 'Active tables', icon: Icons.table_restaurant, helper: 'Table management not enabled'),
                  MetricCard(title: 'Pending KOTs', icon: Icons.soup_kitchen_outlined, helper: 'Kitchen workflow not enabled'),
                ],
              ),
              const SizedBox(height: 22),
              Card(child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Build milestones', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 14),
                  const Milestone(label: 'Flutter application shell', complete: true),
                  const Milestone(label: 'SQLite schema and persistence layer'),
                  const Milestone(label: 'Menu and item management'),
                  const Milestone(label: 'Cart, GST calculations and billing'),
                  const Milestone(label: 'KOT and order lifecycle'),
                  const Milestone(label: 'Offline-safe LAN synchronization'),
                ]),
              )),
            ]),
          ),
        ),
      );
    });
  }
}

class MetricCard extends StatelessWidget {
  const MetricCard({super.key, required this.title, required this.icon, required this.helper});
  final String title;
  final IconData icon;
  final String helper;

  @override
  Widget build(BuildContext context) => Card(child: Padding(
    padding: const EdgeInsets.all(16),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
      Row(children: [Icon(icon, color: Theme.of(context).colorScheme.primary), const SizedBox(width: 8), Expanded(child: Text(title))]),
      Text('—', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
      Text(helper, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.black54)),
    ]),
  ));
}

class Milestone extends StatelessWidget {
  const Milestone({super.key, required this.label, this.complete = false});
  final String label;
  final bool complete;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Row(children: [
      Icon(complete ? Icons.check_circle : Icons.radio_button_unchecked, size: 20, color: complete ? const Color(0xFF176B55) : Colors.black38),
      const SizedBox(width: 10),
      Expanded(child: Text(label)),
      if (complete) const Text('Done', style: TextStyle(color: Color(0xFF176B55), fontWeight: FontWeight.w600, fontSize: 12)),
    ]),
  );
}

class FeaturePlaceholder extends StatelessWidget {
  const FeaturePlaceholder({super.key, required this.title});
  final String title;

  @override
  Widget build(BuildContext context) => Center(child: Padding(
    padding: const EdgeInsets.all(24),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      const Icon(Icons.construction_outlined, size: 48),
      const SizedBox(height: 16),
      Text(title, style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 8),
      const Text('This module will be enabled after its data model and workflows are implemented and tested.', textAlign: TextAlign.center),
    ]),
  ));
}

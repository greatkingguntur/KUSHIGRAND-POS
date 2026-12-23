// ignore_for_file: prefer_interpolation_to_compose_strings, deprecated_member_use
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

class HotelChannelManagerPage extends StatefulWidget {
  const HotelChannelManagerPage({super.key, required this.hotelId, required this.restaurantId});
  final String hotelId, restaurantId;
  @override
  State<HotelChannelManagerPage> createState() => _HotelChannelManagerPageState();
}

class _HotelChannelManagerPageState extends State<HotelChannelManagerPage> with SingleTickerProviderStateMixin {
  late final TabController tabs = TabController(length: 3, vsync: this);
  final client = sb.Supabase.instance.client;
  final property = TextEditingController();
  final from = TextEditingController(text: date(DateTime.now().subtract(const Duration(days: 29))));
  final to = TextEditingController(text: date(DateTime.now()));
  String provider = 'booking_com', mode = 'mock';
  bool busy = false;
  String? error;
  Map<String,dynamic> data = {};
  static String date(DateTime d) => d.year.toString().padLeft(4,'0')+'-'+d.month.toString().padLeft(2,'0')+'-'+d.day.toString().padLeft(2,'0');
  @override
  void initState(){super.initState();load();}
  @override
  void dispose(){tabs.dispose();property.dispose();from.dispose();to.dispose();super.dispose();}

  Future<Map<String,dynamic>> call(String action,[Map<String,dynamic> args=const{}]) async {
    final r=await client.functions.invoke('hotel-channel-manager',body:{'restaurant_id':widget.restaurantId,'action':action,...args});
    if(r.status<200||r.status>=300) throw Exception(r.data is Map?(r.data['error']??'Channel Manager request failed'):'Channel Manager request failed');
    final v=Map<String,dynamic>.from(r.data as Map);
    if(v['error']!=null) throw Exception(v['error'].toString());
    return v;
  }
  Future<void> run(Future<void> Function() task) async {
    if(busy)return;setState(() { busy = true; error = null; });
    try{await task();}catch(e){if(mounted)setState(()=>error=e.toString());}
    finally{if(mounted)setState(()=>busy=false);}
  }
  Future<void> load()=>run(()async{
    final v=await Future.wait([call('list'),call('sync_history'),call('inventory_conflicts'),call('availability_queue'),call('rate_queue'),call('revenue_intelligence',{'from_date':from.text,'to_date':to.text})]);
    if(!mounted)return;
    setState(()=>data={'configuration':v[0],'history':v[1],'conflicts':v[2]['conflicts']??[],'availability':v[3]['jobs']??[],'rateJobs':v[4]['jobs']??[],'revenue':v[5]['report']??{}});
  });
  Future<void> refresh(String key,String action,String resultKey)async{final v=await call(action);if(mounted)setState(()=>data[key]=v[resultKey]??[]);}
  Future<void> reloadData() async {
    final v = await Future.wait([
      call('list'), call('sync_history'), call('inventory_conflicts'),
      call('availability_queue'), call('rate_queue'), call('revenue_intelligence', {'from_date': from.text, 'to_date': to.text}),
    ]);
    if (!mounted) return;
    setState(() => data = {'configuration': v[0], 'history': v[1],
      'conflicts': v[2]['conflicts'] ?? [], 'availability': v[3]['jobs'] ?? [], 'rateJobs': v[4]['jobs'] ?? [],
      'revenue': v[5]['report'] ?? {}});
  }
  Map<String,dynamic> get config=>Map<String,dynamic>.from(data['configuration'] as Map? ?? const{});
  Map<String,dynamic> get report=>Map<String,dynamic>.from(data['revenue'] as Map? ?? const{});
  Map<String,dynamic> get actual=>Map<String,dynamic>.from(report['actual'] as Map? ?? const{});
  List<dynamic> rows(String key)=>data[key] is List?data[key] as List:const[];
  Widget panel(String title,List<Widget> children)=>Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(title,style:Theme.of(context).textTheme.titleMedium),const SizedBox(height:8),...children])));
  Widget metric(String label,Object? value)=>SizedBox(width:145,child:Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(value.toString(),style:Theme.of(context).textTheme.titleLarge),Text(label)]))));
  Widget empty(String value)=>Padding(padding:const EdgeInsets.all(10),child:Text(value));


  Future<void> editRoomMapping(String connectionId) async {
    final roomTypes = (config['room_types'] as List? ?? []).cast<Map>();
    final roomId = TextEditingController();
    final roomName = TextEditingController();
    String? selected = roomTypes.isEmpty ? null : roomTypes.first['id']?.toString();
    final ok = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(
      builder: (ctx, refreshDialog) => AlertDialog(
        title: const Text('Map OTA room type'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButtonFormField<String>(value: selected, decoration: const InputDecoration(labelText: 'Funtastik room type'),
            items: roomTypes.map((r) => DropdownMenuItem<String>(value: r['id'].toString(), child: Text(r['name'].toString()))).toList(),
            onChanged: (v) => refreshDialog(() => selected = v)),
          TextField(controller: roomId, decoration: const InputDecoration(labelText: 'External OTA room type ID')),
          TextField(controller: roomName, decoration: const InputDecoration(labelText: 'External room type name (optional)')),
        ]),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save mapping'))],
      ),
    ));
    if (ok != true) return;
    if (selected == null || roomId.text.trim().isEmpty) throw Exception('Choose a room type and enter the external ID.');
    await call('save_mapping', {'connection_id': connectionId, 'room_type_id': selected,
      'external_room_type_id': roomId.text.trim(), 'external_room_type_name': roomName.text.trim()});
    await reloadData();
    roomId.dispose(); roomName.dispose();
  }

  Future<void> editRateMapping(String connectionId) async {
    final tariffs = (config['tariffs'] as List? ?? []).cast<Map>();
    final rateId = TextEditingController();
    final rateName = TextEditingController();
    String? selected = tariffs.isEmpty ? null : tariffs.first['id']?.toString();
    final ok = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(
      builder: (ctx, refreshDialog) => AlertDialog(
        title: const Text('Map OTA rate plan'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButtonFormField<String>(value: selected, decoration: const InputDecoration(labelText: 'Funtastik tariff'),
            items: tariffs.map((r) => DropdownMenuItem<String>(value: r['id'].toString(), child: Text(r['name'].toString()))).toList(),
            onChanged: (v) => refreshDialog(() => selected = v)),
          TextField(controller: rateId, decoration: const InputDecoration(labelText: 'External OTA rate plan ID')),
          TextField(controller: rateName, decoration: const InputDecoration(labelText: 'External rate plan name (optional)')),
        ]),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save mapping'))],
      ),
    ));
    if (ok != true) return;
    if (selected == null || rateId.text.trim().isEmpty) throw Exception('Choose a tariff and enter the external rate plan ID.');
    await call('save_rate_mapping', {'connection_id': connectionId, 'tariff_id': selected,
      'external_rate_plan_id': rateId.text.trim(), 'external_rate_plan_name': rateName.text.trim()});
    await reloadData();
    rateId.dispose(); rateName.dispose();
  }

  Future<void> editInventory(String connectionId) async {
    final roomTypes = (config['room_types'] as List? ?? []).cast<Map>();
    if (roomTypes.isEmpty) throw Exception('Configure at least one active room type first.');
    String roomTypeId = roomTypes.first['id'].toString();
    final start = TextEditingController(text: date(DateTime.now()));
    final end = TextEditingController(text: date(DateTime.now().add(const Duration(days: 30))));
    final allotment = TextEditingController(text: '1');
    final ok = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(
      builder: (ctx, refreshDialog) => AlertDialog(
        title: const Text('Update channel inventory'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButtonFormField<String>(value: roomTypeId, decoration: const InputDecoration(labelText: 'Room type'),
            items: roomTypes.map((r) => DropdownMenuItem<String>(value: r['id'].toString(), child: Text(r['name'].toString()))).toList(),
            onChanged: (v) => refreshDialog(() { if (v != null) roomTypeId = v; })),
          TextField(controller: start, decoration: const InputDecoration(labelText: 'Start date (YYYY-MM-DD)')),
          TextField(controller: end, decoration: const InputDecoration(labelText: 'End date (YYYY-MM-DD)')),
          TextField(controller: allotment, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Allotment')),
        ])),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save inventory'))],
      ),
    ));
    if (ok != true) return;
    final value = int.tryParse(allotment.text.trim());
    if (value == null || value < 0) throw Exception('Enter a valid non-negative allotment.');
    await call('bulk_inventory', {'connection_id': connectionId, 'room_type_id': roomTypeId,
      'start_date': start.text.trim(), 'end_date': end.text.trim(), 'allotment': value,
      'scope_type': 'room_type', 'stop_sell': false});
    await refresh('availability', 'availability_queue', 'jobs');
    start.dispose(); end.dispose(); allotment.dispose();
  }

  Future<void> editRates(String connectionId) async {
    final tariffs = (config['tariffs'] as List? ?? []).cast<Map>();
    if (tariffs.isEmpty) throw Exception('Configure an active tariff first.');
    String tariffId = tariffs.first['id'].toString();
    final start = TextEditingController(text: date(DateTime.now()));
    final end = TextEditingController(text: date(DateTime.now().add(const Duration(days: 30))));
    final rate = TextEditingController(text: tariffs.first['base_rate']?.toString() ?? '0');
    final ok = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(
      builder: (ctx, refreshDialog) => AlertDialog(
        title: const Text('Update OTA rate calendar'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButtonFormField<String>(value: tariffId, decoration: const InputDecoration(labelText: 'Tariff'),
            items: tariffs.map((r) => DropdownMenuItem<String>(value: r['id'].toString(), child: Text(r['name'].toString()))).toList(),
            onChanged: (v) => refreshDialog(() { if (v != null) { tariffId = v; final t = tariffs.firstWhere((r) => r['id'].toString() == v); rate.text = t['base_rate']?.toString() ?? '0'; } })),
          TextField(controller: start, decoration: const InputDecoration(labelText: 'Start date (YYYY-MM-DD)')),
          TextField(controller: end, decoration: const InputDecoration(labelText: 'End date (YYYY-MM-DD)')),
          TextField(controller: rate, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Nightly rate')),
        ])),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save rates'))],
      ),
    ));
    if (ok != true) return;
    final amount = double.tryParse(rate.text.trim());
    if (amount == null || amount < 0) throw Exception('Enter a valid non-negative nightly rate.');
    await call('bulk_rates', {'connection_id': connectionId, 'tariff_id': tariffId,
      'start_date': start.text.trim(), 'end_date': end.text.trim(), 'nightly_rate': amount, 'day_pattern': 'all'});
    await reloadData();
    start.dispose(); end.dispose(); rate.dispose();
  }

  Future<void> editCredentials(Map<String, dynamic> connection) async {
    final key = TextEditingController();
    final secret = TextEditingController();
    final username = TextEditingController();
    final password = TextEditingController();
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text('Secure ${connection['provider']} credentials'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: key, decoration: const InputDecoration(labelText: 'API key / client ID')),
        TextField(controller: secret, obscureText: true, decoration: const InputDecoration(labelText: 'API secret / client secret')),
        TextField(controller: username, decoration: const InputDecoration(labelText: 'Account username (if required)')),
        TextField(controller: password, obscureText: true, decoration: const InputDecoration(labelText: 'Account password (if required)')),
        const SizedBox(height: 8),
        const Text('Credentials are sent to the authenticated server function and encrypted there. They are not stored in this app.'),
      ])),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save encrypted credentials'))],
    ));
    if (ok == true) {
      final credentials = <String, dynamic>{
        if (key.text.trim().isNotEmpty) 'api_key': key.text.trim(),
        if (secret.text.isNotEmpty) 'api_secret': secret.text,
        if (username.text.trim().isNotEmpty) 'username': username.text.trim(),
        if (password.text.isNotEmpty) 'password': password.text,
      };
      if (credentials.isEmpty) throw Exception('Enter at least one credential value.');
      await call('save_connection', {'connection_id': connection['id'],
        'provider': connection['provider'], 'connection_mode': connection['connection_mode'],
        'external_property_id': connection['external_property_id'], 'credentials': credentials});
      await load();
    }
    key.dispose(); secret.dispose(); username.dispose(); password.dispose();
  }

  @override
  Widget build(BuildContext context)=>Scaffold(
    appBar:AppBar(title:const Text('Hotel Channel Manager'),actions:[IconButton(onPressed:busy?null:load,icon:const Icon(Icons.refresh))],
      bottom:TabBar(controller:tabs,isScrollable:true,tabs:const[Tab(text:'Channels'),Tab(text:'Reports'),Tab(text:'Sync & Recovery')])),
    body:Column(children:[if(busy)const LinearProgressIndicator(),if(error!=null)MaterialBanner(content:Text(error!),leading:const Icon(Icons.error_outline),actions:[TextButton(onPressed:()=>setState(()=>error=null),child:const Text('Dismiss'))]),Expanded(child:TabBarView(controller:tabs,children:[channels(),reports(),recovery()]))]),
  );

  Widget channels(){
    final connections=config['connections'] as List? ?? [];
    final mappings=config['mappings'] as List? ?? [];
    final rateMappings=config['rate_mappings'] as List? ?? [];
    return ListView(padding:const EdgeInsets.all(12),children:[
      panel('Add OTA channel',[
        DropdownButtonFormField<String>(initialValue:provider,decoration:const InputDecoration(labelText:'Provider'),items:const[DropdownMenuItem(value:'booking_com',child:Text('Booking.com')),DropdownMenuItem(value:'expedia',child:Text('Expedia')),DropdownMenuItem(value:'agoda',child:Text('Agoda'))],onChanged:busy?null:(v)=>setState(()=>provider=v??provider)),
        DropdownButtonFormField<String>(initialValue:mode,decoration:const InputDecoration(labelText:'Connection mode'),items:const[DropdownMenuItem(value:'mock',child:Text('Mock adapter (not live)')),DropdownMenuItem(value:'sandbox',child:Text('Sandbox'))],onChanged:busy?null:(v)=>setState(()=>mode=v??mode)),
        TextField(controller:property,decoration:const InputDecoration(labelText:'External property ID')),
        Align(alignment:Alignment.centerRight,child:FilledButton(onPressed:busy?null:()=>run(()async{if(property.text.trim().isEmpty)throw Exception('Enter external property ID');await call('save_connection',{'provider':provider,'connection_mode':mode,'external_property_id':property.text.trim()});final v=await call('list');if(mounted)setState(()=>data['configuration']=v);}),child:const Text('Save channel'))),
        const Text('Provider credentials are encrypted by the server. Live activation stays locked until partner authorization and sandbox certification are verified.'),
      ]),
      panel('Connected channels',connections.isEmpty ? [empty('No channels configured.') ] :connections.map((raw){
        final c=Map<String,dynamic>.from(raw as Map);final id=c['id'].toString();
        final authRows=(config['authorizations'] as List? ?? []).where((dynamic item) { if (item is! Map) return false; return item['connection_id'] == id; }).toList();
        final auth=authRows.isEmpty ? <String,dynamic>{} : Map<String,dynamic>.from(authRows.first as Map);
        return ExpansionTile(
          title: Text(c['provider'].toString()+' · '+c['connection_mode'].toString()),
          subtitle: Text(c['status'].toString()+' · '+(c['external_property_id']??'No property ID').toString()+' · Auth: '+(auth['authorization_status']??'not_authorized').toString()+' · Sandbox: '+(auth['sandbox_status']??'not_tested').toString()),
          children: [
            Wrap(spacing: 8, runSpacing: 8, children: [
              OutlinedButton.icon(onPressed: busy ? null : () => run(() => editCredentials(c)), icon: const Icon(Icons.key), label: const Text('Credentials')),
              OutlinedButton.icon(onPressed: busy ? null : () => run(() => editRoomMapping(id)), icon: const Icon(Icons.meeting_room), label: const Text('Map rooms')),
              OutlinedButton.icon(onPressed: busy ? null : () => run(() => editRateMapping(id)), icon: const Icon(Icons.price_change), label: const Text('Map rates')),
              OutlinedButton.icon(onPressed: busy ? null : () => run(() => editInventory(id)), icon: const Icon(Icons.inventory), label: const Text('Inventory')),
              OutlinedButton.icon(onPressed: busy ? null : () => run(() => editRates(id)), icon: const Icon(Icons.payments), label: const Text('Rate calendar')),
              OutlinedButton.icon(onPressed: busy ? null : () => run(() async { await call('test_connection', {'connection_id': id}); await reloadData(); }), icon: const Icon(Icons.sync), label: const Text('Test')),
              if (auth['authorization_status']=='authorized' && auth['sandbox_status']=='passed') OutlinedButton.icon(onPressed: busy ? null : () => run(() async { await call('activate_live', {'connection_id': id}); await reloadData(); }), icon: const Icon(Icons.verified_user), label: const Text('Activate live')), 
            ]),
          ],
        ));
      }).toList()),
      panel('OTA mapping coverage',[Text('Room type mappings: '+mappings.length.toString()),Text('Rate plan mappings: '+rateMappings.length.toString()),...mappings.take(20).map((raw){final m=Map<String,dynamic>.from(raw as Map);return ListTile(dense:true,title:Text((m['external_room_type_name']??m['external_room_type_id']).toString()),subtitle:Text('Room type '+(m['room_type_id']??'—').toString()));}),...rateMappings.take(20).map((raw){final m=Map<String,dynamic>.from(raw as Map);return ListTile(dense:true,title:Text((m['external_rate_plan_name']??m['external_rate_plan_id']).toString()),subtitle:Text('Tariff '+(m['tariff_id']??'—').toString()));})]),
      panel('Central inventory and rates',[const Text('Room allotments, stop-sell, restrictions, rate calendars and mapping changes are processed by the shared Channel Manager service. Inventory reconciliation and retry controls are available in Sync & Recovery.')]),
    ]);
  }

  Widget reports(){
    final channels=report['channels'] as List? ?? [];final forecasts=report['forecast'] as List? ?? [];
    return ListView(padding:const EdgeInsets.all(12),children:[
      panel('Revenue and occupancy intelligence',[
        Row(children:[Expanded(child:TextField(controller:from,decoration:const InputDecoration(labelText:'From (YYYY-MM-DD)'))),const SizedBox(width:8),Expanded(child:TextField(controller:to,decoration:const InputDecoration(labelText:'To (YYYY-MM-DD)')))]),
        Align(alignment:Alignment.centerRight,child:FilledButton(onPressed:busy?null:()=>run(()async{final v=await call('revenue_intelligence',{'from_date':from.text,'to_date':to.text});if(mounted)setState(()=>data['revenue']=v['report']??{});}),child:const Text('Run report'))),
        Wrap(spacing:6,runSpacing:6,children:[metric('Reservations',actual['reservations']??0),metric('Occupancy %',actual['occupancy_percent']??0),metric('ADR',actual['adr']??0),metric('RevPAR',actual['revpar']??0),metric('Room revenue',actual['room_revenue']??0),metric('Folio outstanding',actual['folio_outstanding']??0)]),
        Text('Cancelled: '+(actual['cancelled']??0).toString()+' · No-shows: '+(actual['no_shows']??0).toString()),
      ]),
      panel('Channel performance',channels.isEmpty ? [empty('No channel reservations in this period.') ] :channels.map((raw){final c=Map<String,dynamic>.from(raw as Map);return ListTile(title:Text((c['channel']??'Unknown').toString()),subtitle:Text((c['reservations']??0).toString()+' reservations · '+(c['room_nights']??0).toString()+' room nights'),trailing:Text((c['booked_revenue']??0).toString()));}).toList()),
      panel('Forecast estimates',forecasts.isEmpty ? [empty('No forecast data.') ] :forecasts.map((raw){final f=Map<String,dynamic>.from(raw as Map);return ListTile(title:Text((f['horizon_days']??'').toString()+' day estimate'),subtitle:Text('Occupancy '+(f['estimated_occupancy_percent']??0).toString()+'% · ADR '+(f['estimated_adr']??0).toString()),trailing:Text((f['estimated_room_revenue']??0).toString()));}).toList()),
    ]);
  }

  Widget recovery(){
    final history=data['history'] as Map? ?? const{};final events=history['events'] as List? ?? [];
    final syncJobs=history['jobs'] as List? ?? [];final providerRuns=config['provider_runs'] as List? ?? [];final logs=config['logs'] as List? ?? [];
    final conflicts=rows('conflicts');final jobs=rows('availability');final rateJobs=rows('rateJobs');
    return ListView(padding:const EdgeInsets.all(12),children:[
      panel('Inventory reconciliation',[const Text('Compare central inventory with hotel reservations and room allocation.'),FilledButton.icon(onPressed:busy?null:()=>run(()async{await call('reconcile_inventory',{'start_date':date(DateTime.now()),'days':90});await refresh('conflicts','inventory_conflicts','conflicts');}),icon:const Icon(Icons.compare_arrows),label:const Text('Reconcile next 90 days'))]),
      panel('Reservation event queue',events.isEmpty ? [empty('No channel events.') ] :events.take(80).map((raw){final e=Map<String,dynamic>.from(raw as Map);final id=e['id'].toString();return ListTile(title:Text(e['event_type'].toString()+' · '+e['status'].toString()),subtitle:Text((e['last_error']??e['received_at']??'').toString()),trailing:e['status']=='failed'?IconButton(icon:const Icon(Icons.replay),onPressed:busy?null:()=>run(()async{await call('retry_event',{'event_id':id});final v=await call('sync_history');if(mounted)setState(()=>data['history']=v);})):null);}).toList()),
      panel('Durable reservation sync jobs',syncJobs.isEmpty ? [empty('No reservation sync jobs.') ] :syncJobs.take(80).map((raw){final j=Map<String,dynamic>.from(raw as Map);return ListTile(leading:Icon(j['status']=='succeeded'?Icons.check_circle_outline:Icons.sync_problem),title:Text(j['status'].toString()+' · '+(j['event_id']??'').toString()),subtitle:Text((j['last_error']??j['next_attempt_at']??'').toString()));}).toList()),
      panel('Provider adapter runs',providerRuns.isEmpty ? [empty('No provider adapter runs have been recorded.') ] :providerRuns.take(80).map((raw){final r=Map<String,dynamic>.from(raw as Map);return ListTile(leading:Icon(r['status']=='succeeded'?Icons.check_circle_outline:Icons.cloud_sync_outlined),title:Text(r['provider'].toString()+' · '+r['operation'].toString()),subtitle:Text(r['execution_mode'].toString()+' · '+r['status'].toString()+' · '+(r['error_message']??r['error_code']??'').toString()));}).toList()),
      panel('Channel event logs',logs.isEmpty ? [empty('No channel logs recorded.') ] :logs.take(80).map((raw){final l=Map<String,dynamic>.from(raw as Map);return ListTile(leading:Icon(l['status']=='success'?Icons.check_circle_outline:Icons.info_outline),title:Text(l['provider'].toString()+' · '+l['event_type'].toString()),subtitle:Text(l['status'].toString()+' · '+l['message'].toString()));}).toList()),
      panel('Inventory conflicts',conflicts.isEmpty ? [empty('No open conflicts.') ] :conflicts.map((raw){final c=Map<String,dynamic>.from(raw as Map);final id=c['id'].toString();return ListTile(title:Text((c['conflict_type']??'Inventory conflict').toString()),subtitle:Text((c['description']??'Review required').toString()),trailing:IconButton(icon:const Icon(Icons.task_alt),tooltip:'Resolve',onPressed:busy?null:()=>run(()async{await call('resolve_conflict',{'conflict_id':id});await refresh('conflicts','inventory_conflicts','conflicts');})));}).toList()),
      panel('Rate publication queue',rateJobs.isEmpty ? [empty('No queued rate updates.') ] :rateJobs.map((raw){final j=Map<String,dynamic>.from(raw as Map);final id=j['id'].toString();return ListTile(title:Text(j['status'].toString()+' · '+(j['stay_date']??'').toString()),subtitle:Text((j['last_error']??j['tariff_id']??'').toString()),trailing:['retry','dead_letter','blocked'].contains(j['status'])?IconButton(icon:const Icon(Icons.replay),onPressed:busy?null:()=>run(()async{await call('retry_rate',{'job_id':id});await refresh('rateJobs','rate_queue','jobs');})):null);}).toList()),
      panel('Availability delivery queue',jobs.isEmpty ? [empty('No queued availability updates.') ] :jobs.map((raw){final j=Map<String,dynamic>.from(raw as Map);final id=j['id'].toString();return ListTile(title:Text(j['status'].toString()+' · '+(j['stay_date']??'').toString()),subtitle:Text((j['last_error']??j['room_type_id']??'').toString()),trailing:['retry','dead_letter'].contains(j['status'])?IconButton(icon:const Icon(Icons.replay),onPressed:busy?null:()=>run(()async{await call('retry_availability',{'job_id':id});await refresh('availability','availability_queue','jobs');})):null);}).toList()),
    ]);
  }
}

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
    final v=await Future.wait([call('list'),call('sync_history'),call('inventory_conflicts'),call('availability_queue'),call('revenue_intelligence',{'from_date':from.text,'to_date':to.text})]);
    if(!mounted)return;
    setState(()=>data={'configuration':v[0],'history':v[1],'conflicts':v[2]['conflicts']??[],'availability':v[3]['jobs']??[],'revenue':v[4]['report']??{}});
  });
  Future<void> refresh(String key,String action,String resultKey)async{final v=await call(action);if(mounted)setState(()=>data[key]=v[resultKey]??[]);}
  Map<String,dynamic> get config=>Map<String,dynamic>.from(data['configuration'] as Map? ?? const{});
  Map<String,dynamic> get report=>Map<String,dynamic>.from(data['revenue'] as Map? ?? const{});
  Map<String,dynamic> get actual=>Map<String,dynamic>.from(report['actual'] as Map? ?? const{});
  List<dynamic> rows(String key)=>data[key] is List?data[key] as List:const[];
  Widget panel(String title,List<Widget> children)=>Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(title,style:Theme.of(context).textTheme.titleMedium),const SizedBox(height:8),...children])));
  Widget metric(String label,Object? value)=>SizedBox(width:145,child:Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(value.toString(),style:Theme.of(context).textTheme.titleLarge),Text(label)]))));
  Widget empty(String value)=>Padding(padding:const EdgeInsets.all(10),child:Text(value));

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
        DropdownButtonFormField<String>(initialValue:mode,decoration:const InputDecoration(labelText:'Connection mode'),items:const[DropdownMenuItem(value:'mock',child:Text('Mock adapter (not live)')),DropdownMenuItem(value:'sandbox',child:Text('Sandbox')),DropdownMenuItem(value:'live',child:Text('Live — authorization required'))],onChanged:busy?null:(v)=>setState(()=>mode=v??mode)),
        TextField(controller:property,decoration:const InputDecoration(labelText:'External property ID')),
        Align(alignment:Alignment.centerRight,child:FilledButton(onPressed:busy?null:()=>run(()async{if(property.text.trim().isEmpty)throw Exception('Enter external property ID');await call('save_connection',{'provider':provider,'connection_mode':mode,'external_property_id':property.text.trim()});final v=await call('list');if(mounted)setState(()=>data['configuration']=v);}),child:const Text('Save channel'))),
        const Text('Provider credentials must be managed by the secure integration service, not stored on this device.'),
      ]),
      panel('Connected channels',connections.isEmpty?[empty('No channels configured.')]:connections.map((raw){
        final c=Map<String,dynamic>.from(raw as Map);final id=c['id'].toString();
        return ListTile(contentPadding:EdgeInsets.zero,title:Text(c['provider'].toString()+' · '+c['connection_mode'].toString()),subtitle:Text(c['status'].toString()+' · '+(c['external_property_id']??'No property ID').toString()),trailing:IconButton(icon:const Icon(Icons.sync),tooltip:'Test connection',onPressed:busy?null:()=>run(()async{await call('test_connection',{'connection_id':id});final v=await call('list');if(mounted)setState(()=>data['configuration']=v);})));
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
      panel('Channel performance',channels.isEmpty?[empty('No channel reservations in this period.')]:channels.map((raw){final c=Map<String,dynamic>.from(raw as Map);return ListTile(title:Text((c['channel']??'Unknown').toString()),subtitle:Text((c['reservations']??0).toString()+' reservations · '+(c['room_nights']??0).toString()+' room nights'),trailing:Text((c['booked_revenue']??0).toString()));}).toList()),
      panel('Forecast estimates',forecasts.isEmpty?[empty('No forecast data.')]:forecasts.map((raw){final f=Map<String,dynamic>.from(raw as Map);return ListTile(title:Text((f['horizon_days']??'').toString()+' day estimate'),subtitle:Text('Occupancy '+(f['estimated_occupancy_percent']??0).toString()+'% · ADR '+(f['estimated_adr']??0).toString()),trailing:Text((f['estimated_room_revenue']??0).toString()));}).toList()),
    ]);
  }

  Widget recovery(){
    final history=data['history'] as Map? ?? const{};final events=history['events'] as List? ?? [];
    final conflicts=rows('conflicts');final jobs=rows('availability');
    return ListView(padding:const EdgeInsets.all(12),children:[
      panel('Inventory reconciliation',[const Text('Compare central inventory with hotel reservations and room allocation.'),FilledButton.icon(onPressed:busy?null:()=>run(()async{await call('reconcile_inventory',{'start_date':date(DateTime.now()),'days':90});await refresh('conflicts','inventory_conflicts','conflicts');}),icon:const Icon(Icons.compare_arrows),label:const Text('Reconcile next 90 days'))]),
      panel('Reservation event queue',events.isEmpty?[empty('No channel events.')]:events.take(80).map((raw){final e=Map<String,dynamic>.from(raw as Map);final id=e['id'].toString();return ListTile(title:Text(e['event_type'].toString()+' · '+e['status'].toString()),subtitle:Text((e['last_error']??e['received_at']??'').toString()),trailing:e['status']=='failed'?IconButton(icon:const Icon(Icons.replay),onPressed:busy?null:()=>run(()async{await call('retry_event',{'event_id':id});final v=await call('sync_history');if(mounted)setState(()=>data['history']=v);})):null);}).toList()),
      panel('Inventory conflicts',conflicts.isEmpty?[empty('No open conflicts.')]:conflicts.map((raw){final c=Map<String,dynamic>.from(raw as Map);final id=c['id'].toString();return ListTile(title:Text((c['conflict_type']??'Inventory conflict').toString()),subtitle:Text((c['description']??'Review required').toString()),trailing:IconButton(icon:const Icon(Icons.task_alt),tooltip:'Resolve',onPressed:busy?null:()=>run(()async{await call('resolve_conflict',{'conflict_id':id});await refresh('conflicts','inventory_conflicts','conflicts');})));}).toList()),
      panel('Availability delivery queue',jobs.isEmpty?[empty('No queued availability updates.')]:jobs.map((raw){final j=Map<String,dynamic>.from(raw as Map);final id=j['id'].toString();return ListTile(title:Text(j['status'].toString()+' · '+(j['stay_date']??'').toString()),subtitle:Text((j['last_error']??j['room_type_id']??'').toString()),trailing:['retry','dead_letter'].contains(j['status'])?IconButton(icon:const Icon(Icons.replay),onPressed:busy?null:()=>run(()async{await call('retry_availability',{'job_id':id});await refresh('availability','availability_queue','jobs');})):null);}).toList()),
    ]);
  }
}

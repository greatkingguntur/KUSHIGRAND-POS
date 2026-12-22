// ignore: deprecated_member_use
import 'dart:math';
import 'package:flutter/material.dart';
import '../services/hotel_housekeeping_outbox.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

/// Native housekeeping dispatch and inspection-gated room readiness.
class HotelHousekeepingPage extends StatefulWidget {
  const HotelHousekeepingPage({super.key,required this.hotelId});
  final String hotelId;
  @override State<HotelHousekeepingPage> createState()=>_HotelHousekeepingPageState();
}
class _HotelHousekeepingPageState extends State<HotelHousekeepingPage>{
  final db=sb.Supabase.instance.client;
  bool loading=true; String? error;
  List<Map<String,dynamic>> tasks=[],rooms=[],staff=[],inspections=[],supplies=[],linenItems=[];
  String _newId(){final r=Random.secure();final b=List<int>.generate(16,(_)=>r.nextInt(256));b[6]=(b[6]&0x0f)|0x40;b[8]=(b[8]&0x3f)|0x80;final h=b.map((v)=>v.toRadixString(16).padLeft(2,'0')).join();return '${h.substring(0,8)}-${h.substring(8,12)}-${h.substring(12,16)}-${h.substring(16,20)}-${h.substring(20)}';}
  @override void initState(){super.initState();load();}
  Future<void> load() async {
    setState(()=>loading=true);
    try{
      await HotelHousekeepingOutbox.instance.drain(db,widget.hotelId);
      final r=await Future.wait([
        db.from('hotel_housekeeping_tasks').select('*').eq('hotel_id',widget.hotelId).order('created_at',ascending:false),
        db.from('hotel_rooms').select('id,room_number,operational_status,housekeeping_status').eq('hotel_id',widget.hotelId).eq('is_active',true).order('room_number'),
        db.from('hotel_staff_profiles').select('id,display_name').eq('hotel_id',widget.hotelId),
        db.from('hotel_housekeeping_inspections').select('*').eq('hotel_id',widget.hotelId).order('inspected_at',ascending:false).limit(60),
        db.from('hotel_housekeeping_supplies').select('id,item_name,unit_name,on_hand,reorder_level').eq('hotel_id',widget.hotelId).eq('is_active',true),
        db.from('hotel_linen_items').select('id,item_name,item_code,unit_name,on_hand,reorder_level').eq('hotel_id',widget.hotelId).eq('is_active',true),
      ]);
      if(!mounted)return; setState((){
        tasks=List<Map<String,dynamic>>.from(r[0] as List); rooms=List<Map<String,dynamic>>.from(r[1] as List);
        staff=List<Map<String,dynamic>>.from(r[2] as List); inspections=List<Map<String,dynamic>>.from(r[3] as List);
        supplies=List<Map<String,dynamic>>.from(r[4] as List); linenItems=List<Map<String,dynamic>>.from(r[5] as List); loading=false;error=null;
      });
    }catch(e){if(mounted)setState(() { loading=false; error=e.toString(); });}
  }
  String room(String? id){final x=rooms.where((r)=>r['id']==id).firstOrNull;return x==null?'Room': 'Room ${x['room_number']}';}
  String staffName(String? id){final x=staff.where((s)=>s['id']==id).firstOrNull;return x?['display_name']?.toString()??'Unassigned';}
  int count(bool Function(Map<String,dynamic>) f)=>tasks.where(f).length;
  void msg(String s){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(s)));}
  Future<void> create() async{
    if(rooms.isEmpty){msg('Create rooms before adding housekeeping tasks.');return;}
    String roomId=rooms.first['id'].toString(),type='cleaning',priority='normal';String? assigned;DateTime dueAt=DateTime.now().add(const Duration(hours:1));
    final title=TextEditingController(text:'Room cleaning'),notes=TextEditingController();
    final ok=await showDialog<bool>(context:context,builder:(c)=>StatefulBuilder(builder:(c,setD)=>AlertDialog(
      title:const Text('New housekeeping task'),content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        TextField(controller:title,decoration:const InputDecoration(labelText:'Task title')),
        DropdownButtonFormField<String>(initialValue:roomId,decoration:const InputDecoration(labelText:'Room'),items:rooms.map((r)=>DropdownMenuItem(value:r['id'].toString(),child:Text('Room ${r['room_number']}'))).toList(),onChanged:(v)=>setD(()=>roomId=v!)),
        DropdownButtonFormField<String>(initialValue:type,decoration:const InputDecoration(labelText:'Task type'),items:['cleaning','turnover','deep_clean','linen','other'].map((v)=>DropdownMenuItem(value:v,child:Text(v))).toList(),onChanged:(v)=>setD(()=>type=v!)),
        DropdownButtonFormField<String>(initialValue:priority,decoration:const InputDecoration(labelText:'Priority'),items:['low','normal','high','urgent'].map((v)=>DropdownMenuItem(value:v,child:Text(v))).toList(),onChanged:(v)=>setD(()=>priority=v!)),
        DropdownButtonFormField<String>(initialValue:assigned,decoration:const InputDecoration(labelText:'Assign staff'),items:[const DropdownMenuItem(value:null,child:Text('Unassigned')),...staff.map((s)=>DropdownMenuItem(value:s['id'].toString(),child:Text(s['display_name']?.toString()??'Staff')))],onChanged:(v)=>setD(()=>assigned=v)),
        ListTile(contentPadding:EdgeInsets.zero,title:const Text('Due date and time'),subtitle:Text(dueAt.toLocal().toString()),trailing:const Icon(Icons.schedule),onTap:()async{final d=await showDatePicker(context:c,initialDate:dueAt,minDate:DateTime.now().subtract(const Duration(days:1)),firstDate:DateTime.now().subtract(const Duration(days:1)),lastDate:DateTime.now().add(const Duration(days:365)));if(d==null)return;final t=await showTimePicker(context:c,initialTime:TimeOfDay.fromDateTime(dueAt));if(t!=null)setD(()=>dueAt=DateTime(d.year,d.month,d.day,t.hour,t.minute));}),
        TextField(controller:notes,decoration:const InputDecoration(labelText:'Notes')),
      ])),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Create'))])));
    if(ok!=true)return;
    final id=_newId();final values={'room_id':roomId,'task_type':type,'priority':priority,'title':title.text.trim(),'notes':notes.text.trim(),'assigned_staff_id':assigned,'status':assigned==null?'open':'assigned','due_at':dueAt.toUtc().toIso8601String()};
    try{await db.from('hotel_housekeeping_tasks').insert({'id':id,'hotel_id':widget.hotelId,...values});await load();}
    catch(e){await HotelHousekeepingOutbox.instance.enqueue(hotelId:widget.hotelId,operation:'insert',taskId:id,values:values);msg('Saved to the offline queue. It will sync automatically when the connection is restored.');setState(()=>loading=false);}
  }
  Future<void> assign(Map<String,dynamic> t)async{
    String? id=t['assigned_staff_id']?.toString();
    final ok=await showDialog<bool>(context:context,builder:(c)=>StatefulBuilder(builder:(c,setD)=>AlertDialog(title:const Text('Assign staff'),content:DropdownButtonFormField<String>(initialValue:id,items:[const DropdownMenuItem(value:null,child:Text('Unassigned')),...staff.map((s)=>DropdownMenuItem(value:s['id'].toString(),child:Text(s['display_name']?.toString()??'Staff')))],onChanged:(v)=>setD(()=>id=v)),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Save'))])));
    if(ok!=true)return;
    final values={'assigned_staff_id':id,'status':id==null?'open':'assigned'};
    try{await db.from('hotel_housekeeping_tasks').update(values).eq('id',t['id']).eq('hotel_id',widget.hotelId);await load();}catch(e){await HotelHousekeepingOutbox.instance.enqueue(hotelId:widget.hotelId,operation:'update',taskId:t['id'].toString(),values:values);msg('Assignment saved for retry when online.');}
  }
  Future<void> status(Map<String,dynamic> t,String next)async{
    final values={'status':next,'completed_at':next=='completed'?DateTime.now().toUtc().toIso8601String():null};
    try{await db.from('hotel_housekeeping_tasks').update(values).eq('id',t['id']).eq('hotel_id',widget.hotelId);await load();}
    catch(e){await HotelHousekeepingOutbox.instance.enqueue(hotelId:widget.hotelId,operation:'update',taskId:t['id'].toString(),values:values);msg('Task update saved for retry when online.');}
  }
  Future<void> inspect(Map<String,dynamic> t)async{
    const labels=['Bed and linen','Bathroom sanitised','Floor and surfaces clean','Amenities replenished','Fixtures and safety checked'];
    final checks=List<bool>.filled(labels.length,true);final notes=TextEditingController();String result='passed';
    final ok=await showDialog<bool>(context:context,builder:(c)=>StatefulBuilder(builder:(c,setD)=>AlertDialog(
      title:Text('Inspect ${room(t['room_id']?.toString())}'),content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        for(var i=0;i<labels.length;i++)CheckboxListTile(contentPadding:EdgeInsets.zero,title:Text(labels[i]),value:checks[i],onChanged:(v)=>setD(()=>checks[i]=v??false)),
        TextField(controller:notes,decoration:const InputDecoration(labelText:'Inspection notes')),
        SegmentedButton<String>(segments:const [ButtonSegment(value:'passed',label:Text('Pass')),ButtonSegment(value:'failed',label:Text('Fail'))],selected:{result},onSelectionChanged:(v)=>setD(()=>result=v.first)),
      ])),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Submit'))])));
    if(ok!=true)return;
    try{await db.rpc('hotel_submit_housekeeping_inspection',params:{'p_task_id':t['id'],'p_result':result,'p_checklist':[for(var i=0;i<labels.length;i++){'label':labels[i],'passed':checks[i]}],'p_notes':notes.text.trim().isEmpty?null:notes.text.trim()});msg(result=='passed'?'Inspection passed; server evaluated room readiness.':'Inspection failed; room remains unavailable.');await load();}
    catch(e){msg('Inspection failed: $e');}
  }
  Future<void> issueSupply()async{
    if(supplies.isEmpty||rooms.isEmpty){msg('No supplies or rooms are configured.');return;}
    String supply=supplies.first['id'].toString(),roomId=rooms.first['id'].toString();final qty=TextEditingController(text:'1');
    final ok=await showDialog<bool>(context:context,builder:(c)=>StatefulBuilder(builder:(c,setD)=>AlertDialog(title:const Text('Issue supplies'),content:Column(mainAxisSize:MainAxisSize.min,children:[
      DropdownButtonFormField<String>(initialValue:supply,items:supplies.map((s)=>DropdownMenuItem(value:s['id'].toString(),child:Text('${s['item_name']} · ${s['on_hand']}'))).toList(),onChanged:(v)=>setD(()=>supply=v!)),
      DropdownButtonFormField<String>(initialValue:roomId,items:rooms.map((r)=>DropdownMenuItem(value:r['id'].toString(),child:Text('Room ${r['room_number']}'))).toList(),onChanged:(v)=>setD(()=>roomId=v!)),
      TextField(controller:qty,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'Quantity')),
    ]),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Issue'))])));
    if(ok!=true)return;
    try{await db.rpc('hotel_record_housekeeping_supply_movement',params:{'p_supply_id':supply,'p_movement_type':'issue','p_quantity':double.parse(qty.text),'p_room_id':roomId,'p_reference_note':'Room replenishment','p_reference_type':'housekeeping'});await load();}
    catch(e){msg('Supply issue failed: $e');}
  }

  Future<void> moveLinen() async {
    if(linenItems.isEmpty||rooms.isEmpty){msg('Create linen stock items and rooms first.');return;}
    String itemId=linenItems.first['id'].toString(),roomId=rooms.first['id'].toString(),movement='issue';
    final qty=TextEditingController(text:'1'),note=TextEditingController();
    final ok=await showDialog<bool>(context:context,builder:(c)=>StatefulBuilder(builder:(c,setD)=>AlertDialog(
      title:const Text('Linen issue, return or loss'),content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        DropdownButtonFormField<String>(initialValue:itemId,items:linenItems.map((x)=>DropdownMenuItem(value:x['id'].toString(),child:Text('${x['item_name']} · stock ${x['on_hand']}'))).toList(),onChanged:(v)=>setD(()=>itemId=v!)),
        DropdownButtonFormField<String>(initialValue:roomId,items:rooms.map((x)=>DropdownMenuItem(value:x['id'].toString(),child:Text('Room ${x['room_number']}'))).toList(),onChanged:(v)=>setD(()=>roomId=v!)),
        DropdownButtonFormField<String>(initialValue:movement,decoration:const InputDecoration(labelText:'Movement'),items:const [DropdownMenuItem(value:'issue',child:Text('Issue to room')),DropdownMenuItem(value:'return',child:Text('Return from room')),DropdownMenuItem(value:'write_off',child:Text('Lost / damaged (write-off)'))],onChanged:(v)=>setD(()=>movement=v!)),
        TextField(controller:qty,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:const InputDecoration(labelText:'Quantity')),
        TextField(controller:note,decoration:const InputDecoration(labelText:'Reference / notes')),
      ])),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Save movement'))])));
    if(ok!=true)return;
    try{await db.rpc('hotel_record_linen_stock_movement',params:{'p_linen_item_id':itemId,'p_movement_type':movement,'p_quantity':double.parse(qty.text),'p_room_id':roomId,'p_reference_note':note.text.trim().isEmpty?null:note.text.trim(),'p_reference_type':'housekeeping'});msg('Linen movement recorded.');await load();}
    catch(e){msg('Linen movement failed: $e');}
  }
  @override Widget build(BuildContext context){
    final active=count((t)=>['open','assigned','in_progress','paused'].contains(t['status']));
    final overdue=count((t)=>['open','assigned','in_progress','paused'].contains(t['status'])&&t['due_at']!=null&&DateTime.tryParse(t['due_at'].toString())?.isBefore(DateTime.now())==true);
    return Scaffold(appBar:AppBar(title:const Text('Housekeeping & Room Readiness'),actions:[IconButton(onPressed:load,icon:const Icon(Icons.refresh))]),floatingActionButton:FloatingActionButton.extended(onPressed:create,icon:const Icon(Icons.add),label:const Text('New task')),
      body:loading?const Center(child:CircularProgressIndicator()):error!=null?Center(child:Column(mainAxisSize:MainAxisSize.min,children:[Text(error!),FilledButton(onPressed:load,child:const Text('Retry'))])):RefreshIndicator(onRefresh:load,child:ListView(padding:const EdgeInsets.fromLTRB(12,12,12,90),children:[
        Wrap(spacing:8,children:[_metric('Pending',active),_metric('Overdue',overdue),_metric('Completed',count((t)=>t['status']=='completed')),_metric('Inspections',inspections.length)]),
        Row(children:[Text('Room readiness',style:Theme.of(context).textTheme.titleLarge),const Spacer(),TextButton.icon(onPressed:issueSupply,icon:const Icon(Icons.inventory_2_outlined),label:const Text('Issue supplies'))]),
        Row(children:[Text('Linen ledger',style:Theme.of(context).textTheme.titleMedium),const Spacer(),TextButton.icon(onPressed:moveLinen,icon:const Icon(Icons.local_laundry_service_outlined),label:const Text('Issue / return / loss'))]),
        for(final l in linenItems)ListTile(dense:true,title:Text(l['item_name'].toString()),subtitle:Text('Stock ${l['on_hand']} ${l['unit_name']} · reorder ${l['reorder_level']}')),
        for(final r in rooms)Card(child:ListTile(leading:const Icon(Icons.bed_outlined),title:Text('Room ${r['room_number']}'),subtitle:Text('${r['housekeeping_status']??'unknown'} · ${r['operational_status']??'unknown'}'))),
        Text('Staff workload',style:Theme.of(context).textTheme.titleLarge),
        for(final s in staff)ListTile(leading:const Icon(Icons.person_outline),title:Text(s['display_name']?.toString()??'Staff'),subtitle:Text('${count((t)=>t['assigned_staff_id']==s['id']&&['open','assigned','in_progress','paused'].contains(t['status']))} active tasks')),
        Text('Alerts & escalation',style:Theme.of(context).textTheme.titleLarge),
        for(final t in tasks.where((t)=>['open','assigned','in_progress','paused'].contains(t['status'])&&t['due_at']!=null&&DateTime.tryParse(t['due_at'].toString())?.isBefore(DateTime.now())==true))
          Card(color:Theme.of(context).colorScheme.errorContainer,child:ListTile(leading:const Icon(Icons.warning_amber),title:Text('Overdue: ${t['title']}'),subtitle:Text('${room(t['room_id']?.toString())} · Assigned: ${staffName(t['assigned_staff_id']?.toString())}'),trailing:TextButton(onPressed:()=>assign(t),child:const Text('Reassign')))),
        Text('Task queue',style:Theme.of(context).textTheme.titleLarge),
        for(final t in tasks)Card(child:Padding(padding:const EdgeInsets.all(10),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text(t['title']?.toString()??'Task',style:Theme.of(context).textTheme.titleMedium),Text('${room(t['room_id']?.toString())} · ${t['task_type']} · ${t['priority']} · ${t['status']}'),Text('Assigned: ${staffName(t['assigned_staff_id']?.toString())}'),
          Wrap(children:[
            TextButton(onPressed:()=>assign(t),child:const Text('Assign')),
            if(['open','assigned','paused'].contains(t['status']))TextButton(onPressed:()=>status(t,'in_progress'),child:Text(t['status']=='paused'?'Resume':'Start')),
            if(t['status']=='in_progress')TextButton(onPressed:()=>status(t,'paused'),child:const Text('Pause')),
            if(['in_progress','paused'].contains(t['status']))TextButton(onPressed:()=>status(t,'completed'),child:const Text('Complete')),
            if(t['status']=='completed'&&['cleaning','turnover','deep_clean'].contains(t['task_type']))FilledButton.tonal(onPressed:()=>inspect(t),child:const Text('Supervisor inspect')),
            if(['completed','cancelled'].contains(t['status']))TextButton(onPressed:()=>status(t,'open'),child:const Text('Reopen')),
          ]),
        ]))),
        Text('Inspection history',style:Theme.of(context).textTheme.titleLarge),
        for(final i in inspections.take(15))ListTile(leading:Icon(i['result']=='passed'?Icons.verified_outlined:Icons.warning_amber),title:Text('${room(i['room_id']?.toString())} · ${i['result']}'),subtitle:Text(i['inspected_at']?.toString()??'')),
        if(supplies.isNotEmpty)...[Text('Supply stock',style:Theme.of(context).textTheme.titleLarge),for(final s in supplies)ListTile(title:Text(s['item_name'].toString()),subtitle:Text('On hand ${s['on_hand']} ${s['unit_name']} · reorder ${s['reorder_level']}'))],
      ])));
  }
  Widget _metric(String label,int n)=>SizedBox(width:155,child:Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text('$n',style:Theme.of(context).textTheme.titleLarge),Text(label)]))));
}

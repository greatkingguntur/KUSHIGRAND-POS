// These diagnostics are currently style-only lints in this large native form page.
// Keep the project-wide analyzer strict for all other files while these are
// cleaned up in a dedicated formatting pass.
// ignore_for_file: deprecated_member_use, unnecessary_cast, prefer_interpolation_to_compose_strings, curly_braces_in_flow_control_structures

import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

class HotelGuestCrmPage extends StatefulWidget {
  const HotelGuestCrmPage({super.key,required this.hotelId});
  final String hotelId;
  @override State<HotelGuestCrmPage> createState()=>_HotelGuestCrmPageState();
}
class _HotelGuestCrmPageState extends State<HotelGuestCrmPage> with SingleTickerProviderStateMixin {
  final db=sb.Supabase.instance.client;
  late final TabController tabs;
  bool loading=true,busy=false; String? error;
  List<Map<String,dynamic>> guests=[],staff=[],tags=[],cases=[],prefs=[],consents=[],assignments=[],summaries=[],timeline=[];
  String? timelineGuest; String timelineType='',timelineStatus='',caseStatus='',casePriority='',reportFilter='';
  final timelineSearch=TextEditingController(),reportSearch=TextEditingController();
  static const prefTypes=['room','dietary','accessibility','amenity','communication','other'];
  static const caseTypes=['complaint','request','compliment','service_recovery','incident','follow_up'];
  static const priorities=['low','normal','high','urgent'];
  static const statuses=['open','in_progress','waiting_guest','resolved','closed'];
  static const consentTypes=['marketing','email','sms','whatsapp','data_processing'];
  static const methods=['front_desk','website','email','phone','import','other'];
  String get userId=>db.auth.currentUser?.id??'';
  @override void initState(){super.initState();tabs=TabController(length:5,vsync:this);_load();}
  @override void dispose(){tabs.dispose();timelineSearch.dispose();reportSearch.dispose();super.dispose();}
  Future<List<Map<String,dynamic>>> _query(String table) async {
    final r=await db.from(table).select('*').eq('hotel_id',widget.hotelId);
    return (r as List).map((e)=>Map<String,dynamic>.from(e as Map)).toList();
  }
  Future<void> _load() async {
    setState(()=>loading=true);error=null;
    try {
      final r=await Future.wait([
        db.from('hotel_guests').select('id,full_name,phone,email,city,nationality,company_name,archived_at,merged_into_guest_id').eq('hotel_id',widget.hotelId),
        db.from('hotel_staff_profiles').select('id,full_name,department,employment_status').eq('hotel_id',widget.hotelId),
        _query('hotel_guest_tags'),_query('hotel_guest_service_cases'),_query('hotel_guest_preferences'),
        _query('hotel_guest_consents'),_query('hotel_guest_tag_assignments'),_query('hotel_guest_crm_summary'),
      ]);
      guests=(r[0] as List).map((e)=>Map<String,dynamic>.from(e as Map)).where((g)=>g['archived_at']==null&&g['merged_into_guest_id']==null).toList();
      staff=(r[1] as List).map((e)=>Map<String,dynamic>.from(e as Map)).where((s)=>s['employment_status']=='active').toList();
      tags=r[2] as List<Map<String,dynamic>>;cases=r[3] as List<Map<String,dynamic>>;
      prefs=r[4] as List<Map<String,dynamic>>;consents=r[5] as List<Map<String,dynamic>>;
      assignments=r[6] as List<Map<String,dynamic>>;summaries=r[7] as List<Map<String,dynamic>>;
      if(timelineGuest!=null)await _loadTimeline();
    }catch(e){error=e.toString();}
    if(mounted)setState(()=>loading=false);
  }
  Future<void> _act(Future<void> Function() fn,String success) async {
    if(busy)return;setState(()=>busy=true);
    try{await fn();await _load();if(mounted)_msg(success);}catch(e){if(mounted)_msg('Action failed: '+e.toString(),true);}
    if(mounted)setState(()=>busy=false);
  }
  void _msg(String s,[bool bad=false])=>ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(s),backgroundColor:bad?Theme.of(context).colorScheme.error:null));
  String _pretty(Object? v)=>(v??'').toString().replaceAll('_',' ').split(' ').map((s)=>s.isEmpty?s:s[0].toUpperCase()+s.substring(1)).join(' ');
  String _guest(Object? id){for(final g in guests){if(g['id'].toString()==id.toString())return g['full_name']??'Guest';}return 'Guest';}
  String _staff(Object? id){for(final s in staff){if(s['id'].toString()==id.toString())return s['full_name']??'Staff';}return 'Unassigned';}
  String _tag(Object? id){for(final t in tags){if(t['id'].toString()==id.toString())return t['name']??'Tag';}return 'Tag';}
  List<DropdownMenuItem<String>> _opts(List<String> values)=>values.map((v)=>DropdownMenuItem(value:v,child:Text(_pretty(v)))).toList();
  Widget _guestSelect(String? value,ValueChanged<String?> change)=>DropdownButtonFormField<String>(initialValue:value,isExpanded:true,decoration:const InputDecoration(labelText:'Guest',border:OutlineInputBorder()),items:guests.map((g)=>DropdownMenuItem(value:g['id'].toString(),child:Text(g['full_name']??'Guest'))).toList(),onChanged:change);
  Widget _panel(String title,Widget child,{List<Widget> actions=const[]})=>Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Row(children:[Expanded(child:Text(title,style:Theme.of(context).textTheme.titleMedium)),...actions]),const SizedBox(height:8),child])));
  Future<void> _loadTimeline() async {
    if(timelineGuest==null)return;
    try{
      var q=db.from('hotel_guest_timeline').select('*').eq('hotel_id',widget.hotelId).eq('guest_id',timelineGuest!);
      if(timelineType.isNotEmpty)q=q.eq('event_type',timelineType);
      if(timelineStatus.isNotEmpty)q=q.eq('status',timelineStatus);
      final r=await q.order('event_at',ascending:false).limit(250);
      final term=timelineSearch.text.toLowerCase();
      timeline=(r as List).map((e)=>Map<String,dynamic>.from(e as Map)).where((e)=>term.isEmpty||(e['title'].toString()+' '+e['description'].toString()).toLowerCase().contains(term)).toList();
    }catch(e){if(mounted)_msg('Timeline failed: '+e.toString(),true);}
    if(mounted)setState((){});
  }
  Future<void> _preference() async {
    if(guests.isEmpty)return;String gid=guests.first['id'].toString(),type='room';
    final val=TextEditingController(),notes=TextEditingController();
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,refresh)=>AlertDialog(title:const Text('Add guest preference'),content:Column(mainAxisSize:MainAxisSize.min,children:[
      _guestSelect(gid,(v)=>refresh(()=>gid=v??gid)),
      DropdownButtonFormField<String>(initialValue:type,decoration:const InputDecoration(labelText:'Type'),items:_opts(prefTypes),onChanged:(v)=>refresh(()=>type=v??type)),
      TextField(controller:val,maxLength:240,decoration:const InputDecoration(labelText:'Preference *')),
      TextField(controller:notes,decoration:const InputDecoration(labelText:'Notes')),
    ]),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(ctx,val.text.trim().isNotEmpty),child:const Text('Save'))])));
    if(ok==true)await _act(()async{await db.from('hotel_guest_preferences').insert({'hotel_id':widget.hotelId,'guest_id':gid,'preference_type':type,'preference_value':val.text.trim(),'notes':notes.text.trim().isEmpty?null:notes.text.trim(),'created_by':userId});},'Preference saved.');
    val.dispose();notes.dispose();
  }
  Future<void> _newCase() async {
    if(guests.isEmpty)return;String gid=guests.first['id'].toString(),cat='complaint',priority='normal';String? assignee;
    final subject=TextEditingController(),description=TextEditingController(),follow=TextEditingController();
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,refresh)=>AlertDialog(title:const Text('New complaint / service case'),content:SizedBox(width:500,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
      _guestSelect(gid,(v)=>refresh(()=>gid=v??gid)),
      DropdownButtonFormField<String>(initialValue:cat,decoration:const InputDecoration(labelText:'Category'),items:_opts(caseTypes),onChanged:(v)=>refresh(()=>cat=v??cat)),
      DropdownButtonFormField<String>(initialValue:priority,decoration:const InputDecoration(labelText:'Priority'),items:_opts(priorities),onChanged:(v)=>refresh(()=>priority=v??priority)),
      DropdownButtonFormField<String>(initialValue:assignee,decoration:const InputDecoration(labelText:'Assign staff'),items:[const DropdownMenuItem<String>(value:null,child:Text('Unassigned')),...staff.map((s)=>DropdownMenuItem(value:s['id'].toString(),child:Text(s['full_name']??'Staff')))],onChanged:(v)=>refresh(()=>assignee=v)),
      TextField(controller:subject,maxLength:160,decoration:const InputDecoration(labelText:'Subject *')),
      TextField(controller:description,minLines:3,maxLines:5,maxLength:5000,decoration:const InputDecoration(labelText:'Description *')),
      TextField(controller:follow,decoration:const InputDecoration(labelText:'Follow-up time (ISO date/time)')),
    ]))),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(ctx,subject.text.trim().length>=3&&description.text.trim().length>=3),child:const Text('Create'))])));
    if(ok==true)await _act(()async{
      final now=DateTime.now().toUtc(),suffix=Random.secure().nextInt(0xffffff).toRadixString(16).padLeft(6,'0').toUpperCase();
      await db.from('hotel_guest_service_cases').insert({'hotel_id':widget.hotelId,'guest_id':gid,'case_number':'CRM-'+now.toIso8601String().substring(0,10).replaceAll('-','')+'-'+suffix,'category':cat,'priority':priority,'subject':subject.text.trim(),'description':description.text.trim(),'assigned_staff_id':assignee,'follow_up_at':DateTime.tryParse(follow.text.trim())?.toUtc().toIso8601String(),'created_by':userId});
    },'Service case created.');
    subject.dispose();description.dispose();follow.dispose();
  }
  Future<void> _editCase(Map<String,dynamic> c) async {
    String status=c['status']??'open',priority=c['priority']??'normal';String? assignee=c['assigned_staff_id']?.toString();final resolution=TextEditingController(text:c['resolution_notes']??'');
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,refresh)=>AlertDialog(title:Text('Update '+c['case_number']),content:Column(mainAxisSize:MainAxisSize.min,children:[
      DropdownButtonFormField<String>(initialValue:status,decoration:const InputDecoration(labelText:'Status'),items:_opts(statuses),onChanged:(v)=>refresh(()=>status=v??status)),
      DropdownButtonFormField<String>(initialValue:priority,decoration:const InputDecoration(labelText:'Priority'),items:_opts(priorities),onChanged:(v)=>refresh(()=>priority=v??priority)),
      DropdownButtonFormField<String>(initialValue:assignee,decoration:const InputDecoration(labelText:'Assigned staff'),items:[const DropdownMenuItem<String>(value:null,child:Text('Unassigned')),...staff.map((s)=>DropdownMenuItem(value:s['id'].toString(),child:Text(s['full_name']??'Staff')))],onChanged:(v)=>refresh(()=>assignee=v)),
      TextField(controller:resolution,maxLines:3,decoration:const InputDecoration(labelText:'Resolution / recovery notes')),
    ]),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Save'))])));
    if(ok==true)await _act(()async{final now=DateTime.now().toUtc().toIso8601String();await db.from('hotel_guest_service_cases').update({'status':status,'priority':priority,'assigned_staff_id':assignee,'resolution_notes':resolution.text.trim().isEmpty?null:resolution.text.trim(),'resolved_at':{'resolved','closed'}.contains(status)?now:null,'closed_at':status=='closed'?now:null,'updated_at':now}).eq('hotel_id',widget.hotelId).eq('id',c['id']);},'Case updated.');
    resolution.dispose();
  }
  Future<void> _createTag() async {final c=TextEditingController();final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(title:const Text('Create guest tag'),content:TextField(controller:c,maxLength:48),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(ctx,c.text.trim().isNotEmpty),child:const Text('Create'))]));if(ok==true)await _act(()async{await db.from('hotel_guest_tags').insert({'hotel_id':widget.hotelId,'name':c.text.trim()});},'Tag created.');c.dispose();}
  Future<void> _assignTag() async {
    if(guests.isEmpty||tags.isEmpty)return;String gid=guests.first['id'].toString(),tid=tags.first['id'].toString();
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,refresh)=>AlertDialog(title:const Text('Assign tag'),content:Column(mainAxisSize:MainAxisSize.min,children:[
      _guestSelect(gid,(v)=>refresh(()=>gid=v??gid)),
      DropdownButtonFormField<String>(initialValue:tid,decoration:const InputDecoration(labelText:'Tag'),items:tags.map((t)=>DropdownMenuItem(value:t['id'].toString(),child:Text(t['name']??'Tag'))).toList(),onChanged:(v)=>refresh(()=>tid=v??tid)),
    ]),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Assign'))])));
    if(ok==true)await _act(()async{await db.from('hotel_guest_tag_assignments').upsert({'hotel_id':widget.hotelId,'guest_id':gid,'tag_id':tid,'assigned_by':userId},onConflict:'hotel_id,guest_id,tag_id');},'Tag assigned.');
  }
  Future<void> _removeTag(Map<String,dynamic> a)=>_act(()async{await db.from('hotel_guest_tag_assignments').delete().eq('hotel_id',widget.hotelId).eq('guest_id',a['guest_id']).eq('tag_id',a['tag_id']);},'Tag removed.');
  Future<void> _consent() async {
    if(guests.isEmpty)return;String gid=guests.first['id'].toString(),type='marketing',status='granted',method='front_desk';final notes=TextEditingController();
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,refresh)=>AlertDialog(title:const Text('Record consent decision'),content:Column(mainAxisSize:MainAxisSize.min,children:[
      _guestSelect(gid,(v)=>refresh(()=>gid=v??gid)),
      DropdownButtonFormField<String>(initialValue:type,decoration:const InputDecoration(labelText:'Consent type'),items:_opts(consentTypes),onChanged:(v)=>refresh(()=>type=v??type)),
      DropdownButtonFormField<String>(initialValue:status,decoration:const InputDecoration(labelText:'Decision'),items:const[DropdownMenuItem(value:'granted',child:Text('Granted')),DropdownMenuItem(value:'withdrawn',child:Text('Withdrawn'))],onChanged:(v)=>refresh(()=>status=v??status)),
      DropdownButtonFormField<String>(initialValue:method,decoration:const InputDecoration(labelText:'Capture method'),items:_opts(methods),onChanged:(v)=>refresh(()=>method=v??method)),
      TextField(controller:notes,maxLines:3,decoration:const InputDecoration(labelText:'Notes')),
    ]),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Record'))])));
    if(ok==true)await _act(()async{await db.from('hotel_guest_consents').insert({'hotel_id':widget.hotelId,'guest_id':gid,'consent_type':type,'consent_status':status,'capture_method':method,'notes':notes.text.trim().isEmpty?null:notes.text.trim(),'captured_by':userId});},'Consent event recorded. Earlier consent history is preserved.');
    notes.dispose();
  }
  List<Map<String,dynamic>> get _reports {
    final term=reportSearch.text.toLowerCase();
    final vip=assignments.where((a)=>_tag(a['tag_id']).toLowerCase()=='vip').map((a)=>a['guest_id'].toString()).toSet();
    final open=cases.where((c)=>!{'resolved','closed'}.contains(c['status'])).map((c)=>c['guest_id'].toString()).toSet();
    return summaries.where((s){
      final text=(s['full_name'].toString()+' '+s['city'].toString()+' '+s['nationality'].toString()+' '+s['company_name'].toString()).toLowerCase();
      if(term.isNotEmpty&&!text.contains(term))return false;
      if(reportFilter=='vip'&&!vip.contains(s['guest_id'].toString()))return false;
      if(reportFilter=='repeat'&&((s['lifetime_stay_count'] as num?)?.toInt()??0)<2)return false;
      if(reportFilter=='open_cases'&&!open.contains(s['guest_id'].toString()))return false;
      return true;
    }).toList()..sort((a,b)=>((b['lifetime_spend'] as num?)??0).compareTo((a['lifetime_spend'] as num?)??0));
  }
  Future<void> _export() async {
    const cols=['full_name','city','nationality','company_name','lifetime_stay_count','lifetime_nights','lifetime_spend','last_checkout_at','active_reservations'];
    String cell(Object? v)=>'"'+(v??'').toString().replaceAll('"','""')+'"';
    final csv=([cols.join(',')]+_reports.map((r)=>cols.map((c)=>cell(r[c])).join(',')).toList()).join('\r\n');
    await Clipboard.setData(ClipboardData(text:csv));if(mounted)_msg('CRM report copied to clipboard.');
  }
  Widget _timelineView()=>ListView(padding:const EdgeInsets.all(12),children:[
    _panel('Guest activity timeline',Column(children:[
      _guestSelect(timelineGuest,(v){setState(()=>timelineGuest=v);_loadTimeline();}),
      TextField(controller:timelineSearch,decoration:const InputDecoration(labelText:'Search timeline',prefixIcon:Icon(Icons.search)),onChanged:(_)=>_loadTimeline()),
      DropdownButtonFormField<String>(initialValue:timelineType,decoration:const InputDecoration(labelText:'Activity type'),items:[const DropdownMenuItem(value:'',child:Text('All activity')),..._opts(['reservation','check_in','check_out','room','preference','service_case','tag','consent'])],onChanged:(v){timelineType=v??'';_loadTimeline();}),
      DropdownButtonFormField<String>(initialValue:timelineStatus,decoration:const InputDecoration(labelText:'Status'),items:[const DropdownMenuItem(value:'',child:Text('All statuses')),..._opts(['open','in_progress','resolved','closed','granted','withdrawn'])],onChanged:(v){timelineStatus=v??'';_loadTimeline();}),
      Align(alignment:Alignment.centerRight,child:TextButton(onPressed:_loadTimeline,child:const Text('Refresh timeline'))),
    ])),
    if(timelineGuest==null)const Card(child:Padding(padding:EdgeInsets.all(16),child:Text('Select a guest to view reservations, stays, room activity, preferences, cases, tags and consent history.')))
    else if(timeline.isEmpty)const Card(child:Padding(padding:EdgeInsets.all(16),child:Text('No matching activity.')))
    else ...timeline.map((e)=>Card(child:ListTile(leading:const Icon(Icons.history),title:Text(e['title']??_pretty(e['event_type'])),subtitle:Text((e['description']??'').toString()+'\n'+(e['event_at']??'').toString()),trailing:e['status']==null?null:Chip(label:Text(_pretty(e['status'])))))),
  ]);
  Widget _preferencesView()=>ListView(padding:const EdgeInsets.all(12),children:[
    _panel('Guest preferences',Column(children:[
      Align(alignment:Alignment.centerRight,child:IconButton(onPressed:_preference,icon:const Icon(Icons.add))),
      if(prefs.isEmpty)const Text('No preferences recorded.'),
      for(final p in prefs)ListTile(title:Text(_guest(p['guest_id'])+' · '+_pretty(p['preference_type'])),subtitle:Text((p['preference_value']??'').toString()+'\n'+(p['notes']??'').toString()),trailing:Switch(value:p['is_active']==true,onChanged:(_)=>_act(()async{await db.from('hotel_guest_preferences').update({'is_active':p['is_active']!=true,'updated_at':DateTime.now().toUtc().toIso8601String()}).eq('hotel_id',widget.hotelId).eq('id',p['id']);},'Preference updated.'))),
    ])),
  ]);
  Widget _casesView()=>ListView(padding:const EdgeInsets.all(12),children:[
    _panel('Complaints & service recovery',Column(children:[
      Align(alignment:Alignment.centerRight,child:IconButton(onPressed:_newCase,icon:const Icon(Icons.add))),
      DropdownButtonFormField<String>(initialValue:caseStatus,decoration:const InputDecoration(labelText:'Status filter'),items:[const DropdownMenuItem(value:'',child:Text('All statuses')),..._opts(statuses)],onChanged:(v)=>setState(()=>caseStatus=v??'')),
      DropdownButtonFormField<String>(initialValue:casePriority,decoration:const InputDecoration(labelText:'Priority filter'),items:[const DropdownMenuItem(value:'',child:Text('All priorities')),..._opts(priorities)],onChanged:(v)=>setState(()=>casePriority=v??'')),
    ])),
    for(final c in cases.where((c)=>(caseStatus.isEmpty||c['status']==caseStatus)&&(casePriority.isEmpty||c['priority']==casePriority)))
      Card(child:ListTile(title:Text((c['case_number']??'').toString()+' · '+(c['subject']??'').toString()),subtitle:Text(_guest(c['guest_id'])+' · '+_pretty(c['category'])+' · '+_pretty(c['priority'])+'\n'+_pretty(c['status'])+' · '+_staff(c['assigned_staff_id'])+'\n'+(c['description']??'').toString()),isThreeLine:true,trailing:IconButton(onPressed:()=>_editCase(c),icon:const Icon(Icons.edit_outlined)))),
  ]);
  Widget _tagsView()=>ListView(padding:const EdgeInsets.all(12),children:[
    _panel('Guest tags, VIP and priority categories',Column(children:[
      Wrap(children:[TextButton.icon(onPressed:_createTag,icon:const Icon(Icons.add),label:const Text('Create tag')),FilledButton.icon(onPressed:_assignTag,icon:const Icon(Icons.person_add),label:const Text('Assign tag'))]),
      Wrap(spacing:8,children:tags.map((t)=>Chip(label:Text(t['name']??'Tag'))).toList()),
      for(final a in assignments)ListTile(title:Text(_guest(a['guest_id'])+' · '+_tag(a['tag_id'])),trailing:IconButton(onPressed:()=>_removeTag(a),icon:const Icon(Icons.remove_circle_outline))),
    ])),
    _panel('Consent decisions',Column(children:[
      Align(alignment:Alignment.centerRight,child:IconButton(onPressed:_consent,icon:const Icon(Icons.add))),
      const Text('Consent is append-only. Record a new withdrawal instead of overwriting an earlier decision.'),
      for(final c in [...consents]..sort((a,b)=>(b['captured_at']??'').toString().compareTo((a['captured_at']??'').toString())))
        ListTile(title:Text(_guest(c['guest_id'])+' · '+_pretty(c['consent_type'])+' · '+_pretty(c['consent_status'])),subtitle:Text(_pretty(c['capture_method'])+' · '+(c['captured_at']??'').toString()+'\n'+(c['notes']??'').toString())),
    ])),
  ]);
  Widget _reportsView()=>ListView(padding:const EdgeInsets.all(12),children:[
    _panel('Guest CRM reports',Column(children:[
      TextField(controller:reportSearch,decoration:const InputDecoration(labelText:'Search guest, city, nationality or company',prefixIcon:Icon(Icons.search)),onChanged:(_)=>setState((){})),
      DropdownButtonFormField<String>(initialValue:reportFilter,decoration:const InputDecoration(labelText:'Relationship filter'),items:const[
        DropdownMenuItem(value:'',child:Text('All guests')),DropdownMenuItem(value:'vip',child:Text('VIP guests')),DropdownMenuItem(value:'repeat',child:Text('Repeat guests (2+ stays)')),DropdownMenuItem(value:'open_cases',child:Text('Guests with open cases')),
      ],onChanged:(v)=>setState(()=>reportFilter=v??'')),
      Align(alignment:Alignment.centerRight,child:Wrap(children:[IconButton(onPressed:_load,icon:const Icon(Icons.refresh)),IconButton(onPressed:_export,icon:const Icon(Icons.file_download_outlined))])),
      for(final s in _reports)ListTile(title:Text(s['full_name']??'Guest'),subtitle:Text((s['company_name']??'').toString()+' · '+(s['lifetime_stay_count']??0).toString()+' stays · '+(s['lifetime_nights']??0).toString()+' nights\nLast checkout: '+(s['last_checkout_at']??'—').toString()+' · Active bookings: '+(s['active_reservations']??0).toString()),trailing:Text('₹'+(((s['lifetime_spend'] as num?)??0).toStringAsFixed(2)))),
    ])),
  ]);
  @override Widget build(BuildContext context)=>Scaffold(
    appBar:AppBar(title:const Text('Guest CRM & Relationship Management'),actions:[IconButton(onPressed:busy||loading?null:_load,icon:const Icon(Icons.refresh))],bottom:TabBar(controller:tabs,isScrollable:true,tabs:const[
      Tab(icon:Icon(Icons.timeline),text:'Timeline'),Tab(icon:Icon(Icons.favorite_outline),text:'Preferences'),Tab(icon:Icon(Icons.support_agent),text:'Service recovery'),Tab(icon:Icon(Icons.sell_outlined),text:'Tags & consent'),Tab(icon:Icon(Icons.analytics_outlined),text:'Reports'),
    ])),
    body:loading?const Center(child:CircularProgressIndicator()):error!=null?Center(child:Column(mainAxisSize:MainAxisSize.min,children:[Text('Unable to load guest CRM: '+error!),FilledButton(onPressed:_load,child:const Text('Retry'))])):Stack(children:[
      TabBarView(controller:tabs,children:[_timelineView(),_preferencesView(),_casesView(),_tagsView(),_reportsView()]),
      if(busy)const Align(alignment:Alignment.topCenter,child:LinearProgressIndicator()),
    ]),
  );
}

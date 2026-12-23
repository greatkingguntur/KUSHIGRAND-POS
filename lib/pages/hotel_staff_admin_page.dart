// ignore_for_file: deprecated_member_use, curly_braces_in_flow_control_structures, prefer_interpolation_to_compose_strings, unnecessary_brace_in_string_interps
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

/// Native hotel administration. Supabase RLS is the authorization boundary;
/// this screen never treats hidden controls as a security mechanism.
class HotelStaffAdminPage extends StatefulWidget {
  const HotelStaffAdminPage({super.key, required this.hotelId, required this.restaurantId});
  final String hotelId;
  final String restaurantId;
  @override
  State<HotelStaffAdminPage> createState() => _HotelStaffAdminPageState();
}

class _HotelStaffAdminPageState extends State<HotelStaffAdminPage> with SingleTickerProviderStateMixin {
  final _db = sb.Supabase.instance.client;
  late final TabController _tabs;
  bool _busy = true;
  String? _error;
  List<Map<String,dynamic>> staff = [], departments = [], roles = [], permissions = [];
  Map<String,dynamic>? property;

  @override
  void initState() { super.initState(); _tabs=TabController(length:4,vsync:this); _load(); }
  @override
  void dispose() { _tabs.dispose(); super.dispose(); }

  Future<void> _load() async {
    setState(() { _busy=true; _error=null; });
    try {
      final result=await Future.wait([
        _db.from('hotel_staff_profiles').select('id,full_name,email,phone,job_title,department,department_id,employment_status,user_id').eq('hotel_id',widget.hotelId).order('full_name'),
        _db.from('hotel_departments').select('id,name,description,is_active').eq('hotel_id',widget.hotelId).order('name'),
        _db.from('hotel_roles').select('id,name,role_key,description,is_system,is_active').eq('hotel_id',widget.hotelId).order('name'),
        _db.from('hotel_permissions').select('id,permission_key,module,description').order('module,permission_key'),
        _db.from('hotel_properties').select('id,display_name,legal_name,phone,email,address_line1,city,state,postal_code,country,timezone,currency_code,check_in_time,check_out_time,tax_registration_number,invoice_prefix,invoice_footer').eq('id',widget.hotelId).single(),
      ]);
      if(!mounted)return;
      setState(() {
        staff=List<Map<String,dynamic>>.from(result[0] as List);
        departments=List<Map<String,dynamic>>.from(result[1] as List);
        roles=List<Map<String,dynamic>>.from(result[2] as List);
        permissions=List<Map<String,dynamic>>.from(result[3] as List);
        property=Map<String,dynamic>.from(result[4] as Map); _busy=false;
      });
    } catch(e) { if(mounted)setState((){_error=e.toString();_busy=false;}); }
  }

  void _toast(String s) { if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(s))); }
  Future<void> _saveStaff([Map<String,dynamic>? row]) async {
    final name=TextEditingController(text:row?['full_name']?.toString()??'');
    final email=TextEditingController(text:row?['email']?.toString()??'');
    final phone=TextEditingController(text:row?['phone']?.toString()??'');
    final job=TextEditingController(text:row?['job_title']?.toString()??'');
    var status=row?['employment_status']?.toString()??'invited';
    String? department=row?['department_id']?.toString();
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,update)=>AlertDialog(
      title:Text(row==null?'Add hotel staff':'Edit hotel staff'),
      content:SizedBox(width:440,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        TextField(controller:name,decoration:const InputDecoration(labelText:'Full name')),
        TextField(controller:email,decoration:const InputDecoration(labelText:'Email')),
        TextField(controller:phone,decoration:const InputDecoration(labelText:'Phone')),
        TextField(controller:job,decoration:const InputDecoration(labelText:'Job title')),
        DropdownButtonFormField<String?>(value:department,decoration:const InputDecoration(labelText:'Department'),items:[
          const DropdownMenuItem<String?>(value:null,child:Text('Unassigned')),
          ...departments.where((d)=>d['is_active']==true).map((d)=>DropdownMenuItem<String?>(value:d['id'].toString(),child:Text(d['name'].toString())))
        ],onChanged:(v)=>update(()=>department=v)),
        DropdownButtonFormField<String>(value:status,decoration:const InputDecoration(labelText:'Account status'),items:const [
          DropdownMenuItem(value:'invited',child:Text('Invited / pending')),
          DropdownMenuItem(value:'active',child:Text('Active')),
          DropdownMenuItem(value:'inactive',child:Text('Inactive')),
        ],onChanged:(v)=>update(()=>status=v??'invited')),
      ]))),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Save'))],
    )));
    if(ok==true)try {
      if(name.text.trim().length<2)throw Exception('Enter a valid staff name.');
      final data=<String,dynamic>{'full_name':name.text.trim(),'email':email.text.trim().isEmpty?null:email.text.trim(),'phone':phone.text.trim().isEmpty?null:phone.text.trim(),'job_title':job.text.trim().isEmpty?null:job.text.trim(),'department_id':department,'department':departments.where((d)=>d['id']==department).map((d)=>d['name']).firstOrNull,'employment_status':status,'updated_at':DateTime.now().toUtc().toIso8601String()};
      if(row==null){data['hotel_id']=widget.hotelId;await _db.from('hotel_staff_profiles').insert(data);}
      else{await _db.from('hotel_staff_profiles').update(data).eq('hotel_id',widget.hotelId).eq('id',row['id']);}
      await _load();_toast('Staff record saved.');
    }catch(e){_toast('Staff save failed: '+e.toString());}
    name.dispose();email.dispose();phone.dispose();job.dispose();
  }

  Future<void> _saveDepartment([Map<String,dynamic>? row]) async {
    final name=TextEditingController(text:row?['name']?.toString()??'');
    final desc=TextEditingController(text:row?['description']?.toString()??'');
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(title:Text(row==null?'Add department':'Edit department'),content:SizedBox(width:400,child:Column(mainAxisSize:MainAxisSize.min,children:[TextField(controller:name,decoration:const InputDecoration(labelText:'Department name')),TextField(controller:desc,decoration:const InputDecoration(labelText:'Description'))])),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Save'))]));
    if(ok==true)try{if(name.text.trim().length<2)throw Exception('Enter a department name.');final data={'name':name.text.trim(),'description':desc.text.trim(),'updated_at':DateTime.now().toUtc().toIso8601String()};if(row==null){await _db.from('hotel_departments').insert({...data,'hotel_id':widget.hotelId});}else{await _db.from('hotel_departments').update(data).eq('hotel_id',widget.hotelId).eq('id',row['id']);}await _load();}catch(e){_toast('Department save failed: '+e.toString());}
    name.dispose();desc.dispose();
  }

  Future<void> _editRole([Map<String,dynamic>? row]) async {
    final name=TextEditingController(text:row?['name']?.toString()??'');
    final desc=TextEditingController(text:row?['description']?.toString()??'');
    final roleId=row?['id']?.toString();
    final chosen=<String>{};
    if(roleId!=null){final current=await _db.from('hotel_role_permissions').select('permission_id,hotel_permissions(permission_key)').eq('hotel_id',widget.hotelId).eq('role_id',roleId);for(final item in current){final p=item['hotel_permissions'];if(p is Map&&p['permission_key']!=null)chosen.add(p['permission_key'].toString());}}
    if(!mounted)return;
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,update)=>AlertDialog(
      title:Text(row==null?'Create hotel role':'Permissions — '+row['name'].toString()),
      content:SizedBox(width:480,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        if(row==null)TextField(controller:name,decoration:const InputDecoration(labelText:'Role name')),
        if(row==null)TextField(controller:desc,decoration:const InputDecoration(labelText:'Description')),
        ...permissions.map((p){final key=p['permission_key'].toString();return CheckboxListTile(contentPadding:EdgeInsets.zero,value:chosen.contains(key),title:Text(p['description'].toString()),subtitle:Text(key),onChanged:(v)=>update(()=>v==true?chosen.add(key):chosen.remove(key)));}),
      ]))),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Save permissions'))])));
    if(ok==true)try{
      var id=roleId;
      if(id==null){if(name.text.trim().length<2)throw Exception('Enter a role name.');final inserted=await _db.from('hotel_roles').insert({'hotel_id':widget.hotelId,'name':name.text.trim(),'description':desc.text.trim(),'is_system':false}).select('id').single();id=inserted['id'].toString();}
      await _db.from('hotel_role_permissions').delete().eq('hotel_id',widget.hotelId).eq('role_id',id);
      final ids=permissions.where((p)=>chosen.contains(p['permission_key'])).map((p)=>{'hotel_id':widget.hotelId,'role_id':id,'permission_id':p['id']}).toList();
      if(ids.isNotEmpty)await _db.from('hotel_role_permissions').insert(ids);
      await _load();_toast('Role permissions saved.');
    }catch(e){_toast('Role save failed: '+e.toString());}
    name.dispose();desc.dispose();
  }

  Future<void> _assignRoles(Map<String,dynamic> member) async {
    final rows=await _db.from('hotel_staff_role_assignments').select('role_id').eq('hotel_id',widget.hotelId).eq('staff_id',member['id']);
    final selected=rows.map<String>((r)=>r['role_id'].toString()).toSet();
    if(!mounted)return;
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,update)=>AlertDialog(title:Text('Roles — '+member['full_name'].toString()),content:SizedBox(width:420,child:Column(mainAxisSize:MainAxisSize.min,children:roles.where((r)=>r['is_active']==true).map((r)=>CheckboxListTile(value:selected.contains(r['id']),title:Text(r['name'].toString()),onChanged:(v)=>update(()=>v==true?selected.add(r['id'].toString()):selected.remove(r['id'].toString())))).toList())),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Assign'))])));
    if(ok==true)try{await _db.from('hotel_staff_role_assignments').delete().eq('hotel_id',widget.hotelId).eq('staff_id',member['id']);if(selected.isNotEmpty)await _db.from('hotel_staff_role_assignments').insert(selected.map((id)=>{'hotel_id':widget.hotelId,'staff_id':member['id'],'role_id':id,'assigned_by':_db.auth.currentUser?.id}).toList());_toast('Staff roles updated.');}catch(e){_toast('Role assignment failed: '+e.toString());}
  }

  Future<void> _editProperty() async {
    if(property==null)return;
    const fields=['display_name','legal_name','phone','email','address_line1','city','state','postal_code','country','timezone','currency_code','check_in_time','check_out_time','tax_registration_number','invoice_prefix','invoice_footer'];
    final ctrls={for(final f in fields) f:TextEditingController(text:property![f]?.toString()??'')};
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(title:const Text('Property and operating settings'),content:SizedBox(width:460,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:fields.map((f)=>TextField(controller:ctrls[f],decoration:InputDecoration(labelText:f.replaceAll('_',' ')))).toList()))),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Save'))]));
    if(ok==true)try{await _db.from('hotel_properties').update({for(final f in fields)f:ctrls[f]!.text.trim()}).eq('id',widget.hotelId);await _load();_toast('Property settings updated.');}catch(e){_toast('Property update failed: '+e.toString());}
    for(final c in ctrls.values){c.dispose();}
  }

  Widget _staffTab()=>ListView(padding:const EdgeInsets.all(12),children:[
    Align(alignment:Alignment.centerRight,child:FilledButton.icon(onPressed:()=>_saveStaff(),icon:const Icon(Icons.person_add),label:const Text('Add staff'))),
    for (final m in staff)
      Card(
        child: ListTile(
          leading: const CircleAvatar(child: Icon(Icons.person)),
          title: Text(m['full_name'].toString()),
          subtitle: Text("${m['job_title'] ?? 'Staff'} · ${m['employment_status'] ?? ''} · ${m['email'] ?? 'No email'}"),
          trailing: PopupMenuButton<String>(
            onSelected: (v) async {
              if (v == 'edit') { await _saveStaff(m); }
              if (v == 'roles') { await _assignRoles(m); }
              if (v == 'status') {
                final active = m['employment_status'] == 'active';
                try {
                  await _db.from('hotel_staff_profiles').update({
                    'employment_status': active ? 'inactive' : 'active',
                    'deactivated_at': active ? DateTime.now().toUtc().toIso8601String() : null,
                  }).eq('hotel_id', widget.hotelId).eq('id', m['id']);
                  await _load();
                } catch (e) { _toast('Status update failed: ${e}'); }
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'edit', child: Text('Edit')),
              PopupMenuItem(value: 'roles', child: Text('Assign roles')),
              PopupMenuItem(value: 'status', child: Text('Activate / deactivate')),
            ],
          ),
        ),
      ),
  ]);
  Widget _departmentTab()=>ListView(padding:const EdgeInsets.all(12),children:[Align(alignment:Alignment.centerRight,child:FilledButton.icon(onPressed:()=>_saveDepartment(),icon:const Icon(Icons.add),label:const Text('Add department'))),for(final d in departments)Card(child:ListTile(title:Text(d['name'].toString()),subtitle:Text(d['description']?.toString()??''),trailing:IconButton(onPressed:()=>_saveDepartment(d),icon:const Icon(Icons.edit))))]);
  Widget _roleTab()=>ListView(padding:const EdgeInsets.all(12),children:[Align(alignment:Alignment.centerRight,child:FilledButton.icon(onPressed:()=>_editRole(),icon:const Icon(Icons.add),label:const Text('Create role'))),for(final r in roles)Card(child:ListTile(title:Text(r['name'].toString()),subtitle:Text(r['description']?.toString()??(r['is_system']==true?'Built-in role':'Custom role')),trailing:IconButton(onPressed:()=>_editRole(r),icon:const Icon(Icons.tune))))]);
  Widget _propertyTab()=>ListView(padding:const EdgeInsets.all(16),children:[ListTile(leading:const Icon(Icons.domain),title:Text(property?['display_name']?.toString()??'Property'),subtitle:const Text('Address, contact, timezone, currency, check-in/out and invoice configuration.')),FilledButton.icon(onPressed:_editProperty,icon:const Icon(Icons.edit),label:const Text('Edit property settings'))]);

  @override
  Widget build(BuildContext context)=>Scaffold(
    appBar:AppBar(title:const Text('Hotel Staff & Administration'),bottom:TabBar(controller:_tabs,isScrollable:true,tabs:const [Tab(text:'Staff'),Tab(text:'Departments'),Tab(text:'Roles & access'),Tab(text:'Property')]),actions:[IconButton(onPressed:_load,tooltip:'Refresh',icon:const Icon(Icons.refresh))]),
    body: _busy
        ? const Center(child: CircularProgressIndicator())
        : _error != null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Hotel administration unavailable: $_error'),
                      TextButton(onPressed: _load, child: const Text('Retry')),
                    ],
                  ),
                ),
              )
            : TabBarView(
                controller: _tabs,
                children: [_staffTab(), _departmentTab(), _roleTab(), _propertyTab()],
              ),
  );
}

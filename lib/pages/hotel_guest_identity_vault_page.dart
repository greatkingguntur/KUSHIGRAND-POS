import 'dart:math';
import 'package:file_picker/file_picker.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import 'package:url_launcher/url_launcher.dart';

class HotelGuestIdentityVaultPage extends StatefulWidget {
  const HotelGuestIdentityVaultPage({super.key, required this.hotelId});
  final String hotelId;
  @override
  State<HotelGuestIdentityVaultPage> createState() => _HotelGuestIdentityVaultPageState();
}
class _HotelGuestIdentityVaultPageState extends State<HotelGuestIdentityVaultPage> {
  final db = sb.Supabase.instance.client;
  final camera = ImagePicker();
  static const bucket = 'hotel-guest-identity', maxBytes = 10 * 1024 * 1024;
  static const types = <String,String>{'passport':'Passport','national_id':'National ID','driving_license':'Driving licence','voter_id':'Voter ID','visa':'Visa','other':'Other'};
  bool loading = true, busy = false, allowed = false;
  String? error;
  List<Map<String,dynamic>> guests = [], docs = [];
  String guestFilter = '', statusFilter = '', typeFilter = '', expiryFilter = '', search = '';
  String get userId => db.auth.currentUser?.id ?? '';

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    setState(() { loading = true; error = null; });
    try {
      final p = await db.from('hotel_properties').select('restaurant_id').eq('id',widget.hotelId).single();
      if (userId.isEmpty) throw StateError('Sign in with an authorized hotel account.');
      final m = await db.from('restaurant_memberships').select('role')
        .eq('restaurant_id',p['restaurant_id']).eq('user_id',userId).eq('status','active').maybeSingle();
      allowed = ['owner','manager'].contains(m?['role']);
      if (!allowed) throw StateError('Only hotel owners and managers can access identity documents.');
      final r = await Future.wait([
        db.from('hotel_guests').select('id,full_name,phone,email').eq('hotel_id',widget.hotelId)
          .isFilter('archived_at',null).isFilter('merged_into_guest_id',null).order('full_name'),
        db.from('hotel_guest_documents').select('*').eq('hotel_id',widget.hotelId).order('created_at',ascending:false),
      ]);
      guests = (r[0] as List).map((e)=>Map<String,dynamic>.from(e as Map)).toList();
      docs = (r[1] as List).map((e)=>Map<String,dynamic>.from(e as Map)).toList();
    } catch(e) { error = e.toString(); }
    if (mounted) setState(()=>loading=false);
  }

  String _guestName(Object? id) {
    for (final g in guests) { if (g['id'].toString()==id.toString()) return g['full_name']?.toString()??'Guest'; }
    return 'Guest';
  }
  String _uuid() {
    final r=Random.secure(), b=List<int>.generate(16,(_)=>r.nextInt(256));
    b[6]=(b[6]&15)|64; b[8]=(b[8]&63)|128;
    final h=b.map((x)=>x.toRadixString(16).padLeft(2,'0')).join();
    return '${h.substring(0,8)}-${h.substring(8,12)}-${h.substring(12,16)}-${h.substring(16,20)}-${h.substring(20)}';
  }
  String _mime(String n)=>switch(n.split('.').last.toLowerCase()){'pdf'=>'application/pdf','jpg'||'jpeg'=>'image/jpeg','png'=>'image/png',_=>''};
  String _ext(String m)=>switch(m){'application/pdf'=>'pdf','image/jpeg'=>'jpg','image/png'=>'png',_=>throw const FormatException('Only PDF, JPEG and PNG are accepted.')};
  String _date(DateTime d)=>'${d.year.toString().padLeft(4,'0')}-${d.month.toString().padLeft(2,'0')}-${d.day.toString().padLeft(2,'0')}';
  void _msg(String s,{bool bad=false})=>ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(s),backgroundColor:bad?Theme.of(context).colorScheme.error:null));

  Future<void> _run(Future<void> Function() action) async {
    if(busy)return; setState(()=>busy=true);
    try { await action(); await _load(); if(mounted)_msg('Document vault updated.'); }
    catch(e) { if(mounted)_msg('Action failed: $e',bad:true); }
    if(mounted)setState(()=>busy=false);
  }

  Future<void> _uploadDialog() async {
    if(!allowed||guests.isEmpty){_msg('No eligible guest records.',bad:true);return;}
    String gid=guests.first['id'].toString(), type='passport', label='', masked='', fileName='', mime='';
    String? replaceId; DateTime? expiry; Uint8List? bytes;
    await showDialog<void>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,refresh)=>AlertDialog(
      title:const Text('Upload identity document'),
      content:SizedBox(width:520,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        DropdownButtonFormField<String>(initialValue:gid,isExpanded:true,decoration:const InputDecoration(labelText:'Guest *'),
          items:guests.map((g)=>DropdownMenuItem(value:g['id'].toString(),child:Text(g['full_name']??'Guest'))).toList(),
          onChanged:(v)=>refresh(() {gid=v??gid;replaceId=null;})),
        DropdownButtonFormField<String>(initialValue:type,decoration:const InputDecoration(labelText:'Document type'),
          items:types.entries.map((e)=>DropdownMenuItem(value:e.key,child:Text(e.value))).toList(),onChanged:(v)=>refresh(()=>type=v??type)),
        TextField(maxLength:160,decoration:const InputDecoration(labelText:'Display name'),onChanged:(v)=>label=v),
        TextField(maxLength:4,inputFormatters:[FilteringTextInputFormatter.allow(RegExp('[a-zA-Z0-9]'))],
          decoration:const InputDecoration(labelText:'Last four characters only',helperText:'Never enter the full document number.'),onChanged:(v)=>masked=v),
        ListTile(contentPadding:EdgeInsets.zero,title:Text(expiry==null?'Expiry date (optional)':'Expiry: ${_date(expiry!)}'),
          trailing:const Icon(Icons.calendar_month),onTap:()async{
            final d=await showDatePicker(context:ctx,initialDate:expiry??DateTime.now().add(const Duration(days:365)),firstDate:DateTime.now(),lastDate:DateTime(2100));
            if(d!=null)refresh(()=>expiry=d);
          }),
        DropdownButtonFormField<String>(initialValue:replaceId,isExpanded:true,decoration:const InputDecoration(labelText:'Replace existing document'),
          items:[const DropdownMenuItem<String>(value:null,child:Text('New document')),...docs.where((d)=>d['guest_id'].toString()==gid&&!['replaced','expired'].contains(d['verification_status'])).map((d)=>DropdownMenuItem<String>(value:d['id'].toString(),child:Text('${types[d['document_type']]} · ${d['display_name']}')))],
          onChanged:(v)=>refresh(()=>replaceId=v)),
        const SizedBox(height:8),
        Wrap(spacing:8,children:[
          OutlinedButton.icon(icon:const Icon(Icons.attach_file),label:const Text('Choose file'),onPressed:()async{
            final p=await FilePicker.platform.pickFiles(type:FileType.custom,allowedExtensions:const['pdf','jpg','jpeg','png'],withData:true);
            if(p==null||p.files.isEmpty)return;final f=p.files.single, mt=_mime(p.files.single.name);
            if(mt.isEmpty||f.bytes==null){_msg('Unsupported or unreadable file.',bad:true);return;}
            refresh(() {bytes=f.bytes;fileName=f.name;mime=mt;});
          }),
          OutlinedButton.icon(icon:const Icon(Icons.photo_camera),label:const Text('Camera'),onPressed:()async{
            final photo=await camera.pickImage(source:ImageSource.camera,imageQuality:90,maxWidth:2400);if(photo==null)return;
            final data=await photo.readAsBytes();refresh(() {bytes=data;fileName='camera_${DateTime.now().millisecondsSinceEpoch}.jpg';mime='image/jpeg';});
          }),
        ]),
        if(fileName.isNotEmpty)ListTile(leading:Icon(mime=='application/pdf'?Icons.picture_as_pdf:Icons.image),title:Text(fileName),subtitle:Text('${((bytes?.length??0)/1024).ceil()} KB')),
        const Text('Private bucket · PDF/JPEG/PNG · maximum 10 MB'),
      ]))),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Cancel')),
        FilledButton.icon(icon:const Icon(Icons.lock_outline),label:const Text('Upload securely'),onPressed:busy?null:()async{
          if(bytes==null||bytes!.isEmpty||bytes!.length>maxBytes){_msg('Choose a valid file up to 10 MB.',bad:true);return;}
          if(masked.isNotEmpty&&!RegExp(r'^[a-zA-Z0-9]{4}$').hasMatch(masked)){_msg('Only the last four alphanumeric characters are allowed.',bad:true);return;}
          if(expiry!=null&&DateUtils.dateOnly(expiry!).isBefore(DateUtils.dateOnly(DateTime.now()))){_msg('Expiry date cannot be in the past.',bad:true);return;}
          Navigator.pop(ctx);
          await _run(()=>_upload(gid,type,label.trim().isEmpty?fileName:label.trim(),masked.trim().isEmpty?null:masked.trim(),expiry,bytes!,mime,replaceId));
        }),
      ],
    )));
  }

  Future<void> _upload(String gid,String type,String label,String? masked,DateTime? expiry,Uint8List bytes,String mime,String? replaceId) async {
    final id=_uuid(), path='${widget.hotelId}/$gid/$id.${_ext(mime)}';
    Map<String,dynamic>? old;
    for(final d in docs){if(d['id'].toString()==replaceId)old=d;}
    if(replaceId!=null&&(old==null||old['guest_id'].toString()!=gid))throw StateError('Replacement record is invalid or belongs to another guest.');
    await db.storage.from(bucket).uploadBinary(path,bytes,fileOptions:sb.FileOptions(contentType:mime,upsert:false));
    try {
      await db.from('hotel_guest_documents').insert({
        'id':id,'hotel_id':widget.hotelId,'guest_id':gid,'document_type':type,
        'display_name':label.length>160?label.substring(0,160):label,'object_path':path,
        'mime_type':mime,'file_size_bytes':bytes.length,'masked_reference':masked,
        'expiry_date':expiry==null?null:_date(expiry),'uploaded_by':userId,
      });
    } catch(_) { await db.storage.from(bucket).remove([path]); rethrow; }
    if(old!=null) {
      try {
        await db.from('hotel_guest_documents').update({
          'verification_status':'replaced','replaced_by_document_id':id,'updated_at':DateTime.now().toUtc().toIso8601String(),
        }).eq('hotel_id',widget.hotelId).eq('id',replaceId!);
      } catch(e) { throw StateError('New document was uploaded, but the previous document could not be marked replaced. Review both records. $e'); }
    }
  }

  Future<void> _open(Map<String,dynamic> d) async {
    if(!allowed)throw StateError('You do not have permission to view identity documents.');
    final url=await db.storage.from(bucket).createSignedUrl(d['object_path'].toString(),60);
    if(!await launchUrl(Uri.parse(url),mode:LaunchMode.externalApplication)){
      await Clipboard.setData(ClipboardData(text:url));if(mounted)_msg('Could not open file; a 60-second private link was copied.');
    }
  }
  Future<void> _setStatus(Map<String,dynamic> d,String status,{String? reason}) async {
    await db.rpc('hotel_set_guest_document_status',params:{'p_document_id':d['id'],'p_status':status,'p_rejection_reason':reason});
  }
  Future<void> _reject(Map<String,dynamic> d) async {
    final c=TextEditingController();
    final reason=await showDialog<String>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('Reject document'),content:TextField(controller:c,minLines:2,maxLines:4,maxLength:500,decoration:const InputDecoration(labelText:'Reason (minimum 5 characters)')),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(ctx,c.text.trim()),child:const Text('Reject'))]));
    c.dispose();if(reason==null)return;if(reason.length<5){_msg('Rejection reason must be at least 5 characters.',bad:true);return;}
    await _run(()=>_setStatus(d,'rejected',reason:reason));
  }

  List<Map<String,dynamic>> get filtered {
    final now=DateUtils.dateOnly(DateTime.now()), end=now.add(const Duration(days:30));
    return docs.where((d){
      final state=d['verification_status']?.toString()??'', exp=DateTime.tryParse(d['expiry_date']?.toString()??'');
      if(guestFilter.isNotEmpty&&d['guest_id'].toString()!=guestFilter)return false;
      if(statusFilter.isNotEmpty&&state!=statusFilter)return false;
      if(typeFilter.isNotEmpty&&d['document_type']!=typeFilter)return false;
      if(expiryFilter=='expiring'&&(exp==null||exp.isBefore(now)||exp.isAfter(end)||['replaced','rejected'].contains(state)))return false;
      if(expiryFilter=='expired'&&(exp==null||!exp.isBefore(now)))return false;
      final hay='${_guestName(d['guest_id'])} ${d['display_name']} ${d['masked_reference']??''}'.toLowerCase();
      return search.isEmpty||hay.contains(search.toLowerCase());
    }).toList();
  }
  int get expiring {
    final now=DateUtils.dateOnly(DateTime.now()),end=now.add(const Duration(days:30));
    return docs.where((d){final x=DateTime.tryParse(d['expiry_date']?.toString()??'');return x!=null&&!x.isBefore(now)&&!x.isAfter(end)&&!['replaced','rejected'].contains(d['verification_status']);}).length;
  }

  Widget _metric(String title,int value,IconData icon)=>Card(child:Padding(padding:const EdgeInsets.all(12),child:Row(children:[Icon(icon),const SizedBox(width:8),Expanded(child:Text(title)),Text('$value',style:Theme.of(context).textTheme.titleLarge)])));
  Widget _filter(String title,String value,List<DropdownMenuItem<String>> items,ValueChanged<String> onChanged)=>SizedBox(width:175,child:DropdownButtonFormField<String>(
    initialValue:value,isExpanded:true,decoration:InputDecoration(labelText:title),items:items,onChanged:(v)=>onChanged(v??'')));

  @override
  Widget build(BuildContext context)=>Scaffold(
    appBar:AppBar(title:const Text('Guest Identity Document Vault'),actions:[IconButton(onPressed:_load,icon:const Icon(Icons.refresh),tooltip:'Refresh')]),
    floatingActionButton:FloatingActionButton.extended(onPressed:busy||!allowed?null:_uploadDialog,icon:const Icon(Icons.upload_file),label:const Text('Upload document')),
    body:loading?const Center(child:CircularProgressIndicator()):error!=null?Center(child:Padding(padding:const EdgeInsets.all(24),child:Column(mainAxisSize:MainAxisSize.min,children:[Text(error!,textAlign:TextAlign.center),TextButton(onPressed:_load,child:const Text('Retry'))]))):
      RefreshIndicator(onRefresh:_load,child:ListView(padding:const EdgeInsets.fromLTRB(12,12,12,88),children:[
        const Text('Private storage · signed links expire after 60 seconds'),
        LayoutBuilder(builder:(context,c){final n=c.maxWidth>850?4:c.maxWidth>520?2:1;return GridView.count(shrinkWrap:true,physics:const NeverScrollableScrollPhysics(),crossAxisCount:n,childAspectRatio:n==1?5.5:2.8,children:[
          _metric('Total documents',docs.length,Icons.folder_outlined),
          _metric('Pending',docs.where((d)=>d['verification_status']=='pending').length,Icons.pending_actions),
          _metric('Verified',docs.where((d)=>d['verification_status']=='verified').length,Icons.verified_outlined),
          _metric('Expiring in 30 days',expiring,Icons.warning_amber_outlined),
        ]);}),
        Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text('Guest identity records',style:Theme.of(context).textTheme.titleMedium),
          TextField(decoration:const InputDecoration(labelText:'Search guest or document',prefixIcon:Icon(Icons.search)),onChanged:(v)=>setState(()=>search=v)),
          Wrap(spacing:8,runSpacing:8,children:[
            _filter('Guest',guestFilter,[const DropdownMenuItem(value:'',child:Text('All guests')),...guests.map((g)=>DropdownMenuItem(value:g['id'].toString(),child:Text(g['full_name'])))],(v)=>setState(()=>guestFilter=v)),
            _filter('Status',statusFilter,const [DropdownMenuItem(value:'',child:Text('All statuses')),DropdownMenuItem(value:'pending',child:Text('Pending')),DropdownMenuItem(value:'verified',child:Text('Verified')),DropdownMenuItem(value:'rejected',child:Text('Rejected')),DropdownMenuItem(value:'expired',child:Text('Expired')),DropdownMenuItem(value:'replaced',child:Text('Replaced'))],(v)=>setState(()=>statusFilter=v)),
            _filter('Type',typeFilter,[const DropdownMenuItem(value:'',child:Text('All types')),...types.entries.map((e)=>DropdownMenuItem(value:e.key,child:Text(e.value)))],(v)=>setState(()=>typeFilter=v)),
            _filter('Expiry',expiryFilter,const [DropdownMenuItem(value:'',child:Text('All expiry')),DropdownMenuItem(value:'expiring',child:Text('Expiring in 30 days')),DropdownMenuItem(value:'expired',child:Text('Expired'))],(v)=>setState(()=>expiryFilter=v)),
          ]),
          const SizedBox(height:8),
          if(filtered.isEmpty)const Padding(padding:EdgeInsets.all(20),child:Center(child:Text('No documents match these filters.'))),
          ...filtered.map(_card),
        ]))),
      ])),
  );

  Widget _card(Map<String,dynamic> d) {
    final state=d['verification_status']?.toString()??'pending', expiry=d['expiry_date']?.toString(), replaced=state=='replaced';
    final expired=expiry!=null&&DateTime.tryParse(expiry)?.isBefore(DateUtils.dateOnly(DateTime.now()))==true;
    return Card(margin:const EdgeInsets.symmetric(vertical:5),child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Row(children:[Icon(d['mime_type']=='application/pdf'?Icons.picture_as_pdf_outlined:Icons.image_outlined),const SizedBox(width:8),Expanded(child:Text(d['display_name']?.toString()??'Identity document')),Chip(label:Text(state.replaceAll('_',' ')))]),
      Text('${_guestName(d['guest_id'])} · ${types[d['document_type']]??d['document_type']}'),
      Text('Number: ${d['masked_reference']==null?'Not recorded':'•••• ${d['masked_reference']}'}'),
      Text('Expiry: ${expiry??'Not recorded'}${expired?' · Expired':''}'),
      if(d['rejection_reason']!=null)Text('Rejection: ${d['rejection_reason']}'),
      Wrap(spacing:6,children:[
        TextButton.icon(onPressed:replaced?null:()=>_open(d).catchError((e)=>_msg('$e',bad:true)),icon:const Icon(Icons.lock_outline),label:const Text('Open private file')),
        if(!replaced&&state=='pending')TextButton.icon(onPressed:()=>_run(()=>_setStatus(d,'verified')),icon:const Icon(Icons.verified_outlined),label:const Text('Verify')),
        if(!replaced&&state=='pending')TextButton.icon(onPressed:()=>_reject(d),icon:const Icon(Icons.block_outlined),label:const Text('Reject')),
        if(!replaced&&state!='expired')TextButton.icon(onPressed:()=>_run(()=>_setStatus(d,'expired')),icon:const Icon(Icons.event_busy_outlined),label:const Text('Mark expired')),
      ]),
    ])));
  }
}

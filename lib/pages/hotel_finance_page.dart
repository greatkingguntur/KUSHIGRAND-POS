// The stable Flutter SDK still supports Material widgets; keep this file compatible
// with the repository's current UI dependency while Flutter migrates Material APIs.
// ignore_for_file: deprecated_member_use

import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import '../data/app_database.dart';

class HotelFinancePage extends StatefulWidget {
  const HotelFinancePage({super.key, required this.restaurantId});
  final String restaurantId;
  @override
  State<HotelFinancePage> createState() => _HotelFinancePageState();
}

class _HotelFinancePageState extends State<HotelFinancePage> {
  final _client = sb.Supabase.instance.client;
  bool _loading = true, _busy = false;
  String? _error;
  List<Map<String,dynamic>> _folios = [];
  int _pending = 0;

  String _uuid() {
    final r=Random.secure(), b=List<int>.generate(16, (_) => r.nextInt(256));
    b[6]=(b[6]&15)|64; b[8]=(b[8]&63)|128;
    final h=b.map((v)=>v.toRadixString(16).padLeft(2,'0')).join();
    return '${h.substring(0,8)}-${h.substring(8,12)}-${h.substring(12,16)}-${h.substring(16,20)}-${h.substring(20)}';
  }
  String _money(Object? v) => '₹${(((v as num?)?.toInt() ?? 0)/100).toStringAsFixed(2)}';
  int _paise(String v) {
    final n=double.tryParse(v.trim());
    if(n==null || !n.isFinite || n<=0) throw const FormatException('Enter a valid amount greater than zero.');
    return (n*100).round();
  }
  Future<void> _queueReady() async {
    final db=await AppDatabase.instance.database;
    await db.execute('''CREATE TABLE IF NOT EXISTS hotel_finance_pending_ops(
      id TEXT PRIMARY KEY, restaurant_id TEXT NOT NULL, rpc_name TEXT NOT NULL,
      args_json TEXT NOT NULL, idempotency_key TEXT NOT NULL UNIQUE,
      attempt_count INTEGER NOT NULL DEFAULT 0, last_error TEXT,
      created_at_utc_ms INTEGER NOT NULL)''');
  }
  Future<void> _syncPending() async {
    await _queueReady();
    final db=await AppDatabase.instance.database;
    final rows=await db.query('hotel_finance_pending_ops',
      where:'restaurant_id=?',whereArgs:[widget.restaurantId],orderBy:'created_at_utc_ms');
    for(final row in rows) {
      try {
        await _client.rpc(row['rpc_name']! as String,
          params: jsonDecode(row['args_json']! as String) as Map<String,dynamic>);
        await db.delete('hotel_finance_pending_ops',where:'id=?',whereArgs:[row['id']]);
      } catch(e) {
        await db.update('hotel_finance_pending_ops',
          {'attempt_count':(row['attempt_count'] as int? ?? 0)+1,'last_error':e.toString()},
          where:'id=?',whereArgs:[row['id']]);
        break;
      }
    }
    final count=await db.rawQuery('SELECT COUNT(*) n FROM hotel_finance_pending_ops WHERE restaurant_id=?',[widget.restaurantId]);
    if(mounted) setState(()=>_pending=(count.first['n'] as num).toInt());
  }
  Future<void> _load() async {
    if(mounted) setState(()=>_loading=true);
    try {
      await _syncPending();
      final rows=await _client.from('hospitality_guest_folios').select(
        'id,stay_id,status,subtotal_paise,discount_paise,tax_paise,total_paise,paid_paise,updated_at')
        .eq('restaurant_id',widget.restaurantId).order('updated_at',ascending:false);
      final fs=List<Map<String,dynamic>>.from(rows);
      final ids=fs.map((f)=>f['stay_id']).whereType<String>().toSet().toList();
      final stays=ids.isEmpty?<Map<String,dynamic>>[]:List<Map<String,dynamic>>.from(
        await _client.from('hospitality_guest_stays').select('id,room_id,primary_guest_id,status')
          .eq('restaurant_id',widget.restaurantId).inFilter('id',ids));
      final gids=stays.map((s)=>s['primary_guest_id']).whereType<String>().toSet().toList();
      final rids=stays.map((s)=>s['room_id']).whereType<String>().toSet().toList();
      final guests=gids.isEmpty?<Map<String,dynamic>>[]:List<Map<String,dynamic>>.from(
        await _client.from('hospitality_guests').select('id,full_name,phone')
          .eq('restaurant_id',widget.restaurantId).inFilter('id',gids));
      final rooms=rids.isEmpty?<Map<String,dynamic>>[]:List<Map<String,dynamic>>.from(
        await _client.from('hospitality_rooms').select('id,room_number')
          .eq('restaurant_id',widget.restaurantId).inFilter('id',rids));
      for(final f in fs) {
        Map<String,dynamic>? find(List<Map<String,dynamic>> list,String? id) {
          for(final x in list) { if(x['id']==id) return x; } return null;
        }
        final s=find(stays,f['stay_id'] as String?);
        f['stay']=s; f['guest']=find(guests,s?['primary_guest_id'] as String?);
        f['room']=find(rooms,s?['room_id'] as String?);
      }
      if(mounted) setState(()=>_folios=fs);
    } catch(e) { if(mounted) setState(()=>_error=e.toString()); }
    finally { if(mounted) setState(()=>_loading=false); }
  }
  @override void initState(){super.initState();_load();}

  Future<void> _rpc(String name,Map<String,dynamic> args,String key) async {
    setState(()=>_busy=true);
    try {
      await _client.rpc(name,params:args);
      _snack('Saved successfully.');
    } catch(e) {
      final s=e.toString().toLowerCase();
      final transport=['socket','network','timeout','connection','host lookup','clientexception'].any(s.contains);
      if(transport) {
        await _queueReady();
        final db=await AppDatabase.instance.database;
        await db.insert('hotel_finance_pending_ops',{
          'id':key,'restaurant_id':widget.restaurantId,'rpc_name':name,
          'args_json':jsonEncode(args),'idempotency_key':key,
          'created_at_utc_ms':DateTime.now().millisecondsSinceEpoch,
        });
        _snack('Offline: saved with the same idempotency key for safe retry. Balance updates after server confirmation.');
      } else {_snack('Not saved: $e');}
    } finally {if(mounted){setState(()=>_busy=false);await _load();}}
  }
  void _snack(String s)=>ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(s)));

  Future<void> _charge(Map<String,dynamic> f) async {
    final stay=f['stay'] as Map<String,dynamic>?;
    if(stay?['status']!='active'){_snack('Only active stays can receive charges.');return;}
    final desc=TextEditingController(),amt=TextEditingController(),qty=TextEditingController(text:'1');
    String type='other';
    final ok=await showDialog<bool>(context:context,builder:(d)=>StatefulBuilder(builder:(c,setD)=>AlertDialog(
      title:const Text('Add folio charge'),content:Column(mainAxisSize:MainAxisSize.min,children:[
        DropdownButtonFormField<String>(initialValue:type,decoration:const InputDecoration(labelText:'Type'),
          items:const [DropdownMenuItem(value:'other',child:Text('Additional service')),
            DropdownMenuItem(value:'laundry',child:Text('Laundry')),DropdownMenuItem(value:'room_tariff',child:Text('Room tariff'))],
          onChanged:(v)=>setD(()=>type=v??'other')),
        TextField(controller:desc,decoration:const InputDecoration(labelText:'Description')),
        TextField(controller:qty,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'Quantity')),
        TextField(controller:amt,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:const InputDecoration(labelText:'Unit amount ₹')),
      ]),actions:[TextButton(onPressed:()=>Navigator.pop(d,false),child:const Text('Cancel')),
        FilledButton(onPressed:()=>Navigator.pop(d,true),child:const Text('Add'))])));
    if(ok!=true)return;
    try {
      final key=_uuid();
      await _rpc('add_hospitality_folio_charge',{
        'p_restaurant_id':widget.restaurantId,'p_stay_id':stay!['id'],
        'p_charge_type':type,'p_description':desc.text.trim(),
        'p_quantity':double.parse(qty.text),'p_unit_amount_paise':_paise(amt.text),
        'p_idempotency_key':key},key);
    } catch(e){_snack('Invalid charge: $e');}
  }

  Future<void> _payment(Map<String,dynamic> f) async {
    final due=(f['total_paise'] as num).toInt()-(f['paid_paise'] as num).toInt();
    if(due<=0){_snack('No outstanding balance.');return;}
    final amount=TextEditingController(text:(due/100).toStringAsFixed(2));
    final ref=TextEditingController(); String method='cash';
    final ok=await showDialog<bool>(context:context,builder:(d)=>StatefulBuilder(builder:(c,setD)=>AlertDialog(
      title:const Text('Record payment'),content:Column(mainAxisSize:MainAxisSize.min,children:[
        Text('Outstanding: ${_money(due)}'),
        TextField(controller:amount,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:const InputDecoration(labelText:'Amount ₹')),
        DropdownButtonFormField<String>(initialValue:method,decoration:const InputDecoration(labelText:'Method'),
          items:const [DropdownMenuItem(value:'cash',child:Text('Cash')),DropdownMenuItem(value:'card',child:Text('Card')),
            DropdownMenuItem(value:'upi',child:Text('UPI')),DropdownMenuItem(value:'bank_transfer',child:Text('Bank transfer'))],
          onChanged:(v)=>setD(()=>method=v??'cash')),
        TextField(controller:ref,decoration:const InputDecoration(labelText:'Reference (optional)')),
      ]),actions:[TextButton(onPressed:()=>Navigator.pop(d,false),child:const Text('Cancel')),
        FilledButton(onPressed:()=>Navigator.pop(d,true),child:const Text('Record'))])));
    if(ok!=true)return;
    try{
      final n=_paise(amount.text);if(n>due)throw const FormatException('Payment exceeds balance.');
      final key=_uuid();
      await _rpc('settle_hospitality_guest_folio',{
        'p_restaurant_id':widget.restaurantId,'p_folio_id':f['id'],
        'p_payments':[{'idempotency_key':key,'amount_paise':n,'payment_method':method,'reference':ref.text.trim()}],
        'p_discount_amount_paise':0,'p_discount_reason':null,'p_discount_idempotency_key':null},key);
    }catch(e){_snack('Payment not saved: $e');}
  }

  Future<void> _history(Map<String,dynamic> f) async {
    try{
      final res=await Future.wait([
        _client.from('hospitality_folio_charges').select('description,charge_type,amount_paise,created_at')
          .eq('restaurant_id',widget.restaurantId).eq('folio_id',f['id']).order('created_at'),
        _client.from('hospitality_folio_payments').select('amount_paise,payment_method,reference,received_at')
          .eq('restaurant_id',widget.restaurantId).eq('folio_id',f['id']).order('received_at'),
        _client.from('hospitality_folio_refunds').select('amount_paise,status,reason,created_at')
          .eq('restaurant_id',widget.restaurantId).eq('folio_id',f['id']).order('created_at'),
      ]);
      if(!mounted)return;
      await showDialog<void>(context:context,builder:(d)=>AlertDialog(title:const Text('Folio history'),
        content:SizedBox(width:480,child:SingleChildScrollView(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          const Text('Charges',style:TextStyle(fontWeight:FontWeight.bold)),
          for(final x in res[0])ListTile(dense:true,title:Text(x['description'].toString()),trailing:Text(_money(x['amount_paise']))),
          const Divider(),const Text('Payments',style:TextStyle(fontWeight:FontWeight.bold)),
          for(final x in res[1])ListTile(dense:true,title:Text(x['payment_method'].toString()),subtitle:Text(x['reference']?.toString()??''),trailing:Text(_money(x['amount_paise']))),
          const Divider(),const Text('Refunds',style:TextStyle(fontWeight:FontWeight.bold)),
          for(final x in res[2])ListTile(dense:true,title:Text(x['status'].toString()),subtitle:Text(x['reason'].toString()),trailing:Text(_money(x['amount_paise']))),
        ]))),actions:[TextButton(onPressed:()=>Navigator.pop(d),child:const Text('Close'))]));
    }catch(e){_snack('History unavailable: $e');}
  }
  Future<void> _invoice(Map<String,dynamic> f) async {
    try{
      final id=await _client.rpc('issue_hospitality_invoice',params:{'p_restaurant_id':widget.restaurantId,'p_folio_id':f['id']});
      final inv=await _client.from('hospitality_invoices').select().eq('restaurant_id',widget.restaurantId).eq('id',id).single();
      final lines=await _client.from('hospitality_invoice_lines').select('description,total_paise,quantity')
        .eq('restaurant_id',widget.restaurantId).eq('invoice_id',id);
      if(!mounted)return;
      await showDialog<void>(context:context,builder:(d)=>AlertDialog(title:Text('Invoice ${inv['invoice_number']}'),
        content:SizedBox(width:460,child:SingleChildScrollView(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text('Guest: ${inv['guest_name']} · Room: ${inv['room_number']}'),
          for(final l in lines)ListTile(dense:true,title:Text(l['description'].toString()),trailing:Text(_money(l['total_paise']))),
          Text('Taxable: ${_money(inv['taxable_paise'])}'),Text('Tax: ${_money(inv['total_tax_paise'])}'),
          Text('Total: ${_money(inv['total_paise'])}'),Text('Paid: ${_money(inv['paid_paise'])}'),
          Text('Balance: ${_money(inv['balance_paise'])}'),
        ]))),actions:[TextButton(onPressed:()=>Navigator.pop(d),child:const Text('Close'))]));
    }catch(e){_snack('Invoice unavailable: $e');}
  }
  Future<void> _refund(Map<String,dynamic> f) async {
    try{
      final ps=await _client.from('hospitality_folio_payments').select('id,amount_paise,payment_method')
        .eq('restaurant_id',widget.restaurantId).eq('folio_id',f['id']);
      if(!mounted)return;
      if(ps.isEmpty){_snack('No payments available for refund.');return;}
      String? pid=ps.last['id'] as String?;final amount=TextEditingController(text:((ps.last['amount_paise'] as num).toInt()/100).toStringAsFixed(2));
      final reason=TextEditingController();
      final ok=await showDialog<bool>(context:context,builder:(d)=>StatefulBuilder(builder:(c,setD)=>AlertDialog(
        title:const Text('Request refund'),content:Column(mainAxisSize:MainAxisSize.min,children:[
          DropdownButtonFormField<String>(initialValue:pid,items:ps.map((p)=>DropdownMenuItem<String>(value:p['id'] as String,child:Text('${p['payment_method']} · ${_money(p['amount_paise'])}'))).toList(),onChanged:(v)=>setD(()=>pid=v)),
          TextField(controller:amount,decoration:const InputDecoration(labelText:'Amount ₹')),
          TextField(controller:reason,decoration:const InputDecoration(labelText:'Reason')),
        ]),actions:[TextButton(onPressed:()=>Navigator.pop(d,false),child:const Text('Cancel')),
          FilledButton(onPressed:()=>Navigator.pop(d,true),child:const Text('Request'))])));
      if(!mounted||ok!=true||pid==null)return;
      await _client.rpc('request_hospitality_folio_refund',params:{
        'p_restaurant_id':widget.restaurantId,'p_folio_id':f['id'],'p_payment_id':pid,
        'p_amount_paise':_paise(amount.text),'p_reason':reason.text.trim(),'p_idempotency_key':_uuid()});
      _snack('Refund requested; owner/manager approval is required.');await _load();
    }catch(e){_snack('Refund request failed: $e');}
  }
  Future<void> _checkout(Map<String,dynamic> f) async {
    final due=(f['total_paise'] as num).toInt()-(f['paid_paise'] as num).toInt();
    final s=f['stay'] as Map<String,dynamic>?;
    if(due!=0||s?['status']!='active'){_snack('Checkout blocked: settle the folio first.');return;}
    try{
      await _client.rpc('hospitality_check_out_stay_settled',params:{
        'p_restaurant_id':widget.restaurantId,'p_stay_id':s!['id'],
        'p_actual_check_out_at':DateTime.now().toUtc().toIso8601String(),
        'p_notes':'Native Hotel Finance checkout'});
      _snack('Guest checked out and room turnover was queued.');await _load();
    }catch(e){_snack('Checkout blocked: $e');}
  }
  @override Widget build(BuildContext context){
    final due=_folios.fold<int>(0,(sum,f)=>sum+(((f['total_paise'] as num?)?.toInt()??0)-((f['paid_paise'] as num?)?.toInt()??0)).clamp(0,1<<62));
    return Scaffold(appBar:AppBar(title:const Text('Guest Folios & Finance'),actions:[IconButton(onPressed:_load,icon:const Icon(Icons.refresh))]),
      body:_loading?const Center(child:CircularProgressIndicator()):_error!=null?Center(child:Text('Unable to load folios: $_error')):
      RefreshIndicator(onRefresh:_load,child:ListView(padding:const EdgeInsets.all(16),children:[
        Card(child:ListTile(title:const Text('Outstanding guest balances'),subtitle:Text('${_folios.length} folios · $_pending offline operation(s) queued'),trailing:Text(_money(due),style:Theme.of(context).textTheme.titleLarge))),
        if(_folios.isEmpty)const Card(child:Padding(padding:EdgeInsets.all(20),child:Text('No guest folios found.'))),
        for(final f in _folios)_card(f),
      ])));
  }
  Widget _card(Map<String,dynamic> f){
    final guest=f['guest'] as Map<String,dynamic>?,room=f['room'] as Map<String,dynamic>?,stay=f['stay'] as Map<String,dynamic>?;
    final total=(f['total_paise'] as num?)?.toInt()??0,paid=(f['paid_paise'] as num?)?.toInt()??0,due=total-paid;
    final active=stay?['status']=='active'&&f['status']=='open';
    return Card(margin:const EdgeInsets.only(bottom:12),child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Row(children:[Expanded(child:Text(guest?['full_name']?.toString()??'Guest folio',style:Theme.of(context).textTheme.titleMedium)),Chip(label:Text(f['status'].toString()))]),
      Text('Room ${room?['room_number']??'—'} · ${guest?['phone']??''}'),
      Wrap(spacing:14,children:[Text('Total ${_money(total)}'),Text('Paid ${_money(paid)}'),Text('Due ${_money(due)}',style:const TextStyle(fontWeight:FontWeight.bold))]),
      Wrap(spacing:4,runSpacing:4,children:[
        OutlinedButton(onPressed:_busy||!active?null:()=>_charge(f),child:const Text('Add charge')),
        FilledButton.tonal(onPressed:_busy||!active||due<=0?null:()=>_payment(f),child:const Text('Payment')),
        OutlinedButton(onPressed:()=>_history(f),child:const Text('History')),
        OutlinedButton(onPressed:()=>_invoice(f),child:const Text('Invoice')),
        OutlinedButton(onPressed:paid<=0?null:()=>_refund(f),child:const Text('Refund')),
        OutlinedButton(onPressed:!active||due!=0?null:()=>_checkout(f),child:const Text('Checkout')),
      ]),
    ])));
  }
}

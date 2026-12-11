// ignore_for_file: prefer_interpolation_to_compose_strings, deprecated_member_use
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import '../data/auth_repository.dart';
import '../services/payroll_payslip_pdf.dart';
import '../widgets/pos_responsive.dart';

class PayrollPage extends StatefulWidget {
  const PayrollPage({super.key, required this.actor});
  final AuthSession actor;
  @override
  State<PayrollPage> createState() => _PayrollPageState();
}

class _PayrollPageState extends State<PayrollPage> with SingleTickerProviderStateMixin {
  final client = sb.Supabase.instance.client;
  late final TabController tabs;
  bool loading = true, busy = false, allowed = false;
  String? error;
  List<Map<String,dynamic>> employees = [], attendance = [], runs = [], balances = [], breakdown = [];
  String? selectedRun;
  String paymentFilter = 'all';
  DateTime month = DateTime(DateTime.now().year, DateTime.now().month);
  String get restaurantId => widget.actor.restaurantId ?? '';
  static const tabNames = ['Overview','Employees','Attendance','Payroll','Payments'];

  @override
  void initState() { super.initState(); tabs = TabController(length: 5, vsync: this); load(); }
  @override
  void dispose() { tabs.dispose(); super.dispose(); }

  String date(DateTime d) => d.year.toString().padLeft(4,'0')+'-'+d.month.toString().padLeft(2,'0')+'-'+d.day.toString().padLeft(2,'0');
  String money(Object? v, [String currency='INR']) => currency+' '+((v as num?)?.toDouble() ?? 0).toStringAsFixed(2);
  String monthName(DateTime d) => const ['January','February','March','April','May','June','July','August','September','October','November','December'][d.month-1]+' '+d.year.toString();

  Future<void> load() async {
    if (!mounted) return;
    setState(() { loading=true; error=null; });
    try {
      if (client.auth.currentUser == null || restaurantId.isEmpty) {
        throw const sb.AuthException('Sign in with your cloud restaurant account to access payroll. Local-only sessions do not have cloud payroll access.');
      }
      final access = await client.rpc('can_manage_payroll', params: {'p_restaurant_id':restaurantId});
      if (access != true) throw const sb.AuthException('Payroll access requires owner, manager, or payroll.manage permission.');
      allowed=true;
      await Future.wait([loadEmployees(),loadAttendance(),loadRuns(),loadBalances()]);
    } catch(e) { error = e is sb.PostgrestException ? e.message : e.toString(); }
    finally { if(mounted) setState(()=>loading=false); }
  }

  Future<void> loadEmployees() async {
    final rows=await client.from('payroll_employee_salary_profiles')
      .select('id,employee_code,employee_name,email,phone,department,designation,date_of_joining,employment_status,pay_frequency,basic_salary,gross_salary,currency_code,effective_from')
      .eq('restaurant_id',restaurantId).order('employee_name');
    employees=List<Map<String,dynamic>>.from(rows);
  }
  Future<void> loadAttendance() async {
    final rows=await client.from('payroll_attendance_records')
      .select('id,employee_salary_profile_id,attendance_date,attendance_status,clock_in,clock_out,late_minutes,overtime_minutes')
      .eq('restaurant_id',restaurantId).gte('attendance_date',date(DateTime(month.year,month.month,1)))
      .lte('attendance_date',date(DateTime(month.year,month.month+1,0)))
      .order('attendance_date',ascending:false).limit(500);
    attendance=List<Map<String,dynamic>>.from(rows);
  }
  Future<void> loadRuns() async {
    final rows=await client.from('payroll_calculation_runs')
      .select('id,period_start,period_end,status,employee_count,gross_total,deduction_total,net_total,validation_errors')
      .eq('restaurant_id',restaurantId).order('period_start',ascending:false).limit(100);
    runs=List<Map<String,dynamic>>.from(rows);
    final wf=await client.from('payroll_processing_workflows')
      .select('payroll_run_id,workflow_status').eq('restaurant_id',restaurantId);
    final byId={for(final x in wf) x['payroll_run_id'].toString():x['workflow_status']};
    for(final r in runs){r['workflow_status']=byId[r['id'].toString()]??'draft';}
  }
  Future<void> loadBalances() async {
    final rows=await client.from('payroll_salary_payment_balances')
      .select('payroll_run_id,payroll_item_id,employee_salary_profile_id,employee_code,employee_name,period_start,period_end,workflow_status,currency_code,gross_pay,total_deductions,net_pay,paid_amount,pending_amount,payment_status')
      .eq('restaurant_id',restaurantId).order('period_start',ascending:false).limit(1000);
    balances=List<Map<String,dynamic>>.from(rows);
  }
  Future<void> loadBreakdown(String id) async {
    final rows=await client.from('payroll_employee_salary_breakdown')
      .select('employee_name,employee_code,present_days,unpaid_days,gross_pay,total_deductions,net_pay,currency_code')
      .eq('restaurant_id',restaurantId).eq('payroll_run_id',id).order('employee_name');
    if(!mounted)return;
    setState(()=>breakdown=List<Map<String,dynamic>>.from(rows));
    selectedRun=id;
  }
  Future<void> act(Future<void> Function() fn) async {
    if(busy)return;setState(()=>busy=true);
    try{await fn();}catch(e){if(mounted)setState(()=>error=e is sb.PostgrestException?e.message:e.toString());}
    finally{if(mounted)setState(()=>busy=false);}
  }

  Future<void> editEmployee([Map<String,dynamic>? e]) async {
    final form=GlobalKey<FormState>();
    final code=TextEditingController(text:e?['employee_code']?.toString()??'');
    final name=TextEditingController(text:e?['employee_name']?.toString()??'');
    final dept=TextEditingController(text:e?['department']?.toString()??'');
    final designation=TextEditingController(text:e?['designation']?.toString()??'');
    final basic=TextEditingController(text:e?['basic_salary']?.toString()??'0');
    final gross=TextEditingController(text:e?['gross_salary']?.toString()??'0');
    final effective=TextEditingController(text:e?['effective_from']?.toString()??date(DateTime.now()));
    String frequency=e?['pay_frequency']?.toString()??'monthly';
    String currency=e?['currency_code']?.toString()??'INR';
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:Text(e==null?'Add employee':'Edit salary profile'),
      content:SizedBox(width:PosResponsive.dialogWidth(context,maxWidth:520),child:Form(key:form,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        field(code,'Employee code'),field(name,'Employee name'),field(dept,'Department',required:false),field(designation,'Designation',required:false),
        field(basic,'Basic salary',keyboard:const TextInputType.numberWithOptions(decimal:true)),
        field(gross,'Gross salary',keyboard:const TextInputType.numberWithOptions(decimal:true)),field(effective,'Effective from (YYYY-MM-DD)'),
        DropdownButtonFormField<String>(value:frequency,decoration:const InputDecoration(labelText:'Pay frequency'),items:const ['weekly','biweekly','semimonthly','monthly','quarterly','annual'].map((v)=>DropdownMenuItem(value:v,child:Text(v))).toList(),onChanged:(v){if(v!=null)frequency=v;}),
        DropdownButtonFormField<String>(value:currency,decoration:const InputDecoration(labelText:'Currency'),items:const ['INR','USD','EUR','GBP'].map((v)=>DropdownMenuItem(value:v,child:Text(v))).toList(),onChanged:(v){if(v!=null)currency=v;}),
      ])))),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),FilledButton(onPressed:()=>form.currentState!.validate()?Navigator.pop(ctx,true):null,child:const Text('Save'))],
    ));
    if(ok!=true)return;
    await act(() async {
      final payload={'employee_code':code.text.trim(),'employee_name':name.text.trim(),'department':dept.text.trim().isEmpty?null:dept.text.trim(),'designation':designation.text.trim().isEmpty?null:designation.text.trim(),'basic_salary':double.tryParse(basic.text)??0,'gross_salary':double.tryParse(gross.text)??0,'effective_from':effective.text.trim(),'pay_frequency':frequency,'currency_code':currency};
      if(e==null){await client.from('payroll_employee_salary_profiles').insert({...payload,'restaurant_id':restaurantId,'created_by':client.auth.currentUser!.id});}
      else{await client.from('payroll_employee_salary_profiles').update(payload).eq('restaurant_id',restaurantId).eq('id',e['id']);}
      await loadEmployees();
      if(mounted)setState((){});
    });
  }
  Widget field(TextEditingController c,String label,{bool required=true,TextInputType? keyboard})=>Padding(padding:const EdgeInsets.only(bottom:10),child:TextFormField(controller:c,keyboardType:keyboard,decoration:InputDecoration(labelText:label,border:const OutlineInputBorder()),validator:(v)=>required&&(v==null||v.trim().isEmpty)?'Required':null));

  Future<void> generate() async {
    final id=await client.rpc('generate_monthly_payroll',params:{'p_restaurant_id':restaurantId,'p_month':date(DateTime(month.year,month.month,1))});
    await loadRuns();await loadBalances();await loadBreakdown(id.toString());
    if(mounted)setState((){});
  }
  Future<void> runRpc(String rpc,String id,{Map<String,dynamic>? args}) async {
    await client.rpc(rpc,params:{'p_run_id':id,...?args});
    await loadRuns();await loadBalances();
    if(selectedRun==id)await loadBreakdown(id);
    if(mounted)setState((){});
  }
  Future<void> recordPayment(Map<String,dynamic> row) async {
    final amount=TextEditingController(text:row['pending_amount'].toString());
    String method='upi';
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,setDialog)=>AlertDialog(
      title:Text('Record salary payment · '+row['employee_name'].toString()),
      content:Column(mainAxisSize:MainAxisSize.min,children:[
        Text('Pending: '+money(row['pending_amount'],row['currency_code'].toString())),
        field(amount,'Amount',keyboard:const TextInputType.numberWithOptions(decimal:true)),
        DropdownButtonFormField<String>(value:method,items:const ['upi','bank','cash'].map((v)=>DropdownMenuItem(value:v,child:Text(v.toUpperCase()))).toList(),onChanged:(v){if(v!=null)setDialog(()=>method=v);}),
      ]),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),FilledButton(onPressed:()=>double.tryParse(amount.text)!=null&&double.parse(amount.text)>0?Navigator.pop(ctx,true):null,child:const Text('Record'))],
    )));
    if(ok!=true)return;
    await act(()async{
      await client.rpc('record_payroll_salary_payment',params:{'p_payroll_run_id':row['payroll_run_id'],'p_employee_salary_profile_id':row['employee_salary_profile_id'],'p_amount':double.parse(amount.text),'p_payment_method':method,'p_payment_reference':null,'p_paid_on':date(DateTime.now()),'p_notes':''});
      await loadBalances();if(mounted)setState((){});
    });
  }
  Future<void> payslip(Map<String,dynamic> row) async {
    await act(()async{
      final payments=await client.from('payroll_salary_payments').select('amount,payment_method,payment_reference,paid_on').eq('restaurant_id',restaurantId).eq('payroll_item_id',row['payroll_item_id']).order('paid_on');
      final bytes=await PayrollPayslipPdf.build(businessName:widget.actor.restaurantName??'Funtastik POS',employeeName:row['employee_name'].toString(),employeeCode:row['employee_code'].toString(),periodStart:DateTime.parse(row['period_start'].toString()),periodEnd:DateTime.parse(row['period_end'].toString()),currencyCode:row['currency_code'].toString(),grossPay:(row['gross_pay'] as num).toDouble(),deductions:(row['total_deductions'] as num).toDouble(),netPay:(row['net_pay'] as num).toDouble(),paidAmount:(row['paid_amount'] as num).toDouble(),pendingAmount:(row['pending_amount'] as num).toDouble(),paymentEntries:List<Map<String,Object?>>.from(payments.map((x)=>Map<String,Object?>.from(x))));
      await PayrollPayslipPdf.shareOrDownload(bytes,name:'payslip-'+row['employee_code'].toString()+'-'+row['period_start'].toString()+'.pdf');
    });
  }

  @override
  Widget build(BuildContext context) {
    final pad=PosResponsive.pagePadding(context);
    return Column(children:[
      Padding(padding:EdgeInsets.fromLTRB(pad,12,pad,8),child:Row(children:[
        const Icon(Icons.account_balance_wallet_outlined),const SizedBox(width:10),
        Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text('Payroll Management',style:Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight:FontWeight.w800)),
          Text(widget.actor.restaurantName??'Funtastik POS',style:Theme.of(context).textTheme.bodySmall),
        ])),
        IconButton(onPressed:loading||busy?null:load,icon:const Icon(Icons.refresh)),
      ])),
      if(error!=null)Padding(padding:EdgeInsets.symmetric(horizontal:pad),child:Text(error!,style:TextStyle(color:Theme.of(context).colorScheme.error))),
      if(busy)const LinearProgressIndicator(),
      Expanded(child:loading?const Center(child:CircularProgressIndicator()):!allowed?Center(child:Padding(padding:EdgeInsets.all(pad),child:Text(error??'Payroll access unavailable.'))):Column(children:[
        TabBar(controller:tabs,isScrollable:true,tabs:tabNames.map((v)=>Tab(text:v)).toList()),
        Expanded(child:TabBarView(controller:tabs,children:[overview(),employeeTab(),attendanceTab(),payrollTab(),paymentsTab()])),
      ])),
    ]);
  }
  Widget metric(String title,String value,IconData icon)=>Card(child:Padding(padding:const EdgeInsets.all(14),child:Row(children:[Icon(icon),const SizedBox(width:10),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(title),Text(value,style:Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight:FontWeight.bold))]))])));
  Widget overview()=>RefreshIndicator(onRefresh:load,child:ListView(padding:const EdgeInsets.all(14),children:[
    LayoutBuilder(builder:(ctx,c){final n=PosResponsive.gridColumns(c,phone:1,tablet:2,wide:4);return GridView.count(shrinkWrap:true,physics:const NeverScrollableScrollPhysics(),crossAxisCount:n,crossAxisSpacing:8,mainAxisSpacing:8,childAspectRatio:n==1?3.2:1.6,children:[
      metric('Active employees',employees.where((e)=>e['employment_status']=='active').length.toString(),Icons.people_outline),
      metric('Present this month',attendance.where((a)=>a['attendance_status']=='present').length.toString(),Icons.event_available),
      metric('Pending approvals',runs.where((r)=>r['workflow_status']=='submitted').length.toString(),Icons.approval),
      metric('Pending salary',money(balances.fold<double>(0,(s,r)=>s+((r['pending_amount'] as num?)?.toDouble()??0))),Icons.payments),
    ]);}),
    const SizedBox(height:12),Text('Recent payroll runs',style:Theme.of(context).textTheme.titleLarge),
    ...runs.take(5).map(runCard),
  ]));
  Widget employeeTab(){
    final filtered=employees.where((e)=>[e['employee_name'],e['employee_code'],e['department']].any((v)=>v.toString().toLowerCase().contains(_employeeSearch.toLowerCase()))).toList();
    return Column(children:[
      Padding(padding:const EdgeInsets.all(10),child:Row(children:[
        Expanded(child:TextField(decoration:const InputDecoration(prefixIcon:Icon(Icons.search),labelText:'Search employees',border:OutlineInputBorder()),onChanged:(v)=>setState(()=>_employeeSearch=v))),
        IconButton.filled(onPressed:busy?null:()=>editEmployee(),icon:const Icon(Icons.add)),
      ])),
      Expanded(child:ListView(children:filtered.map((e)=>Card(margin:const EdgeInsets.symmetric(horizontal:10,vertical:4),child:ListTile(
        title:Text(e['employee_name'].toString()+' · '+e['employee_code'].toString()),
        subtitle:Text((e['department']??'No department').toString()+' · '+(e['designation']??'').toString()+'\nBasic '+money(e['basic_salary'],e['currency_code'].toString())+' · Gross '+money(e['gross_salary'],e['currency_code'].toString())+'\n'+e['employment_status'].toString()),
        isThreeLine:true,trailing:IconButton(icon:const Icon(Icons.edit_outlined),onPressed:busy?null:()=>editEmployee(e)),
      ))).toList())),
    ]);
  }
  String _employeeSearch='';
  Widget attendanceTab(){
    final byId={for(final e in employees)e['id'].toString():e};
    return Column(children:[
      Padding(padding:const EdgeInsets.all(10),child:Row(children:[
        Expanded(child:Text('Attendance · '+monthName(month),style:Theme.of(context).textTheme.titleMedium)),
        IconButton(onPressed:busy?null:()=>act(()async{await loadAttendance();setState((){});}),icon:const Icon(Icons.refresh)),
      ])),
      Expanded(child:attendance.isEmpty?const Center(child:Text('No attendance records for this month.')):ListView(children:attendance.map((a){
        final e=byId[a['employee_salary_profile_id'].toString()];
        return Card(child:ListTile(title:Text(e?['employee_name']?.toString()??'Employee'),subtitle:Text(a['attendance_date'].toString()+' · '+a['attendance_status'].toString()+' · Late '+a['late_minutes'].toString()+' min · OT '+a['overtime_minutes'].toString()+' min')));
      }).toList())),
    ]);
  }
  Widget payrollTab()=>ListView(padding:const EdgeInsets.all(12),children:[
    Card(child:Padding(padding:const EdgeInsets.all(12),child:Wrap(spacing:8,runSpacing:8,children:[
      Text(monthName(month),style:Theme.of(context).textTheme.titleMedium),
      OutlinedButton(onPressed:busy?null:()async{final d=await showDatePicker(context:context,initialDate:month,firstDate:DateTime(2020),lastDate:DateTime.now().add(const Duration(days:365)),initialDatePickerMode:DatePickerMode.year);if(d!=null){setState(()=>month=DateTime(d.year,d.month));await act(()async{await loadAttendance();});}},child:const Text('Choose month')),
      FilledButton.icon(onPressed:busy?null:()=>act(generate),icon:const Icon(Icons.calculate),label:const Text('Generate payroll')),
    ]))),
    ...runs.map(runCard),
    if(selectedRun!=null)Text('Employee breakdown',style:Theme.of(context).textTheme.titleLarge),
    ...breakdown.map((b)=>Card(child:ListTile(title:Text(b['employee_name'].toString()+' · '+b['employee_code'].toString()),subtitle:Text('Present '+b['present_days'].toString()+' · Unpaid '+b['unpaid_days'].toString()+'\nGross '+money(b['gross_pay'],b['currency_code'].toString())+' · Deductions '+money(b['total_deductions'],b['currency_code'].toString())),isThreeLine:true,trailing:Text(money(b['net_pay'],b['currency_code'].toString()))))),
  ]);
  Widget runCard(Map<String,dynamic> r){
    final id=r['id'].toString(),state=r['workflow_status'].toString(),calc=r['status'].toString();
    return Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Row(children:[Expanded(child:Text(r['period_start'].toString()+' – '+r['period_end'].toString(),style:Theme.of(context).textTheme.titleMedium)),Chip(label:Text(state))]),
      Text(r['employee_count'].toString()+' employees · Gross '+money(r['gross_total'])+' · Net '+money(r['net_total'])),
      Wrap(spacing:4,children:[
        TextButton(onPressed:busy?null:()=>act(()=>loadBreakdown(id)),child:const Text('Breakdown')),
        if(calc=='draft'||calc=='validated')TextButton(onPressed:busy?null:()=>act(()async{await client.rpc('validate_payroll_run',params:{'p_run_id':id});await loadRuns();await loadBreakdown(id);}),child:const Text('Validate')),
        if(['draft','reopened','rejected'].contains(state)&&calc=='validated')TextButton(onPressed:busy?null:()=>act(()=>runRpc('submit_payroll_for_approval',id)),child:const Text('Submit')),
        if(state=='submitted')TextButton(onPressed:busy?null:()=>act(()=>runRpc('review_payroll_run',id,args:{'p_approve':true,'p_note':'Approved in Android Payroll'})),child:const Text('Approve')),
        if(state=='submitted')TextButton(onPressed:busy?null:()=>act(()=>runRpc('review_payroll_run',id,args:{'p_approve':false,'p_note':'Rejected in Android Payroll'})),child:const Text('Reject')),
        if(state=='approved')TextButton(onPressed:busy?null:()=>act(()=>runRpc('lock_payroll_run',id)),child:const Text('Lock')),
      ]),
    ])));
  }
  Widget paymentsTab(){
    final rows=balances.where((r)=>paymentFilter=='all'||r['payment_status']==paymentFilter).toList();
    return Column(children:[
      Padding(padding:const EdgeInsets.all(10),child:DropdownButtonFormField<String>(value:paymentFilter,decoration:const InputDecoration(labelText:'Payment status',border:OutlineInputBorder()),items:const [
        DropdownMenuItem(value:'all',child:Text('All statuses')),DropdownMenuItem(value:'pending',child:Text('Pending')),DropdownMenuItem(value:'partially_paid',child:Text('Partially paid')),DropdownMenuItem(value:'paid',child:Text('Paid')),
      ],onChanged:(v)=>setState(()=>paymentFilter=v??'all'))),
      Expanded(child:rows.isEmpty?const Center(child:Text('No salary payment balances.')):ListView(children:rows.map((r)=>Card(child:ListTile(
        title:Text(r['employee_name'].toString()+' · '+r['employee_code'].toString()),
        subtitle:Text(r['period_start'].toString()+' · Net '+money(r['net_pay'],r['currency_code'].toString())+'\nPaid '+money(r['paid_amount'],r['currency_code'].toString())+' · Pending '+money(r['pending_amount'],r['currency_code'].toString())+'\n'+r['payment_status'].toString()),isThreeLine:true,
        trailing:PopupMenuButton<String>(onSelected:(v){if(v=='pay'&&r['workflow_status']=='locked'&&(r['pending_amount'] as num)>0)recordPayment(r);if(v=='slip')payslip(r);},itemBuilder:(_)=>[
          if(r['workflow_status']=='locked'&&(r['pending_amount'] as num)>0)const PopupMenuItem(value:'pay',child:Text('Record payment')),
          const PopupMenuItem(value:'slip',child:Text('View / download payslip')),
        ]),
      ))).toList())),
    ]);
  }
}

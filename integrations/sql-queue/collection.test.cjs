const {test}=require("node:test");
const assert=require("node:assert/strict");
const fs=require("node:fs");
const {stripTypeScriptTypes}=require("node:module");
const row={Fecha:"2026-12-23",Turno:2,DeclaraEfe:100,DeclaraChe:0,DeclaraDol:0,DeclaraTar:50,Vales:0,ContraVale:0,TotalMV:30};
const columns=Object.keys(row);
const phone="5493410000000", id="aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const saved={idEstacion:1,fechaDesde:"2026-12-23",fechaHasta:"2026-12-23",turnoDesde:0,turnoHasta:99,database_name:"SiSRL",format:"xlsx",source:"whatsapp"};
function boot(file,opts={}){
 let handler,inserted,updated;const audits=[];
 const state={
  env:{SUPABASE_URL:"https://test.invalid",SUPABASE_SERVICE_ROLE_KEY:"fake-service",DOINGLIO_SQL_N8N_TOKEN:"n8n-secret",DOINGLIO_SQL_WORKER_TOKEN:"worker-secret"},
  rpc: async(name)=>({data:name==="doinglio_gateway_secret"?"gw-secret":name==="doinglio_sql_claim_next"?[{id,intent:"collection_report",phone_e164:phone,result_metadata:saved}]:[{allowed:opts.allowed!==false,reason:opts.allowed===false?"disabled":"allowed"}],error:null}),
  query(table){
   let action="select",values,filters={},excluded={},minimum={};
   const finish=()=>{if(table==="doinglio_wa_message_audit"){
     if(action==="upsert"){audits.push({...values,created_at:new Date().toISOString()});return {data:null,error:null}}
     return {data:audits.filter(a=>Object.entries(filters).every(([k,v])=>a[k]===v)&&Object.entries(excluded).every(([k,v])=>a[k]!==v)&&Object.entries(minimum).every(([k,v])=>a[k]>=v)).reverse().slice(0,1),error:null};
    }
    if(table==="doinglio_phone_access")return {data:{enabled:true,payment_exempt:true,station_ids:[1]},error:null};
    if(table==="doinglio_core_installations"){
      if(filters.installation_id)return {data:opts.bound?{database_name:opts.actualDatabase||"SiSRL",station_ids:opts.boundStations||[1]}:null,error:null};
      return {data:opts.subscriber?[]:[{database_name:"SiSRL",station_ids:[1]}],error:null};
    }
    if(table==="doinglio_phone_installation_access")return {data:opts.bound?{installation_id:id,database_name:opts.pinnedDatabase||"SiSRL"}:null,error:null};
    if(table==="doinglio_sql_question_queue"){
      if(action==="upsert"){inserted=values;return {error:null}}
      if(action==="update"){updated=values;return {data:{id},error:null}}
      if(file.includes("wa-gateway")&&inserted){const meta=inserted.result_metadata;return {data:{status:"answered",intent:"collection_report",reply_text:"SQL verificado",result_metadata:{...meta,source:"dbo.SalCaj+MP_OrdenPago+YPF_PaymentIntention",columns,rows:[{...row,Fecha:meta.fechaDesde,Turno:meta.turnoDesde}],row_count:1}},error:null}}
      return {data:{intent:"collection_report",result_metadata:saved},error:null};
    }
    throw new Error(table);
   };
   const chain={select(){return chain},eq(k,v){filters[k]=v;return chain},neq(k,v){excluded[k]=v;return chain},contains(){return chain},gte(k,v){minimum[k]=v;return chain},order(){return chain},limit(){return chain},upsert(v){action="upsert";values=v;return chain},update(v){action="update";values=v;return chain},maybeSingle(){return Promise.resolve(finish())},then(resolve,reject){return Promise.resolve(finish()).then(resolve,reject)}};
   return chain;
  }
 };
 const source=stripTypeScriptTypes(fs.readFileSync(require("node:path").join(__dirname,file),"utf8"),{mode:"strip"}).replace(/^import.*\n/gm,"");
 new Function("Deno","createClient",source)({env:{get:k=>state.env[k]},serve:fn=>handler=fn},()=>({rpc:state.rpc,from:state.query}));
 const call=async(body,token=file.includes("wa-gateway")?"gw-secret":"worker-secret")=>{let resp=await handler(new Request("https://test.invalid",{method:"POST",headers:{"x-doinglio-gateway-key":token,"x-doinglio-token":token,"content-type":"application/json"},body:JSON.stringify(body)}));return {status:resp.status,...await resp.json()}};
 return {call,get inserted(){return inserted},get updated(){return updated}};
}


test("recaudación: fecha y turnos, Excel por defecto y texto explícito",async()=>{
 for(const [text,from,to,s1,s2,format] of [
 ["recaudación del 23/12/2026","2026-12-23","2026-12-23",0,99,"xlsx"],
 ["recaudacion del 01/12/2026 al 23/12/2026 turnos 1 a 3","2026-12-01","2026-12-23",1,3,"xlsx"],
 ["recaudación 2026-12-23 turno 2 en texto","2026-12-23","2026-12-23",2,2,"text"],
 ["recaudación 23-12-2026 turnos 00-99","2026-12-23","2026-12-23",0,99,"xlsx"]
 ]){
 const x=boot("wa-gateway.ts");const out=await x.call({phone,message_id:"collection-test",text});
 assert.deepEqual(x.inserted.result_metadata,{...saved,fechaDesde:from,fechaHasta:to,turnoDesde:s1,turnoHasta:s2,format});
 assert.equal(out.reason,format==="xlsx"?"SQL_RESULT_XLSX":"SQL_RESULT");
 if(format==="xlsx"){assert.equal(out.attachment.rows[0].TotalMV,30);assert.deepEqual(out.attachment.columns,columns)}else assert.equal(out.attachment,undefined);
 }
});
test("recaudación rechaza fecha, rango, turno, estación o empresa no autorizada",async()=>{
 for(const [text,reason] of [["recaudación del 31/02/2026","INVALID_DATE"],["recaudación del 01/10/2026 al 23/12/2026","INVALID_DATE"],["recaudación turnos 9 a 1","INVALID_SHIFT"],["recaudacion turno 100","INVALID_SHIFT"],["recaudacion estación 2","STATION_REQUIRED"]]){
 const x=boot("wa-gateway.ts");const out=await x.call({phone,message_id:"invalid",text});assert.equal(out.reason,reason);assert.equal(x.inserted,undefined);
 }
 const x=boot("wa-gateway.ts",{subscriber:true});assert.equal((await x.call({phone,message_id:"unbound",text:"recaudación hoy"})).reason,"COMPANY_LINK_REQUIRED");
});
test("recaudación hoy: vinculación explícita Maestros",async()=>{
 const x=boot("wa-gateway.ts",{subscriber:true,bound:true,actualDatabase:"Maestros",pinnedDatabase:"Maestros"});const out=await x.call({phone,message_id:"bound",text:"recaudación hoy"});
 assert.equal(out.reason,"SQL_RESULT_XLSX");assert.equal(x.inserted.result_metadata.database_name,"Maestros");
});
test("cola conserva parámetros y filas exactas de recaudación",async()=>{
 const x=boot("edge-function.ts");const claim=await x.call({action:"claim"});for(const k of ["fechaDesde","fechaHasta","turnoDesde","turnoHasta","database_name","format","idEstacion"])assert.equal(claim.job[k],saved[k]);
 const m={...saved,source:"dbo.SalCaj+MP_OrdenPago+YPF_PaymentIntention",rows:[row],columns,row_count:1};
 const complete=await x.call({action:"complete",id,ok:true,reply_text:"OK",summary:m});assert.equal(complete.ok,true);assert.equal(x.updated.status,"answered");assert.deepEqual(x.updated.result_metadata.rows,[row]);
});
test("cola rechaza metadatos alterados, fechas y turnos fuera de rango",async()=>{
 for(const bad of [{fechaDesde:"2026-12-22"},{turnoHasta:3},{idEstacion:2},{database_name:"Otra"},{source:"otra"},{rows:[{...row,Fecha:"2026-12-22"}]},{rows:[{...row,Turno:100}]},{columns:["TotalMV"]}]){
 const x=boot("edge-function.ts");const out=await x.call({action:"complete",id,ok:true,reply_text:"OK",summary:{...saved,source:"dbo.SalCaj+MP_OrdenPago+YPF_PaymentIntention",rows:[row],columns,row_count:1,...bad}});assert.equal(out.verified,false);assert.equal(x.updated.status,"failed");
 }
});

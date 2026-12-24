const {test}=require("node:test");
const assert=require("node:assert/strict");
const fs=require("node:fs");
const {stripTypeScriptTypes}=require("node:module");
const row={ID_DESPACHO:10,FECHA:"2026-12-23 00:00:00.000",LITROS:7.5,PESOS:15000,OTRO:"dato"};
const columns=Object.keys(row);
const phone="5493410000000", id="aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const saved={idEstacion:1,fecha:"2026-12-23",cantidad:10,database_name:"SiSRL",format:"xlsx",source:"whatsapp"};
function boot(file,opts={}){
 let handler,inserted,updated;
 const state={
  env:{SUPABASE_URL:"https://test.invalid",SUPABASE_SERVICE_ROLE_KEY:"fake-service",DOINGLIO_SQL_N8N_TOKEN:"n8n-secret",DOINGLIO_SQL_WORKER_TOKEN:"worker-secret"},
  rpc: async(name)=>({data:name==="doinglio_gateway_secret"?"gw-secret":name==="doinglio_sql_claim_next"?[{id,intent:"dispatches_detail",phone_e164:phone,result_metadata:saved}]:[{allowed:true,reason:"allowed"}],error:null}),
  query(table){
   let action="select",values,filters={};
   const finish=()=>{if(table==="doinglio_wa_message_audit")return {data:null,error:null};
    if(table==="doinglio_phone_access")return {data:{enabled:true,payment_exempt:true,station_ids:[1]},error:null};
    if(table==="doinglio_core_installations")return {data:[{database_name:"SiSRL",station_ids:[1]}],error:null};
    if(table==="doinglio_sql_question_queue"){
      if(action==="upsert"){inserted=values;return {error:null}}
      if(action==="update"){updated=values;return {data:{id},error:null}}
      if(file.includes("wa-gateway")&&inserted){const meta=inserted.result_metadata;return {data:{status:"answered",intent:"dispatches_detail",reply_text:"SQL verificado",result_metadata:{...meta,source:"dbo.Despachos.FECHA",columns,rows:[row]}},error:null}}
      return {data:{intent:"dispatches_detail",result_metadata:saved},error:null};
    }
    throw new Error(table);
   };
   const chain={select(){return chain},eq(k,v){filters[k]=v;return chain},contains(){return chain},gte(){return chain},order(){return chain},limit(){return chain},upsert(v){action="upsert";values=v;return chain},update(v){action="update";values=v;return chain},maybeSingle(){return Promise.resolve(finish())},then(resolve,reject){return Promise.resolve(finish()).then(resolve,reject)}};
   return chain;
  }
 };
 const source=stripTypeScriptTypes(fs.readFileSync(require("node:path").join(__dirname,file),"utf8"),{mode:"strip"}).replace(/^import.*\n/gm,"");
 new Function("Deno","createClient",source)({env:{get:k=>state.env[k]},serve:fn=>handler=fn},()=>({rpc:state.rpc,from:state.query}));
 const call=async(body,token=file.includes("wa-gateway")?"gw-secret":"worker-secret")=>{let resp=await handler(new Request("https://test.invalid",{method:"POST",headers:{"x-doinglio-gateway-key":token,"x-doinglio-token":token,"content-type":"application/json"},body:JSON.stringify(body)}));return {status:resp.status,...await resp.json()}};
 return {call,get inserted(){return inserted},get updated(){return updated}};
}
test("Gateway: cantidad, FECHA y archivo Excel completo ISO/local",async()=>{for(const date of ["23-12-2026","2026-12-23"]){const x=boot("wa-gateway.ts");const out=await x.call({action:"authorize",phone,message_id:"msg-1",text:"dame los 10 despachos del "+date+" en excel"});assert.equal(out.reason,"SQL_RESULT_XLSX");assert.deepEqual(x.inserted.result_metadata,saved);assert.deepEqual(out.attachment.rows,[row]);assert.equal(out.attachment.file_name,"Despachos_2026-12-23_estacion_1.xlsx")}});
test("Gateway: cantidad variable, sin fecha, pide texto",async()=>{let x=boot("wa-gateway.ts");const out=await x.call({phone,message_id:"msg-2",text:"dame los 20 despachos por texto"});assert.equal(x.inserted.result_metadata.cantidad,20);assert.equal(x.inserted.result_metadata.fecha,"");assert.equal(x.inserted.result_metadata.format,"text");assert.equal(out.reason,"SQL_RESULT");assert.equal(out.attachment,undefined)});
test("Gateway: rechaza exceso cantidad, fecha inválida, estación no permitida y token incorrecto",async()=>{let x=boot("wa-gateway.ts");for(const [text,reason] of [["101 despachos en excel","INVALID_QUANTITY"],["10 despachos del 31-02-2026 en excel","INVALID_DATE"],["10 despachos del 23-12-2026 en excel estación 2","STATION_REQUIRED"]]){assert.equal((await x.call({phone,message_id:"msg-reject",text})).reason,reason);assert.equal(x.inserted,undefined)}assert.equal((await x.call({phone,message_id:"invalid",text:"10 despachos"},"invalid")).status,401)});
test("Queue: claim conserva parámetros y complete conserva filas exactas",async()=>{const x=boot("edge-function.ts");let out=await x.call({action:"claim"});assert.equal(out.job.cantidad,10);assert.equal(out.job.format,"xlsx");assert.equal(out.job.fecha,"2026-12-23");assert.equal(out.job.database_name,"SiSRL");let s={...saved,source:"dbo.Despachos.FECHA",rows:[row],columns,dispatches:1};out=await x.call({action:"complete",id,ok:true,reply_text:"OK",summary:s});assert.equal(out.ok,true);assert.equal(x.updated.status,"answered");assert.deepEqual(x.updated.result_metadata.rows,[row]);assert.equal(x.updated.result_metadata.idEstacion,1)});
test("Queue: rechaza respuesta que altera la fecha o devuelve fuente antigua",async()=>{for(const bad of [{fecha:"2026-12-22"},{source:"dbo.Despachos.ULDATE"},{cantidad:5}]){const x=boot("edge-function.ts");const out=await x.call({action:"complete",id,ok:true,reply_text:"OK",summary:{...saved,source:"dbo.Despachos.FECHA",rows:[row],columns,dispatches:1,...bad}});assert.equal(out.verified,false);assert.equal(x.updated.status,"failed");assert.equal(x.updated.result_metadata.rows,undefined)}});
test("n8n: convierte todas las columnas ordenadas sin tocar valores",()=>{const fn=new Function("$input",fs.readFileSync(require("node:path").join(__dirname,"excel-rows.js"),"utf8"));const result=fn({first:()=>({json:{attachment:{type:"xlsx",columns,rows:[row]}}})});assert.deepEqual(result,[{json:row}]);assert.deepEqual(Object.keys(result[0].json),columns)});
test("Gateway: despachos por fecha sin indicar formato devuelve Excel de 10",async()=>{const x=boot("wa-gateway.ts");const out=await x.call({phone,message_id:"msg-default",text:"despachos del 23-12-2026"});assert.equal(out.reason,"SQL_RESULT_XLSX");assert.equal(x.inserted.result_metadata.cantidad,10);assert.equal(x.inserted.result_metadata.format,"xlsx")});

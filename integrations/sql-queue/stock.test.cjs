const {test}=require("node:test");
const assert=require("node:assert/strict");
const fs=require("node:fs");
const {stripTypeScriptTypes}=require("node:module");
const row={_Ubicacion:"gondola",_Resultado:1,CODART:2902,STOCK:7.5};
const columns=Object.keys(row);
const phone="5493410000000", id="aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const saved={idEstacion:1,fecha:"2026-12-23",producto:"2902",ubicacion:"gondola",database_name:"SiSRL",format:"xlsx",source:"whatsapp"};
function boot(file,opts={}){
 let handler,inserted,updated;const audits=[];
 const state={
  env:{SUPABASE_URL:"https://test.invalid",SUPABASE_SERVICE_ROLE_KEY:"fake-service",DOINGLIO_SQL_N8N_TOKEN:"n8n-secret",DOINGLIO_SQL_WORKER_TOKEN:"worker-secret"},
  rpc: async(name)=>({data:name==="doinglio_gateway_secret"?"gw-secret":name==="doinglio_sql_claim_next"?[{id,intent:"product_stock",phone_e164:phone,result_metadata:saved}]:[{allowed:opts.allowed!==false,reason:opts.allowed===false?"disabled":"allowed"}],error:null}),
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
      if(file.includes("wa-gateway")&&inserted){const meta=inserted.result_metadata;return {data:{status:"answered",intent:"product_stock",reply_text:"SQL verificado",result_metadata:{...meta,source:"dbo.PA_ESTADISSTOCKAFECHAPORDEPOSITO",columns,rows:[{...row,_Ubicacion:meta.ubicacion==="deposito"?"deposito":"gondola"}],row_count:1}},error:null}}
      return {data:{intent:"product_stock",result_metadata:saved},error:null};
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

test("stock: código, fechas y ubicaciones, Excel predeterminado",async()=>{
 for(const [text,ubicacion,format,fecha] of [
 ["stock producto 2902 en góndola al 23/12/2026 en Excel","gondola","xlsx","2026-12-23"],
 ["stock artículo 2902 en depósito al 23-12-2026 en texto","deposito","text","2026-12-23"],
 ["stock 2902 depósito y góndola al 2026-12-23 en excel","ambos","xlsx","2026-12-23"],
 ["stock 2902 en ambos al 23/12/2026","ambos","xlsx","2026-12-23"],
 ["stock 2902 en depósito hoy","deposito","xlsx",new Intl.DateTimeFormat("sv-SE",{timeZone:"America/Argentina/Buenos_Aires",year:"numeric",month:"2-digit",day:"2-digit"}).format(new Date())]
 ]){
 const x=boot("wa-gateway.ts");const out=await x.call({phone,message_id:"stock-test",text});
 assert.deepEqual(x.inserted.result_metadata,{...saved,ubicacion,format,fecha});
 assert.equal(out.reason,format==="xlsx"?"SQL_RESULT_XLSX":"SQL_RESULT");
 if(format==="xlsx")assert.equal(out.attachment.rows[0].CODART,2902);else assert.equal(out.attachment,undefined);
 }
});
test("stock: pide código/ubicación y rechaza fecha o estación inválidas",async()=>{
 for(const [text,reason] of [["stock en depósito al 23/12/2026","PRODUCT_REQUIRED"],["stock 2902 al 23/12/2026","LOCATION_REQUIRED"],["stock 2902 en góndola al 31/02/2026","INVALID_DATE"],["stock 2902 en depósito estación 2","STATION_REQUIRED"]]){
 const x=boot("wa-gateway.ts");const out=await x.call({phone,message_id:"stock-invalid",text});assert.equal(out.reason,reason);assert.equal(x.inserted,undefined);
 }
});
test("cola: parámetros fijos y preservación de filas SQL",async()=>{
 const x=boot("edge-function.ts");const claim=await x.call({action:"claim"});for(const k of ["producto","ubicacion","fecha","database_name","format","idEstacion"])assert.equal(claim.job[k],saved[k]);
 const m={...saved,source:"dbo.PA_ESTADISSTOCKAFECHAPORDEPOSITO",rows:[row],columns,row_count:1};
 const complete=await x.call({action:"complete",id,ok:true,reply_text:"OK",summary:m});
 assert.equal(complete.ok,true);assert.equal(x.updated.status,"answered");assert.deepEqual(x.updated.result_metadata.rows,[row]);
});
test("cola: rechaza resultado de otro producto, fecha, ubicación, estación o fuente",async()=>{
 for(const bad of [{producto:"9999"},{fecha:"2026-12-22"},{ubicacion:"deposito"},{idEstacion:2},{source:"otra"},{rows:[{...row,_Ubicacion:"deposito"}]}]){
 const x=boot("edge-function.ts");const out=await x.call({action:"complete",id,ok:true,reply_text:"OK",summary:{...saved,source:"dbo.PA_ESTADISSTOCKAFECHAPORDEPOSITO",rows:[row],columns,row_count:1,...bad}});assert.equal(out.verified,false);assert.equal(x.updated.status,"failed");
 }
});

test("stock: «Ambos» conserva el artículo, fecha y Excel de la pregunta anterior",async()=>{
 const x=boot("wa-gateway.ts");const first=await x.call({phone,message_id:"first",text:"dame stock del 1802 al 22/12/2026 en Excel"});
 assert.equal(first.reason,"LOCATION_REQUIRED");assert.equal(x.inserted,undefined);
 const out=await x.call({phone,message_id:"follow",text:"Ambos"});assert.equal(out.reason,"SQL_RESULT_XLSX");
 assert.deepEqual(x.inserted.result_metadata,{...saved,producto:"1802",fecha:"2026-12-22",ubicacion:"ambos"});
});
test("stock: «1802 ambos» funciona también sin contexto",async()=>{
 const x=boot("wa-gateway.ts");const out=await x.call({phone,message_id:"short",text:"1802 ambos"});
 assert.equal(out.reason,"SQL_RESULT_XLSX");assert.equal(x.inserted.result_metadata.producto,"1802");assert.equal(x.inserted.result_metadata.ubicacion,"ambos");
});
test("stock: «Ambos» sin contexto, de otro teléfono o después de otra pregunta no ejecuta SQL",async()=>{
 const x=boot("wa-gateway.ts");
 assert.equal((await x.call({phone,message_id:"bare",text:"Ambos"})).reason,"PRODUCT_REQUIRED");
 await x.call({phone,message_id:"pending",text:"stock 1802 al 23/12/2026"});
 assert.equal((await x.call({phone:"5493410000001",message_id:"other",text:"Ambos"})).reason,"PRODUCT_REQUIRED");
 await x.call({phone,message_id:"unrelated",text:"empresa"});
 assert.equal((await x.call({phone,message_id:"late",text:"Ambos"})).reason,"PRODUCT_REQUIRED");
 assert.equal(x.inserted,undefined);
});
test("stock: acceso denegado no recupera ni ejecuta una continuación",async()=>{
 const x=boot("wa-gateway.ts",{allowed:false});const out=await x.call({phone,message_id:"denied",text:"1802 ambos"});assert.equal(out.allowed,false);assert.equal(x.inserted,undefined);
});

test("subscriber 1049: explicit link resolves SiSRL without admin role",async()=>{
 const x=boot("wa-gateway.ts",{subscriber:true,bound:true});
 const out=await x.call({phone,message_id:"subscriber",text:"stock 1802 en ambos"});assert.equal(out.reason,"SQL_RESULT_XLSX");assert.equal(x.inserted.result_metadata.database_name,"SiSRL");assert.equal(x.inserted.result_metadata.producto,"1802");
});
test("subscriber cannot query a different company or station via shared station number",async()=>{
 for(const opts of [{subscriber:true},{subscriber:true,bound:true,actualDatabase:"OtraEmpresa"},{subscriber:true,bound:true,boundStations:[2]}]){
 const x=boot("wa-gateway.ts",opts);const out=await x.call({phone,message_id:"subscriber-denied",text:"stock 1802 en ambos"});assert.equal(out.reason,"COMPANY_LINK_REQUIRED");assert.equal(x.inserted,undefined);
 }
});

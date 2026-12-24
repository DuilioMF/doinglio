const a=$input.first().json.attachment;
if(a?.type!=='xlsx'||!Array.isArray(a.columns)||!a.columns.length||!Array.isArray(a.rows)||!a.rows.length||a.rows.length>100) throw new Error('Detalle XLSX no verificado');
return a.rows.map(r=>({json:Object.fromEntries(a.columns.map(c=>[c,r[c]??null]))}));
const assert=require('node:assert/strict');
const handler=require('../api/roboflow-workflow');
const image='data:image/png;base64,iVBORw0KGgo=';
const token='a'.repeat(64),proof='11111111-1111-4111-8111-111111111111';
(async()=>{
 const previousKey=process.env.ROBOFLOW_API_KEY,previousService=process.env.SUPABASE_SERVICE_ROLE_KEY,previousFetch=global.fetch;
 const previousSecret=process.env.SUPABASE_SECRET_KEY;
 let upstream,status=200,calls=0;
 const failures=[];
 const receipt={name:'JE**O D.',number:'09123456789',amount:'150.00',reference_number:'6028 871 884223',date:'2025-05-20',time:'4:01 PM',raw_extraction:'GCash Sent to JE**O D. Amount PHP150 Ref No 6028871884223',parse_error:false};
 async function send(body,headers={'x-gcord-session':token}){let code,data;await handler({method:'POST',headers,body},{status(n){code=n;return this},json(v){data=v}});return {code,data};}
 try{
  delete process.env.ROBOFLOW_API_KEY;
  assert.equal((await send({image})).data.fallback,true);
  process.env.ROBOFLOW_API_KEY='test-key';
  delete process.env.SUPABASE_SECRET_KEY;
  delete process.env.SUPABASE_SERVICE_ROLE_KEY;
  const missingKey=await send({image});
  assert.equal(missingKey.code,503);
  assert.match(missingKey.data.error,/server-side Supabase secret key/);
  process.env.SUPABASE_SERVICE_ROLE_KEY='server-only-test-key';
  global.fetch=async(url,options)=>{
   calls++;
   if(url.includes('/rest/v1/rpc/')){
    const secret=process.env.SUPABASE_SECRET_KEY;
    assert.equal(options.headers.apikey,secret || 'server-only-test-key');
    assert.equal(options.headers.Authorization,secret ? undefined : 'Bearer server-only-test-key');
   }
   if(url.includes('/app_current_user_id'))return {ok:true,json:async()=>2};
   if(url.includes('/app_log_receipt_failure')){
    assert.equal(options.headers['x-gcord-session'],token);
    failures.push(JSON.parse(options.body));
    return {ok:true};
   }
   if(url.includes('/app_issue_receipt_proof')){assert.equal(options.headers['x-gcord-session'],token);assert.equal(JSON.parse(options.body).p_receipt.reference_number,'6028871884223');return {ok:true,json:async()=>proof};}
   assert.equal(options.headers.Authorization,undefined);
   assert.equal(JSON.parse(options.body).api_key,'test-key');
   return {ok:status===200,status,json:async()=>upstream};
  };
  for(const format of [[receipt],receipt,{outputs:[receipt]},{outputs:[{receipt}]},{outputs:[{model:{output:JSON.stringify(receipt)}}]},{outputs:[{result:'```json\n'+JSON.stringify(receipt)+'\n```'}]}]){
   upstream=format;const result=await send({image});assert.equal(result.code,200);assert.equal(result.data.receipt_proof,proof);assert.equal(result.data.reference_number,'6028871884223');assert.equal(result.data.verification_status,'requires_verification');
  }
  process.env.SUPABASE_SECRET_KEY='sb_secret_test';
  delete process.env.SUPABASE_SERVICE_ROLE_KEY;
  upstream=receipt;
  assert.equal((await send({image,mode:'upload'})).data.receipt_proof,proof);
  for(const bad of [{...receipt,raw_extraction:'Holiday picture'},{...receipt,reference_number:''},{...receipt,date:''},{...receipt,amount:'-100'},{...receipt,amount:'1,25.50'},{...receipt,date:'2025-02-30'},{...receipt,name:''},[]]){upstream=bad;assert.equal((await send({image})).code,422);}
  const before=calls;assert.equal((await send({image},{})).code,401);assert.equal(calls,before,'missing session must not reach OCR');
  assert.equal((await send({imageUrl:'https://example.com/image.png'})).code,400);
  upstream={message:'Missing receipt_image input test-key'};status=400;
  const error=await send({image,mode:'upload'});assert.equal(error.code,400);assert(error.data.error.includes('Missing receipt_image'));assert(!error.data.error.includes('test-key'));
  assert.deepEqual(failures,[...Array(8).fill({p_mode:'camera',p_reason:'unreadable_receipt'}),{p_mode:'upload',p_reason:'extraction_unavailable'}]);
  console.log('Receipt backend PASS: structured formats, image/session rejection, missing/invalid fields, server proof and secret redaction');
 }finally{global.fetch=previousFetch;if(previousKey===undefined)delete process.env.ROBOFLOW_API_KEY;else process.env.ROBOFLOW_API_KEY=previousKey;if(previousService===undefined)delete process.env.SUPABASE_SERVICE_ROLE_KEY;else process.env.SUPABASE_SERVICE_ROLE_KEY=previousService;if(previousSecret===undefined)delete process.env.SUPABASE_SECRET_KEY;else process.env.SUPABASE_SECRET_KEY=previousSecret;}
})().catch(error=>{console.error(error);process.exitCode=1});

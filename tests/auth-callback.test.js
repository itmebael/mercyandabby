const assert=require('node:assert/strict');
const fs=require('node:fs'),vm=require('node:vm');
const source=fs.readFileSync('verified-auth.js','utf8');
async function callback({search='?code=oauth-code',hash='',user={id:2,role:'staff',verification_status:'verified',session_token:'session'},error}={}){
 let exchanged=0,signedOut=0,saved,destination;
 const fields={loginError:{style:{}},suEmail:{},signupView:{showModal(){this.open=true;},addEventListener(){}}};
 const context={Date,Intl,TextEncoder,URLSearchParams,URL,location:{href:'https://app.example/login.html'+search,search,hash,pathname:'/login.html',replace:value=>{destination=value}},history:{replaceState(){}},document:{getElementById:id=>fields[id],querySelector:()=>({addEventListener(){}})},GCORD_SUPABASE:{url:'https://example.supabase.co',anonKey:'public-key'},supabase:{createClient(url,key,options){assert.equal(options.auth.flowType,'pkce');assert.equal(options.auth.detectSessionInUrl,false);return {auth:{exchangeCodeForSession:async code=>{assert.equal(code,'oauth-code');exchanged++;return {data:{session:{user:{email:'staff@example.com'}}}};},getSession:async()=>({data:{session:{}}}),signOut:async()=>{signedOut++;}},rpc:async name=>{assert.equal(name,'app_login_verified_identity');return error?{error:{message:error}}:{data:user};}};}},GcordAPI:{setSession:value=>{saved=value;},isAdmin:value=>['admin','super_admin'].includes(value.role)}};
 context.window=context;vm.createContext(context);vm.runInContext(source,context);await new Promise(setImmediate);await new Promise(setImmediate);
 return {exchanged,signedOut,saved,destination,fields,context};
}
(async()=>{
 for(const role of ['staff','admin','super_admin']){const result=await callback({user:{id:2,role,verification_status:'verified',session_token:'database-issued'}});assert.equal(result.exchanged,1);assert.equal(result.saved.session_token,'database-issued');assert.equal(result.destination,role==='staff'?'dashboard.html':'admin-dashboard.html');assert.equal(result.signedOut,1);}
 const missing=await callback({user:{needs_registration:true,email:'staff@example.com'}});assert.equal(missing.saved,undefined);assert.equal(missing.fields.signupView.open,true);assert.equal(missing.fields.suEmail.readOnly,true);
 const rejected=await callback({error:'Registration rejected: Missing address'});assert.equal(rejected.saved,undefined);assert.match(rejected.fields.loginError.textContent,/Missing address/);
 const denied=await callback({search:'?error=access_denied&error_description=Google+sign-in+cancelled'});assert.equal(denied.exchanged,0);assert.match(denied.fields.loginError.textContent,/cancelled/);
 const pending=await callback({user:{id:2,role:'staff',verification_status:'pending'}});assert.equal(pending.saved,undefined);assert.match(pending.fields.loginError.textContent,/approval/);
 const checks=missing.context.GcordIdentity;assert.throws(()=>checks.checkPassword('Abc12!x'),/8 characters/); checks.checkPassword('Abc12!xy');
 await assert.rejects(checks.signup({password:'Strong@Test1234',confirm_password:'Strong@Test1234',phone:'09123456789',first_name:'Young',last_name:'User',birthday:'2020-01-01'}),/18 years old/);
 console.log('Authentication PASS: PKCE exchange once, staff/admin redirects, pending/rejected access, new Google registration, provider errors, password and age validation');
})().catch(error=>{console.error(error);process.exitCode=1});

const assert=require('node:assert/strict');
const fs=require('node:fs');
const vm=require('node:vm');
const handler=require('../api/roboflow-workflow');
async function send(body) { let code,data;await handler({method:'POST',body},{status(n){code=n;return this},json(value){data=value}});return {code,data}; }
(async()=>{
 for(const body of [{image:'data:application/pdf;base64,JVBERg=='},{image:'https://example.com/image.png'},{image:'data:image/png;base64,dGVzdA=='},'{bad json']) {
  const result=await send(body);assert.equal(result.code,400);assert(result.data.error);
 }
 for(const file of ['dashboard.html','scan.html','system-logs.html','admin-management.html','login.html','profile.html','admin-settings.html']) {
  for(const match of fs.readFileSync(file,'utf8').matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)) new vm.Script(match[1],{filename:file});
 }
 new vm.Script(fs.readFileSync('form-validation.js','utf8'));
 console.log('Receipt endpoint rejects documents, URL inputs, forged image types and malformed JSON; changed page scripts parse PASS');
})().catch(error=>{console.error(error);process.exitCode=1});

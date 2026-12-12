const assert=require('node:assert/strict');
const {chromium}=require('playwright');
const {spawn}=require('node:child_process');
const fs=require('node:fs');
const port=Number(process.env.TEST_PORT||8016),base='http://127.0.0.1:'+port;
const session={id:1,role:'admin',verification_status:'verified',session_token:'a'.repeat(64),first_name:'Admin',full_name:'Admin User',email:'admin@example.com'};
const users=[{...session,username:'admin',status:'active',created_at:'2026-01-01'}, {id:2,username:'staff',full_name:'Staff User',first_name:'Staff',last_name:'User',role:'staff',status:'active',verification_status:'verified',email:'staff@example.com',phone:'09123456789',created_at:'2026-01-01'}];
let transactions=Array.from({length:23},(_,i)=>({id:i+1,ref_no:String(1000000000000+i),recipient_name:'GCash Owner',recipient_number:'09123456789',sender_name:'Sender User',sender_number:'09123456789',claimant_name:'Customer Name',amount:100,txn_date:i<11?'2026-10-01':'2026-10-02',txn_time:'10:00:00',status:'verified',source:'manual',notes:'',created_by_user_id:2,created_at:'2026-10-03T10:00:00Z',is_deleted:i>=21,edit_count:0,claimed_at:'2026-10-03T10:00:00Z',receipt_verification_status:'not_applicable'})).reverse();
const automaticArchive = {is_deleted:true,deleted_by_user_id:null,deleted_by_name:'Scheduled maintenance',deletion_reason:'Automatic monthly archive'};
transactions.filter(row=>row.is_deleted).forEach(row=>Object.assign(row,automaticArchive));
let policy={monthly_archive:false,retention_schedule:'monthly',retention_months:12,retention_action:'archive'};
const logs=Array.from({length:25},(_,i)=>({id:i+1,actor_user_id:2,actor_name:'Staff User',actor_role:'staff',action_code:'TRANSACTION_CREATED',message:'Created transaction '+i,status:'success',created_at:'2026-10-03T10:00:00Z',is_archived:false}));
Object.assign(logs[0],{message:'Manual transaction saved',transaction_id:1,meta_json:{reference:'1000000000000',source:'manual'}});
function filterRows(rows,url){return rows.filter(row=>Array.from(url.searchParams).every(([key,value])=>{if(['select','order','limit','offset'].includes(key))return true;var index=value.indexOf('.'),operator=value.slice(0,index),expected=value.slice(index+1),actual=row[key];if(operator==='eq')return String(actual)===expected;if(operator==='gte')return String(actual)>=expected;if(operator==='lte')return String(actual)<=expected;if(operator==='lt')return String(actual)<expected;return true;}));}
(async()=>{
 const server=spawn(process.execPath,['local-server.js'],{env:{...process.env,PORT:String(port)},windowsHide:true,stdio:'pipe'});
 let browser;
 try{
  await new Promise((resolve,reject)=>{server.stdout.once('data',resolve);server.once('error',reject);server.once('exit',code=>reject(new Error('Server exited '+code)));});
  browser=await chromium.launch({executablePath:process.env.BROWSER_EXECUTABLE||'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe',headless:true});
  const context=await browser.newContext({viewport:{width:1440,height:900}});
  await context.addInitScript(value=>{if(location.pathname.endsWith('login.html'))localStorage.removeItem('gcord_session');else localStorage.setItem('gcord_session',JSON.stringify(value));},session);
  let hasClaimDate=true;
  let archiveAttempts=0;
  const routeHandler=async route=>{
   const url=new URL(route.request().url());
   if(url.hostname==='127.0.0.1')return route.continue();
   if(url.hostname==='psgc.cloud')return route.fulfill({json:{data:[{code:'1300000000',name:'National Capital Region'}]}});
   if(!url.hostname.endsWith('supabase.co'))return route.abort();
   const name=url.pathname.split('/').pop(),request=route.request();let data=[];
   if(url.pathname.includes('/rpc/')){
    const args=request.postDataJSON()||{};
    if(name==='app_current_user_id')data=request.headers()['x-gcord-session']==='b'.repeat(64)?2:1;
    else if(name==='app_current_user_role')data=request.headers()['x-gcord-session']==='b'.repeat(64)?'staff':'admin';
    else if(name==='app_approval_status')data='verified';
    else if(name==='app_get_operational_policy')data=policy;
    else if(name==='app_set_operational_policy'){policy={monthly_archive:args.p_monthly_archive,retention_schedule:args.p_schedule,retention_months:args.p_months,retention_action:args.p_action};data=null;}
    else if(name==='app_edit_transaction_parties'){const tx=transactions.find(row=>String(row.id)===String(args.p_transaction_id));if(tx.edit_count)return route.fulfill({status:400,json:{message:'Already edited'}});Object.assign(tx,{recipient_name:args.p_details.recipient,sender_name:args.p_details.sender,claimant_name:args.p_details.claimant,edit_count:1});data={id:tx.id};}
    else if(name==='app_soft_delete_transaction'){
     if(++archiveAttempts===1)return route.fulfill({status:403,json:{message:'Archive access denied.'}});
     Object.assign(transactions.find(row=>String(row.id)===String(args.p_transaction_id)),{is_deleted:true,deletion_reason:args.p_reason});
     data=null;
    }
    else if(name==='app_find_transaction_by_ref')data=transactions.filter(row=>row.ref_no===args.p_ref && row.status==='verified');
    else if(name==='app_duplicate_claim_details')data=transactions.filter(row=>row.ref_no===args.p_ref && row.status==='verified').map(row=>({claimed_by_name:row.claimant_name,claimed_at:row.claimed_at}));
    else if(name==='app_create_transaction'){data={...args.p_details,id:100,status:'verified',is_deleted:false,edit_count:0,created_at:new Date().toISOString(),receipt_verification_status:'not_applicable'};transactions.unshift(data);}
    else if(name==='app_change_password')data={ok:true};
    else if(name==='app_set_claim_date'){transactions.find(row=>String(row.id)===String(args.p_transaction_id)).claimed_at=args.p_date+'T00:00:00Z';data=null;}
    return route.fulfill({json:data});
   }
   if(name==='transactions'){
    if(!hasClaimDate && url.searchParams.get('select')?.split(',').includes('claimed_at')){
     return route.fulfill({status:400,json:{code:'42703',message:'column transactions.claimed_at does not exist'}});
    }
    data=filterRows(transactions,url);
    if(!hasClaimDate) data=data.map(({claimed_at,...row})=>row);
   }
   else if(name==='users'){data=filterRows(users,url);if(request.method()==='PATCH')data.forEach(user=>Object.assign(user,request.postDataJSON()));}
   else if(name==='system_logs')data=filterRows(logs,url);
   else if(name==='v_admin_account_stats')data={total_admins:1,total_staff:1};
   else if(name==='v_transaction_stats')data={total_transactions:22,verified_count:22,total_cash_out:2200};
   else if(name==='v_daily_transaction_trends'){
    const today=new Intl.DateTimeFormat('sv-SE',{timeZone:'Asia/Manila',year:'numeric',month:'2-digit',day:'2-digit'}).format(new Date());
    const dateAtOffset=offset=>new Date(Date.parse(today+'T00:00:00Z')+offset*86400000).toISOString().slice(0,10);
    const rows=[{txn_date:dateAtOffset(-6),total_count:3},{txn_date:today,total_count:6}];
    for(let offset=1;offset<=7;offset++) rows.push({txn_date:dateAtOffset(offset),total_count:99});
    data=filterRows(rows,url).sort((a,b)=>b.txn_date.localeCompare(a.txn_date)).slice(0,Number(url.searchParams.get('limit')||rows.length));
   }
   else if(name==='user_security_settings')data={login_alerts:true,duplicate_alerts:true,require_reauth:false};
   if(Array.isArray(data)){
    const offset=Number(url.searchParams.get('offset')||0),limit=Number(url.searchParams.get('limit')||500);
    data=data.slice(offset,offset+limit);
    if(request.headers().accept?.includes('vnd.pgrst.object'))data=data[0]||null;
   }
   return route.fulfill({json:data});
  };
  await context.route('**/*',routeHandler);
  const page=await context.newPage(),errors=[];page.on('pageerror',error=>errors.push(error.message));
  hasClaimDate=false;
  await page.goto(base+'/dashboard.html#transactions',{waitUntil:'domcontentloaded'});
  await page.waitForFunction(()=>document.querySelectorAll('[data-transaction-id]').length===23);
  assert.deepEqual((await page.locator('.transaction-row.head > div').allTextContents()).slice(-3),['Date Claimed','View Details','Actions']);
  const reference=page.locator('.transaction-reference:visible').first();
  assert.match(await reference.textContent(),/^#\d{13}$/);
  assert.equal(await reference.locator('br').count(),0);
  assert.equal(await page.locator('.staff-topbar').count(),0);
  assert.equal(await page.getByText('Failed to load transactions', {exact:false}).count(),0);
  hasClaimDate=true;
  await page.goto(base+'/dashboard.html#transactions',{waitUntil:'domcontentloaded'});
  await page.waitForFunction(()=>document.querySelectorAll('.transaction-row:not(.head)').length===23);
  assert.equal(await page.locator('.transaction-row:not(.head):visible').count(),10);
  assert.equal(await page.locator('#transactionPageLabel').textContent(),'Page 1 of 3');
  await page.locator('#transactionNext').click();assert.equal(await page.locator('.transaction-row:not(.head):visible').count(),10);
  await page.locator('#transactionDateFilter').fill('2026-10-01');await page.locator('#transactionDateFilter').dispatchEvent('change');assert.equal(await page.locator('#transactionPageLabel').textContent(),'Page 1 of 2');
  assert.equal(await page.locator('#transactionMonthFilter').count(),0);
  await page.locator('#transactionDateFilter').fill('2026-09-01');await page.locator('#transactionDateFilter').dispatchEvent('change');assert.equal(await page.locator('#transactionTable .transaction-empty').isVisible(),true);
  await page.locator('#transactionFilterReset').click();
  assert.equal(await page.locator('#transactionDateFilter').inputValue(),'');
  const originalTransactions = transactions;
  transactions = transactions.map(row => row.id===1 ? {...row,is_deleted:true,deleted_by_user_id:1} : {...row,...automaticArchive});
  await page.reload({waitUntil:'domcontentloaded'});
  await page.waitForFunction(()=>document.getElementById('statTotal').textContent==='22');
  assert.equal(await page.locator('[data-transaction-category=verified]').count(),0);
  assert.equal(await page.locator('#statDeleted').textContent(),'1');
  assert.match(await page.locator('#statCashOut').textContent(),/2,200\.00/);
  await page.locator('[data-transaction-category=all]').click();
  assert.equal(await page.locator('#transactionCountLabel').textContent(),'22 transactions');
  assert.equal(await page.getByRole('button',{name:'Archive transaction',exact:true}).count(),10);
  await page.locator('[data-transaction-category=deleted]').click();
  assert.equal(await page.locator('#transactionTable .deleted-row:visible').count(),1);
  assert.equal(await page.getByText('Failed to load transactions', {exact:false}).count(),0);
  transactions = originalTransactions;
  await page.reload({waitUntil:'domcontentloaded'});
  const row=page.locator('.transaction-row[data-status=verified]:visible').first(),id=await row.getAttribute('data-transaction-id');
  const archiveLayout=await row.locator('.delete-transaction').evaluate(button=>{
    const bounds=button.getBoundingClientRect(),icon=button.querySelector('svg').getBoundingClientRect();
    const label=document.createRange();
    label.selectNode(button.lastChild);
    const text=label.getBoundingClientRect();
    return icon.left>=bounds.left && icon.right<text.left && text.right<=bounds.right &&
      icon.top>=bounds.top && icon.bottom<=bounds.bottom &&
      Math.abs((icon.top+icon.bottom)-(text.top+text.bottom))<=2;
  });
  assert.equal(archiveLayout,true,'Archive icon and label fit on one line inside the button');
  assert.equal(await row.locator('.actions-cell button').count(),2);
  const actionsFit = await row.locator('.actions-cell').evaluate(cell => {
    const edit = cell.querySelector('.edit-transaction').getBoundingClientRect();
    const archive = cell.querySelector('.delete-transaction').getBoundingClientRect();
    return edit.top === archive.top && edit.right <= archive.left &&
      archive.right <= cell.getBoundingClientRect().right;
  });
  assert.equal(actionsFit, true, 'Edit and Archive fit side by side in the Actions column');
  assert.equal(await row.getByRole('button',{name:'View transaction details'}).count(),1);
  await page.locator('[data-transaction-id="'+id+'"] .delete-transaction').click();
  await page.locator('#confirmDeleteYes').click();
  const archiveReason=page.locator('#deleteReason'), archiveSave=page.locator('#deleteReasonForm button[type=submit]');
  await archiveReason.fill('   ');
  await archiveSave.click();
  assert.equal(await page.locator('#deleteReasonInlineError').innerText(),'This field is required.');
  await archiveReason.fill('  Completed transaction  ');
  await archiveSave.click();
  await page.getByRole('alert').filter({hasText:'Archive access denied.'}).waitFor();
  assert.equal(await archiveReason.inputValue(),'  Completed transaction  ');
  await archiveSave.click();
  await page.locator('#deleteReasonDialog').waitFor({state:'hidden'});
  await page.waitForFunction(()=>document.getElementById('transactionTableTitle').textContent==='Archived Transactions');
  assert.equal(transactions.find(row=>String(row.id)===id).deletion_reason,'Completed transaction');
  assert(transactions.find(row=>String(row.id)===id).is_deleted);assert.equal(transactions.length,23);
  const adminCashOut=transactions.find(row=>row.status==='verified' && !row.is_deleted);
  adminCashOut.created_by_user_id=1;
  await page.reload({waitUntil:'domcontentloaded'});
  await page.waitForFunction(()=>document.getElementById('statTotal').textContent==='22');
  await page.locator('#transactionSearch').fill('  AdMiN   Us  ');
  assert.deepEqual(await page.locator('[data-transaction-id]:visible').evaluateAll(rows=>rows.map(row=>row.dataset.userId)),['1']);
  assert.equal(await page.locator('#transactionCountLabel').textContent(),'1 transaction');
  assert.equal(await page.locator('#statTotal').textContent(),'1');
  assert.equal(await page.locator('#statCashOut').textContent(),'\u20b1100.00');
  await page.locator('#transactionSearch').clear();
  assert.equal(await page.locator('#statTotal').textContent(),'22');
  await page.goto(base+'/admin-dashboard.html',{waitUntil:'domcontentloaded'});
  assert.equal(await page.locator('.admin-topbar.has-welcome').count(),1);
  await page.locator('#dashboardCharts').waitFor({state:'visible'});
  assert.equal(await page.locator('#dashTotalTx').textContent(),'22');
  assert.equal(await page.locator('#dashCashOut').textContent(),'\u20b12,200.00');
  assert.equal(await page.locator('#dashVerified, #outcomesTitle').count(),0);
  assert.equal(await page.locator('#outcomeDuplicate').count(),0);
  assert.equal(await page.locator('#dailyTransactionCounts li').count(),7);
  assert.deepEqual(await page.locator('#dailyTransactionCounts li strong').allTextContents(),['3','0','0','0','0','0','6']);
  const staffPie=page.locator('.staff-pie-section').filter({hasText:'Transactions processed by staff'});
  await staffPie.locator('.staff-pie-chart').waitFor({state:'visible'});
  assert.match(await staffPie.locator('.staff-pie-legend li').first().textContent(), /Staff User21 \(100\.0%\)/);
  const cashOutPie=page.locator('.staff-pie-section').filter({hasText:'Cash-out amount by user'});
  await cashOutPie.locator('.staff-pie-chart').waitFor({state:'visible'});
  const cashOutLegend=await cashOutPie.locator('.staff-pie-legend li').allTextContents();
  assert.equal(cashOutLegend.length,2);
  assert.match(cashOutLegend[0],/Staff User.*2,100\.00/);
  assert.match(cashOutLegend[1],/Admin User.*100\.00/);
  adminCashOut.created_by_user_id=2;
  assert.equal(await page.getByRole('heading',{name:'Cash-out records by staff'}).count(),0);
  await page.goto(base+'/admin-settings.html',{waitUntil:'domcontentloaded'});await page.waitForSelector('#operationalPolicyForm');await page.waitForFunction(()=>!document.querySelector('#operationalPolicyForm button[type=submit]').disabled);
  await page.locator('#operationalPolicyForm input[name=monthly]').check();await page.locator('#operationalPolicyForm input[name=months]').fill('24');await page.locator('#operationalPolicyForm button[type=submit]').click();await page.waitForFunction(()=>document.querySelector('[data-policy-status]').textContent==='Policy saved.');assert.equal(policy.retention_months,24);
  await page.locator('#currentPassword').fill('CorrectPass123!');await page.locator('#newPassword').fill('short');await page.locator('#confirmPassword').fill('short');await page.locator('#passwordForm button[type=submit]').click();assert.equal(await page.evaluate(()=>document.activeElement.id),'newPassword');
  await page.locator('#newPassword').fill('SecretPassword123!');await page.locator('#confirmPassword').fill('SecretPassword123!');
  await page.locator('#newPassword').locator('..').locator('.secure-password-toggle').click();assert.equal(await page.locator('#newPassword').getAttribute('type'),'text');
  await page.locator('#confirmPassword').locator('..').locator('.secure-password-toggle').click();assert.equal(await page.locator('#confirmPassword').getAttribute('type'),'text');
  await page.goto(base+'/system-logs.html',{waitUntil:'domcontentloaded'});await page.waitForSelector('.log-table tbody tr');assert.equal(await page.locator('.log-table tbody tr').count(),10);await page.locator('#logsNext').click();assert.equal(await page.locator('#logsPageLabel').textContent(),'Page 2 of 3');
  await page.locator('#logSearch').fill('1000000000000');
  assert.equal(await page.locator('.log-table tbody tr').count(),1);
  assert.equal(await page.locator('.log-action').innerText(),'Manual Entry');
  await page.locator('#logSearch').clear();
  assert.equal(await page.locator('.admin-topbar').count(),0);
  await page.locator('#logSearch').fill('no matching staff member');
  assert.equal(await page.locator('#logList').textContent(),'No logs match your search.');
  assert.equal(await page.locator('#logsPager').isVisible(),false);
  await page.locator('#logSearch').fill('Staff User');
  assert.equal(await page.locator('.log-table tbody tr').count(),10);
  await page.goto(base+'/admin-reports.html',{waitUntil:'domcontentloaded'});await page.waitForSelector('#userFilter option[value="2"]',{state:'attached'});
  assert.equal(await page.locator('.admin-topbar').count(),0);
  await page.locator('#periodFilter').selectOption('custom');await page.locator('#fromDate').fill('2026-10-02');await page.locator('#toDate').fill('2026-10-01');await page.locator('#toDate').dispatchEvent('change');
  assert.equal(await page.locator('#downloadExcel').isDisabled(),true);assert.equal(await page.locator('#toDateInlineError').isVisible(),true);
  await page.locator('#toDate').fill('2026-10-02');await page.locator('#toDate').dispatchEvent('change');await page.locator('#applyCustom').click();await page.waitForFunction(()=>document.getElementById('statTotal').textContent==='11');
  assert.equal(await page.locator('#downloadExcel').isDisabled(),false);assert.equal(await page.locator('#reportBody tr:visible').count(),10);
  const reportDates=await page.locator('#reportBody tr').first().locator('td').allTextContents();
  assert.equal(reportDates.length,11);
  assert.match(reportDates[7],/Oct 2, 2026/);
  assert.match(reportDates[8],/Oct 3, 2026/);
  assert.match(reportDates[9],/6:00\s*PM/i);
  assert.match(reportDates[10],/Oct 3, 2026/);
  assert.equal(await page.locator('#dataFilter option[value=duplicates], #statDuplicate').count(),0);
  const reportsBanner=await page.locator('.page-banner').evaluate(element=>getComputedStyle(element).backgroundImage);
  await page.goto(base+'/admin-management.html',{waitUntil:'domcontentloaded'});
  await page.locator('.table-row[data-id="2"] .name').click();
  assert.equal(await page.locator('#registrationRejectionForm').isVisible(),false);
  assert.equal(await page.locator('#verifyUserBtn').isVisible(),false);
  await page.locator('#rejectUserBtn').click();
  assert.equal(await page.locator('#registrationRejectionReason').evaluate(field=>document.activeElement===field),true);
  await page.locator('#registrationRejectionReason').fill('Draft reason');
  await page.locator('#cancelUserRejection').click();
  assert.equal(await page.locator('#registrationRejectionForm').isVisible(),false);
  assert.equal(await page.locator('#registrationRejectionReason').inputValue(),'');
  for(const viewport of [{width:1440,height:900},{width:1100,height:900},{width:440,height:956},{width:390,height:844},{width:320,height:568},{width:768,height:1024}]){
    await page.setViewportSize(viewport);
    for(const path of ['/dashboard.html#transactions','/admin-dashboard.html','/admin-management.html','/system-logs.html','/scan.html']){
      await page.goto(base+path,{waitUntil:'domcontentloaded'});
      await page.waitForTimeout(150);
      const banner=page.locator('.page-banner, .staff-page-banner, .transaction-header').first();
      assert.equal(await banner.evaluate(element=>getComputedStyle(element).backgroundImage),reportsBanner,path+' header color');
      const overflow=await page.evaluate(()=>document.documentElement.scrollWidth>innerWidth+2);
      assert.equal(overflow,false,path+' overflows at '+viewport.width);
      if(path==='/dashboard.html#transactions'){
        const columns=await page.locator('.transaction-stats').evaluate(grid=>getComputedStyle(grid).gridTemplateColumns.split(' ').length);
        assert.equal(columns,viewport.width<=360?1:viewport.width<=1050?2:3);
      }
    }
    await page.goto(base+'/login.html',{waitUntil:'domcontentloaded'});await page.evaluate(()=>localStorage.removeItem('gcord_session'));await page.reload({waitUntil:'domcontentloaded'});
    await page.locator('#showSignup').click();await page.waitForSelector('#signupView[open]');await page.locator('#suRegionTrigger').click();
    assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth>innerWidth+2),false,'Registration region menu overflows at '+viewport.width);
    if(viewport.width===440){fs.mkdirSync('test-results',{recursive:true});await page.screenshot({path:'test-results/registration-iphone-16-pro-max.png'});}
  }
  const staffContext=await browser.newContext({viewport:{width:440,height:956}});
  await staffContext.addInitScript(value=>localStorage.setItem('gcord_session',JSON.stringify(value)),{...session,id:2,role:'staff',full_name:'Staff User',session_token:'b'.repeat(64)});
  await staffContext.route('**/*',routeHandler);
  const staffPage=await staffContext.newPage();staffPage.on('pageerror',error=>errors.push(error.message));
  await staffPage.goto(base+'/admin-reports.html',{waitUntil:'domcontentloaded'});await staffPage.waitForURL('**/dashboard.html');
  await staffPage.waitForFunction(() => Number(document.querySelector('#overviewTotal').textContent) > 0);
  const staffSummary = staffPage.getByRole('region', {name:'Your transaction summary'});
  assert.equal(await staffSummary.locator('.stat-card').count(), 5);
  assert.equal(await staffSummary.getByText('Duplicates Blocked').count(), 0);
  assert.match(await staffSummary.locator('.stat-total').evaluate(card => getComputedStyle(card).backgroundImage), /linear-gradient/);
  const dailyCounts = staffPage.locator('#staffDailyCounts li');
  await staffPage.locator('#staffDailyTrend').waitFor({state:'visible'});
  assert.equal(await dailyCounts.count(), 7);
  await staffPage.evaluate(() => {
   const today = GcordAPI.manilaDateKey();
   renderStaffOverview([{status:'verified', amount:51320, txnDate:today}]);
  });
  assert.equal(await dailyCounts.count(), 7);
  assert.equal(await dailyCounts.last().locator('strong').textContent(), '1');
  for (const width of [440, 1440]) {
   await staffPage.setViewportSize({width, height:956});
   const bounds = await staffSummary.boundingBox();
   assert(bounds && bounds.x + bounds.width <= width);
   const columns = await staffSummary.evaluate(grid => getComputedStyle(grid).gridTemplateColumns.split(' ').length);
   assert.equal(columns, width === 1440 ? 5 : 2);
   assert(await staffSummary.locator('.stat-cash .stat-value').evaluateAll(values =>
    values.every(value => getComputedStyle(value).whiteSpace === 'nowrap' && value.scrollWidth <= value.clientWidth)
   ));
  }
  await staffPage.setViewportSize({width:440,height:956});
  await staffPage.goto(base+'/scan.html',{waitUntil:'domcontentloaded'});
  await staffPage.locator('.staff-page-topbar .account-toggle').waitFor({state:'visible'});
  await staffPage.locator('[data-mode=manual]').click();
  await staffPage.locator('#manualForm button[type=submit]').click();
  assert.equal(await staffPage.evaluate(()=>document.activeElement.id),'manualClaimer');
  assert.equal(await staffPage.locator('#manualRef').getAttribute('aria-invalid'),'true');
  await staffPage.locator('#manualClaimer').fill('Jane Customer');await staffPage.locator('#manualName').fill('Jane Sender');
  await staffPage.locator('#manualNumber').fill('09123456789');await staffPage.locator('#manualAmount').fill('150.00');await staffPage.locator('#manualRef').fill('7777777777777');
  await staffPage.locator('#manualDate').fill(new Date(Date.now()+2*86400000).toISOString().slice(0,10));await staffPage.locator('#manualTime').fill('10:00');await staffPage.locator('#manualForm button[type=submit]').click();assert.equal(await staffPage.evaluate(()=>document.activeElement.id),'manualDate');
  await staffPage.locator('#manualDate').fill('2026-10-10');await staffPage.locator('#manualTime').fill('10:00');
  await staffPage.locator('#manualForm button[type=submit]').click();await staffPage.waitForURL('**/dashboard.html#transactions');
  assert.equal(transactions.find(row=>row.ref_no==='7777777777777').sender_name,'JANE SENDER');
  assert.equal(transactions.find(row=>row.ref_no==='7777777777777').created_by_user_id,2);
  const savedCount=transactions.length;
  await staffPage.goto(base+'/scan.html',{waitUntil:'domcontentloaded'});
  await staffPage.locator('[data-mode=manual]').click();
  await staffPage.locator('#manualRef').fill('7777777777777');
  const duplicatePopup=staffPage.getByRole('dialog',{name:'Already claimed'});
  await duplicatePopup.waitFor();
  assert.match(await duplicatePopup.innerText(),/Jane Customer/i);
  await duplicatePopup.getByRole('button',{name:'Okay',exact:true}).click();
  await duplicatePopup.waitFor({state:'hidden'});
  assert.equal(new URL(staffPage.url()).pathname,'/scan.html');
  assert.equal(transactions.length,savedCount);
  await staffContext.close();
  assert.deepEqual(errors,[],'browser runtime errors');
  console.log('Browser workflows PASS: transaction filters/pagination/archive, policy settings, log pagination, password toggles, desktop/tablet/iPhone 16 Pro Max/390px/320px layouts and registration fields');
  await context.close();
 }finally{if(browser)await browser.close();server.kill();}
})().catch(error=>{console.error(error);process.exitCode=1});

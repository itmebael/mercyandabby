(function () {
  'use strict';
  var rows = [], dates, page = 0, size = 10;
  var money = new Intl.NumberFormat('en-PH',{style:'currency',currency:'PHP'});
  var body = document.getElementById('staffReportRows'), download = document.getElementById('downloadStaffReport');
  var filter = document.getElementById('reportPeriod'), form = document.getElementById('reportFilters');
  var from = document.getElementById('reportFrom'), to = document.getElementById('reportTo');
  var notice = document.getElementById('reportFilterStatus'), dialog = document.getElementById('staffReportDetails');
  var pagination = document.getElementById('reportPagination');
  function statusLabel(row) { return row.status === 'duplicate' ? 'Duplicate' : 'Verified'; }
  function recordedAt(row) {
    var date = GcordAPI.parseDatabaseTimestamp(row.createdAt);
    return isNaN(date.getTime()) ? 'Unavailable' : date.toLocaleString('en-PH', {
      timeZone: 'Asia/Manila', year: 'numeric', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit'
    }) + ' PHT';
  }
  function empty(message) { body.replaceChildren(); var tr=document.createElement('tr'),td=document.createElement('td'); td.colSpan=4;td.textContent=message;tr.appendChild(td);body.appendChild(tr); }
  function details(row) {
    var fields = document.getElementById('staffReportDetailFields'); fields.replaceChildren();
    [['Reference number',row.ref],['Recipient (GCash owner)',row.recipient],['Claimed by',row.claimant],['GCash number',row.number],['Amount',money.format(row.amount)],['Recorded at',recordedAt(row)],['Receipt date',row.txnDate],['Date Claimed',row.recordedDate],['Receipt time',row.txnTime],['Status',statusLabel(row)],['Source',row.source]].forEach(function(item){
      var term=document.createElement('dt'), value=document.createElement('dd'); term.textContent=item[0];value.textContent=item[1] || 'Unavailable';fields.append(term,value);
    });
    dialog.showModal();
  }
  function render() {
    body.replaceChildren();
    rows.slice(page*size,(page+1)*size).forEach(function(row){
      var tr=document.createElement('tr');
      [row.ref,money.format(row.amount)].forEach(function(value){var td=document.createElement('td');td.textContent=value;tr.appendChild(td);});
      var statusCell = tr.insertCell();
      var statusBadge = document.createElement('span');
      statusBadge.className = 'report-status report-' + row.status;
      statusBadge.textContent = statusLabel(row);
      statusCell.appendChild(statusBadge);
      var td=document.createElement('td'),button=document.createElement('button');button.type='button';button.className='earnings-button';button.textContent='View details';button.setAttribute('aria-label','View details for reference '+row.ref);button.addEventListener('click',function(){details(row);});td.appendChild(button);tr.appendChild(td);body.appendChild(tr);
    });
    if(!rows.length) empty('No transactions in the selected period.');
    pagination.hidden = rows.length <= size;
    document.getElementById('reportPrev').disabled=page===0;
    document.getElementById('reportNext').disabled=(page+1)*size>=rows.length;
    document.getElementById('reportPage').textContent='Page '+(page+1)+' of '+Math.max(1,Math.ceil(rows.length/size));
  }
  window.addEventListener('staff-report-loading',function(){
    rows=[];download.disabled=true;dialog.close();empty('Loading transactions...');
    pagination.hidden = true;
    ['reportTotal','reportVerified','reportAmount'].forEach(function(id){document.getElementById(id).textContent='—';});
    document.getElementById('reportPrev').disabled=document.getElementById('reportNext').disabled=true;
    notice.textContent='Updating totals and transactions...';
  });
  window.addEventListener('staff-report-data',function(event){
    rows=event.detail.rows; dates=event.detail.dates; page=0;
    var verified=rows.filter(function(row){return row.status==='verified';});
    document.getElementById('reportTotal').textContent=rows.length;
    document.getElementById('reportVerified').textContent=verified.length;
    document.getElementById('reportAmount').textContent=money.format(verified.reduce(function(sum,row){return sum+Math.round(Number(row.amount)*100);},0)/100);
    notice.textContent=dates.start+' to '+dates.end+' · Recorded dates (PHT)';
    document.getElementById('reportListCaption').textContent=rows.length+' transactions · '+dates.start+' to '+dates.end;
    if(filter.value!=='Custom') {from.value=dates.start;to.value=dates.end;}
    download.disabled=filter.value==='Custom'&&(from.value!==dates.start||to.value!==dates.end);render();
  });
  window.addEventListener('staff-report-error',function(event){empty(event.detail);notice.textContent=event.detail;});
  function apply() {
    if(filter.value==='Custom') {
      if(!form.reportValidity()) return;
      if(from.value>to.value) {notice.textContent='End date must be on or after start date.';return;}
      if((Date.parse(to.value)-Date.parse(from.value))/86400000>365) {notice.textContent='Choose a range of up to one year.';return;}
    }
    window.GcordStaffReport.load(filter.value,filter.value==='Custom'?{from:from.value,to:to.value}:undefined);
  }
  filter.addEventListener('change',function(){var custom=filter.value==='Custom';from.disabled=to.disabled=!custom;from.required=to.required=custom;document.getElementById('reportFromLabel').hidden=document.getElementById('reportToLabel').hidden=!custom;if(!custom)apply();else notice.textContent='Choose a date range and select Apply filter. Current results remain labeled with their applied dates.';});
  function stagedRange(){if(filter.value==='Custom'){download.disabled=true;notice.textContent='Apply a valid date range before exporting.';}}
  from.addEventListener('change',stagedRange);to.addEventListener('change',stagedRange);
  form.addEventListener('submit',function(event){event.preventDefault();apply();});
  document.getElementById('reportPrev').addEventListener('click',function(){if(page>0){page--;render();}});
  document.getElementById('reportNext').addEventListener('click',function(){if((page+1)*size<rows.length){page++;render();}});
  document.getElementById('closeReportDetails').addEventListener('click',function(){dialog.close();});
  dialog.addEventListener('click',function(event){if(event.target===dialog){var r=dialog.getBoundingClientRect();if(event.clientX<r.left||event.clientX>r.right||event.clientY<r.top||event.clientY>r.bottom)dialog.close();}});
  download.addEventListener('click',function(){
    if(!dates||download.disabled)return;
    var data=[['Reference','Recipient (GCash owner)','Claimed by','Recorded at (PHT)','Receipt date','Receipt time','Amount (PHP)','Status','Date Claimed']].concat(rows.map(function(row){return [row.ref,row.recipient,row.claimant,recordedAt(row),row.txnDate,row.txnTime,row.amount,row.status,row.recordedDate];}));
    var filename='transactions-'+dates.start+'-to-'+dates.end+'.xlsx';
    GcordExportPreview(data, filename, function () {
    var url=URL.createObjectURL(new Blob([GcordSpreadsheet(data)],{type:'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'}));
    var link=document.createElement('a');link.href=url;link.download=filename;document.body.appendChild(link);link.click();link.remove();setTimeout(function(){URL.revokeObjectURL(url);},1000);
    });
  });
  apply();
})();

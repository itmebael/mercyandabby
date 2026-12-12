(function () {
  function textCell(row,value) {var td=document.createElement('td');td.textContent=value==null?'':String(value);row.appendChild(td);}
  async function rpc(name,args) {var result=await GcordAPI.client().rpc(name,args||{});if(result.error)throw result.error;return result.data;}
  function panel(title) {
    var section=document.createElement('section');section.className='panel operational-panel';
    var heading=document.createElement('h2');heading.textContent=title;section.appendChild(heading);
    return section;
  }
  async function settings() {
    ['loginAlerts','duplicateAlerts'].forEach(function(id){var input=document.getElementById(id);if(input)input.closest('.toggle-row').hidden=true;});
    var host=document.querySelector('main');if(!host)return;
    var section=panel('Archiving and log retention');host.appendChild(section);
    section.innerHTML+='<form id="operationalPolicyForm"><label class="policy-checkbox"><input name="monthly" type="checkbox"> Automatically archive previous months’ transactions</label><label>Log cleanup schedule<select name="schedule"><option value="monthly">Monthly</option><option value="yearly">Yearly</option></select></label><label>Keep operational logs for (months)<input name="months" type="number" min="1" max="120" value="12" required></label><label>Eligible old operational logs<select name="action"><option value="archive">Archive</option><option value="delete">Delete</option></select></label><p>Transaction records and protected accountability logs are retained. Scheduled cleanup runs daily and follows this policy.</p><div class="txn-dialog-actions"><button type="submit" class="btn btn-primary">Save</button><button type="button" data-policy-cancel>Cancel</button></div><p role="status" aria-live="polite" data-policy-status></p></form><button type="button" class="btn" data-maintenance>Run scheduled policy now</button>';
    var form=section.querySelector('form'),status=section.querySelector('[data-policy-status]');var saved;
    function fill(policy) {form.elements.monthly.checked=policy.monthly_archive;form.elements.schedule.value=policy.retention_schedule;form.elements.months.value=policy.retention_months;form.elements.action.value=policy.retention_action;}
    section.querySelector('[data-policy-cancel]').onclick=function(){if(saved)fill(saved);status.textContent='';};
    try {saved=await rpc('app_get_operational_policy');fill(saved);}catch(error){status.textContent='Could not load policy: '+error.message;form.querySelector('[type=submit]').disabled=true;return;}
    form.onsubmit=async function(event){event.preventDefault();var button=form.querySelector('[type=submit]');if(button.disabled||!form.reportValidity())return;button.disabled=true;
      try{await rpc('app_set_operational_policy',{p_monthly_archive:form.elements.monthly.checked,p_schedule:form.elements.schedule.value,p_months:Number(form.elements.months.value),p_action:form.elements.action.value});saved=await rpc('app_get_operational_policy');status.textContent='Policy saved.';}catch(error){status.textContent=error.message;}finally{button.disabled=false;}};
    section.querySelector('[data-maintenance]').onclick=async function(){if(!confirm('Apply the configured archive and operational log retention policy now?'))return;this.disabled=true;try{var result=await rpc('app_run_maintenance');status.textContent=result.archived_transactions+' transactions archived; '+result.cleaned_logs+' operational logs cleaned.';}catch(error){status.textContent=error.message;}finally{this.disabled=false;}};
  }
  function rankedPie(entries, options) {
    var section = document.createElement('section');
    section.className = 'staff-pie-section';
    var heading = document.createElement('h3');
    heading.textContent = options.title;
    section.appendChild(heading);
    var ranked = entries.filter(function (entry) { return entry.value > 0; })
      .sort(function (a, b) { return b.value - a.value || a.name.localeCompare(b.name); });
    var total = ranked.reduce(function (sum, entry) { return sum + entry.value; }, 0);
    if (!total) {
      var empty = document.createElement('p');
      empty.textContent = options.emptyMessage;
      section.appendChild(empty);
      return section;
    }

    var colors = ['#083a85', '#0052cc', '#2679e8', '#579cf5', '#91bfff', '#c8d9ef'];
    var chart = document.createElement('div');
    chart.className = 'staff-pie-chart';
    chart.setAttribute('aria-hidden', 'true');
    var legend = document.createElement('ol');
    legend.className = 'staff-pie-legend';
    var start = 0;
    var stops = ranked.map(function (entry, index) {
      var end = start + entry.value / total;
      var color = colors[index] || 'hsl(' + Math.round(index * 137.508 % 360) + ', 65%, 45%)';
      var stop = color + ' ' + start + 'turn ' + end + 'turn';
      start = end;
      var item = document.createElement('li');
      item.style.setProperty('--slice-color', color);
      var label = document.createElement('span');
      label.textContent = entry.name;
      var count = document.createElement('strong');
      count.textContent = options.formatValue(entry.value) + ' (' + (entry.value / total * 100).toFixed(1) + '%)';
      item.append(label, count);
      legend.appendChild(item);
      return stop;
    });
    var layout = document.createElement('div');
    layout.className = 'staff-pie-layout';
    chart.style.background = stops.length === 1 ? colors[0] : 'conic-gradient(' + stops.join(', ') + ')';
    layout.append(chart, legend);
    section.appendChild(layout);
    return section;
  }
  async function staffRecords() {
    var host=document.querySelector('.admin-overview');if(!host)return;
    var section=panel('Staff transactions');section.classList.add('staff-records');host.appendChild(section);
    var status=document.createElement('p');status.setAttribute('role','status');status.textContent='Loading staff records…';section.appendChild(status);
    try{
      var results=await Promise.all([GcordAPI.getAdminReport({type:'all'}),GcordAPI.listUsers({role:'staff'})]);
      var report=results[0],staff=results[1];
      var summary=document.createElement('table');summary.innerHTML='<thead><tr><th>Staff name</th><th>Total processed</th><th>Verified</th><th>Cash-out amount</th></tr></thead><tbody></tbody>';
      var staffLabels = GcordAPI.numberedStaffLabels(staff);
      var staffMetrics = staff.map(function (user) {
        var stats = report.usage.find(function (item) { return String(item.userId) === String(user.id); })
          || { total: 0, verified: 0, cashOut: 0 };
        return { name: staffLabels[String(user.id)], stats: stats };
      });
      var charts = document.createElement('div');
      charts.className = 'staff-pie-grid';
      charts.append(
        rankedPie(staffMetrics.map(function (staff) {
          return { name: staff.name, value: Number(staff.stats.total) };
        }), {
          title: 'Transactions processed by staff',
          emptyMessage: 'No staff transactions to chart.',
          formatValue: function (value) { return value.toLocaleString(); }
        }),
        rankedPie(report.usage.map(function (user) {
          return { name: user.recordedByLabel || staffLabels[String(user.userId)] || user.staffName, value: Math.round(user.cashOut * 100) };
        }), {
          title: 'Cash-out amount by user',
          emptyMessage: 'No verified cash-outs to chart.',
          formatValue: function (cents) { return GcordAPI.formatAmount(cents / 100); }
        })
      );
      section.appendChild(charts);
      staffMetrics.forEach(function (staff) {
        var stats = staff.stats, row = document.createElement('tr');
        [staff.name, stats.total, stats.verified, GcordAPI.formatAmount(stats.cashOut)]
          .forEach(function (value) { textCell(row, value); });
        summary.tBodies[0].appendChild(row);
      });
      var wrap=document.createElement('div');wrap.className='table-wrap';wrap.appendChild(summary);section.appendChild(wrap);
      status.remove();
      // Tables are created after DOMContentLoaded; use the shared paginator's discovery event.
      document.dispatchEvent(new Event('gcord:tables-updated'));
    }catch(error){status.textContent='Could not load staff records: '+error.message;}
  }
  function init(){if(!window.GcordAPI||!GcordAPI.isAdmin())return;var page=location.pathname.split('/').pop();if(page==='admin-settings.html')settings();if(page==='admin-dashboard.html')staffRecords();}
  if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',init);else init();
})();

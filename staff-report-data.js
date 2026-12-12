(function () {
  'use strict';
  var version = 0;
  function range(period, custom) {
    if (period === 'Custom') return {start: custom.from, end: custom.to};
    var today = GcordAPI.manilaDateKey();
    var start = new Date(today + 'T00:00:00Z');
    if (period === 'Last 7 Days') start.setUTCDate(start.getUTCDate() - 6);
    if (period === 'This Month') start.setUTCDate(1);
    return {start: start.toISOString().slice(0,10), end: today};
  }
  async function load(period, custom) {
    var token = ++version;
    window.dispatchEvent(new Event('staff-report-loading'));
    try {
      var user = GcordAPI.requireAuth(); if (!user) return;
      var dates = range(period, custom), client = GcordAPI.client();

      var session = await client.rpc('app_current_user_id');
      if (session.error) throw session.error;
      if(String(session.data)!==String(user.id)) throw new Error('Please sign in again to view your transactions.');
      var rows = await GcordAPI.listTransactions({
        userId: user.id, useRecordedDate: true,
        fromDate: dates.start, toDate: dates.end
      });
      if(token === version) window.dispatchEvent(new CustomEvent('staff-report-data', {detail:{rows:rows,dates:dates}}));
    } catch(error) {
      if(token === version) window.dispatchEvent(new CustomEvent('staff-report-error', {
        detail: 'Could not load report: ' + (error.message || 'Please try again.')
      }));
    }
  }
  window.GcordStaffReport = {load:load};
})();

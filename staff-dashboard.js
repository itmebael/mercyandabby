/* Statistics use the existing staff-scoped active transaction query. */
function renderStaffOverview(transactions) {
  var verified = transactions.filter(function (tx) { return tx.status === 'verified'; });
  var cashOut = verified.reduce(function (total, tx) { return total + (Number(tx.amount) || 0); }, 0);
  var verificationRate = (transactions.length ? verified.length / transactions.length * 100 : 0).toFixed(1) + '%';
  document.getElementById('overviewRate').textContent = verificationRate;
  document.getElementById('overviewAverage').textContent = GcordTransactions.formatAmount(verified.length ? cashOut / verified.length : 0);
  document.getElementById('staffTotalBar').style.width = transactions.length ? '100%' : '0%';
  document.getElementById('staffVerifiedBar').style.width = verificationRate;

  var counts = new Map();
  transactions.forEach(function (tx) {
    counts.set(tx.txnDate, (counts.get(tx.txnDate) || 0) + 1);
  });
  var today = new Date(GcordAPI.manilaDateKey() + 'T00:00:00Z');
  var days = Array.from({ length: 7 }, function (_, index) {
    var date = new Date(today);
    date.setUTCDate(date.getUTCDate() - 6 + index);
    var txnDate = date.toISOString().slice(0, 10);
    return { txnDate: txnDate, count: counts.get(txnDate) || 0 };
  });
  renderDailyTransactionGraph(document.getElementById('staffDailyGraph'), document.getElementById('staffDailyCounts'), days);
  document.getElementById('staffDailyTrend').hidden = false;
}

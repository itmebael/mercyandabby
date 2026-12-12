/* Ten-row pagination for rendered tables. Search/filter renderers keep all data. */
(function () {
  function bind(body) {
    if (body.dataset.paginated || ['staffReportRows','dlPreviewBody','earningsRows'].includes(body.id) || body.closest('.log-table')) return;
    body.dataset.paginated = 'true';
    var page = 1, table = body.closest('table') || body;
    var pager = document.createElement('div'); pager.className = 'record-pagination';
    var previous = document.createElement('button'), label = document.createElement('span'), next = document.createElement('button');
    previous.type = next.type = 'button'; previous.textContent = 'Previous'; next.textContent = 'Next'; label.setAttribute('aria-live','polite');
    pager.append(previous,label,next); (table === body ? body : table.parentElement).after(pager);
    function render(reset) {
      if (reset) page = 1;
      var rows = Array.from(body.children);
      var empty = rows.length === 1 && !!rows[0].querySelector('[colspan]');
      var pages = Math.max(1,Math.ceil((empty ? 0 : rows.length)/10));
      page = Math.max(1,Math.min(page,pages));
      rows.forEach(function(row,index) {row.hidden = !empty && (index<(page-1)*10 || index>=page*10);});
      label.textContent = 'Page ' + page + ' of ' + pages;
      previous.disabled = page === 1; next.disabled = page === pages;
      pager.hidden = !!table.hidden;
    }
    previous.onclick = function() {page--;render(false);}; next.onclick = function() {page++;render(false);};
    new MutationObserver(function() {render(true);}).observe(body,{childList:true});
    new MutationObserver(function() {pager.hidden=!!table.hidden;}).observe(table,{attributes:true,attributeFilter:['hidden']});
    render(true);
  }
  function init() {document.querySelectorAll('tbody, #adminTable, #duplicateList').forEach(bind);}
  document.addEventListener('gcord:tables-updated',init);
  if(document.readyState==='loading') document.addEventListener('DOMContentLoaded',init); else init();
})();

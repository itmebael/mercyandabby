(function () {
  function init() {
    var header = document.querySelector('.staff-page-topbar, .staff-topbar');
    if (!header) return;
    var user = window.GcordAPI && GcordAPI.getCurrentUser();
    if (user && GcordAPI.isAdmin(user)) {
      document.querySelectorAll('.staff-page-kicker, .staff-eyebrow').forEach(function (label) {
        if (/your workspace/i.test(label.textContent)) label.textContent = 'ADMIN WORKSPACE';
      });
      header.remove();
      return;
    }
    var old = header.querySelector('.top-icons, nav');
    if (old) old.remove();
    var earningsUser = header.querySelector('#earningsUser');
    if (earningsUser) earningsUser.hidden = true;
    header.classList.add('account-header');
    var host = document.createElement('div'); host.className = 'account-dropdowns';
    var bell = '<path d="M18 8a6 6 0 0 0-12 0c0 7-3 7-3 9h18c0-2-3-2-3-9M10 21h4"/>';
    var person = '<circle cx="12" cy="8" r="3"/><path d="M5 21c0-8 14-8 14 0"/>';
    function create(label, icon, id) {
      var button = document.createElement('button'); button.type = 'button'; button.className = 'account-toggle';
      button.setAttribute('aria-label', label); button.setAttribute('aria-expanded', 'false'); button.setAttribute('aria-controls', id);
      button.innerHTML = '<svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8">'+icon+'</svg>';
      var panel = document.createElement('section'); panel.id = id; panel.className = 'account-panel'; panel.hidden = true; panel.setAttribute('aria-label', label);
      host.append(button,panel);
      button.onclick = function () { var open = panel.hidden; close(); panel.hidden = !open; button.setAttribute('aria-expanded', String(open)); };
      return panel;
    }
    function close() { host.querySelectorAll('.account-panel').forEach(function(p){p.hidden=true;}); host.querySelectorAll('button').forEach(function(b){b.setAttribute('aria-expanded','false');}); }
    var profile = create('Your profile',person,'account-profile');
    profile.innerHTML = '<div class="account-identity"><span class="account-avatar" aria-hidden="true"></span><div><span class="account-eyebrow">MY ACCOUNT</span><p class="account-name"></p><span class="account-role">Staff workspace</span></div></div><a class="account-menu-link" href="profile.html"><span class="account-menu-icon" aria-hidden="true">'+ '<svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8">'+person+'</svg></span><span><strong>Profile Management</strong><small>Personal details &amp; security</small></span><span aria-hidden="true">›</span></a>';
    var workspaceHeading = header.querySelector(':scope > span');
    if (workspaceHeading) workspaceHeading.textContent = 'Staff workspace';
    profile.querySelector('.account-name').textContent = user ? user.full_name || user.username || 'Staff' : 'Staff';
    profile.querySelector('.account-avatar').textContent = profile.querySelector('.account-name').textContent.trim().split(/\s+/).slice(0,2).map(function(part){return part[0];}).join('').toUpperCase();
    header.appendChild(host);
    document.addEventListener('click',function(e){if(!host.contains(e.target))close();});
    host.addEventListener('keydown',function(e){if(e.key==='Escape'){var active=host.querySelector('[aria-expanded="true"]');close();if(active)active.focus();}});
    host.addEventListener('focusout',function(){setTimeout(function(){if(!host.contains(document.activeElement))close();},0);});
  }
  if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',init);else init();
})();

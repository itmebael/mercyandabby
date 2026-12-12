/* Shared admin sidebar — mounts into <div id="sidebar-root"></div> */
(function () {
  var ICON = {
    brand: '<svg width="22" height="22" fill="none" stroke="white" stroke-width="2" viewBox="0 0 24 24"><rect x="4" y="5" width="16" height="14" rx="3"/><path d="M8 10h8M8 14h5"/></svg>',
    storefront: '<img src="workspace-storefront.svg" width="72" height="65" alt="">',
    dashboard: '<svg width="24" height="24" fill="none" stroke="white" stroke-width="2" viewBox="0 0 24 24"><path d="M3 13h8V3H3v10zm0 8h8v-6H3v6zm10 0h8V11h-8v10zm0-18v6h8V3h-8z"/></svg>',
    admin: '<svg width="24" height="24" fill="none" stroke="white" stroke-width="2" viewBox="0 0 24 24"><path d="M12 3l7 4v5c0 5-3 8-7 9-4-1-7-4-7-9V7l7-4z"/><circle cx="12" cy="10" r="2.5"/><path d="M8.5 16c1.2-1.4 2.3-2 3.5-2s2.3.6 3.5 2"/></svg>',
    logs: '<svg width="24" height="24" fill="none" stroke="white" stroke-width="2" viewBox="0 0 24 24"><path d="M8 4h8l1 3h3v14H4V7h3l1-3z"/><path d="M8 12h8M8 16h8"/></svg>',
    reports: '<svg width="24" height="24" fill="none" stroke="white" stroke-width="2" viewBox="0 0 24 24"><path d="M4 19V5M4 19h16M8 15v4M12 11v8M16 7v12"/></svg>',
    transactions: '<svg width="24" height="24" fill="none" stroke="white" stroke-width="2" viewBox="0 0 24 24"><path d="M17 7H5m0 0 4-4M5 7l4 4M7 17h12m0 0-4-4m4 4-4 4"/></svg>',
    scan: '<svg width="24" height="24" fill="none" stroke="white" stroke-width="2" viewBox="0 0 24 24"><path d="M4 7V4h3M17 4h3v3M20 17v3h-3M7 20H4v-3"/><path d="M8 12h8"/></svg>',
    notification: '<svg width="24" height="24" fill="none" stroke="white" stroke-width="2" viewBox="0 0 24 24"><path d="M18 8a6 6 0 0 0-12 0c0 7-3 7-3 7h18s-3 0-3-7"/><path d="M13.7 21a2 2 0 0 1-3.4 0"/></svg>',
    profile: '<svg width="24" height="24" fill="none" stroke="white" stroke-width="2" viewBox="0 0 24 24"><circle cx="12" cy="8" r="3"/><path d="M5 21c0-4 3-7 7-7s7 3 7 7"/></svg>',
    logout: '<svg width="24" height="24" fill="none" stroke="white" stroke-width="2" viewBox="0 0 24 24"><path d="M15 3h4a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2h-4"/><path d="M10 17l5-5-5-5M15 12H3"/></svg>'
  };

  var GROUPS = [
    {
      label: 'User Workspace',
      links: [
        { page: 'admin-dashboard', href: 'admin-dashboard.html', label: 'Dashboard', icon: ICON.dashboard },
        { page: 'admin-management', href: 'admin-management.html', label: 'User Management', icon: ICON.admin },
        { page: 'transactions', href: 'dashboard.html#transactions', label: 'Transactions', icon: ICON.transactions },
        { page: 'scan', href: 'scan.html', label: 'Scan and Records', icon: ICON.scan },
        { page: 'admin-reports', href: 'admin-reports.html', label: 'Reports', icon: ICON.reports },
      ]
    },
    {
      label: 'Administration',
      links: [
        { page: 'system-logs', href: 'system-logs.html', label: 'System Logs', icon: ICON.logs }
      ]
    }
  ];

  function currentPage() {
    if (location.hash === '#transactions') return 'transactions';
    return (location.pathname.split('/').pop() || 'admin-dashboard.html').replace('.html', '');
  }

  function buildSidebar() {
    var active = currentPage();
    var dashboard = document.body.classList.contains('admin-workspace');
    var links = GROUPS.reduce(function (all, group) {
      return all.concat(group.links);
    }, []).map(function (it) {
      var cls = it.page === active ? ' class="active" aria-current="page"' : '';
      return '<a href="' + it.href + '" data-page="' + it.page + '"' + cls + '>' + it.icon + '<span>' + it.label + '</span></a>';
    }).join('');

    return '' +
      '<aside class="sidebar' + (dashboard ? ' dashboard-sidebar' : '') + '" id="adminSidebar">' +
        '<div class="side-top">' +
          '<div class="brand-mark">' + (dashboard ? ICON.storefront : ICON.brand) + '</div>' +
          '<div class="brand-text">' + (dashboard ? '<strong>Mercy and Abby Store</strong>' : '<strong>G-Cash</strong><span>Cash Out System</span>') + '</div>' +
        '</div>' +
        '<nav class="menu" aria-label="Admin main menu">' +
          links +
          '<a href="login.html" class="logout-link">' + ICON.logout + 'Logout</a>' +
        '</nav>' +
      '</aside>';
  }

  var root = document.getElementById('sidebar-root');
  var user = window.GcordAPI && typeof GcordAPI.getCurrentUser === 'function'
    ? GcordAPI.getCurrentUser()
    : null;
  if (root && window.GcordAPI && GcordAPI.isAdmin(user)) root.outerHTML = buildSidebar();
})();

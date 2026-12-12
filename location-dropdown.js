/* Keep native selects for form values; present bounded, searchable location menus. */
(function () {
  var closeMenus = [];
  ['suRegion', 'suProvince', 'suCity', 'suBarangay', 'adminRegion', 'adminProvince', 'adminCity', 'adminBarangay'].forEach(function (id) {
    var select = document.getElementById(id);
    if (!select) return;
    var wrapper = document.createElement('div');
    wrapper.className = 'location-picker';
    var trigger = document.createElement('button');
    trigger.type = 'button';
    trigger.id = id + 'Trigger';
    trigger.className = 'location-trigger';
    trigger.setAttribute('aria-expanded', 'false');
    trigger.setAttribute('aria-haspopup', 'listbox');
    var caption = document.createElement('span');
    trigger.append(caption);
    var menu = document.createElement('div');
    menu.className = 'location-menu';
    menu.hidden = true;
    var search = document.createElement('input');
    search.type = 'search';
    search.className = 'location-search';
    search.placeholder = 'Search locations...';
    search.setAttribute('aria-label', 'Search ' + id.replace(/^(su|admin)/, '').toLowerCase());
    var options = document.createElement('div');
    options.className = 'location-options';
    options.id = id + 'Options';
    options.setAttribute('role', 'listbox');
    trigger.setAttribute('aria-controls', options.id);
    var label = document.querySelector('label[for="' + id + '"]');
    if (label) {
      label.id = label.id || id + 'Label';
      label.htmlFor = trigger.id;
      trigger.setAttribute('aria-labelledby', label.id + ' ' + trigger.id);
      options.setAttribute('aria-labelledby', label.id);
    }
    menu.append(search, options);
    wrapper.append(trigger, menu);
    select.after(wrapper);
    select.hidden = true;
    function close() {
      menu.hidden = true;
      trigger.setAttribute('aria-expanded', 'false');
    }
    closeMenus.push(close);
    function sync() {
      caption.textContent = select.options[select.selectedIndex]?.textContent || select.options[0]?.textContent || 'Select location';
      trigger.disabled = select.disabled;
      if (select.disabled) close();
    }
    function render() {
      options.replaceChildren();
      var query = search.value.trim().toLowerCase();
      Array.from(select.options).forEach(function (option) {
        if (!option.value || !option.textContent.toLowerCase().includes(query)) return;
        var item = document.createElement('button');
        item.type = 'button';
        item.className = 'location-option';
        item.textContent = option.textContent;
        item.setAttribute('role', 'option');
        item.setAttribute('aria-selected', String(select.value === option.value));
        item.addEventListener('click', function () {
          select.value = option.value;
          select.dispatchEvent(new Event('change', { bubbles: true }));
          sync();
          close();
          trigger.focus();
        });
        options.append(item);
      });
      if (!options.children.length) {
        var empty = document.createElement('div');
        empty.className = 'location-empty';
        empty.textContent = 'No matching locations';
        options.append(empty);
      }
    }
    trigger.addEventListener('click', function () {
      var wasOpen = !menu.hidden;
      closeMenus.forEach(function (closeMenu) { closeMenu(); });
      sync();
      if (wasOpen || trigger.disabled) return;
      search.value = '';
      render();
      menu.hidden = false;
      trigger.setAttribute('aria-expanded', 'true');
      search.focus();
    });
    search.addEventListener('input', render);
    wrapper.addEventListener('keydown', function (event) {
      if (event.key === 'Escape') {
        event.preventDefault();
        event.stopPropagation();
        close();
        trigger.focus();
      }
      if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
        var items = Array.from(options.querySelectorAll('button'));
        if (menu.hidden || !items.length) return;
        event.preventDefault();
        var index = items.indexOf(document.activeElement);
        var next = event.key === 'ArrowDown' ? index + 1 : index < 0 ? items.length - 1 : index - 1;
        items[(next + items.length) % items.length].focus();
      }
    });
    wrapper.addEventListener('focusout', function (event) {
      if (!wrapper.contains(event.relatedTarget)) close();
    });
    document.addEventListener('click', function (event) {
      if (!wrapper.contains(event.target)) close();
    });
    select.addEventListener('change', sync);
    new MutationObserver(function () { sync(); if (!menu.hidden) render(); }).observe(select, { childList: true, attributes: true, subtree: true });
    var modal = select.closest('.backdrop');
    if (modal) new MutationObserver(function () { close(); sync(); }).observe(modal, { attributes: true, attributeFilter: ['class', 'aria-hidden'] });
    if (select.form) select.form.addEventListener('reset', function () { close(); setTimeout(sync, 0); });
    sync();
  });
})();

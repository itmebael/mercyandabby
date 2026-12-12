/* Cascading Philippine LGU dropdowns for staff signup. */
(function () {
  var base = 'https://psgc.cloud/api/v2';
  var region = document.getElementById('suRegion');
  var province = document.getElementById('suProvince');
  var city = document.getElementById('suCity');
  var barangay = document.getElementById('suBarangay');
  var status = document.getElementById('signupLocationStatus');

  function showStatus(message) {
    status.textContent = message || '';
    status.hidden = !message;
  }
  function reset(select, placeholder, disabled) {
    select.replaceChildren(new Option(placeholder, ''));
    select.disabled = disabled;
    select.value = '';
  }
  function addItems(select, items, placeholder) {
    reset(select, placeholder, false);
    (items || []).forEach(function (item) {
      var option = new Option(item.name, item.code);
      option.dataset.name = item.name;
      select.add(option);
    });
    if (!items || !items.length) {
      reset(select, 'No options available', true);
      return false;
    }
    return true;
  }
  async function getList(path) {
    var response = await fetch(base + path, {
      headers: { Accept: 'application/json' },
      signal: AbortSignal.timeout(15000)
    });
    if (!response.ok) throw new Error('Location list request failed (' + response.status + ').');
    var json = await response.json();
    var items = Array.isArray(json) ? json : json.data;
    if (!Array.isArray(items)) throw new Error('Location list response was invalid.');
    return items;
  }
  function selection(select) {
    var option = select.options[select.selectedIndex];
    return option && option.value ? { code: option.value, name: option.dataset.name || option.textContent } : null;
  }
  function fail(error) {
    showStatus('Could not load the Philippine location list. Check your internet connection and reload this page.');
    console.error('Signup location list:', error);
  }

  if (region && province && city && barangay) {
  reset(province, 'Select a region first', true);
  reset(city, 'Select a province first', true);
  reset(barangay, 'Select a city / municipality first', true);

  getList('/regions').then(function (items) {
    if (addItems(region, items, 'Select region')) showStatus('');
  }).catch(function (error) {
    reset(region, 'Location list unavailable', true);
    fail(error);
  });

  region.addEventListener('change', async function () {
    var selectedRegion = selection(region);
    reset(province, 'Loading provinces…', true);
    reset(city, 'Select a province first', true);
    reset(barangay, 'Select a city / municipality first', true);
    if (!selectedRegion) return;
    showStatus('Loading locations…');
    try {
      var provinces = await getList('/regions/' + encodeURIComponent(selectedRegion.code) + '/provinces');
      if (provinces.length) {
        province.required = true;
        addItems(province, provinces, 'Select province');
        showStatus('');
      } else {
        // NCR and other province-free regions go directly to their cities.
        province.required = false;
        reset(province, 'Not applicable for this region', true);
        var cities = await getList('/regions/' + encodeURIComponent(selectedRegion.code) + '/cities-municipalities');
        addItems(city, cities, 'Select city / municipality');
        showStatus('');
      }
    } catch (error) { fail(error); }
  });

  province.addEventListener('change', async function () {
    var selectedProvince = selection(province);
    reset(city, 'Loading cities / municipalities…', true);
    reset(barangay, 'Select a city / municipality first', true);
    if (!selectedProvince) return;
    showStatus('Loading locations…');
    try {
      var cities = await getList('/provinces/' + encodeURIComponent(selectedProvince.code) + '/cities-municipalities');
      addItems(city, cities, 'Select city / municipality');
      showStatus('');
    } catch (error) { fail(error); }
  });

  city.addEventListener('change', async function () {
    var selectedCity = selection(city);
    reset(barangay, 'Loading barangays…', true);
    if (!selectedCity) return;
    showStatus('Loading barangays…');
    try {
      var barangays = await getList('/cities-municipalities/' + encodeURIComponent(selectedCity.code) + '/barangays');
      addItems(barangay, barangays, 'Select barangay');
      showStatus('');
    } catch (error) { fail(error); }
  });

  window.GcordSignupLocation = {
    getValues: function () {
      return {
        region: selection(region),
        province: selection(province),
        city: selection(city),
        barangay: selection(barangay),
        street: document.getElementById('suStreet').value.trim()
      };
    }
  };
  }

  var adminRegion = document.getElementById('adminRegion');
  var adminProvince = document.getElementById('adminProvince');
  var adminCity = document.getElementById('adminCity');
  var adminBarangay = document.getElementById('adminBarangay');
  var adminStatus = document.getElementById('adminLocationStatus');
  if (adminRegion && adminProvince && adminCity && adminBarangay) {
    function adminMessage(message) {
      adminStatus.textContent = message || '';
      adminStatus.hidden = !message;
    }
    function adminReset(select, placeholder, disabled) {
      select.replaceChildren(new Option(placeholder, ''));
      select.disabled = disabled;
      select.value = '';
    }
    function adminRead(select) {
      var option = select.options[select.selectedIndex];
      return option && option.value ? { code: option.value, name: option.dataset.name || option.textContent } : null;
    }
    async function adminFetch(path) {
      return getList(path);
    }
    async function adminLoad(select, path, placeholder) {
      var items = await adminFetch(path);
      if (!addItems(select, items, placeholder)) throw new Error('No locations found.');
      return items;
    }
    adminReset(adminProvince, 'Select a region first', true);
    adminReset(adminCity, 'Select a province first', true);
    adminReset(adminBarangay, 'Select a city / municipality first', true);
    adminLoad(adminRegion, '/regions', 'Select region').catch(function (error) {
      adminReset(adminRegion, 'Location list unavailable', true);
      adminMessage('Could not load locations. Check your internet connection and reopen Add user.');
      console.error('Admin location list:', error);
    });
    adminRegion.addEventListener('change', async function () {
      var selected = adminRead(adminRegion);
      adminReset(adminProvince, 'Loading provinces…', true);
      adminReset(adminCity, 'Select a province first', true);
      adminReset(adminBarangay, 'Select a city / municipality first', true);
      if (!selected) return;
      adminMessage('Loading locations…');
      try {
        var provinces = await adminFetch('/regions/' + encodeURIComponent(selected.code) + '/provinces');
        if (provinces.length) {
          adminProvince.required = true;
          addItems(adminProvince, provinces, 'Select province');
        } else {
          adminProvince.required = false;
          adminReset(adminProvince, 'Not applicable for this region', true);
          await adminLoad(adminCity, '/regions/' + encodeURIComponent(selected.code) + '/cities-municipalities', 'Select city / municipality');
        }
        adminMessage('');
      } catch (error) {
        adminMessage('Could not load locations. Check your internet connection and try again.');
        console.error('Admin location list:', error);
      }
    });
    adminProvince.addEventListener('change', async function () {
      var selected = adminRead(adminProvince);
      adminReset(adminCity, 'Loading cities / municipalities…', true);
      adminReset(adminBarangay, 'Select a city / municipality first', true);
      if (!selected) return;
      adminMessage('Loading locations…');
      try {
        await adminLoad(adminCity, '/provinces/' + encodeURIComponent(selected.code) + '/cities-municipalities', 'Select city / municipality');
        adminMessage('');
      } catch (error) {
        adminMessage('Could not load locations. Check your internet connection and try again.');
        console.error('Admin location list:', error);
      }
    });
    adminCity.addEventListener('change', async function () {
      var selected = adminRead(adminCity);
      adminReset(adminBarangay, 'Loading barangays…', true);
      if (!selected) return;
      adminMessage('Loading barangays…');
      try {
        await adminLoad(adminBarangay, '/cities-municipalities/' + encodeURIComponent(selected.code) + '/barangays', 'Select barangay');
        adminMessage('');
      } catch (error) {
        adminMessage('Could not load barangays. Check your internet connection and try again.');
        console.error('Admin location list:', error);
      }
    });
    window.GcordAdminLocation = {
      getValues: function () {
        return { region: adminRead(adminRegion), province: adminRead(adminProvince), city: adminRead(adminCity), barangay: adminRead(adminBarangay), street: document.getElementById('addressStreet').value.trim() };
      }
    };
  }
})();

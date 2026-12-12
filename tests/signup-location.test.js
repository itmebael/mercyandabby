const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const source = fs.readFileSync(require('node:path').join(__dirname, '..', 'signup-location.js'), 'utf8');

async function load(prefix, fail = false) {
  const elements = {};
  for (const name of ['Region', 'Province', 'City', 'Barangay']) {
    elements[prefix + name] = {
      options: [], selectedIndex: 0, value: '',
      replaceChildren(option) { this.options = [option]; },
      add(option) { this.options.push(option); },
      addEventListener(event, handler) { this[event] = handler; }
    };
  }
  elements[prefix === 'su' ? 'signupLocationStatus' : 'adminLocationStatus'] = {};
  const requests = [];
  const context = {
    document: { getElementById: id => elements[id] || null },
    Option: function (name, code) { this.textContent = name; this.value = code; this.dataset = {}; },
    AbortSignal,
    console: { error() {} },
    fetch: async (url, options) => {
      assert(options.signal instanceof AbortSignal);
      requests.push(url);
      if (fail) throw new Error('Network unavailable');
      return { ok: true, json: async () => [{ name: 'Test location', code: '123' }] };
    }
  };
  context.window = context;
  vm.runInNewContext(source, context);
  await new Promise(resolve => setImmediate(resolve));
  const region = elements[prefix + 'Region'];
  assert.equal(requests.length, 1, 'The form must request regions even without the other form');
  if (fail) {
    assert.equal(region.options[0].textContent, 'Location list unavailable');
    assert.equal(region.disabled, true);
  } else {
    assert.equal(region.options[0].textContent, 'Select region');
    assert.equal(region.options[1].value, '123');
    region.selectedIndex = 1;
    await region.change();
    assert(requests[1].endsWith('/regions/123/provinces'));
    assert.equal(elements[prefix + 'Province'].options[0].textContent, 'Select province');
    assert(context[prefix === 'su' ? 'GcordSignupLocation' : 'GcordAdminLocation']);
  }
}

(async () => {
  await load('admin');
  await load('su');
  await load('admin', true);
  await load('su', true);
  console.log('Location dropdown initialization and failure handling passed.');
})().catch(error => { console.error(error); process.exitCode = 1; });

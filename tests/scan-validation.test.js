const assert = require('assert');
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const source = fs.readFileSync(path.join(__dirname, '../scan.html'), 'utf8');
const messages = [];
const context = { document: { createElement: () => ({ style: {} }) }, showToast: message => messages.push(message) };
context.window = context;
vm.createContext(context);
vm.runInContext(fs.readFileSync(path.join(__dirname, '../transactions.js'), 'utf8'), context);
vm.runInContext(source.slice(source.indexOf('  function validatePayload('), source.indexOf('  async function savePayload(')), context);

const values = { recipient: 'JE**O D', claimant: 'Test Customer', number: '+63 979 507 692',
  amount: '150.00', ref: '6028871884223', date: '2025-05-20', time: '4:01 PM' };
const fields = Object.entries(values).map(([name, value]) => {
  const attributes = {};
  const input = { name, value, id: name, focus() { this.focused = true; },
    setAttribute(key, value) { attributes[key] = value; }, getAttribute(key) { return attributes[key]; } };
  return { input, classList: { toggle() {} },
    querySelector(selector) { return selector === 'input' ? input : this.error; },
    appendChild(error) { this.error = error; } };
});
const form = { id: 'resultForm', querySelectorAll: () => fields };
const byName = name => fields.find(field => field.input.name === name);
assert.strictEqual(context.validatePayload(values, form), false);
assert.ok(byName('number').input.focused);
assert.ok(byName('number').error.textContent.includes('9 digits after +63; it needs 10'));
assert.strictEqual(byName('number').input.value, '+63979507692');
assert.strictEqual(values.number, '+63979507692');
for (const number of ['+63 979 507 6921', '09795076921', '9795076921', '0979 507 6921', '+63\u00a0979\u00a0507\u00a06921']) {
  byName('number').input.value = number;
  assert.strictEqual(context.validatePayload(values, form), true, 'Accept complete formatted numbers');
  assert.strictEqual(byName('number').error.hidden, true);
  assert.strictEqual(byName('number').input.value, '09795076921');
  assert.strictEqual(values.number, '09795076921', 'Save the normalized value');
}
form.id = 'manualForm';
byName('claimant').input.value = '';
assert.strictEqual(context.validatePayload(values, form), false);
assert.strictEqual(messages.at(-1), 'Enter Claimed by (customer name).');
byName('claimant').input.value = 'Test Customer';
byName('ref').input.value = '123';
assert.strictEqual(context.validatePayload(values, form), false);
assert.ok(messages.at(-1).includes('Reference Number'));
byName('ref').input.value = values.ref;
for (const ref of ['123456789012', '12345678901234']) {
  byName('ref').input.value = ref;
  assert.strictEqual(context.validatePayload(values, form), false);
  assert.ok(byName('ref').error.textContent.includes('exactly 13'));
}
byName('ref').input.value = values.ref;
for (const number of ['0912345678', '091234567890', '+639123456789', '09123a56789']) {
  byName('number').input.value = number;
  assert.strictEqual(context.validatePayload(values, form), false);
  assert.ok(byName('number').error.textContent.includes('exactly 11'));
}
byName('number').input.value = '09123456789';
for (const recipient of ['123456', 'MARIA2', 'Owner@Name', '***', 'Maria Santos.', 'Maria-Santos', "O'Connor", 'JE\u2022\u2022O D']) {
  byName('recipient').input.value = recipient;
  assert.strictEqual(context.validatePayload(values, form), false);
  assert.ok(byName('recipient').error.textContent.includes('Sender name'));
}
for (const recipient of ['María Santos', 'JE**O D', 'J*** S**']) {
  byName('recipient').input.value = recipient;
  assert.strictEqual(context.validatePayload(values, form), true);
}
byName('ref').input.value = '6028871884223abc';
assert.strictEqual(context.validatePayload(values, form), false);
assert.ok(byName('ref').error.textContent.includes('digits only'));
byName('ref').input.value = values.ref;
byName('amount').input.value = '0';
assert.strictEqual(context.validatePayload(values, form), false);
assert.strictEqual(messages.at(-1), 'Amount must be greater than zero.');
for (const amount of ['88980--55.', '1e3', '+55', '55.2.5']) {
  byName('amount').input.value = amount;
  assert.strictEqual(context.validatePayload(values, form), false);
  assert.ok(byName('amount').error.textContent.includes('single decimal point'));
}
console.log('Scan validation: PASS (filled invalid phone, formatted numbers, claimant, reference, amount)');

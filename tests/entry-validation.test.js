const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const inputs = {};
for (const prefix of ['manual', 'edit']) {
  for (const [suffix, name] of [['Name', 'recipient'], ['Number', 'number'], ['Ref', 'ref'], ...(prefix === 'manual' ? [['Amount', 'amount']] : [])]) {
    const id = prefix === 'edit' && name === 'recipient' ? 'editRecipient' : prefix + suffix;
    const listeners = {};
    const errors = [];
    const submits = [];
    inputs[id] = { id, name, value: '', selectionStart: 0, selectionEnd: 0,
      attrs: {}, errors, submits, listeners,
      closest: () => ({ appendChild: error => errors.push(error) }),
      setAttribute(key, value) { this.attrs[key] = value; },
      getAttribute(key) { return this.attrs[key] || ''; },
      setSelectionRange(start, end) { this.selectionStart = start; this.selectionEnd = end; },
      addEventListener(type, fn) { listeners[type] = fn; },
      form: { addEventListener(type, fn) { if (type === 'submit') submits.push(fn); } },
      focus() { this.focused = true; }
    };
  }
}
vm.runInNewContext(fs.readFileSync('entry-validation.js', 'utf8'), {
  document: { readyState: 'complete', getElementById: id => inputs[id],
    createElement: () => ({ style: {}, setAttribute() {} }) }
});
for (const input of Object.values(inputs)) {
  if (input.name === 'amount') continue;
  const isName = input.name === 'recipient';
  let prevented = false;
  input.listeners.beforeinput({ inputType: 'insertText', data: isName ? '2' : 'a',
    preventDefault() { prevented = true; } });
  assert.equal(prevented, true, input.id + ' blocks invalid typing');
  assert.equal(input.errors[0].hidden, false);
  input.value = isName ? 'María2 O’Connor-Santos J***' : '001a23-45';
  input.listeners.input({});
  assert.equal(input.value, isName ? 'María OConnorSantos J***' : '0012345', input.id + ' filters paste');
  assert.equal(input.errors[0].hidden, false);
  input.listeners.blur();
  assert.equal(input.errors[0].hidden, isName);
  input.value = isName ? 'Owner9' : '123a';
  prevented = false;
  input.submits[0]({ preventDefault() { prevented = true; }, stopImmediatePropagation() {} });
  assert.equal(prevented, true, input.id + ' rejects invalid programmatic values before save');
  assert.equal(input.attrs['aria-invalid'], 'true');
  input.listeners.compositionend();
  assert.equal(input.value, isName ? 'Owner' : '123');
  if (!isName) input.value = input.name === 'number' ? '09123456789' : '0012345678901';
  prevented = false;
  input.submits[0]({ preventDefault() { prevented = true; }, stopImmediatePropagation() {} });
  assert.equal(prevented, false);
  assert.equal(input.attrs['aria-invalid'], 'false');
}
const amount = inputs.manualAmount;
for (const input of Object.values(inputs).filter(input => ['number', 'ref'].includes(input.name))) {
  const length = input.name === 'number' ? 11 : 13;
  const full = '0' + '1'.repeat(length - 1);
  assert.equal(input.attrs.maxlength, String(length));
  for (const value of [full.slice(1), full, full + '2']) {
    input.value = value;
    let blocked = false;
    input.submits[0]({ preventDefault() { blocked = true; }, stopImmediatePropagation() {} });
    assert.equal(blocked, value.length !== length, input.id + ' enforces exact length');
  }
  input.value = full;
  input.selectionStart = input.selectionEnd = length;
  let blocked = false;
  input.listeners.beforeinput({ inputType: 'insertText', data: '2', preventDefault() { blocked = true; } });
  assert.equal(blocked, true, input.id + ' blocks extra digits');
  input.selectionStart = length - 1;
  blocked = false;
  input.listeners.beforeinput({ inputType: 'insertText', data: '2', preventDefault() { blocked = true; } });
  assert.equal(blocked, false, input.id + ' allows selection replacement');
  input.value = full + '234';
  input.listeners.input({});
  assert.equal(input.value, full, input.id + ' caps pasted digits and preserves leading zero');
  input.value = full.slice(1);
  input.listeners.input({});
  assert.equal(input.errors[0].hidden, false);
  assert.ok(input.errors[0].textContent.includes('exactly ' + length));
  input.value = full;
  input.listeners.input({});
  assert.equal(input.errors[0].hidden, true);
}
for (const input of Object.values(inputs).filter(input => input.name === 'recipient')) {
  for (const symbol of ['.', '-', "'", '’', '•', '·', '@', '1']) {
    let blocked = false;
    input.listeners.beforeinput({ inputType: 'insertText', data: symbol, preventDefault() { blocked = true; } });
    assert.equal(blocked, true, input.id + ' blocks ' + symbol);
  }
  let blocked = false;
  input.listeners.beforeinput({ inputType: 'insertText', data: '*', preventDefault() { blocked = true; } });
  assert.equal(blocked, false, input.id + ' accepts asterisks');
}
for (const character of ['-', '+', 'e', 'a', ',', '.']) {
  amount.value = '55.00';
  amount.selectionStart = amount.selectionEnd = 5;
  let blocked = false;
  amount.listeners.beforeinput({ inputType: 'insertText', data: character, preventDefault() { blocked = true; } });
  assert.equal(blocked, true, 'Block amount character: ' + character);
}
amount.selectionStart = 2;
amount.selectionEnd = 3;
let blocked = false;
amount.listeners.beforeinput({ inputType: 'insertText', data: '.', preventDefault() { blocked = true; } });
assert.equal(blocked, false, 'Allow replacing the existing decimal point');
amount.value = '88980--55..25abc';
amount.listeners.input({});
assert.equal(amount.value, '8898055.25');
for (const value of ['55.25', '55', '.50', '55.', '0', '.', '-55', '1e3', '55..25']) {
  amount.value = value;
  blocked = false;
  amount.submits[0]({ preventDefault() { blocked = true; }, stopImmediatePropagation() {} });
  assert.equal(blocked, !['55.25', '55', '.50', '55.'].includes(value), 'Validate amount before save: ' + value);
}
console.log('Entry validation: typing, paste, composition, messages and submission passed for Add and Edit.');

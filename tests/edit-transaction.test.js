const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

(async () => {
  const api = fs.readFileSync('supabase-api.js', 'utf8');
  const html = fs.readFileSync('dashboard.html', 'utf8');
  let response = { data: { id: 30, status: 'verified' } };
  let request;
  const context = { requireClient: () => ({ rpc: async (name, args) => {
    request = { name, args }; return response;
  } }) };
  vm.createContext(context);
  vm.runInContext(api.slice(api.indexOf('  async function updateTransactionClaimant('), api.indexOf('  async function updateTransaction(id,')), context);
  const elements = {};
  for (const id of ['editClaimantName', 'editTransactionError', 'editClaimantDialog', 'editClaimantForm']) {
    elements[id] = { value: '', addEventListener(type, handler) { this[type] = handler; },
      showModal() { this.open = true; }, close() { this.open = false; }, focus() {} };
  }
  const original = { id: '30', ref: '0012345678901', recipient: 'Owner', claimant: 'Customer', number: '09123456789',
    amount: 1090.25, txnDate: '2026-10-05', txnTime: '20:30:00', status: 'verified', source: 'scan', notes: 'Original' };
  const row = { dataset: { transactionId: '30' } };
  let reloads = 0;
  let notice;
  Object.assign(context, {
    document: { getElementById: id => elements[id] },
    transactionTable: { addEventListener(type, handler) { this[type] = handler; } },
    allTransactionRows: [original], selectedTransactionRow: null, isAdminUser: true,
    GcordAPI: { updateTransactionClaimant: context.updateTransactionClaimant },
    renderTransactions: async () => { reloads++; }, showTransactionNotice(message) { notice = message; }
  });
  const start = html.indexOf("    transactionTable.addEventListener('click', (event) => {", html.indexOf('function showTransactionNotice'));
  vm.runInContext(html.slice(start, html.indexOf("    const archiveDialog =", start)), context);
  function click() {
    context.transactionTable.click({ target: { closest: selector => selector.includes('transaction-row') ? row : selector === '.edit-transaction' ? {} : null } });
  }
  context.isAdminUser = false;
  click();
  assert.equal(elements.editClaimantDialog.open, undefined);
  context.isAdminUser = true;
  click();
  assert.equal(elements.editClaimantName.value, '', 'The saved claimant is not revealed in the editor');
  assert.equal(elements.editClaimantDialog.open, true);
  const button = { disabled: false };
  const event = { preventDefault() {}, currentTarget: { reportValidity: () => true, querySelector: () => button } };
  elements.editClaimantName.value = '   ';
  await elements.editClaimantForm.submit(event);
  assert.equal(elements.editTransactionError.textContent, 'Claimant name is required.');
  assert.equal(request, undefined);
  elements.editClaimantName.value = '  Corrected claimant  ';
  await elements.editClaimantForm.submit(event);
  assert.equal(request.name, 'app_edit_transaction_claimant');
  assert.deepEqual({ ...request.args }, { p_transaction_id: '30', p_claimant_name: 'Corrected claimant' });
  assert.equal(reloads, 1);
  assert.equal(elements.editClaimantDialog.open, false);
  assert.equal(button.disabled, false);
  click();
  elements.editClaimantName.value = 'Corrected claimant';
  response = { error: { message: 'You are not authorized.' } };
  await elements.editClaimantForm.submit(event);
  assert.equal(elements.editClaimantDialog.open, true);
  assert.equal(elements.editTransactionError.textContent, 'You are not authorized.');
  assert.equal(reloads, 1);
  elements.editClaimantDialog.close();
  original.editCount = 1;
  original.isDeleted = true;
  original.isManuallyArchived = false;
  click();
  assert.equal(elements.editClaimantDialog.open, true);
  elements.editClaimantName.value = 'Corrected claimant';
  response = { error: { message: 'Deleted transactions cannot be edited.' } };
  await elements.editClaimantForm.submit(event);
  assert.equal(reloads, 2);
  assert.equal(elements.editClaimantDialog.open, true);
  assert.match(elements.editTransactionError.textContent, /latest database revision/);
  original.isManuallyArchived = true;
  await elements.editClaimantForm.submit(event);
  assert.equal(reloads, 3);
  assert.match(notice, /has been archived/);
  assert.equal(elements.editClaimantDialog.open, false);
  click();
  assert.equal(elements.editClaimantDialog.open, false);
  assert.match(html, /<button class="transaction-op edit-transaction"/);
  const form = html.match(/<form id="editClaimantForm">([\s\S]*?)<\/form>/)[1];
  assert.deepEqual(Array.from(form.matchAll(/<(?:input|select|textarea)\b[^>]*\bname="([^"]+)"/g), match => match[1]), ['claimant']);
  for (const match of html.matchAll(/<script(?:\s[^>]*)?>([\s\S]*?)<\/script>/g)) new vm.Script(match[1]);
  console.log('Transaction edit: claimant-only saving, validation, errors, and script syntax passed.');
})().catch(error => { console.error(error); process.exitCode = 1; });

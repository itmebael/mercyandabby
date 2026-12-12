const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

(async () => {
  const api = fs.readFileSync('supabase-api.js', 'utf8');
  const scan = fs.readFileSync('scan.html', 'utf8');
  let existing = { id: 51, claimed_by_name: 'Original claimant' };
  const fields = new Map();
  const calls = [];
  const context = {
    clearTimeout() {},
    showToast: {},
    toast: {},
    duplicateDialog: {
      querySelector(selector) {
        if (!fields.has(selector)) fields.set(selector, {});
        return fields.get(selector);
      },
      showModal() { this.open = true; }
    },
    requireClient: () => ({
      async rpc(name) {
        calls.push(name);
        return { error: { code: 'GC001' } };
      }
    }),
    requireActiveSession: async () => ({ id: 7 }),
    findTransactionByRef: async () => existing,
    normalizeRef: ref => ref.replace(/\D/g, ''),
    normalizeNumber: number => number,
    isAdmin: () => false,
    manilaDateKey: () => '2026-11-08'
  };
  context.GcordTransactions = { normalizeRef: context.normalizeRef };
  vm.createContext(context);
  vm.runInContext(api.slice(api.indexOf('  async function addTransaction('), api.indexOf('  async function listSystemLogs(')), context);
  vm.runInContext(scan.slice(scan.indexOf('  function showDuplicatePopup('), scan.indexOf('  function checkClaimBanner(')), context);

  const payload = { ref: '1234567890123', amount: 100, date: '2026-11-07' };
  assert.equal((await context.addTransaction(payload)).isDuplicate, true);
  context.showDuplicatePopup(existing, payload.ref);
  assert.equal(context.duplicateDialog.open, true);
  assert.equal(fields.get('[data-duplicate="name"]').textContent, 'Original claimant');
  assert.deepEqual(calls, [], 'Known duplicates and the popup make no write request');

  existing = null;
  assert.equal((await context.addTransaction(payload)).isDuplicate, true);
  assert.deepEqual(calls, ['app_create_transaction'], 'An overlapping save uses the same duplicate popup result');
  console.log('Duplicate popup and save rejection PASS');
})().catch(error => { console.error(error); process.exitCode = 1; });

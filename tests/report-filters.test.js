const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

class Clock extends Date {
  constructor(...args) { super(...(args.length ? args : ['2026-09-16T16:30:00Z'])); }
}
function element() {
  return { children: [], style: {}, textContent: '', replaceChildren() { this.children = []; },
    append(...items) { this.children.push(...items); }, appendChild(item) { this.children.push(item); },
    setAttribute() {}, addEventListener(type, fn) { this[type] = fn; } };
}
const elements = new Map();
const fixtures = [
  { id: 1, created_at: '2026-09-16T15:59:59Z', txn_date: '2026-09-17', created_by_user_id: 7, status: 'verified' },
  { id: 2, created_at: '2026-09-16T16:00:00', txn_date: '2026-01-01', created_by_user_id: 7, status: 'verified', is_deleted: true, deleted_by_name: 'Scheduled maintenance', deletion_reason: 'Automatic monthly archive' },
  { id: 3, created_at: '2026-09-17T15:59:59.999Z', txn_date: '2026-01-01', created_by_user_id: 7, status: 'duplicate' },
  { id: 4, created_at: '2026-09-17T16:00:00Z', txn_date: '2026-09-17', created_by_user_id: 7, status: 'verified' },
  { id: 5, created_at: '2026-09-16T16:00:00Z', txn_date: '2026-09-17', created_by_user_id: 8, status: 'verified' },
  { id: 6, created_at: '2026-09-16T16:00:00Z', txn_date: '2026-09-17', created_by_user_id: 7, status: 'verified', is_deleted: true, deleted_by_user_id: 8 }
];
const results = [];
let hasClaimDate = true;
const context = {
  Date: Clock, Intl, Event: class { constructor(type) { this.type = type; } },
  CustomEvent: class { constructor(type, options) { this.type = type; this.detail = options.detail; } },
  document: { createElement: element, getElementById(id) { if (!elements.has(id)) elements.set(id, element()); return elements.get(id); } },
  dispatchEvent(event) { if (event.type === 'staff-report-data') results.push(event.detail); },
  localStorage: { getItem: () => JSON.stringify({ id: 7, role: 'staff' }) },
  supabase: {}, GCORD_SUPABASE: {},
  __gcordSb: {
    rpc: async () => ({ data: 7 }),
    from() {
      let selectedColumns;
      const filters = [];
      return {
        select(columns) { assert(columns.includes('created_at')); selectedColumns = columns; return this; },
        eq(key, value) { filters.push(row => row[key] === value); return this; },
        gte(key, value) { assert.equal(key, 'created_at'); filters.push(row => context.GcordAPI.parseDatabaseTimestamp(row[key]) >= context.GcordAPI.parseDatabaseTimestamp(value)); return this; },
        lt(key, value) { assert.equal(key, 'created_at'); filters.push(row => context.GcordAPI.parseDatabaseTimestamp(row[key]) < context.GcordAPI.parseDatabaseTimestamp(value)); return this; },
        order() { return this; },
        async range(start, end) {
          if (!hasClaimDate && selectedColumns.includes('claimed_at')) {
            return { error: { code: '42703', message: 'column transactions.claimed_at does not exist' } };
          }
          return { data: fixtures.filter(row => filters.every(fn => fn(row))).slice(start, end + 1) };
        }
      };
    }
  }
};
context.window = context;
vm.createContext(context);
for (const file of ['supabase-api.js', 'staff-report-data.js']) vm.runInContext(fs.readFileSync(path.join(__dirname, '..', file), 'utf8'), context);
(async () => {
  const loader = context.GcordStaffReport;
  await loader.load('Today');
  let report = results.at(-1);
  assert.equal(report.dates.start, '2026-09-17', 'Today follows Manila even while UTC is September 16');
  assert.deepEqual(Array.from(report.rows, row => Number(row.id)), [2], 'Uses Manila recorded dates and excludes duplicate records and other users');
  await loader.load('Last 7 Days');
  assert.equal(results.at(-1).dates.start, '2026-09-11');
  assert.deepEqual(Array.from(results.at(-1).rows, row => Number(row.id)), [1, 2], 'Last 7 Days changes the returned records');
  await loader.load('This Month');
  assert.equal(results.at(-1).dates.start, '2026-09-01');
  assert.deepEqual(Array.from(results.at(-1).rows, row => Number(row.id)), [1, 2], 'This Month excludes future records and other staff');
  await loader.load('Custom', { from: '2026-09-16', to: '2026-09-16' });
  assert.deepEqual(Array.from(results.at(-1).rows, row => Number(row.id)), [1]);
  await loader.load('Custom', { from: '2026-01-01', to: '2026-01-01' });
  assert.equal(results.at(-1).rows.length, 0);
  hasClaimDate = false;
  await loader.load('Today');
  assert.deepEqual(Array.from(results.at(-1).rows, row => row.status), ['verified']);
  const staffRows = await context.GcordAPI.listTransactions({
    userId: 7, includeDeleted: true, useRecordedDate: true, fromDate: '2026-09-17', toDate: '2026-09-17'
  });
  assert.deepEqual(Array.from(staffRows, row => Number(row.id)), [2, 6]);
  assert(staffRows.every(row => row.dateClaimed === null));
  const regularRows = await context.GcordAPI.listTransactions({userId: 7, useRecordedDate: true, fromDate: '2026-09-17', toDate: '2026-09-17'});
  assert.deepEqual(Array.from(regularRows, row => Number(row.id)), [2]);
  console.log('Report filters: Manila day boundaries, presets, custom dates, duplicate exclusion, missing claim dates, and user isolation PASS');
})().catch(error => { console.error(error); process.exitCode = 1; });

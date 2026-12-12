const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
let session = { id: 7, role: 'staff' };
const rows = Array.from({ length: 1100 }, (_, i) => ({ id: i + 1, user_id: i % 2 ? 7 : 8,
  category: 'alerts', title: 'Duplicate transaction detected', created_at: '2026-10-12T00:00:00Z' }));
rows.push({ id: 1101, user_id: 7, category: 'transactions' });
const transactions = [7, 8].map(owner => ({ id: owner, created_by_user_id: owner,
  ref_no: '0012345678901', status: 'duplicate', created_at: '2026-10-12T00:00:00Z' }));
const context = { Date, Intl, supabase: {}, GCORD_SUPABASE: {},
  localStorage: { getItem: () => JSON.stringify(session) },
  __gcordSb: { from(table) {
    const filters = [];
    return { select() { return this; }, order() { return this; },
      eq(key, value) { filters.push(row => String(row[key]) === String(value)); return this; },
      async range(start, end) { return { data: (table === 'transactions' ? transactions : rows).filter(row => filters.every(filter => filter(row))).slice(start, end + 1) }; }
    };
  } }
};
context.window = context;
vm.runInNewContext(fs.readFileSync('supabase-api.js', 'utf8'), context);
(async () => {
  const own = await context.GcordAPI.listNotifications({ userId: 'all', category: 'alerts', all: true });
  assert.equal(own.length, 550);
  assert(own.every(row => row.userId === 7 && row.category === 'alerts'), 'Staff cannot request another inbox');
  session = { id: 1, role: 'admin' };
  const all = await context.GcordAPI.listNotifications({ userId: 'all', category: 'alerts', all: true });
  assert.equal(all.length, 1100, 'Admins see every staff alert across pages');
  const selected = await context.GcordAPI.listNotifications({ userId: 8, category: 'alerts', all: true });
  assert.equal(selected.length, 550);
  assert(selected.every(row => row.userId === 8));
  rows.length = 0;
  let recovered = await context.GcordAPI.listNotifications({ userId: 'all', category: 'alerts', all: true, includeDuplicateAlerts: true });
  assert.equal(recovered.length, 2, 'Missing notification rows are recovered from duplicates');
  session = { id: 7, role: 'staff' };
  recovered = await context.GcordAPI.listNotifications({ userId: 'all', category: 'alerts', all: true, includeDuplicateAlerts: true });
  assert.equal(recovered.length, 1);
  assert.equal(recovered[0].userId, 7, 'Recovered staff alerts stay private');
  rows.push({ id: 1200, user_id: 7, category: 'alerts', transaction_id: 7, created_at: '2026-10-12T00:00:00Z' });
  recovered = await context.GcordAPI.listNotifications({ category: 'alerts', all: true, includeDuplicateAlerts: true });
  assert.equal(recovered.length, 1, 'Stored alerts are not duplicated by the fallback');
  for (const match of fs.readFileSync('notification.html', 'utf8').matchAll(/<script(?:\s[^>]*)?>([\s\S]*?)<\/script>/g)) new vm.Script(match[1]);
  console.log('Duplicate alerts: staff isolation, admin all-staff feed, user filtering, pagination, and page syntax passed.');
})().catch(error => { console.error(error); process.exitCode = 1; });

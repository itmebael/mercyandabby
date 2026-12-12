const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const api = fs.readFileSync('supabase-api.js', 'utf8');
const page = fs.readFileSync('admin-management.html', 'utf8');
const context = {};
vm.createContext(context);
vm.runInContext(api.slice(api.indexOf('  function parseDatabaseTimestamp('), api.indexOf('  function formatTime(')), context);
context.GcordAPI = { parseDatabaseTimestamp: context.parseDatabaseTimestamp };
vm.runInContext(page.slice(page.indexOf('  function formatAccountTimestamp('), page.indexOf('  function openUserDetail(')), context);

for (const timezone of ['UTC', 'Asia/Manila', 'America/Los_Angeles']) {
  process.env.TZ = timezone;
  for (const timestamp of ['2026-10-28T11:20:14', '2026-10-28 11:20:14', '2026-10-28T11:20:14Z', '2026-10-28T19:20:14+08:00']) {
    assert.equal(context.formatAccountTimestamp(timestamp, '—'), '10/28/2026, 7:20:14 PM PHT');
  }
  assert.equal(context.formatAccountTimestamp('2026-10-28T20:15:00Z', '—'), '10/29/2026, 4:15:00 AM PHT');
}
assert.equal(context.formatAccountTimestamp(null, 'Never'), 'Never');
assert.equal(context.formatAccountTimestamp('', '—'), '—');
assert.equal(context.formatAccountTimestamp('invalid', '—'), '—');
assert.ok(page.includes("['Created', formatAccountTimestamp(user.created_at, '—')]"));
assert.ok(page.includes("['Last Login', formatAccountTimestamp(user.last_login_at, 'Never')]"));
for (const match of page.matchAll(/<script(?:\s[^>]*)?>([\s\S]*?)<\/script>/g)) new vm.Script(match[1]);
console.log('Account timestamps: UTC, explicit offsets, Philippine day rollover, browser timezones and empty dates PASS');

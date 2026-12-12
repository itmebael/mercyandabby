/* Supabase client + API helpers for Gcord */
(function (global) {
  var SESSION_KEY = 'gcord_session';

  function getSessionToken() {
    var s = getSession();
    return (s && s.session_token) || '';
  }

  function requireClient() {
    if (!global.supabase || !global.GCORD_SUPABASE) {
      throw new Error('Supabase SDK or config missing. Load supabase-config.js and supabase-js first.');
    }
    if (!global.__gcordSb) {
      global.__gcordSb = global.supabase.createClient(
        global.GCORD_SUPABASE.url,
        global.GCORD_SUPABASE.anonKey,
        {
          global: {
            fetch: function (input, init) {
              init = init || {};
              var headers = new Headers(init.headers || {});
              var token = getSessionToken();
              if (token) headers.set('x-gcord-session', token);
              init.headers = headers;
              return fetch(input, init);
            }
          }
        }
      );
    }
    return global.__gcordSb;
  }

  function getSession() {
    try {
      var raw = localStorage.getItem(SESSION_KEY);
      return raw ? JSON.parse(raw) : null;
    } catch (e) {
      return null;
    }
  }

  function setSession(user) {
    var session = {
      id: user.id || user.user_id,
      username: user.username,
      email: user.email,
      first_name: user.first_name,
      last_name: user.last_name,
      middle_initial: user.middle_initial || null,
      middle_name: user.middle_name || null,
      extension_name: user.extension_name || null,
      full_name: user.full_name || [user.first_name, user.middle_name || user.middle_initial, user.last_name, user.extension_name].filter(Boolean).join(' ').trim(),
      role: user.role,
      phone: user.phone || null,
      verification_status: user.verification_status || null,
      session_token: user.session_token || null
    };
    localStorage.setItem(SESSION_KEY, JSON.stringify(session));
    return session;
  }

  function clearSession() {
    localStorage.removeItem(SESSION_KEY);
  }

  function getCurrentUser() {
    return getSession();
  }

  async function requireActiveSession() {
    var user = getSession();
    var message = 'Your session is no longer valid. Please sign in again on this device. Signing in on another device may have ended this session.';
    if (!user || !user.id || !user.session_token) throw new Error(message);
    var check = await requireClient().rpc('app_current_user_id');
    if (check.error) throw new Error('Could not verify your login: ' + check.error.message);
    if (check.data == null || String(check.data) !== String(user.id)) throw new Error(message);
    return user;
  }

  function isAdmin(user) {
    var u = user || getSession();
    return !!(u && (u.role === 'admin' || u.role === 'super_admin'));
  }

  function requireAuth(options) {
    options = options || {};
    var user = getSession();
    if (!user) {
      window.location.href = 'login.html';
      return null;
    }
    if (user.verification_status && user.verification_status !== 'verified') {
      clearSession();
      window.location.replace('login.html');
      return null;
    }
    if (options.adminOnly && !isAdmin(user)) {
      window.location.href = 'dashboard.html';
      return null;
    }
    return user;
  }

  // Recheck approval so revoked accounts lose access during an existing session.
  function watchApproval() {
    var user = getSession();
    if (!user || !user.verification_status || !user.session_token) return;
    var panel;
    var checking = false;
    function lock() {
      if (panel) return;
      panel = document.createElement('section');
      panel.setAttribute('role', 'status');
      panel.style.cssText = 'position:fixed;inset:0;z-index:2147483647;background:#f8fafc;display:grid;place-content:center;text-align:center;padding:24px;color:#1e293b;font:16px system-ui';
      var title = document.createElement('h1');
      title.textContent = 'Waiting for admin approval';
      var description = document.createElement('p');
      description.textContent = 'Your dashboard features will become available after your account is approved.';
      var logout = document.createElement('button');
      logout.textContent = 'Log out';
      logout.onclick = function () { clearSession(); location.replace('login.html'); };
      panel.append(title, description, logout);
      Array.from(document.body.children).forEach(function (child) { child.inert = true; });
      document.body.appendChild(panel);
    }
    async function check() {
      if (checking) return;
      checking = true;
      try {
        var result = await requireClient().rpc('app_approval_status');
        if (result.error) { lock(); return; }
        if (!result.data || result.data === 'rejected') {
          clearSession(); location.replace('login.html'); return;
        }
        if (result.data === 'verified') {
          if (user.verification_status !== 'verified' || panel) {
            user.verification_status = 'verified'; setSession(user); location.reload();
          }
        } else {
          user.verification_status = 'pending'; setSession(user); lock();
          if (!location.pathname.endsWith('/dashboard.html')) location.replace('dashboard.html');
        }
      } catch (error) { lock(); }
      finally { checking = false; }
    }
    if (user.verification_status !== 'verified') lock();
    check();
    setInterval(check, 5000);
    document.addEventListener('visibilitychange', function () { if (!document.hidden) check(); });
  }
  if (typeof document !== 'undefined' && document.readyState === 'loading') document.addEventListener('DOMContentLoaded', watchApproval);
  else if (typeof document !== 'undefined') watchApproval();

  function formatAmount(value) {
    var n = Number(value) || 0;
    return '₱' + n.toLocaleString('en-PH', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  }

  function formatDate(dateStr) {
    if (!dateStr) return '—';
    var raw = String(dateStr);
    var dateOnly = raw.match(/^(\d{4})-(\d{2})-(\d{2})/);
    var d = dateOnly
      ? new Date(Number(dateOnly[1]), Number(dateOnly[2]) - 1, Number(dateOnly[3]))
      : new Date(raw);
    if (isNaN(d.getTime())) return String(dateStr);
    return d.toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric' });
  }

  function manilaDateKey(date) {
    var parts = new Intl.DateTimeFormat('en-CA', {
      timeZone: 'Asia/Manila',
      year: 'numeric',
      month: '2-digit',
      day: '2-digit'
    }).formatToParts(date || new Date());
    var values = {};
    parts.forEach(function (part) { values[part.type] = part.value; });
    return values.year + '-' + values.month + '-' + values.day;
  }

  function nextDateKey(dateKey) {
    var parts = String(dateKey).split('-');
    var date = new Date(Date.UTC(Number(parts[0]), Number(parts[1]) - 1, Number(parts[2]) + 1));
    return date.toISOString().slice(0, 10);
  }

  function manilaDayStartUtc(dateKey) {
    var parts = String(dateKey).split('-');
    return new Date(Date.UTC(Number(parts[0]), Number(parts[1]) - 1, Number(parts[2]), 0, 0, 0) - (8 * 60 * 60 * 1000))
      .toISOString().slice(0, 19);
  }

  function formatRecordedDate(timestamp) {
    if (!timestamp) return '—';
    var date = parseDatabaseTimestamp(timestamp);
    if (isNaN(date.getTime())) return '—';
    return new Intl.DateTimeFormat('en-PH', {
      timeZone: 'Asia/Manila',
      month: 'short',
      day: 'numeric',
      year: 'numeric'
    }).format(date);
  }

  function formatRecordedTime(timestamp) {
    if (!timestamp) return '—';
    var date = parseDatabaseTimestamp(timestamp);
    if (isNaN(date.getTime())) return '—';
    return new Intl.DateTimeFormat('en-PH', {
      timeZone: 'Asia/Manila',
      hour: 'numeric',
      minute: '2-digit'
    }).format(date);
  }

  function parseDatabaseTimestamp(timestamp) {
    var raw = String(timestamp);
    var normalized = raw.indexOf(' ') >= 0 ? raw.replace(' ', 'T') : raw;
    if (!/[zZ]|[+-]\d{2}:?\d{2}$/.test(normalized)) normalized += 'Z';
    return new Date(normalized);
  }

  function formatTime(timeStr) {
    if (!timeStr) return 'Not Available';
    var raw = String(timeStr);
    if (/AM|PM/i.test(raw)) return raw;
    var parts = raw.split(':');
    var h = Number(parts[0]);
    var m = parts[1] || '00';
    var ampm = h >= 12 ? 'PM' : 'AM';
    h = h % 12 || 12;
    return h + ':' + String(m).slice(0, 2) + ' ' + ampm;
  }

  function normalizeRef(ref) {
    return String(ref || '').replace(/\D/g, '');
  }

  function normalizeNumber(num) {
    var n = String(num || '').replace(/\D/g, '');
    if (n.indexOf('63') === 0 && n.length >= 12) n = '0' + n.slice(2);
    return n;
  }

  function normalizePhilippineMobile(num) {
    var digits = String(num || '').replace(/\D/g, '');
    if (digits.indexOf('63') === 0) digits = digits.slice(2);
    if (digits.charAt(0) === '0') digits = digits.slice(1);
    digits = digits.slice(0, 10);
    return digits.length === 10 ? '+63 ' + digits : '';
  }

  function formatRefDisplay(ref) {
    var digits = normalizeRef(ref);
    if (digits.length < 7) return '#' + digits;
    return '#' + digits.slice(0, 5) + '<br>' + digits.slice(5, 10) + (digits.length > 10 ? '<br>' + digits.slice(10) : '');
  }

  function isManuallyArchived(row) {
    return row.is_deleted === true && !(row.deleted_by_user_id == null &&
      row.deleted_by_name === 'Scheduled maintenance' && row.deletion_reason === 'Automatic monthly archive');
  }

  function mapTransaction(row) {
    return {
      id: String(row.id),
      ref: row.ref_no,
      sender: row.sender_name || '',
      senderNumber: row.sender_number || '',
      recipient: row.recipient_name,
      claimant: row.claimant_name || null,
      number: row.recipient_number,
      amount: Number(row.amount) || 0,
      amountLabel: formatAmount(row.amount),
      date: formatDate(row.txn_date),
      time: formatTime(row.txn_time),
      txnDate: row.txn_date || null,
      txnTime: row.txn_time || null,
      recordedDate: formatRecordedDate(row.created_at),
      recordedTime: formatRecordedTime(row.created_at),
      status: row.status === 'duplicate' ? 'duplicate' : 'verified',
      receiptVerification: row.receipt_verification_status || 'requires_verification',
      editCount: Number(row.edit_count) || 0,
      dateClaimed: row.claimed_at ? formatRecordedDate(row.claimed_at) : null,
      isDeleted: row.is_deleted === true,
      isManuallyArchived: isManuallyArchived(row),
      deletedAt: row.deleted_at || null,
      deletedBy: row.deleted_by_user_id == null ? null : String(row.deleted_by_user_id),
      deletedByName: row.deleted_by_name || null,
      deletionReason: row.deletion_reason || '',
      source: row.source || 'scan',
      notes: row.notes || '',
      createdAt: row.created_at,
      createdBy: row.created_by_user_id
    };
  }

  function sha256Hex(text) {
    return global.crypto.subtle.digest('SHA-256', new TextEncoder().encode(text)).then(function (buf) {
      return Array.from(new Uint8Array(buf)).map(function (b) {
        return b.toString(16).padStart(2, '0');
      }).join('');
    });
  }

  async function hashPassword(password) {
    if (global.bcrypt && typeof global.bcrypt.hashSync === 'function') {
      return global.bcrypt.hashSync(password, 10);
    }
    if (global.dcodeIO && global.dcodeIO.bcrypt && typeof global.dcodeIO.bcrypt.hashSync === 'function') {
      return global.dcodeIO.bcrypt.hashSync(password, 10);
    }
    var digest = await sha256Hex('gcord:' + password);
    return 'sha256$' + digest;
  }

  async function verifyPassword(password, hash) {
    var h = String(hash || '');
    if (!h) return false;
    if (h.indexOf('placeholder') !== -1) {
      return password === 'admin1234' || password === 'staff1234';
    }
    if (h.indexOf('sha256$') === 0) {
      var digest = await sha256Hex('gcord:' + password);
      return h === 'sha256$' + digest;
    }
    if (global.bcrypt && typeof global.bcrypt.compareSync === 'function') {
      try { return global.bcrypt.compareSync(password, h); } catch (e) { return false; }
    }
    if (global.dcodeIO && global.dcodeIO.bcrypt && typeof global.dcodeIO.bcrypt.compareSync === 'function') {
      try { return global.dcodeIO.bcrypt.compareSync(password, h); } catch (e) { return false; }
    }
    return password === h;
  }

  async function login(identifier, password) {
    var sb = requireClient();
    var id = String(identifier || '').trim();
    var pwd = String(password || '');
    if (!id || !pwd) throw new Error('Enter username/email and password.');

    // Prefer SQL login (creates DB session token for RLS)
    var rpc = await sb.rpc('app_login', { p_identifier: id, p_password: pwd });
    if (!rpc.error && rpc.data) {
      var row = Array.isArray(rpc.data) ? rpc.data[0] : rpc.data;
      if (!row || row.ok === false) {
        throw new Error((row && row.message) || 'Login failed.');
      }
      return setSession({
        id: row.user_id,
        username: row.username,
        email: row.email,
        first_name: row.first_name,
        last_name: row.last_name,
        full_name: row.full_name,
        phone: row.phone,
        role: row.role,
        verification_status: row.verification_status || 'verified',
        session_token: row.session_token
      });
    }

    throw new Error('Sign-in is unavailable: ' + (rpc.error && rpc.error.message || 'no session was returned') + '. Please contact your administrator.');
  }

  async function logout() {
    var user = getSession();
    try {
      if (user && user.session_token) {
        await requireClient().rpc('app_logout');
      }
    } catch (e) { /* ignore */ }
    clearSession();
  }

  async function listUsers(filters) {
    var sb = requireClient();
    var q = sb.from('users').select(
      'id,username,email,first_name,last_name,middle_initial,middle_name,extension_name,full_name,phone,role,status,age,birthday,valid_id_url,face_capture_url,verification_status,verified_at,rejection_reason,rejected_at,created_at,last_login_at'
    ).order('created_at', { ascending: false, nullsFirst: false })
      .order('id', { ascending: false });
    if (filters && filters.role && filters.role !== 'all') q = q.eq('role', filters.role);
    if (filters && filters.status) q = q.eq('status', filters.status);
    var res = await q;
    if (res.error) throw res.error;
    return res.data || [];
  }

  function numberedStaffLabels(users) {
    var labels = Object.create(null);
    users.filter(function (user) { return user.role === 'staff'; })
      .sort(function (a, b) { return String(a.id).localeCompare(String(b.id), 'en', { numeric: true }); })
      .forEach(function (user, index) { labels[String(user.id)] = 'Staff ' + (index + 1); });
    return labels;
  }

  async function getUserStats() {
    var users = await listUsers();
    return {
      totalAdmins: users.filter(function (u) { return u.role === 'admin' || u.role === 'super_admin'; }).length,
      totalStaff: users.filter(function (u) { return u.role === 'staff'; }).length,
      activeAccounts: users.filter(function (u) { return u.status === 'active'; }).length,
      inactiveAccounts: users.filter(function (u) { return u.status === 'inactive'; }).length,
      admin: users.filter(function (u) { return u.role === 'admin' || u.role === 'super_admin'; }).length,
      users: users
    };
  }

  async function createUser(payload) {
    function accountText(value) {
      var text = String(value || '').trim();
      return /^n\/a$/i.test(text) ? '' : text;
    }
    var sb = requireClient();
    var username = String(payload.username || '').trim() ||
      String(payload.email || '').split('@')[0].toLowerCase().replace(/[^a-z0-9._-]/g, '');
    var password = String(payload.password || '').trim();
    if (Array.from(password).length < 8 || !/[A-Z]/.test(password) || !/[a-z]/.test(password) ||
        !/\d/.test(password) || !/[^A-Za-z0-9\s]/.test(password)) {
      throw new Error('Use at least 8 characters with uppercase, lowercase, a number, and a special character.');
    }

    var role = payload.role || 'staff';
    if (role !== 'staff' && role !== 'admin') {
      throw new Error('Role must be Staff or Admin.');
    }

    var address = payload.address || {};
    var result = await sb.rpc('app_admin_create_user', {
      p_details: {
        email: String(payload.email || '').trim().toLowerCase(),
        password: password,
        first_name: accountText(payload.first_name),
        middle_name: accountText(payload.middle_name) || null,
        last_name: accountText(payload.last_name),
        extension_name: accountText(payload.extension_name) || null,
        phone: payload.phone ? (normalizePhilippineMobile(payload.phone) || normalizeNumber(payload.phone)) : null,
        role: role,
        status: payload.status || 'active',
        birthday: payload.birthday || null,
        sex: payload.sex || null,
        civil_status: payload.civil_status || null,
        address: {
          region: address.region || null,
          province: address.province || null,
          city: address.city || null,
          barangay: address.barangay || null,
          street: accountText(address.street) || null
        }
      }
    });
    if (result.error) throw result.error;
    return result.data;
  }

  async function getOwnProfile() {
    var session = getSession();
    if (!session || !session.id) throw new Error('Please sign in again.');
    var res = await requireClient().from('users')
      .select('id,username,email,first_name,last_name,middle_initial,middle_name,extension_name,full_name,phone,role,status')
      .eq('id', session.id).single();
    if (res.error) throw res.error;
    return res.data;
  }

  async function getAccountSettings() {
    var user = await requireActiveSession();
    var result = await requireClient().from('users')
      .select('id,username,email,first_name,last_name,middle_name,extension_name,full_name,phone,role,status')
      .eq('id', user.id).maybeSingle();
    if (result.error) throw result.error;
    if (!result.data) throw new Error('Your account details are unavailable. Please sign out and sign in again.');
    return setSession(Object.assign({}, getSession(), result.data));
  }

  async function updateUser(id, patch) {
    var sb = requireClient();
    var data = {};
    if (patch.first_name != null) data.first_name = String(patch.first_name).trim();
    if (patch.last_name != null) data.last_name = String(patch.last_name).trim();
    if (patch.middle_initial != null) data.middle_initial = String(patch.middle_initial).trim() || null;
    if (patch.middle_name != null) data.middle_name = String(patch.middle_name).trim() || null;
    if (patch.extension_name != null) data.extension_name = String(patch.extension_name).trim() || null;
    if (patch.email != null) data.email = String(patch.email).trim().toLowerCase();
    if (patch.phone != null) data.phone = normalizePhilippineMobile(patch.phone) || normalizeNumber(patch.phone);
    if (patch.role != null) {
      if (patch.role !== 'staff' && patch.role !== 'admin') {
        throw new Error('Role must be Staff or Admin.');
      }
      data.role = patch.role;
    }
    if (patch.status != null) data.status = patch.status;
    var res = await sb.from('users').update(data).eq('id', id).select('id,username,email,first_name,last_name,middle_initial,middle_name,extension_name,full_name,phone,role,status').single();
    if (res.error) throw res.error;
    return res.data;
  }

  async function changePassword(currentPassword, newPassword, confirmPassword) {
    var session = getSession();
    if (!session || !session.id) throw new Error('Please sign in again.');

    var current = String(currentPassword || '');
    var next = String(newPassword || '');
    if (!current) throw new Error('Current password is required.');
    if (next.length < 8) throw new Error('New password must be at least 8 characters.');
    if (String(confirmPassword || '') !== next) throw new Error('Passwords do not match.');
    if (current === next) throw new Error('New password must be different from the current password.');

    var sb = requireClient();

    var result = await sb.rpc('app_change_password',{p_current_password:current,p_new_password:next,p_confirm_password:confirmPassword});
    if (result.error) throw result.error;
    var response = Array.isArray(result.data) ? result.data[0] : result.data;
    if (!response || response.ok === false) throw new Error(response && response.message || 'Password change was not confirmed.');
    return true;
  }

  async function deleteUser(id) {
    throw new Error('Accounts cannot be deleted. Deactivate the account instead.');
  }

  async function setUserActiveStatus(id, status) {
    if (status !== 'active' && status !== 'inactive') {
      throw new Error('Invalid status.');
    }
    var session = getSession();
    if (session && Number(session.id) === Number(id) && status === 'inactive') {
      throw new Error('You cannot deactivate your own account.');
    }
    return updateUser(id, { status: status });
  }

  async function setUserVerification(id, verificationStatus, rejectionReason) {
    if (verificationStatus !== 'verified' && verificationStatus !== 'rejected' && verificationStatus !== 'pending') {
      throw new Error('Invalid verification status.');
    }
    if (!isAdmin()) throw new Error('Only Admin can verify accounts.');
    var sb = requireClient();
    var session = getSession();
    if (verificationStatus === 'rejected' && !String(rejectionReason || '').trim()) throw new Error('A rejection reason is required.');
    var data = {
      rejection_reason: verificationStatus === 'rejected' ? String(rejectionReason).trim() : null,
      verification_status: verificationStatus
    };
    var res = await sb.from('users').update(data).eq('id', id)
      .select('id,username,email,first_name,last_name,middle_name,extension_name,full_name,phone,role,status,age,birthday,valid_id_url,face_capture_url,verification_status,verified_at')
      .single();
    if (res.error) throw res.error;

    return res.data;
  }

  async function registerSignup(payload) {
    if (!global.GcordIdentity) throw new Error('Open the signup page to verify your email first.');
    return global.GcordIdentity.signup(payload);
  }
  /**
   * Privacy rule:
   * - Staff see ONLY their own transactions (created_by_user_id = session.id)
  * - Admin sees ALL transactions
   * Duplicate-ref checks remain global for fraud protection.
   */
  async function listTransactions(options) {
    options = options || {};
    if (options.fromDate && options.toDate && options.fromDate > options.toDate) throw new Error('Report end date cannot be earlier than the start date.');
    var sb = requireClient();
    var user = getSession();
    if (!options.userId && !user) return [];
    var columns = 'id,ref_no,sender_name,sender_number,recipient_name,claimant_name,recipient_number,amount,txn_date,txn_time,status,source,notes,created_by_user_id,created_at,receipt_verification_status,edit_count,is_deleted,deleted_at,deleted_by_user_id,deletion_reason,deleted_by_name';
    function buildQuery(includeClaimDate) {
      var q = sb.from('transactions')
        .select(includeClaimDate ? columns + ',claimed_at' : columns)
        .order('created_at', { ascending: false }).order('id', { ascending: false });

      if (options.userId) {
        q = q.eq('created_by_user_id', options.userId);
      } else if (!isAdmin(user) && !options.all) {
        // Staff (and any non-admin): only own transactions
        q = q.eq('created_by_user_id', user.id);
      }

      if (options.useRecordedDate) {
        if (options.fromDate) q = q.gte('created_at', manilaDayStartUtc(options.fromDate));
        if (options.toDate) q = q.lt('created_at', manilaDayStartUtc(nextDateKey(options.toDate)));
      } else {
        if (options.fromDate) q = q.gte('txn_date', options.fromDate);
        if (options.toDate) q = q.lte('txn_date', options.toDate);
      }
      if (!options.includeDuplicates) q = q.eq('status', 'verified');
      if (options.deletedOnly) q = q.eq('is_deleted', true);
      return q;
    }

    var includeClaimDate = true;
    var q = buildQuery(includeClaimDate);
    var rows = [], offset = 0;
    while (true) {
      var res = await q.range(offset, offset + 499);
      if (includeClaimDate && res.error &&
          (res.error.code === '42703' || res.error.code === 'PGRST204') &&
          /\bclaimed_at\b/i.test(res.error.message || '')) {
        includeClaimDate = false;
        q = buildQuery(includeClaimDate);
        res = await q.range(offset, offset + 499);
      }
      if (res.error) throw res.error;
      if (!res.data || !res.data.length) break;
      rows = rows.concat(res.data);
      offset += res.data.length;
    }
    if (!options.includeDeleted && !options.deletedOnly) {
      rows = rows.filter(function (row) { return !isManuallyArchived(row); });
    }
    return rows.map(mapTransaction);
  }

  async function updateTransactionClaimant(id, claimantName) {
    var result = await requireClient().rpc('app_edit_transaction_claimant', {
      p_transaction_id: id,
      p_claimant_name: String(claimantName || '').trim()
    });
    if (result.error) throw result.error;
    return true;
  }

  async function updateTransaction(id, details) {
    if (Object.prototype.hasOwnProperty.call(details, 'sender')) {
      var revised = await requireClient().rpc('app_edit_transaction_parties', {p_transaction_id:id,p_details:details});
      if (revised.error) throw revised.error;return revised.data;
    }
    var result = await requireClient().rpc('app_edit_transaction', {
      p_transaction_id: id,
      p_ref_no: String(details.ref || '').trim(),
      p_recipient_name: String(details.recipient || '').trim(),
      p_claimant_name: String(details.claimant || '').trim(),
      p_recipient_number: String(details.number || '').trim(),
      p_amount: Number(details.amount),
      p_txn_date: details.date || null,
      p_txn_time: details.time || null,
      p_status: details.status,
      p_source: details.source,
      p_notes: String(details.notes || '').trim()
    });
    if (result.error) {
      if (result.error.code === 'PGRST202' || result.error.code === '42883') {
        throw new Error('Transaction editing needs the database update: apply database/edit_transaction_details.sql in Supabase.');
      }
      throw result.error;
    }
    return result.data;
  }

  async function softDeleteTransaction(id, reason) {
    var timeout = AbortSignal.timeout(15000);
    var result = await requireClient().rpc('app_soft_delete_transaction', {
      p_transaction_id: id,
      p_reason: String(reason || '').trim()
    }).abortSignal(timeout);
    if (result.error) {
      if (timeout.aborted) throw new Error('Saving timed out. Refresh the transaction list and check Archived Transactions before trying again.');
      if (result.error.code === 'PGRST202' || result.error.code === '42883') {
        throw new Error('Archiving is unavailable. Ask an administrator to apply the transaction management database update.');
      }
      throw result.error;
    }
    return true;
  }

  async function getAdminReport(options) {
    options = options || {};
    if (!isAdmin()) throw new Error('Admin access required.');
    // RLS returns no rows for inactive sessions, which is not an empty report.
    var session = getSession();
    if (!session.session_token) throw new Error('Your session is no longer valid. Please sign in again.');
    var sessionCheck = await requireClient().rpc('app_current_user_id');
    if (sessionCheck.error) throw sessionCheck.error;
    if (sessionCheck.data == null || String(sessionCheck.data) !== String(session.id)) {
      throw new Error('Your session is no longer valid. Please sign in again. Signing in on another device may have ended this session.');
    }

    var type = options.type || 'all';

    var list = await listTransactions({
      all: true,
      userId: options.userId || null,
      fromDate: options.fromDate || null,
      toDate: options.toDate || null,
      useRecordedDate: options.useRecordedDate === true
    });

    var users = [];
    try { users = await listUsers(); } catch (e) { users = []; }
    var userMap = {};
    var staffLabels = numberedStaffLabels(users);
    users.forEach(function (u) {
      userMap[u.id] = u.full_name || ((u.first_name || '') + ' ' + (u.last_name || '')).trim() || u.username;
    });

    list = list.map(function (tx) {
      return Object.assign({}, tx, {
        recordedByLabel: staffLabels[tx.createdBy] || userMap[tx.createdBy],
        staffName: userMap[tx.createdBy] || ('User #' + (tx.createdBy || '—'))
      });
    });

    var verified = list.filter(function (tx) { return tx.status === 'verified'; });
    var cashOut = verified.reduce(function (sum, tx) { return sum + (Number(tx.amount) || 0); }, 0);

    var usage = [];
    if (type === 'usage' || type === 'all') {
      var bucket = {};
      list.forEach(function (tx) {
        var key = tx.createdBy || 'unknown';
        if (!bucket[key]) {
          bucket[key] = {
            userId: tx.createdBy,
            staffName: tx.staffName,
            recordedByLabel: tx.recordedByLabel,
            total: 0,
            verified: 0,
            cashOut: 0
          };
        }
        bucket[key].total += 1;
        bucket[key].verified += 1;
        bucket[key].cashOut += Number(tx.amount) || 0;
      });
      usage = Object.keys(bucket).map(function (k) { return bucket[k]; })
        .sort(function (a, b) { return b.total - a.total || b.cashOut - a.cashOut; });
    }

    return {
      type: type,
      fromDate: options.fromDate || null,
      toDate: options.toDate || null,
      total: list.length,
      verified: verified.length,
      cashOut: cashOut,
      cashOutLabel: formatAmount(cashOut),
      transactions: list,
      usage: usage
    };
  }

  async function getTransactionStats(options) {
    var list = await listTransactions(options);
    var verified = list.filter(function (tx) { return tx.status === 'verified'; });
    var cashOut = verified.reduce(function (sum, tx) { return sum + (Number(tx.amount) || 0); }, 0);
    return {
      total: list.length,
      verified: verified.length,
      cashOut: cashOut,
      cashOutLabel: formatAmount(cashOut),
      list: list
    };
  }

  async function findTransactionByRef(ref) {
    var sb = requireClient();
    var key = normalizeRef(ref);
    var rpc = await sb.rpc('app_find_transaction_by_ref', { p_ref: key });
    if (!rpc.error) {
      var row = Array.isArray(rpc.data) ? rpc.data[0] : (rpc.data && rpc.data[0]) || rpc.data;
      if (row) {
        // These reads are independent; avoid an extra network round trip of waiting.
        var details = await Promise.all([
          sb.rpc('app_duplicate_claim_details', { p_ref: key }),
          sb.from('transactions')
            .select('recipient_name,claimant_name,claimed_at,created_at,txn_date,txn_time').eq('id', row.id).maybeSingle()
        ]);
        var claim = details[0], detail = details[1];
        if (!claim.error) {
          var claimRow = Array.isArray(claim.data) ? claim.data[0] : claim.data;
          if (claimRow) row = Object.assign({}, row, claimRow);
        }
        if (detail.error && (detail.error.code === '42703' || detail.error.code === 'PGRST204')) {
          detail = await sb.from('transactions')
            .select('recipient_name,claimant_name,created_at,txn_date,txn_time').eq('id', row.id).maybeSingle();
        }
        if (!detail.error && detail.data) {
          row = Object.assign({}, row, detail.data, {
            claimed_by_name: detail.data.claimant_name || row.claimed_by_name || null,
            claimed_at: detail.data.claimed_at || row.claimed_at || detail.data.created_at || null
          });
        }
      }
      return row || null;
    }
    // Authentication failures must not be turned into an empty table lookup.
    if (rpc.error.code === '42501' || /not authenticated|session.*(?:expired|invalid)/i.test(rpc.error.message || '')) {
      throw new Error('Your session is no longer valid. Please sign out and sign in again.');
    }
    // Fallback before RLS migration
    var res = await sb.from('transactions').select('id,ref_no,status,created_by_user_id,recipient_name,claimant_name,claimed_at,created_at,txn_date,txn_time').eq('ref_no', key).order('id', { ascending: true }).limit(1);
    if (res.error && (res.error.code === '42703' || res.error.code === 'PGRST204')) {
      res = await sb.from('transactions').select('id,ref_no,status,created_by_user_id,recipient_name,claimant_name,created_at,txn_date,txn_time').eq('ref_no', key).order('id', { ascending: true }).limit(1);
    }
    if (res.error && (res.error.code === '42703' || res.error.code === 'PGRST204')) {
      // Older databases may have neither of the optional claim columns yet.
      res = await sb.from('transactions').select('id,ref_no,status,created_by_user_id,recipient_name,created_at,txn_date,txn_time').eq('ref_no', key).order('id', { ascending: true }).limit(1);
    }
    if (res.error) throw res.error;
    var fallback = (res.data && res.data[0]) || null;
    if (fallback) {
      fallback.claimed_by_name = fallback.claimant_name || null;
      fallback.claimed_at = fallback.claimed_at || fallback.created_at || null;
    }
    return fallback;
  }

  async function addTransaction(payload) {
    var sb = requireClient();
    var user = await requireActiveSession();
    var ref = normalizeRef(payload.ref);
    var number = normalizeNumber(payload.number);
    var rawAmount = String(payload.amount || '').trim();
    if (!/^(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)(?:\.[0-9]{1,2})?$/.test(rawAmount) || Number(rawAmount.replace(/,/g,'')) <= 0) throw new Error('Enter a positive amount with at most two decimal places.');
    var amount = Number(rawAmount.replace(/,/g,''));
    var existing = await findTransactionByRef(ref);
    if (existing) return { isDuplicate: true };

    var ownerId = user && user.id ? user.id : null;
    // Staff always own their own rows; only admin may attribute on behalf of another user
    if (isAdmin(user) && payload.created_by_user_id) {
      ownerId = payload.created_by_user_id;
    }
    var actorName = payload.actor_name || (user && user.full_name) || null;
    var actorRole = payload.actor_role || (user && user.role) || null;

    var txnDate = payload.txn_date || null;
    var txnTime = payload.txn_time || null;

    if (!txnDate && payload.date) {
      var rawDate = String(payload.date).trim();
      var parsedDate = new Date(rawDate);
      if (/^(\d{4})-(\d{2})-(\d{2})$/.test(rawDate)) txnDate = rawDate;
      else if (!isNaN(parsedDate.getTime())) txnDate = manilaDateKey(parsedDate);
    }
    if (!txnDate) throw new Error('Transaction date is required.');
    if (txnDate > manilaDateKey()) throw new Error('Future transaction dates are not allowed.');

    if (!txnTime && payload.time) {
      var t = String(payload.time).trim();
      var m = t.match(/(\d{1,2}):(\d{2})\s*(AM|PM)?/i);
      if (m) {
        var h = Number(m[1]);
        var min = m[2];
        var ap = (m[3] || '').toUpperCase();
        if (ap === 'PM' && h < 12) h += 12;
        if (ap === 'AM' && h === 12) h = 0;
        txnTime = String(h).padStart(2, '0') + ':' + min + ':00';
      }
    }
    if (!ownerId) throw new Error('You must be logged in to save a transaction.');

    var insert = {
      ref_no: ref,
      receipt_proof: payload.receipt_proof || null,
      sender_name: String(payload.sender || (payload.source === 'manual' ? payload.recipient : '') || '').trim() || null,
      sender_number: String(payload.sender_number || (payload.source === 'manual' ? number : '') || '').trim() || null,
      recipient_name: String(payload.recipient || '').trim().toUpperCase(),
      recipient_number: number,
      amount: amount,
      txn_date: txnDate,
      txn_time: txnTime,
      source: payload.source || 'scan',
      created_by_user_id: ownerId,
      claimant_name: String(payload.claimant_name || '').trim() || null
    };

    var res = await sb.rpc('app_create_transaction', {p_details:insert});
    if (res.error) {
      if (res.error.code === 'GC001') return { isDuplicate: true };
      if (res.error.code === '42501') {
        // A session can be ended on another device while the scan is being saved.
        await requireActiveSession();
        throw new Error('Your login is valid, but the database denied this transaction. Ask your administrator to check the transaction access rules.');
      }
      throw res.error;
    }

    return { transaction: mapTransaction(res.data), isDuplicate: res.data.status === 'duplicate' };
  }

  async function listSystemLogs(filters) {
    filters = filters || {};
    if (!isAdmin()) throw new Error('Administrator access required.');
    var q = requireClient().from('system_logs').select('*').order('created_at',{ascending:false}).order('id',{ascending:false});
    if (!filters.includeArchived) q = q.eq('is_archived',false);
    if (filters.action) q = q.eq('action_code',filters.action);
    if (filters.date) q = q.gte('created_at',manilaDayStartUtc(filters.date)).lt('created_at',manilaDayStartUtc(nextDateKey(filters.date)));
    var rows=[],offset=0;
    while(true) {var result=await q.range(offset,offset+499);if(result.error)throw result.error;if(!result.data || !result.data.length)break;rows=rows.concat(result.data);offset+=result.data.length;}
    return rows;
  }

  async function getTopUsers(limit) {
    var sb = requireClient();
    var viewRes = await sb.from('v_top_users_by_transactions')
      .select('user_id,full_name,role,transaction_count,total_cash_out')
      .gt('transaction_count', 0)
      .order('transaction_count', { ascending: false })
      .order('total_cash_out', { ascending: false })
      .limit(limit || 5);
    if (!viewRes.error) {
      return (viewRes.data || []).map(function (u) {
        return {
          id: u.user_id,
          name: u.full_name || 'Unknown',
          role: (u.role === 'admin' || u.role === 'super_admin') ? 'Admin' : 'Staff',
          count: Number(u.transaction_count) || 0,
          amount: Number(u.total_cash_out) || 0
        };
      });
    }

    var usersRes = await sb.from('users').select('id,full_name,role,first_name,last_name').in('role', ['staff', 'admin', 'super_admin']);
    if (usersRes.error) throw usersRes.error;
    var topTransactions = await listTransactions({all: true});

    var map = {};
    (usersRes.data || []).forEach(function (u) {
      map[u.id] = {
        id: u.id,
        name: u.full_name || ((u.first_name || '') + ' ' + (u.last_name || '')).trim(),
        role: (u.role === 'admin' || u.role === 'super_admin') ? 'Admin' : 'Staff',
        count: 0,
        amount: 0
      };
    });
    topTransactions.forEach(function (t) {
      if (!t.createdBy || !map[t.createdBy]) return;
      map[t.createdBy].count += 1;
      if (t.status === 'verified') map[t.createdBy].amount += Number(t.amount) || 0;
    });

    return Object.keys(map).map(function (k) { return map[k]; })
      .filter(function (u) { return u.count > 0; })
      .sort(function (a, b) { return b.count - a.count || b.amount - a.amount; })
      .slice(0, limit || 5);
  }

  async function getCashOutCommissionRate() {
    var result = await requireClient().rpc('app_get_cash_out_commission_rate');
    if (result.error) throw result.error;
    var rate = result.data && result.data[0];
    if (!rate) throw new Error('Commission settings are unavailable for this session.');
    return rate;
  }

  async function getDashboardSummary() {
    if (!isAdmin()) throw new Error('Admin access required.');
    var sb = requireClient();
    var today = manilaDateKey();
    var trendDates = Array.from({ length: 7 }, function (_, index) {
      var date = new Date(today + 'T00:00:00Z');
      date.setUTCDate(date.getUTCDate() - 6 + index);
      return date.toISOString().slice(0, 10);
    });
    // The summary views aggregate all rows inside Postgres. This avoids a
    // misleading zero dashboard when table RLS hides rows from the browser.
    var results = await Promise.all([
      sb.rpc('app_current_user_id'),
      sb.rpc('app_current_user_role'),
      sb.from('v_admin_account_stats').select('*').maybeSingle(),
      sb.from('v_transaction_stats').select('*').maybeSingle(),
      sb.from('v_daily_transaction_trends').select('txn_date,total_count').gte('txn_date', trendDates[0]).lte('txn_date', today)
    ]);
    if (results[0].error) throw results[0].error;
    if (results[1].error) throw results[1].error;
    var session = getSession();
    if (!session || String(results[0].data) !== String(session.id) ||
        (results[1].data !== 'admin' && results[1].data !== 'super_admin')) {
      throw new Error('Your admin session is no longer valid. Please sign in again.');
    }
    if (results[2].error) throw results[2].error;
    if (results[3].error) throw results[3].error;
    if (results[4].error) throw results[4].error;
    var accountStats = results[2].data || {};
    var transactionStats = results[3].data || {};
    var trendRows = results[4].data || [];
    var trendMap = {};
    trendRows.forEach(function (row) { trendMap[row.txn_date] = Number(row.total_count) || 0; });
    var trend = trendDates.map(function (key) {
      return { txnDate: key, count: trendMap[key] || 0 };
    });
    return {
      totalAdmins: Number(accountStats.total_admins) || 0,
      totalStaff: Number(accountStats.total_staff) || 0,
      totalTransactions: Number(transactionStats.total_transactions) || 0,
      verifiedTransactions: Number(transactionStats.verified_count) || 0,
      transactions: trend,
      cashOutLabel: formatAmount(transactionStats.total_cash_out)
    };
  }

  function parseGCashText(rawText) {
    if (global.GcordTransactions && global.GcordTransactions.parseGCashText) {
      return global.GcordTransactions.parseGCashText(rawText);
    }
    return { recipient: '', number: '', amount: '', ref: '', date: '', time: '' };
  }

  global.GcordAPI = {
    client: requireClient,
    getSession: getSession,
    getCurrentUser: getCurrentUser,
    setSession: setSession,
    clearSession: clearSession,
    isAdmin: isAdmin,
    requireAuth: requireAuth,
    login: login,
    logout: logout,
    listUsers: listUsers,
    numberedStaffLabels: numberedStaffLabels,
    getUserStats: getUserStats,
    createUser: createUser,
    updateUser: updateUser,
    getOwnProfile: getOwnProfile,
    changePassword: changePassword,
    getAccountSettings: getAccountSettings,
    deleteUser: deleteUser,
    setUserActiveStatus: setUserActiveStatus,
    setUserVerification: setUserVerification,
    registerSignup: registerSignup,
    listTransactions: listTransactions,
    isManuallyArchived: isManuallyArchived,
    updateTransactionClaimant: updateTransactionClaimant,
    updateTransaction: updateTransaction,
    softDeleteTransaction: softDeleteTransaction,
    getTransactionStats: getTransactionStats,
    findTransactionByRef: findTransactionByRef,
    addTransaction: addTransaction,
    listSystemLogs: listSystemLogs,
    getTopUsers: getTopUsers,
    getDashboardSummary: getDashboardSummary,
    getCashOutCommissionRate: getCashOutCommissionRate,
    getAdminReport: getAdminReport,
    formatAmount: formatAmount,
    formatDate: formatDate,
    formatTime: formatTime,
    parseDatabaseTimestamp: parseDatabaseTimestamp,
    manilaDateKey: manilaDateKey,
    formatRefDisplay: formatRefDisplay,
    normalizeRef: normalizeRef,
    normalizeNumber: normalizeNumber,
    parseGCashText: parseGCashText
  };
})(window);

/* Supabase email/Google identity proof bridged to the existing application accounts. */
(function () {
  var identity;
  function client() {
    if (!identity) identity = supabase.createClient(GCORD_SUPABASE.url, GCORD_SUPABASE.anonKey, {
      auth: {storageKey:'gcord-verified-identity',flowType:'pkce',persistSession:true,detectSessionInUrl:false}
    });
    return identity;
  }
  function strong(password) {
    return Array.from(password).length>=8 && new TextEncoder().encode(password).length<=72 && /[A-Z]/.test(password) && /[a-z]/.test(password) && /\d/.test(password) && /[^A-Za-z0-9\s]/.test(password);
  }
  function checkPassword(password) { if(!strong(password))throw new Error('Use at least 8 characters, uppercase, lowercase, a number and a special character (maximum 72 bytes).'); }
  function modal(title, html) {
    var d=document.createElement('dialog');d.className='identity-dialog';d.setAttribute('aria-label',title);
    var heading=document.createElement('h2');heading.textContent=title;d.appendChild(heading);
    var form=document.createElement('form');form.innerHTML=html+'<p class="identity-status" role="status" aria-live="polite"></p><div class="identity-actions"><button type="button" data-cancel>Cancel</button><button type="submit" class="identity-primary">Continue</button></div>';d.appendChild(form);document.body.appendChild(d);
    form.querySelector('[data-cancel]').onclick=function(){d.close();};d.showModal();return {dialog:d,form:form,status:form.querySelector('.identity-status'),submit:form.querySelector('[type="submit"]')};
  }
  async function verifyEmail(email, shouldCreateUser) {
    await client().auth.signOut({scope:'local'});
    var allowCreate=shouldCreateUser !== false;
    var sent=await client().auth.signInWithOtp({email:email,options:{shouldCreateUser:allowCreate}});
    if(sent.error && allowCreate && /signups? not allowed for otp/i.test(sent.error.message || '')) {
      throw new Error('Email OTP signup is disabled in Supabase. Enable Authentication > Providers > Email > Allow new users to sign up, then try again.');
    }
    if(sent.error)throw sent.error;
    return new Promise(function(resolve,reject){
      var ui=modal('Verify your email','<p>Enter the code sent to <strong data-email></strong>. Check your spam folder too.</p><label>Email code<input name="code" inputmode="numeric" autocomplete="one-time-code" pattern="[0-9]{6,10}" minlength="6" maxlength="10" required></label><button type="button" data-resend>Resend code</button>');
      ui.form.querySelector('[data-email]').textContent=email;ui.submit.textContent='Verify code';ui.form.elements.code.focus();
      var done=false,busy=false,lastSent=Date.now(),resend=ui.form.querySelector('[data-resend]');
      function lock(value){busy=value;ui.submit.disabled=value;resend.disabled=value;ui.form.querySelector('[data-cancel]').disabled=value;}
      ui.dialog.addEventListener('cancel',function(e){if(busy)e.preventDefault();});
      ui.dialog.addEventListener('close',function(){ui.dialog.remove();if(!done)reject(new DOMException('Verification cancelled.','AbortError'));});
      resend.onclick=async function(){
        if(Date.now()-lastSent<60000){ui.status.textContent='Please wait one minute before requesting another code.';return;}
        lock(true);try{var r=await client().auth.signInWithOtp({email:email,options:{shouldCreateUser:allowCreate}});if(r.error)throw r.error;lastSent=Date.now();ui.status.textContent='A new code has been sent.';}catch(e){ui.status.textContent=e.message;}finally{lock(false);}
      };
      ui.form.onsubmit=async function(e){e.preventDefault();if(busy)return;lock(true);ui.status.textContent='Checking code…';
        try{var r=await client().auth.verifyOtp({email:email,token:ui.form.elements.code.value.trim(),type:'email'});if(r.error)throw r.error;if(!r.data.session)throw new Error('Email verification did not complete. Request a new code.');done=true;ui.dialog.close();resolve();}
        catch(error){ui.status.textContent=error.message||'Invalid or expired code.';}finally{lock(false);}
      };
    });
  }
  async function rpc(name,args){var result=await client().rpc(name,args);if(result.error)throw result.error;return result.data;}
  function signupText(value) {
    var text = String(value || '').trim();
    return /^n\/a$/i.test(text) ? '' : text;
  }
  async function signup(payload){
    checkPassword(payload.password);
    if(payload.confirm_password !== payload.password) throw new Error('Passwords do not match.');
    if (!/^[0-9]{11}$/.test(String(payload.phone || ''))) throw new Error('Mobile number must contain exactly 11 digits.');
    var names = [payload.first_name, payload.middle_name, payload.last_name, payload.extension_name].map(signupText);
    if (!names[0] || !names[2]) throw new Error('First name and last name are required.');
    if (names.some(function(name){return Array.from(name).length > 80;}) || Array.from(names.filter(Boolean).join(' ')).length > 160) throw new Error('Each name must be at most 80 characters and the combined name at most 160 characters.');
    if (!/^\d{4}-\d{2}-\d{2}$/.test(payload.birthday || '') || isNaN(Date.parse(payload.birthday)) || payload.birthday > new Date().toISOString().slice(0, 10)) throw new Error('Enter a valid date of birth that is not in the future.');
    var today = new Date(new Intl.DateTimeFormat('en-CA', {timeZone:'Asia/Manila',year:'numeric',month:'2-digit',day:'2-digit'}).format(new Date()) + 'T00:00:00Z');
    var birth = new Date(payload.birthday + 'T00:00:00Z');
    var age = today.getUTCFullYear() - birth.getUTCFullYear() - (today.getUTCMonth() < birth.getUTCMonth() || (today.getUTCMonth() === birth.getUTCMonth() && today.getUTCDate() < birth.getUTCDate()) ? 1 : 0);
    if (age < 18) throw new Error('You must be at least 18 years old to register.');
    if (['Female','Male'].indexOf(payload.sex) < 0) throw new Error('Select a valid sex.');
    if (['Single','Married','Widowed','Separated','Divorced'].indexOf(payload.civil_status) < 0) throw new Error('Select a valid civil status.');
    var address = Object.assign({}, payload.address || {});
    address.street = signupText(address.street);
    if (!address.region || !address.region.code || !address.city || !address.city.code || !address.barangay || !address.barangay.code ||
        (!!address.province !== !!(address.province && address.province.code))) throw new Error('Select a complete region, province (when applicable), city/municipality, and barangay.');
    if (Array.from(String(address.street || '')).length > 160) throw new Error('Street, sitio, or purok must be at most 160 characters.');
    try {
      var currentIdentity = await client().auth.getSession();
      var googleIdentity = currentIdentity.data && currentIdentity.data.session && currentIdentity.data.session.user;
      var googleVerified = googleIdentity && googleIdentity.email_confirmed_at && googleIdentity.email.toLowerCase() === payload.email.trim().toLowerCase() && googleIdentity.app_metadata && googleIdentity.app_metadata.provider === 'google';
      if (!googleVerified) await verifyEmail(payload.email.trim(), true);
      return await rpc('app_complete_verified_signup',{p_details:{first_name:names[0],last_name:names[2],middle_name:names[1]||null,extension_name:names[3]||null,birthday:payload.birthday,sex:payload.sex,civil_status:payload.civil_status,address:address,phone:payload.phone||null,password_confirmation:payload.confirm_password},p_password:payload.password});
    } finally {await client().auth.signOut({scope:'local'});}
  }
  function reset(){
    var ui=modal('Reset your password','<p>Verify your account email before setting a new password.</p><label>Email address<input name="email" type="email" autocomplete="email" required></label><label>New password<input name="password" type="password" autocomplete="new-password" minlength="8" required></label><label>Confirm password<input name="confirm" type="password" autocomplete="new-password" required></label><p>Use 8+ characters with uppercase, lowercase, a number and a special character.</p>');
    ui.submit.textContent='Send verification code';
    ui.dialog.addEventListener('close',function(){ui.dialog.remove();});
    ui.form.onsubmit=async function(e){e.preventDefault();if(ui.submit.disabled)return;
      var password=ui.form.elements.password.value,email=ui.form.elements.email.value.trim();
      try{checkPassword(password);if(password!==ui.form.elements.confirm.value)throw new Error('Passwords do not match.');}catch(error){ui.status.textContent=error.message;return;}
      ui.submit.disabled=true;ui.form.querySelector('[data-cancel]').disabled=true;
      try{await verifyEmail(email, false);await rpc('app_reset_verified_password',{p_password:password});GcordAPI.clearSession();ui.form.reset();ui.status.textContent='Password updated. Close this window and sign in with your new password.';ui.submit.hidden=true;}
      catch(error){ui.status.textContent=error.name==='AbortError'?'Verification cancelled. Your password was not changed.':error.message;}
      finally{await client().auth.signOut({scope:'local'});ui.submit.disabled=false;ui.form.querySelector('[data-cancel]').disabled=false;password='';}
    };
    ui.dialog.addEventListener('cancel',function(e){if(ui.submit.disabled)e.preventDefault();});
  }
  function message(text){var el=document.getElementById('loginError');el.textContent=text;el.style.display='block';}
  async function google(){
    var button=document.querySelector('.btn-google');button.disabled=true;
    try{var redirect=new URL('login.html',location.href);redirect.search='?google=1';var result=await client().auth.signInWithOAuth({provider:'google',options:{redirectTo:redirect.href,queryParams:{prompt:'select_account'}}});if(result.error)throw result.error;}
    catch(error){message(error.message);button.disabled=false;}
  }
  async function callback(){
    var params=new URLSearchParams(location.search);var hash=new URLSearchParams((location.hash || '').slice(1));if(params.get('google')!=='1' && !params.has('code') && !params.has('error') && !hash.has('error'))return;
    message('Completing Google sign-in…');
    try{
      if(params.has('error') || hash.has('error')) throw new Error(params.get('error_description') || hash.get('error_description') || 'Google sign-in was cancelled or failed.');
      var result=params.has('code') ? await client().auth.exchangeCodeForSession(params.get('code')) : await client().auth.getSession();if(result.error)throw result.error;
      if(!result.data.session)throw new Error('Google sign-in did not finish. Please try again.');
      var user=await rpc('app_login_verified_identity',{});
      if(user.needs_registration){
        history.replaceState(null,'',location.pathname);
        var signup=document.getElementById('signupView');var email=document.getElementById('suEmail');
        if(email){email.value=user.email;email.readOnly=true;}
        if(signup)signup.addEventListener('close',function(){if(email)email.readOnly=false;client().auth.signOut({scope:'local'});},{once:true});
        if(signup){signup.showModal();message('Complete registration before your Google account can be approved.');return;}
        throw new Error('Complete registration using your Google email first.');
      }
      if(user.verification_status!=='verified')throw new Error('Account is not verified yet. Wait for Admin approval.');
      GcordAPI.setSession(user);
      await client().auth.signOut({scope:'local'});location.replace(GcordAPI.isAdmin(user)?'admin-dashboard.html':'dashboard.html');
    }catch(error){message(error.message);await client().auth.signOut({scope:'local'});history.replaceState(null,'',location.pathname);}
  }
  window.GcordIdentity={signup:signup,checkPassword:checkPassword};
  document.querySelector('.forgot').addEventListener('click',reset);
  document.querySelector('.btn-google').addEventListener('click',google);
  callback();
})();

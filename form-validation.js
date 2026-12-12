(function () {
  'use strict';
  function today() {
    var parts = new Intl.DateTimeFormat('en-CA', {timeZone:'Asia/Manila',year:'numeric',month:'2-digit',day:'2-digit'}).formatToParts(new Date());
    function part(type) { return parts.find(function(p) { return p.type === type; }).value; }
    return part('year') + '-' + part('month') + '-' + part('day');
  }
  function errorFor(input) {
    if (input.disabled || input.type === 'hidden' || input.type === 'submit' || input.type === 'button') return '';
    if (input.required && !String(input.value || '').trim()) return input.name === 'ref' ? 'A valid reference number is required.' : 'This field is required.';
    if (input.id === 'suBirthday' && input.value && input.max && input.value > input.max) return 'You must be at least 18 years old to register.';
    if (input.type === 'date' && input.value && /(?:manualDate|editDate)/.test(input.id) && input.value > today()) return 'Future transaction dates are not allowed.';
    if (input.type === 'password' && input.value && input.autocomplete !== 'current-password' && input.minLength >= 8 && input.value.length < input.minLength) return 'Use at least ' + input.minLength + ' characters.';
    if (/confirm/i.test(input.name || input.id || '') && input.value && input.form) {var primary=input.form.querySelector('#newPassword,#suPassword,input[name=password]');if(primary&&input.value!==primary.value)return 'Passwords do not match.';}
    return input.validity && !input.validity.valid ? input.validationMessage : '';
  }
  function show(input, text) {
    var fieldId = input.id || (input.id = 'validatedField' + (++show.sequence));
    var id = fieldId + 'InlineError';
    var error = document.getElementById(id) || document.getElementById(fieldId + 'CharacterError');
    if (!error) {
      error = document.createElement('small'); error.id = id; error.className = 'entry-validation-message';
      error.style.cssText = 'display:block;color:#b42318;margin-top:4px';
      error.setAttribute('aria-live','polite'); var trigger = document.getElementById(fieldId + 'Trigger');
      (trigger ? trigger.closest('.location-picker') : input).insertAdjacentElement('afterend',error);
      input.setAttribute('aria-describedby', [input.getAttribute('aria-describedby'),id].filter(Boolean).join(' '));
    }
    error.textContent = text; error.hidden = !text; input.setAttribute('aria-invalid',String(!!text));
  }
  show.sequence = 0;
  document.addEventListener('submit', function(event) {
    var form = event.target;
    if (!form.elements || form.method === 'dialog') return;
    var invalid = [];
    Array.from(form.elements).forEach(function(input) { var message = errorFor(input); if (input.matches('input,select,textarea')) show(input,message); if(message) invalid.push(input); });
    if(invalid.length) { event.preventDefault(); event.stopImmediatePropagation(); (document.getElementById(invalid[0].id + 'Trigger') || invalid[0]).focus(); }
  },true);
  document.addEventListener('invalid',function(event) {show(event.target,errorFor(event.target));},true);
  document.addEventListener('input',function(event) { if(event.target.matches('input,select,textarea') && event.target.getAttribute('aria-invalid') === 'true') show(event.target,errorFor(event.target)); });
  document.addEventListener('change',function(event) { if(event.target.matches('input,select,textarea')) show(event.target,errorFor(event.target)); });
  function init() {
    document.querySelectorAll('#passwordForm input[type=password]').forEach(function(input) {
      if (input.parentElement.querySelector('[data-password-toggle]')) return;
      var wrap=document.createElement('div');wrap.className='secure-password-control';input.before(wrap);wrap.appendChild(input);
      var button=document.createElement('button');button.type='button';button.className='secure-password-toggle';button.setAttribute('aria-label','Show password');button.setAttribute('aria-pressed','false');
      button.innerHTML='<svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><path d="M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7S2 12 2 12Z"/><circle cx="12" cy="12" r="3"/></svg>';
      button.onclick=function(){var visible=input.type==='password';input.type=visible?'text':'password';button.setAttribute('aria-label',visible?'Hide password':'Show password');button.setAttribute('aria-pressed',String(visible));};wrap.appendChild(button);
    });
    document.querySelectorAll('form').forEach(function(form){if(form.querySelector('select[required][hidden]'))form.noValidate=true;});
    var birthday=document.getElementById('suBirthday');if(birthday){var cutoff=new Date(today()+'T00:00:00Z');cutoff.setUTCFullYear(cutoff.getUTCFullYear()-18);birthday.max=cutoff.toISOString().slice(0,10);}
    [['fromDate','toDate'],['reportFrom','reportTo']].forEach(function(ids){var start=document.getElementById(ids[0]),end=document.getElementById(ids[1]);if(!start||!end)return;function range(){end.min=start.value||'';var message=start.value&&end.value&&end.value<start.value?'Report end date cannot be earlier than the start date.':'';end.setCustomValidity(message);show(end,message);}start.addEventListener('change',range);end.addEventListener('change',range);range();});
    document.querySelectorAll('#manualDate,#editDate,#transactionDateFilter').forEach(function(input) { input.max=today(); });}
  if(document.readyState==='loading') document.addEventListener('DOMContentLoaded',init); else init();
})();

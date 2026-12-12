(function () {
  'use strict';
  var nameCharacters = /[^\p{L}\p{M} *]/gu;
  var validName = /^[\p{L}\p{M} *]+$/u;

  function bind(input, isName) {
    var isAmount = input.name === 'amount';
    var nameLabel = input.id === 'manualName' ? 'Sender name' : 'Recipient name';
    var digitLength = input.name === 'number' ? 11 : input.name === 'ref' ? 13 : 0;
    var lengthHint = (input.name === 'ref' ? 'Reference number' : 'Phone number') + ' must contain exactly ' + digitLength + ' digits.';
    var amountHint = 'Only digits and one decimal point are allowed. Dashes are not allowed.';
    var container = input.closest('.field') || input.parentElement;
    var error = document.createElement('small');
    error.id = input.id + 'CharacterError';
    error.className = 'entry-validation-message';
    error.style.color = '#b42318';
    error.setAttribute('aria-live', 'polite');
    error.hidden = true;
    container.appendChild(error);
    input.setAttribute('aria-describedby', [input.getAttribute('aria-describedby'), error.id].filter(Boolean).join(' '));
    if (!isName) input.setAttribute('inputmode', isAmount ? 'decimal' : 'numeric');
    if (digitLength) {
      input.setAttribute('maxlength', String(digitLength));
      input.setAttribute('pattern', '[0-9]{' + digitLength + '}');
    }

    function message(value) {
      if (isAmount) {
        if (!value.trim()) return 'Enter the amount.';
        if (!/^(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)$/.test(value)) return amountHint;
        return Number.isFinite(Number(value)) && Number(value) > 0 ? '' : 'Amount must be greater than zero.';
      }
      if (!value.trim()) return 'Enter ' + (isName ? nameLabel.toLowerCase() + '.' : input.name === 'ref' ? 'the reference number.' : 'the phone number.');
      if (isName && (!validName.test(value) || !/\p{L}/u.test(value))) return nameLabel + ' must contain letters, spaces and asterisks (*) only.';
      if (!isName && !/^[0-9]+$/.test(value)) return (input.name === 'ref' ? 'Reference number' : 'Phone number') + ' must contain digits only (0–9).';
      if (digitLength && value.length !== digitLength) return lengthHint;
      return '';
    }
    function show(text) {
      error.textContent = text;
      error.hidden = !text;
      input.setAttribute('aria-invalid', String(!!text));
    }
    function filter(value) {
      if (isAmount) {
        var decimalSeen = false;
        return value.replace(/[^0-9.]/g, '').replace(/\./g, function () {
          if (decimalSeen) return '';
          decimalSeen = true;
          return '.';
        });
      }
      var cleaned = value.replace(isName ? nameCharacters : /[^0-9]/g, '');
      return digitLength ? cleaned.slice(0, digitLength) : cleaned;
    }
    input.addEventListener('beforeinput', function (event) {
      if (event.isComposing || !event.data || event.inputType.indexOf('insert') !== 0) return;
      var proposed = isAmount || digitLength
        ? input.value.slice(0, input.selectionStart) + event.data + input.value.slice(input.selectionEnd)
        : event.data;
      if (filter(proposed) !== proposed) {
        event.preventDefault();
        if (digitLength && /^[0-9]+$/.test(proposed) && proposed.length > digitLength) {
          show(lengthHint);
          return;
        }
        show(isAmount ? amountHint : isName ? 'Only letters, spaces and asterisks (*) are allowed in the ' + nameLabel.toLowerCase() + '.' : 'Only digits (0–9) are allowed.');
      }
    });
    function clean() {
      var original = input.value;
      var start = input.selectionStart;
      var end = input.selectionEnd;
      input.value = filter(original);
      if (original !== input.value && start !== null && end !== null) input.setSelectionRange(filter(original.slice(0, start)).length, filter(original.slice(0, end)).length);
      show(digitLength && original.replace(/[^0-9]/g, '').length > digitLength
        ? 'Extra digits removed. ' + lengthHint
        : original !== input.value ? (isAmount ? 'Invalid characters removed. ' + amountHint : isName ? 'Invalid characters removed. Only letters, spaces and asterisks (*) are allowed.' : 'Invalid characters removed. Only digits (0–9) are allowed.') : message(input.value));
    }
    input.addEventListener('input', function (event) { if (!event.isComposing) clean(); });
    input.addEventListener('compositionend', clean);
    input.addEventListener('blur', function () { show(message(input.value)); });
    input.form.addEventListener('reset', function () { show(''); });
    input.form.addEventListener('submit', function (event) {
      if (input.disabled) return;
      var text = message(input.value);
      show(text);
      input.setAttribute('aria-invalid', String(!!text));
      if (text) {
        event.preventDefault();
        event.stopImmediatePropagation();
        input.focus();
      }
    }, true);
  }
  function init() {
    ['manualName', 'manualNumber', 'manualRef', 'manualAmount', 'editRecipient', 'editNumber', 'editRef'].forEach(function (id) {
      var input = document.getElementById(id);
      if (input) bind(input, input.name === 'recipient');
    });
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
  else init();
})();

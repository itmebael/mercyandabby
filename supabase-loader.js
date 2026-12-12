/* Local fallback loader for the Supabase browser SDK. */
(function (global) {
  if (global.supabase && typeof global.supabase.createClient === 'function') return;
  if (!global.document || !global.document.write) return;

  global.document.write(
    '<script src="supabase.vendor.js"><\/script>'
  );
})(window);

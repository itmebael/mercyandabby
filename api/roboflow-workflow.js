const DATABASE_URL = process.env.SUPABASE_URL || 'https://zmbzjqwhxbjjhiqpmsvj.supabase.co';
function receiptDatabaseHeaders(request) {
  const key = process.env.SUPABASE_SECRET_KEY?.trim() || process.env.SUPABASE_SERVICE_ROLE_KEY?.trim();
  const token = request.headers && request.headers['x-gcord-session'];
  if (!key || key.startsWith('sb_publishable_')) {
    throw Object.assign(new Error('Receipt scanning needs a server-side Supabase secret key. Ask your administrator to configure it.'), {status:503});
  }
  if(typeof token!=='string' || !/^[a-zA-Z0-9-]{32,128}$/.test(token)) throw Object.assign(new Error('Please sign in again before scanning a receipt.'),{status:401});
  const headers = {'Content-Type':'application/json', apikey:key, 'x-gcord-session':token};
  if (!key.startsWith('sb_secret_')) headers.Authorization = 'Bearer ' + key;
  return headers;
}
async function verifySession(headers) {
  const response=await fetch(DATABASE_URL+'/rest/v1/rpc/app_current_user_id',{method:'POST',headers,body:'{}',signal:AbortSignal.timeout(15000)});
  const actor=await response.json().catch(()=>null);
  if (!response.ok) throw Object.assign(new Error('Receipt scanning could not connect to the database. Ask your administrator to check the scanner setup.'), {status:503});
  if(!Number.isSafeInteger(Number(actor)) || Number(actor)<=0)throw Object.assign(new Error('Your sign-in has expired. Please sign in again.'),{status:401});
}
async function issueProof(headers, receipt, mode) {
  const response = await fetch(DATABASE_URL + '/rest/v1/rpc/app_issue_receipt_proof', {
    method:'POST', headers,
    body:JSON.stringify({p_receipt:receipt,p_mode:mode}),signal:AbortSignal.timeout(15000)
  });
  const result=await response.json().catch(()=>null);
  if ([401,403,404].includes(response.status) || result?.code === '42883') {
    throw Object.assign(new Error('Receipt saving is unavailable. Ask your administrator to check the Supabase key and apply the receipt database update.'), {status:503});
  }
  if (!response.ok || typeof result!=='string') throw Object.assign(new Error('The receipt could not be validated for saving. Check the image and try again.'),{status:422});
  return result;
}
async function logReceiptFailure(headers, mode, reason) {
  try {
    const result = await fetch(DATABASE_URL + '/rest/v1/rpc/app_log_receipt_failure', {
      method: 'POST',
      headers,
      body: JSON.stringify({p_mode:mode,p_reason:reason}),
      signal: AbortSignal.timeout(3000)
    });
    if (!result.ok) console.warn('Receipt failure audit request returned HTTP %d.', result.status);
  } catch {
    console.warn('Receipt failure audit request could not reach the database.');
  }
}
function validateReceipt(output) {
  if (!output || !/gcash/i.test(String(output.raw_extraction||''))) throw Object.assign(new Error('Upload a recognizable GCash transaction receipt. Unrelated images and documents are not accepted.'),{status:422});
  const reference=String(output.reference_number||'').replace(/[\s-]/g,'');
  const amountText=String(output.amount ?? '').trim().replace(/^(?:PHP|\u20b1)\s*/i,'');
  const amount=/^(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d{1,2})?$/.test(amountText) ? amountText.replace(/,/g,'') : '';
  const date=new Date(output.date);
  if (!/^\d{13}$/.test(reference) || !String(output.name||'').trim() || !/^\d+(?:\.\d{1,2})?$/.test(amount) || !Number.isFinite(Number(amount)) || Number(amount)<=0 || !Number.isFinite(date.getTime())) throw Object.assign(new Error('The receipt is unreadable or missing its reference, name, amount or date. Upload a clearer complete receipt.'),{status:422});
  const dateKey = /^\d{4}-\d{2}-\d{2}$/.test(String(output.date)) ? output.date : date.toISOString().slice(0,10);
  const today=new Date(Date.now()+8*3600000).toISOString().slice(0,10);
  if (/^\d{4}-\d{2}-\d{2}$/.test(dateKey) && date.toISOString().slice(0,10)!==dateKey) throw Object.assign(new Error('The receipt date is invalid. Upload a clearer complete receipt.'),{status:422});
  if(dateKey>today) throw Object.assign(new Error('A receipt transaction date cannot be in the future.'),{status:422});
  return {...output,reference_number:reference,amount,date:dateKey};
}


const WORKFLOW_URL = process.env.ROBOFLOW_WORKFLOW_URL || 'https://serverless.roboflow.com/bael/workflows/custom-workflow-5';

// Workflow outputs can contain named blocks or JSON text from a model step.
// Read structured fields only; raw_extraction is OCR text, not a receipt object.
function receiptOutput(value, depth = 0) {
  if (depth > 8 || value == null) return null;
  if (typeof value === 'string') {
    const json = value.trim().replace(/^```(?:json)?\s*/i, '').replace(/\s*```$/, '');
    try { return receiptOutput(JSON.parse(json), depth + 1); }
    catch { return null; }
  }
  if (typeof value !== 'object') return null;
  const fields = ['name', 'number', 'amount', 'reference_number', 'date', 'time', 'parse_error'];
  const isReceipt = fields.some(key => Object.prototype.hasOwnProperty.call(value, key));
  if (isReceipt && typeof value.name === 'string' && value.name.trim() &&
      fields.slice(1).some(key => Object.prototype.hasOwnProperty.call(value, key))) return value;
  for (const key of Object.keys(value)) {
    if (key === 'raw_extraction' || fields.includes(key)) continue;
    const found = receiptOutput(value[key], depth + 1);
    if (found) return found;
  }
  return isReceipt ? value : null;
}

module.exports = async function handler(request, response) {
  if (request.method !== 'POST') {
    response.status(405).json({ error: 'Method not allowed' });
    return;
  }
  const inputBody = typeof request.body === 'string' ? (() => {try {return JSON.parse(request.body);} catch {return null;}})() : request.body;
  const inputImage = inputBody && (inputBody.imageUrl || inputBody.image);
  const match = typeof inputImage === 'string' && /^data:image\/(png|jpeg|webp);base64,([A-Za-z0-9+/]+={0,2})$/.exec(inputImage);
  if (!match || inputImage.length > 14 * 1024 * 1024) {
    response.status(400).json({error:'Upload a readable PNG, JPEG or WebP receipt image smaller than 10 MB.'}); return;
  }
  const bytes = Buffer.from(match[2], 'base64');
  const valid = match[1] === 'png' ? bytes.subarray(0,8).equals(Buffer.from([137,80,78,71,13,10,26,10]))
    : match[1] === 'jpeg' ? bytes[0] === 255 && bytes[1] === 216 && bytes[2] === 255
    : bytes.toString('ascii',0,4) === 'RIFF' && bytes.toString('ascii',8,12) === 'WEBP';
  if (!valid || bytes.length > 10 * 1024 * 1024) {response.status(400).json({error:'Unsupported or invalid receipt image.'}); return;}
  if (!request.headers || !request.headers['x-gcord-session']) {response.status(401).json({error:'Please sign in before scanning a receipt.'});return;}
  if (!process.env.ROBOFLOW_API_KEY) {
    response.status(200).json({
      fallback: true,
      warning: 'Roboflow API key is not configured on Vercel. Add ROBOFLOW_API_KEY under Project Settings > Environment Variables, then redeploy.'
    });
    return;
  }

  const mode = inputBody.mode === 'upload' ? 'upload' : 'camera';
  let failureReason;
  let databaseHeaders;
  try {
    databaseHeaders = receiptDatabaseHeaders(request);
    await verifySession(databaseHeaders);
    failureReason = 'extraction_unavailable';
    const body = typeof request.body === 'string' ? JSON.parse(request.body) : request.body;
    const image = body && (body.imageUrl || body.image);
    const isUrl = typeof image === 'string' && /^https?:\/\//i.test(image);
    const isBase64 = typeof image === 'string' && /^data:image\/[a-z0-9.+-]+;base64,/i.test(image);
    if (!isUrl && !isBase64) {
      response.status(400).json({ error: 'A public image URL or base64 data URL image is required' });
      return;
    }

    const comma = image.indexOf(',');
    const value = isUrl ? image : image.slice(comma + 1);
    const roboflowResponse = await fetch(WORKFLOW_URL, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json'
      },
      signal: AbortSignal.timeout(45000),
      body: JSON.stringify({
        api_key: process.env.ROBOFLOW_API_KEY,
        inputs: { image: { type: isUrl ? 'url' : 'base64', value: value } }
      })
    });
    const result = await roboflowResponse.json().catch(() => null);
    if (!roboflowResponse.ok) {
      await logReceiptFailure(databaseHeaders, mode, failureReason);
      // Return the upstream reason without exposing the API key or image payload.
      const reason = result && (result.message || result.error || result.detail);
      const detail = typeof reason === 'string'
        ? reason.split(process.env.ROBOFLOW_API_KEY).join('[redacted]').slice(0, 500) : '';
      const message = roboflowResponse.status === 401
        ? 'Receipt extraction failed (HTTP 401): Roboflow rejected the API key. Check ROBOFLOW_API_KEY in Vercel Project Settings > Environment Variables for the deployed environment, then redeploy.'
        : 'Receipt extraction failed (HTTP ' + roboflowResponse.status + ').' + (detail ? ' ' + detail : '') +
          (roboflowResponse.status === 400 ? ' Check the deployed Roboflow workflow URL and its image input configuration.' : '');
      response.status(roboflowResponse.status).json({
        error: message
      });
      return;
    }
    failureReason = 'unreadable_receipt';
    const output = validateReceipt(receiptOutput(result));
    failureReason = 'proof_failed';
    const proof = await issueProof(databaseHeaders,output,mode);
    failureReason = null;
    response.status(200).json({
      receipt_proof: proof,
      name: output.name ?? '',
      number: output.number ?? '',
      amount: output.amount ?? '',
      reference_number: output.reference_number ?? '',
      date: output.date ?? '',
      time: output.time ?? '',
      raw_extraction: output.raw_extraction ?? '',
      verification_status: 'requires_verification',
      parse_error: output.parse_error ?? true
    });
  } catch (error) {
    if (failureReason) await logReceiptFailure(databaseHeaders, mode, failureReason);
    response.status(error.status || 502).json({ error: error.status ? error.message : 'Could not reach the receipt scanning service. Please try again.' });
  }
};

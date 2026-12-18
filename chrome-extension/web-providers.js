export const WEB_SERVICES = {
  codex: {label: 'OpenAI / Codex', connectURL: 'https://chatgpt.com/settings/usage?tab=overview',
    origins: ['https://chatgpt.com/*'], permissions: ['cookies']},
  claude: {label: 'Claude', connectURL: 'https://claude.ai/settings/usage',
    origins: ['https://claude.ai/*'], permissions: ['cookies']},
  openaiCredits: {label: 'Crédits API OpenAI', connectURL: 'https://platform.openai.com/settings/organization/billing/overview',
    origins: ['https://platform.openai.com/*', 'https://api.openai.com/*'], permissions: ['scripting']},
  claudeCredits: {label: 'Crédits API Claude', connectURL: 'https://platform.claude.com/spending/billing',
    origins: ['https://platform.claude.com/*'], permissions: ['cookies']},
  gemini: {label: 'Gemini', connectURL: 'https://gemini.google.com/usage',
    origins: ['https://gemini.google.com/*'], permissions: ['cookies']},
  grok: {label: 'Grok', connectURL: 'https://grok.com',
    origins: ['https://grok.com/*'], permissions: ['cookies']},
};

const object = value => value !== null && typeof value === 'object' && !Array.isArray(value);
const numeric = (value, maximum) => typeof value === 'number' && Number.isFinite(value) && value >= 0 && value <= maximum;
const emptyWindow = () => ({used_percent: null, resets_at: null});
const epoch = value => numeric(value, 4294967295) ? Math.floor(value) : null;
function requireValue(valid) {
  if (!valid) throw new TypeError('Réponse de quotas invalide.');
}
function fresh(now) {
  requireValue(Number.isInteger(now) && epoch(now) !== null);
  return {status: 'ok', updated_at: now};
}
function isoEpoch(value) {
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/.test(value)) return null;
  const [year, month, day] = value.slice(0, 10).split('-').map(Number);
  if (day < 1 || month < 1 || month > 12 || day > new Date(Date.UTC(year, month, 0)).getUTCDate()) return null;
  return epoch(Date.parse(value) / 1000);
}
function expirationList(values) {
  return values.sort((a, b) => a - b).map(expires_at => ({expires_at}));
}

export function parseGeminiUsage(html, nowSeconds = Math.floor(Date.now() / 1000)) {
  requireValue(typeof html === 'string' && html.length <= 4194304);
  // shortcut: read Gemini's quota-only Relay preload until a stable public usage API exists.
  const chunks = [];
  for (const match of html.matchAll(/<script\b[^>]*data-bg3-relay-preload[^>]*>([\s\S]*?)<\/script>/gi)) {
    const events = JSON.parse(match[1]).events;
    if (events === undefined) continue;
    requireValue(Array.isArray(events) && events.length <= 1000);
    for (const event of events) if (event.id === 'usage:0' && event.kind === 'chunk') {
      requireValue(typeof event.chunk === 'string');
      chunks.push(event.chunk);
    }
  }
  const results = JSON.parse(chunks.join(''));
  requireValue(Array.isArray(results) && results.length <= 1000);
  const usage = results.map(value => value?.data?.viewer?.rpcs?.getUsageInfo).find(object);
  requireValue(object(usage) && Array.isArray(usage.pools) && usage.pools.length <= 100);
  const window = type => {
    const pool = usage.pools.find(value => value?.poolType === type);
    return numeric(pool?.percentageUsed, 1)
      ? {used_percent: Math.round(pool.percentageUsed * 100), resets_at: isoEpoch(pool.gxu?.windowRefreshesAt)} : emptyWindow();
  };
  const five_hour = window('GXU_FIVE_HOURLY'), weekly = window('GXU_WEEKLY');
  requireValue(five_hour.used_percent !== null || weekly.used_percent !== null);
  return {...fresh(nowSeconds), plan: usage.subscriptionTier === 'TIER1' ? 'Pro' : null, five_hour, weekly};
}

export function parseGrokUsage(responses, subscriptions, nowSeconds = Math.floor(Date.now() / 1000)) {
  requireValue(object(responses));
  const limits = [];
  for (const [model, label] of Object.entries({fast: 'RAPIDE', expert: 'EXPERT', heavy: 'LOURD', auto: 'AUTO'})) {
    const value = responses[model];
    if (!object(value) || !Number.isSafeInteger(value.totalQueries) || value.totalQueries <= 0 ||
      !numeric(value.totalQueries, 1e9) || !Number.isSafeInteger(value.remainingQueries) ||
      !numeric(value.remainingQueries, value.totalQueries) || !numeric(value.windowSizeSeconds, 31536000) || !value.windowSizeSeconds) continue;
    limits.push({label, used_percent: Math.round(100 * (value.totalQueries - value.remainingQueries) / value.totalQueries),
      remaining: value.remainingQueries, total: value.totalQueries, duration_seconds: value.windowSizeSeconds,
      resets_at: numeric(value.waitTimeSeconds, value.windowSizeSeconds) && value.waitTimeSeconds > 0
        ? epoch(nowSeconds + value.waitTimeSeconds) : null});
  }
  requireValue(limits.length > 0);
  const tiers = {SUBSCRIPTION_TIER_SUPER_GROK_PRO: 'Heavy', SUBSCRIPTION_TIER_SUPER_GROK_PLUS: 'Plus',
    SUBSCRIPTION_TIER_GROK_PRO: 'SuperGrok', SUBSCRIPTION_TIER_SUPER_GROK_LITE: 'Lite',
    SUBSCRIPTION_TIER_X_PREMIUM_PLUS: 'Premium+', SUBSCRIPTION_TIER_X_PREMIUM: 'Premium'};
  const list = subscriptions?.subscriptions;
  const active = Array.isArray(list) && list.length <= 100 ? list.filter(value => value?.status === 'SUBSCRIPTION_STATUS_ACTIVE') : null;
  const tier = active && Object.keys(tiers).find(tier => active.some(value => value.tier === tier));
  return {...fresh(nowSeconds), plan: tier ? tiers[tier] : active?.length === 0 ? 'Gratuit' : null, limits};
}

export function parseCodexUsage(usage, resets, nowSeconds = Math.floor(Date.now() / 1000)) {
  requireValue(object(usage) && typeof usage.plan_type === 'string');
  const plans = {plus: 'Plus', prolite: 'Pro 100', pro: 'Pro 200', promax: 'Pro 500'};
  const result = {...fresh(nowSeconds),
    plan: Object.hasOwn(plans, usage.plan_type) ? plans[usage.plan_type] : null,
    five_hour: emptyWindow(), weekly: emptyWindow(), fable_weekly: emptyWindow(), credits: null, banked_resets: null};
  for (const window of [usage.rate_limit?.primary_window, usage.rate_limit?.secondary_window]) {
    if (!object(window) || !numeric(window.used_percent, 100) || !numeric(window.limit_window_seconds, 4294967295)) continue;
    const minutes = window.limit_window_seconds / 60;
    const key = minutes >= 240 && minutes <= 360 ? 'five_hour' : minutes >= 9000 && minutes <= 11000 ? 'weekly' : null;
    if (key) result[key] = {used_percent: Math.floor(window.used_percent), resets_at: epoch(window.reset_at)};
  }
  if (object(usage.credits)) {
    const raw = usage.credits.balance;
    const balance = typeof raw === 'string' && /^\d+(?:\.\d+)?$/.test(raw) ? Number(raw) : raw;
    result.credits = {balance: numeric(balance, 1e12) ? balance : null, unlimited: usage.credits.unlimited === true};
  }
  const count = usage.rate_limit_reset_credits?.available_count;
  if (Number.isInteger(count) && numeric(count, 1000)) result.banked_resets = {available_count: count, expirations: []};
  if (object(resets) && Array.isArray(resets.credits) && resets.credits.length <= 1000) {
    const seen = new Set(), dates = [];
    let available = 0, valid = true;
    for (const credit of resets.credits) {
      if (!object(credit)) { valid = false; break; }
      if (credit.reset_type !== 'codex_rate_limits' || credit.status !== 'available') continue;
      if (typeof credit.id !== 'string' || !credit.id || credit.id.length > 256) { valid = false; break; }
      if (seen.has(credit.id)) continue;
      seen.add(credit.id);
      const expiry = isoEpoch(credit.expires_at);
      if (credit.expires_at != null && expiry === null) { valid = false; break; }
      if (expiry !== null && expiry <= nowSeconds) continue;
      available++;
      if (expiry !== null) dates.push(expiry);
    }
    if (valid) result.banked_resets = {available_count: available, expirations: expirationList(dates)};
  }
  return result;
}

function claudeResets(bank, now) {
  if (!object(bank) || bank.eligible !== true || !Array.isArray(bank.grants) || bank.grants.length > 1000) return null;
  const dates = [], seen = new Set();
  for (const grant of bank.grants) {
    if (!object(grant) || typeof grant.id !== 'string' || !grant.id || grant.id.length > 256) return null;
    if (seen.has(grant.id)) continue;
    seen.add(grant.id);
    if (!Number.isInteger(grant.resets_left) || !Number.isInteger(grant.resets_total)
      || !numeric(grant.resets_total, 1000) || !numeric(grant.resets_left, grant.resets_total)) return null;
    if (!grant.resets_left || grant.paused === true) continue;
    const expiry = isoEpoch(grant.ends_at);
    if (expiry === null) return null;
    if (expiry > now) dates.push(...Array(grant.resets_left).fill(expiry));
    if (dates.length > 1000) return null;
  }
  return {available_count: dates.length, expirations: expirationList(dates)};
}

export function parseClaudeUsage(usage, nowSeconds = Math.floor(Date.now() / 1000)) {
  requireValue(object(usage));
  const window = value => object(value) && numeric(value.utilization ?? value.percent, 100)
    ? {used_percent: Math.floor(value.utilization ?? value.percent), resets_at: isoEpoch(value.resets_at)} : emptyWindow();
  let fable = usage.seven_day_fable;
  if (Array.isArray(usage.limits)) {
    requireValue(usage.limits.length <= 1000);
    fable = usage.limits.find(limit => limit?.kind === 'weekly_scoped' &&
      typeof limit.scope?.model?.display_name === 'string' && limit.scope.model.display_name.toLowerCase() === 'fable') ?? fable;
  }
  const windows = {five_hour: window(usage.five_hour), weekly: window(usage.seven_day), fable_weekly: window(fable)};
  requireValue(Object.values(windows).some(value => value.used_percent !== null));
  const organization = object(usage.organization) ? usage.organization : {};
  const tier = organization.rate_limit_tier ?? usage.rate_limit_tier;
  const subscription = organization.subscription_type ?? usage.subscription_type ?? organization.organization_type ?? tier;
  const text = typeof subscription === 'string' ? subscription.toLowerCase() : '';
  const plan = text.includes('ultra') || (text.includes('max') && typeof tier === 'string' && tier.endsWith('20x')) ? 'Ultra'
    : text.includes('max') ? 'Max' : text.includes('pro') ? 'Pro' : null;
  return {...fresh(nowSeconds), ...windows, plan, banked_resets: claudeResets(usage.cedar_ember, nowSeconds)};
}

export function parseOpenAICredits(summary, organization, nowSeconds = Math.floor(Date.now() / 1000)) {
  requireValue(typeof organization === 'string' && /^org-[A-Za-z0-9]{1,124}$/.test(organization)
    && object(summary) && Array.isArray(summary.grants?.data) && summary.grants.data.length <= 1000);
  const result = {...fresh(nowSeconds), organization_id: organization, currency: 'USD', monthly: 0, monthly_granted: 0, expires_at: null};
  const seen = new Set(), dates = [];
  for (const grant of summary.grants.data) {
    requireValue(object(grant) && typeof grant.id === 'string');
    if (!grant.id.startsWith('chatgpt_api_credits_promo_')) continue;
    requireValue(!seen.has(grant.id) && numeric(grant.grant_amount, 1e12) && numeric(grant.used_amount, grant.grant_amount)
      && epoch(grant.effective_at) !== null && epoch(grant.expires_at) !== null && grant.expires_at > grant.effective_at
      && typeof grant.is_scheduled === 'boolean' && typeof grant.is_held_for_prepaid_transition === 'boolean');
    seen.add(grant.id);
    if (grant.is_scheduled || grant.is_held_for_prepaid_transition || grant.effective_at > nowSeconds || grant.expires_at <= nowSeconds) continue;
    result.monthly += grant.grant_amount - grant.used_amount;
    result.monthly_granted += grant.grant_amount;
    dates.push(Math.floor(grant.expires_at));
  }
  requireValue(numeric(result.monthly_granted, 1e12));
  result.expires_at = dates.length ? Math.min(...dates) : null;
  return result;
}

export function parseClaudeCredits(credits, organization, nowSeconds = Math.floor(Date.now() / 1000)) {
  requireValue(typeof organization === 'string' && /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(organization)
    && object(credits) && credits.currency === 'USD' && Array.isArray(credits.promo_tranches) && credits.promo_tranches.length <= 1000);
  const cents = value => { requireValue(Number.isSafeInteger(value) && numeric(value, 1e14)); return value; };
  const purchased = cents(credits.amount_without_scoped_credits);
  let monthly = 0, granted = 0, promotional = 0;
  const dates = [];
  for (const tranche of credits.promo_tranches) {
    requireValue(object(tranche) && tranche.currency === 'USD');
    const remaining = cents(tranche.remaining_amount_minor_units), initial = cents(tranche.granted_amount_minor_units);
    const expiry = isoEpoch(tranche.expires_at);
    requireValue(remaining <= initial && expiry !== null);
    if (expiry <= nowSeconds) continue;
    if (tranche.program_id === 'subscription_api_credit') {
      monthly += remaining;
      granted += initial;
      dates.push(expiry);
    } else promotional += remaining;
  }
  cents(granted); cents(promotional);
  return {...fresh(nowSeconds), organization_id: organization.toLowerCase(), currency: 'USD', purchased: purchased / 100,
    monthly: monthly / 100, monthly_granted: granted / 100, promotional: promotional / 100,
    expires_at: dates.length ? Math.min(...dates) : null};
}

// Called in WebKit's isolated world. Only the normalized quota result crosses into the Mac app.
export function readGeminiQuotaPage() {
  if (location.origin !== 'https://gemini.google.com' || !/^\/(?:u\/\d+\/)?usage\/?$/.test(location.pathname)) return null;
  try {
    const preloads = Array.from(document.querySelectorAll('script[data-bg3-relay-preload]'), tag => tag.outerHTML);
    if (preloads.length) return parseGeminiUsage(preloads.join(''));
  } catch { /* Some versions render the meters without a complete preload. */ }
  const lines = (document.body?.innerText || '').slice(0, 65536).split(/\n/).map(line => line.trim()).filter(Boolean);
  // Prefix match: the label line can end with the name of the info icon beside it.
  const five = /^(?:current usage|5[- ]hour (?:usage|limit)|utilisation actuelle|limite (?:de|sur) (?:5|cinq) heures)(?!\S)/i;
  const weekly = /^(?:weekly (?:usage|limit)|limite hebdomadaire|utilisation hebdomadaire)(?!\S)/i;
  function meter(label) {
    const index = lines.findIndex(line => label.test(line));
    if (index < 0) return emptyWindow();
    // The value sits on the label's own line or on one of the next few, up to the next meter.
    const block = [lines[index].replace(label, '')];
    for (const line of lines.slice(index + 1, index + 6)) {
      if (five.test(line) || weekly.test(line)) break;
      block.push(line);
    }
    // "1% used" on older pages, "Utilisation : 1 %" since December 2026.
    const used = /(?:^|\s)(\d{1,3})\s*%\s*(?:used|utilisé(?:e|s|es)?)(?=\s|$|[.,])|(?:^|\s)(?:usage|utilisation)\s*:\s*(\d{1,3})\s*%/i
      .exec(block.join(' '));
    const percent = Number(used?.[1] ?? used?.[2]);
    return used && percent <= 100 ? {used_percent: percent, resets_at: null} : emptyWindow();
  }
  const five_hour = meter(five), week = meter(weekly);
  if (five_hour.used_percent === null && week.used_percent === null &&
      Array.from(document.querySelectorAll('a[href]')).some(a => {
        try { const u = new URL(a.href); return u.origin === 'https://accounts.google.com' &&
          /^(?:sign in|se connecter|connexion)$/i.test(a.innerText.trim()); } catch { return false; }
      })) return {signIn: true};
  return five_hour.used_percent !== null || week.used_percent !== null
    ? {...fresh(Math.floor(Date.now() / 1000)), five_hour, weekly: week, plan: null} : null;
}

function claudeBillingSnapshot(organization, source) {
  if (!source || !Array.isArray(source.promo_tranches) || source.promo_tranches.length > 1000) return null;
  const fields = ['currency', 'remaining_amount_minor_units', 'granted_amount_minor_units', 'expires_at', 'program_id'];
  return {organization_id: organization, credits: {currency: source.currency,
    amount_without_scoped_credits: source.amount_without_scoped_credits,
    promo_tranches: source.promo_tranches.map(tranche => Object.fromEntries(fields.filter(key => key in tranche).map(key => [key, tranche[key]])))}};
}

const consoleOrganization = id => typeof id === 'string' && /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(id);
const consoleBillingResource = /^\/api\/organizations\/([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})\/prepaid\/credits\/?$/i;
function consoleBillingPage() {
  return location.origin === 'https://platform.claude.com' && /^\/(?:settings|spending)\/billing\/?$/.test(location.pathname);
}

// Observe the exact read made by the Console. This also works when resource timing is unavailable.
export function observeClaudeBilling() {
  if (location.origin !== 'https://platform.claude.com') return;
  const original = window.fetch;
  window.fetch = function(input, init) {
    const pending = original.apply(this, arguments);
    pending.then(async response => {
      if (!consoleBillingPage() || !response.ok) return;
      const url = new URL(response.url);
      const match = url.origin === location.origin && consoleBillingResource.exec(url.pathname);
      if (!match || (init?.method || (input instanceof Request ? input.method : 'GET')).toUpperCase() !== 'GET') return;
      const text = await response.clone().text();
      if (text.length > 1048576 || !consoleBillingPage()) return;
      const snapshot = claudeBillingSnapshot(match[1], JSON.parse(text));
      if (snapshot) window.webkit.messageHandlers.claudeCredits.postMessage(snapshot);
    }).catch(() => {});
    return pending;
  };
}

// Console also serves the billing table as rendered HTML, with no observable JSON request.
function renderedClaudeCredits() {
  const text = (document.body?.innerText || '').replace(/[\u00a0\u202f]/g, ' ');
  if (!text || text.length > 100000) return null;
  const section = /(?:^|\n)(?:Solde de crédits|Credit balance)\s*\n([\s\S]*?)(?=\n(?:Acheter des crédits|Buy credits|Purchase credits|Crédits promotionnels|Promotional credits)\b|$)/i.exec(text);
  if (!section) return null;
  function cents(input) {
    const m = /^(?:US\$|\$)\s*(\d[\d,]*(?:\.\d{2})?)\s*(?:USD)?$|^(\d[\d ]*(?:,\d{2})?)\s*\$\s*(?:US|USD)$/i.exec(input.trim());
    if (!m) return null;
    const amount = Math.round(Number(m[1] ? m[1].replaceAll(',', '') : m[2].replaceAll(' ', '').replace(',', '.')) * 100);
    return Number.isSafeInteger(amount) && amount >= 0 && amount <= 1e14 ? amount : null;
  }
  const purchased = section[1].split('\n').map(cents).find(value => value !== null);
  if (purchased === undefined) return null;
  const promoText = /(?:^|\n)([^\n]+?)\s+(?:de crédit[s]? promotionnel[s]? disponible[s]?|(?:in )?promotional credits? available)\s*(?:\n|$)/i.exec(text);
  const total = promoText ? cents(promoText[1]) : null;
  if (total === null) return null;
  const tranches = [];
  let sum = 0;
  function addRow(name, balance, datetime, dateLabel) {
    const parts = balance?.trim().split(/\s+(?:sur|of)\s+|\s*\/\s*/i);
    if (!parts || parts.length !== 2 || !name) return false;
    const remaining = cents(parts[0]), granted = cents(parts[1]);
    if (remaining === null || granted === null || remaining > granted) return false;
    tranches.push({currency:'USD', remaining_amount_minor_units:remaining, granted_amount_minor_units:granted,
      program_id:/^(?:API credits?|Crédits? API)\s*\((?:Ultra|Max|Pro|Team|Enterprise)\)$/i.test(name.trim()) ? 'subscription_api_credit' : 'other',
      expires_at:isoEpoch(datetime) === null ? null : datetime, expires_on:consoleBillingDate(dateLabel)});
    sum += remaining;
    return true;
  }
  let foundTable = false;
  for (const table of document.querySelectorAll('table, [role="table"], [role="grid"]')) {
    const rows = Array.from(table.querySelectorAll('tr, [role="row"]'));
    const cells = row => Array.from(row.querySelectorAll('th, td, [role="cell"], [role="columnheader"], [role="gridcell"]'),
      cell => cell.innerText.trim().replace(/[\u00a0\u202f]/g, ' '));
    const headings = rows[0] ? cells(rows[0]) : [];
    const nameIndex = headings.findIndex(t => /^(?:Nom|Name)$/i.test(t));
    const balanceIndex = headings.findIndex(t => /^(?:Solde restant|Remaining balance|Balance remaining)$/i.test(t));
    const dateIndex = headings.findIndex(t => /^(?:Expire le|Expires(?: on)?|Expiration)$/i.test(t));
    if (nameIndex < 0 || balanceIndex < 0) continue;
    foundTable = true;
    for (const row of rows.slice(1)) {
      const values = cells(row);
      if (values.length === 1 && total === 0) continue;
      if (!addRow(values[nameIndex], values[balanceIndex], row.querySelector('time[datetime]')?.getAttribute('datetime'), values[dateIndex])) return null;
    }
    break;
  }
  if (!foundTable) {
    const heading = /(?:^|\n)(?:Crédits promotionnels|Promotional credits)\s*\n/i.exec(text);
    if (heading) {
      const fields = text.slice(heading.index).split(/[\n\t]+/).map(s => s.trim()).filter(Boolean);
      const index = fields.findIndex(s => /^(?:Solde restant|Remaining balance|Balance remaining)$/i.test(s));
      foundTable = index >= 0;
      for (let i = index + 1; foundTable && i < fields.length; i++) {
        if (!/\s(?:sur|of)\s|\s\/\s/i.test(fields[i]) || !/[\d].*\$|\$.*\d/.test(fields[i])) continue;
        const date = fields.slice(i+1,i+6).find(value => consoleBillingDate(value));
        if (!addRow(fields[i-1], fields[i], null, date)) return null;
      }
    }
  }
  if ((!foundTable && total !== 0) || sum !== total || tranches.length > 1000) return null;
  return {source:'billing_page', credits:{currency:'USD', amount_without_scoped_credits:purchased, promo_tranches:tranches}};
}

function consoleBillingDate(label) {
  if (!label) return null;
  const clean = label.normalize('NFD').replace(/[\u0300-\u036f.,]/g,'').trim();
  const m = /^(\d{1,2}) (\w+) (\d{4})(?=\s|$)/.exec(clean) || /^(\w+) (\d{1,2}) (\d{4})(?=\s|$)/.exec(clean);
  if (!m) return null;
  const firstDay = /^\d/.test(m[1]);
  const name = (firstDay ? m[2] : m[1]).toLowerCase().slice(0,3);
  const month = ({jan:1,fev:2,feb:2,mar:3,avr:4,apr:4,mai:5,may:5,jun:6,jul:7,aou:8,aug:8,sep:9,oct:10,nov:11,dec:12})[name]
    || (name === 'jui' ? (clean.toLowerCase().includes('juin') ? 6 : 7) : 0);
  const day = Number(firstDay ? m[1] : m[2]);
  if (!month || day < 1 || day > new Date(Date.UTC(+m[3], month, 0)).getUTCDate()) return null;
  return m[3] + '-' + String(month).padStart(2,'0') + '-' + String(day).padStart(2,'0');
}

export async function readClaudeBillingPage() {
  if (!consoleBillingPage()) return null;
  const rendered = renderedClaudeCredits();
  if (rendered) return rendered;
  const options = {credentials: 'same-origin', redirect: 'error', cache: 'no-store', headers: {Accept: 'application/json'}};
  const get = path => fetch(path, {...options, signal: AbortSignal.timeout(8000)});
  let organization;
  // The Console's selected organization is a non-secret UUID. Request only that UI preference.
  // WebKit itself supplies authentication on the subsequent same-origin billing request.
  try {
    const selected = (await globalThis.cookieStore?.get('lastActiveOrg'))?.value;
    if (consoleOrganization(selected)) organization = selected;
  } catch { /* Older WebKit versions can still use the billing page's resources. */ }
  const candidates = new Set();
  for (const entry of performance.getEntriesByType('resource').reverse()) {
    if (organization) break;
    const url = new URL(entry.name);
    const match = consoleBillingResource.exec(url.pathname);
    if (url.origin !== location.origin) continue;
    if (match) { organization = match[1]; break; }
    const id = /^\/api\/organizations\/([^/]+)(?:\/|$)/.exec(url.pathname)?.[1];
    if (consoleOrganization(id)) candidates.add(id);
  }
  if (!organization && candidates.size === 1) organization = candidates.values().next().value;
  if (!organization) {
    // A server-rendered page may not expose a billing request. A single membership is unambiguous.
    const response = await get('/api/organizations');
    if (!response.ok) return null;
    const text = await response.text();
    if (text.length > 1048576) return null;
    const list = JSON.parse(text);
    if (!Array.isArray(list) || list.length !== 1 || typeof list[0]?.uuid !== 'string' ||
        !consoleBillingResource.test('/api/organizations/' + list[0].uuid + '/prepaid/credits')) return null;
    organization = list[0].uuid;
  }
  const response = await get('/api/organizations/' + organization + '/prepaid/credits');
  if (response.status === 401 || response.status === 403) return {signIn: true};
  if (!response.ok) return null;
  const text = await response.text();
  if (text.length > 1048576) return null;
  return claudeBillingSnapshot(organization, JSON.parse(text));
}

import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import test from 'node:test';
import vm from 'node:vm';

const source = (await readFile(new URL('./web-providers.js', import.meta.url), 'utf8')).replaceAll('export ', '');
const preload = await readFile(new URL('./fixtures/gemini-usage.html', import.meta.url), 'utf8');
const gemini = 'https://gemini.google.com/usage';
const billing = 'https://platform.claude.com/spending/billing';
const org = '00000000-0000-4000-8000-000000000001';
const resource = 'https://platform.claude.com/api/organizations/' + org + '/prepaid/credits';

function page(url, script, {text = '', html = '', links = [], resources = [], fetch, cookieStore} = {}) {
  const document = {body: {innerText: text}, querySelectorAll: selector =>
    selector === 'a[href]' ? links : html ? [{outerHTML: html}] : []};
  return vm.runInNewContext(source + '\n' + script, {location: new URL(url), URL, AbortSignal, document, fetch, cookieStore,
    performance: {getEntriesByType: () => resources.map(name => ({name}))}});
}

test('Claude accepts the current and legacy billing pages only on the Console origin', () => {
  for (const path of ['/spending/billing', '/spending/billing/', '/settings/billing', '/settings/billing/']) {
    assert.equal(page(new URL(path, billing), 'consoleBillingPage()'), true);
  }
  for (const url of [billing + '/history', 'https://platform.claude.com/login',
    'https://platform.claude.com:8443/spending/billing', 'https://claude.ai/spending/billing']) {
    assert.equal(page(url, 'consoleBillingPage()'), false);
  }
});

test('Gemini quota page supplies normalized windows including zero and reset, never raw markup', () => {
  const q = page('https://gemini.google.com/u/1/usage', 'readGeminiQuotaPage()', {html: preload});
  assert.equal(q.five_hour.used_percent, 0);
  assert.equal(q.weekly.used_percent, 3);
  assert.equal(q.weekly.resets_at, Date.parse('2026-11-18T03:19:19Z') / 1000);
  assert.doesNotMatch(JSON.stringify(q), /private-secret|upsell/);
  for (const url of ['https://accounts.google.com/usage', 'https://gemini.google.com/app', 'http://gemini.google.com/usage']) {
    assert.equal(page(url, 'readGeminiQuotaPage()', {html: preload}), null);
  }
});

test('rendered Gemini meters recognize French and English, keep unknowns, and distinguish sign-in', () => {
  for (const text of ['Current usage\n0% used\nWeekly limit\n4% used',
    'Utilisation actuelle\n0 % utilisé\nLimite hebdomadaire\n4 % utilisés']) {
    const q = page(gemini, 'readGeminiQuotaPage()', {text});
    assert.equal(q.five_hour.used_percent, 0);
    assert.equal(q.weekly.used_percent, 4);
  }
  // Page as rendered on 2026-12-18: value after a colon, reset line before or after it, icon name after the label.
  for (const text of ["Limites d'utilisation\nPRO\nMises à jour il y a 1 min\nUtilisation actuelle info\nUtilisation\u00a0: 1\u202f%\n" +
    'Réinitialisation à 20:19\nLimite hebdomadaire\nRéinitialisation le 22 déc. à 22:19\nUtilisation : 3 %',
    'Usage limits\nCurrent usage\nUsage: 1%\nResets at 8:19 PM\nWeekly limit\nResets Dec 22 at 10:19 PM\nUsage: 3%',
    // Same values with the line breaks a different layout would give.
    'Utilisation actuelle info Utilisation : 1 %\nRéinitialisation à 20:19\nLimite hebdomadaire Réinitialisation le 22 déc. à 22:19 Utilisation : 3 %',
    'Utilisation actuelle\ninfo\nUtilisation :\n1 %\nLimite hebdomadaire\nRéinitialisation le 22 déc. à 22:19\nUtilisation :\n3 %']) {
    const q = page(gemini, 'readGeminiQuotaPage()', {text});
    assert.equal(q.five_hour.used_percent, 1);
    assert.equal(q.weekly.used_percent, 3);
  }
  const q = page(gemini, 'readGeminiQuotaPage()', {text:'Current usage\nUnavailable\nWeekly limit\n7% used'});
  assert.equal(q.five_hour.used_percent, null);
  assert.equal(q.weekly.used_percent, 7);
  assert.equal(page(gemini, 'readGeminiQuotaPage()', {text:'Weekly limit\n4 % remaining'}), null);
  assert.equal(page(gemini, 'readGeminiQuotaPage()', {links:[{href:'https://accounts.google.com/signin',innerText:'Se connecter'}]}).signIn,true);
});

test('Claude reads the billing resource for the active organization and returns only balance fields', async () => {
  let count = 0;
  const fetch = async (path, options) => {
    count++;
    assert.equal(path, new URL(resource).pathname);
    assert.equal(options.credentials, 'same-origin');
    assert.equal(options.redirect, 'error');
    return {ok: true, text: async () => JSON.stringify({currency:'USD', amount_without_scoped_credits:0,
      unrelated:'private-secret', promo_tranches:[{currency:'USD', remaining_amount_minor_units:0, private:'private-secret'}]})};
  };
  const settings = {resources:[resource], fetch};
  const q = await page(billing, 'readClaudeBillingPage()', settings);
  assert.equal(q.organization_id, org);
  assert.equal(q.credits.amount_without_scoped_credits, 0);
  assert.doesNotMatch(JSON.stringify(q), /private-secret/);
  assert.equal(await page('https://platform.claude.com/login', 'readClaudeBillingPage()', settings), null);
  assert.equal(await page(billing, 'readClaudeBillingPage()', {resources:[resource.replace('platform.claude.com','example.org')], fetch:async path => { assert.equal(path,'/api/organizations'); return {ok:false}; }}), null);
  assert.equal(count, 1);
  assert.equal((await page(billing, 'readClaudeBillingPage()', {...settings, fetch:async()=>({status:401})})).signIn, true);
});

test('Claude resolves a single membership and never guesses between multiple organizations', async () => {
  function withOrgs(organizations) {
    return async path => {
      if (path === '/api/organizations') return {ok:true,text:async()=>JSON.stringify(organizations)};
      assert.equal(path, new URL(resource).pathname);
      return {ok:true,text:async()=>JSON.stringify({currency:'USD',amount_without_scoped_credits:0,promo_tranches:[]})};
    };
  }
  const one = await page(billing,'readClaudeBillingPage()', {fetch:withOrgs([{uuid:org}])});
  assert.equal(one.organization_id, org);
  for (const list of [[], [{uuid:org},{uuid:org}], [{uuid:'not-an-organization'}]]) {
    assert.equal(await page(billing,'readClaudeBillingPage()', {fetch:withOrgs(list)}), null);
  }
});

test('Claude observes the page response without altering or consuming it', async () => {
  const messages = [];
  const payload = {currency:'USD', amount_without_scoped_credits:250, promo_tranches:[], unrelated:'private'};
  const response = new Response(JSON.stringify(payload));
  Object.defineProperty(response,'url',{value:resource});
  const pending = Promise.resolve(response);
  const window = {fetch:()=>pending, webkit:{messageHandlers:{claudeCredits:{postMessage:value=>messages.push(value)}}}};
  vm.runInNewContext(source + '\nobserveClaudeBilling()', {window, location:new URL(billing), URL, Request});
  assert.equal(window.fetch(resource), pending);
  await new Promise(resolve => setImmediate(resolve));
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(await response.json(), payload);
  assert.equal(messages[0].organization_id,org);
  assert.doesNotMatch(JSON.stringify(messages),/unrelated|private/);
});

test('reads the visible Console credit table when the signed-in page has no JSON resources', async () => {
  const fr = ['Facturation','Solde de crédits','Les crédits achetés sont utilisés par l’API.',
    '0,00 $US','194,73 $US de crédit promotionnel disponible','Acheter des crédits','Crédits promotionnels',
    'Nom\tSolde restant\tS’applique à\tExpire le','API credit (Ultra)\t194,73 $US sur 200,00 $US\tAgent SDK\t25 déc. 2026'].join('\n');
  const en = ['Billing','Credit balance','$0.00','$194.73 in promotional credits available','Buy credits',
    'Promotional credits','Name\tRemaining balance\tApplies to\tExpires on',
    'API credit (Ultra)\t$194.73 of $200.00\tAgent SDK\tDec 25, 2026'].join('\n');
  for (const text of [fr,en]) {
    const value = await page(billing, 'readClaudeBillingPage()', {text,fetch:()=>assert.fail('rendered page already provides credits')});
    assert.equal(value.source,'billing_page');
    assert.equal(value.credits.amount_without_scoped_credits,0);
    const row = value.credits.promo_tranches[0];
    assert.equal(row.remaining_amount_minor_units,19473);
    assert.equal(row.granted_amount_minor_units,20000);
    assert.equal(row.program_id,'subscription_api_credit');
    assert.equal(row.expires_on,'2026-12-25');
  }
  assert.equal(page(billing, 'renderedClaudeCredits()', {text:fr.replace('194,73 $US sur','150,00 $US sur')}), null);
  assert.equal(page(billing, 'renderedClaudeCredits()', {text:fr.split('Nom')[0]}), null);
});

test('an unattended Console refresh uses its selected organization with an empty rendered page', async () => {
  const keys = [], paths = [];
  const cookieStore = {get:async key=>{ keys.push(key); return {value:org}; }};
  const fetch = async path => { paths.push(path); return {ok:true,text:async()=>JSON.stringify({
      currency:'USD', amount_without_scoped_credits:0, promo_tranches:[]})}; };
  const result = await page(billing,'readClaudeBillingPage()', {cookieStore,fetch});
  assert.deepEqual(keys,['lastActiveOrg']);
  assert.deepEqual(paths,[new URL(resource).pathname]);
  assert.equal(result.organization_id,org);
});

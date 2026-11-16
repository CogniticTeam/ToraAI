import {test} from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {handleDeepSeekDirect} from '../src/deepseek-direct.js';
import {defaultCatalog} from '../src/official-model-catalog.js';

function fixture() {
  const sqlite = new DatabaseSync(':memory:');
  const db = {prepare(sql) { return {bind(...args) { return {
    async run() { return sqlite.prepare(sql).run(...args); },
    async first() { return sqlite.prepare(sql).get(...args) || null; }
  }; }}; }};
  return {sqlite, env: {DB:db, DEEPSEEK_API_KEY:'official-direct-fixture-key'}};
}
const request = method => new Request('https://fixture.invalid/tochat/deepseek/direct', {method});

test('only logged-in unbanned accounts receive the official key, with no usage limiter or upstream request', async () => {
  const {sqlite, env} = fixture();
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async () => { throw Error('Provisioning must not proxy DeepSeek content'); };
  try {
    assert.equal((await handleDeepSeekDirect(request('GET'),env,null)).status,401);
    assert.equal((await handleDeepSeekDirect(request('GET'),env,{id:1,banned:true})).status,403);
    assert.equal((await handleDeepSeekDirect(request('POST'),env,{id:1})).status,405);
    for (let count=0; count<65; count++) {
      const response = await handleDeepSeekDirect(request('GET'),env,{id:1});
      assert.equal(response.status,200);
      assert.match(response.headers.get('cache-control'),/private.*no-store/);
      assert.equal((await response.json()).api_key,env.DEEPSEEK_API_KEY);
    }
    assert.equal(sqlite.prepare("SELECT count(*) n FROM sqlite_master WHERE name LIKE '%limit%'").get().n,0);
  } finally { globalThis.fetch=originalFetch; sqlite.close(); }
});

test('direct access resolves the actual official catalog channel; wrong origins and missing keys fail closed', async () => {
  const {sqlite, env} = fixture();
  try {
    assert.equal((await handleDeepSeekDirect(request('GET'),{...env,DEEPSEEK_API_KEY:''},{id:1})).status,503);
    const catalog = defaultCatalog();
    catalog.channels.find(c => c.secretRef==='DEEPSEEK_API_KEY').url='https://unrelated.example/chat/completions';
    sqlite.prepare('UPDATE official_model_catalog SET document=? WHERE id=1').run(JSON.stringify(catalog));
    const rejected = await handleDeepSeekDirect(request('GET'),env,{id:1});
    assert.equal(rejected.status,503);
    assert.ok(!(await rejected.text()).includes(env.DEEPSEEK_API_KEY));
  } finally { sqlite.close(); }
});

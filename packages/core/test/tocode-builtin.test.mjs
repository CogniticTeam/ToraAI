import { after, test } from 'node:test';
import { createServer } from 'node:http';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const home = mkdtempSync(join(tmpdir(), 'tora-desktop-models-'));
process.env.TORA_HOME = home;
const { saveConfig } = await import('../src/config.js');
const { startASAPIServer } = await import('../src/asapi/server.js');
const { resolveRunCfg } = await import('../src/asapi/bridge.js');
const server = await startASAPIServer({ port: 0 });
const base = 'http://127.0.0.1:' + server.address().port;

after(async () => {
  server.closeAllConnections?.();
  await new Promise(resolve => server.close(resolve));
  rmSync(home, { recursive: true, force: true });
});

test('Desktop restores the Flash credential and reads the signed-in account quota', async () => {
  saveConfig({
    modelList: [{ id:'own', model:'personal-model', baseURL:'https://personal.invalid/v1', apiKey:'personal-fixture', provider:'custom', enabled:true }],
  });
  const sync = baseURL => fetch(base + '/admin/tochat-config', {
    method:'POST', headers:{'content-type':'application/json'}, body:JSON.stringify({baseURL,authToken:'fixture-session'}),
  });
  assert.equal((await sync('https://unrelated.invalid')).status,422);
  const cloud = createServer((req,res)=>{
    assert.equal(req.url,'/tochat/quota');
    assert.equal(req.headers.authorization,'Bearer fixture-session');
    res.setHeader('content-type','application/json');
    res.end(JSON.stringify({catalogRevision:1,remainingPercent:77,models:[
      {id:'deepseek-flash',name:'DeepSeek Flash',context:1048576,modes:['chat','work','tocode'],input_modalities:['text','image'],enabled:true},
    ]}));
  });
  await new Promise(resolve=>cloud.listen(0,'127.0.0.1',resolve));
  const origin='http://127.0.0.1:'+cloud.address().port;
  try {
    assert.equal((await sync(origin)).status,200);
    assert.equal((await (await fetch(base+'/admin/tochat-quota')).json()).remainingPercent,77);
    const {credentials}=await (await fetch(base+'/credential/')).json();
    assert.equal(credentials.filter(credential=>credential.id==='tora-official').length,1);
    assert.ok(!JSON.stringify(credentials).includes('fixture-session'));
    const official=await (await fetch(base+'/model/?provider=tora_official')).json();
    assert.deepEqual(official.models.map(card=>card.name),['deepseek-flash']);
    for(const mode of ['tocode','tochat']){
      const config={application_mode:mode,task_mode:'chat',model_source:'official',
        chat_model_config:{type:'tora_official',credential_id:'tora-official',model:'deepseek-flash'}};
      const route=resolveRunCfg({config});
      assert.equal(route.baseURL,origin+'/tochat/v1');
      assert.equal(route.provider,'tochat-official');
      assert.equal(route.tochatMode,mode==='tocode'?'work':'chat');
      config.chat_model_config.model='gpt-6.1-sol';
      assert.throws(()=>resolveRunCfg({config}),/此官方模型已下架/);
    }
  } finally {
    await fetch(base+'/admin/tochat-config',{method:'POST',body:JSON.stringify({baseURL:origin,authToken:''})});
    await new Promise(resolve=>cloud.close(resolve));
  }
  assert.equal((await fetch(base+'/admin/tochat-quota')).status,401);
});

test('custom models keep their own transport and Covey Chat supports custom DeepSeek', async () => {
  const result=await (await fetch(base+'/model/?provider=openai_compatible')).json();
  assert.deepEqual(result.models.map(card=>card.name),['personal-model']);
  const custom = { type:'openai_compatible', model:'personal-model' };
  assert.equal(resolveRunCfg({config:{application_mode:'tocode',chat_model_config:custom}}).model, 'personal-model');
  assert.throws(() => resolveRunCfg({config:{
    application_mode:'tochat', model_source:'custom', chat_model_config:custom,
  }}), /仅支持 DeepSeek/);
  const configured = resolveRunCfg({config:{
    application_mode:'tochat', model_source:'custom', chat_model_config:{...custom,model:'deepseek-ai/DeepSeek-V3'},
  }});
  assert.equal(configured.model,'deepseek-ai/DeepSeek-V3');
  assert.notEqual(configured.provider, 'tochat-official');
});

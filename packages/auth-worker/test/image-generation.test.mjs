import {test,after} from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {registerHooks} from 'node:module';
import {readFileSync} from 'node:fs';
const hooks=registerHooks({load(url,ctx,next){if(url.endsWith('.sql'))return{format:'module',shortCircuit:true,source:`export default ${JSON.stringify(readFileSync(new URL(url),'utf8'))}`};return next(url,ctx);}});
after(()=>hooks.deregister());
const {handleImageGeneration,IMAGE_MODELS,imageQuotaPeriod}=await import('../src/image-generation.js');
function fixture({failure=false}={}){
 const sql=new DatabaseSync(':memory:');sql.exec('PRAGMA foreign_keys=ON; CREATE TABLE users(id INTEGER PRIMARY KEY); INSERT INTO users VALUES(1),(2);');
 const DB={prepare(query){const make=(args=[])=>({bind:(...values)=>make(values),first:async()=>sql.prepare(query).get(...args)||null,run:async()=>{const result=sql.prepare(query).run(...args);return{meta:{changes:result.changes}};}});return make();},exec:async query=>sql.exec(query),batch:async statements=>{sql.exec('BEGIN');try{const result=[];for(const statement of statements)result.push(await statement.run());sql.exec('COMMIT');return result;}catch(error){sql.exec('ROLLBACK');throw error;}}};
 const jobs=[],calls=[];let time=Date.parse('2026-11-15T15:59:59Z');
 const fetcher=async(url,options)=>{calls.push(JSON.parse(options.body));assert.equal(url,'https://ark.cn-beijing.volces.com/api/v3/images/generations');assert.equal(options.headers.authorization,'Bearer provider-fixture-key');return failure?Response.json({error:{message:'upstream fixture failure'}},{status:500}):Response.json({data:[{url:'https://cdn.fixture.invalid/image.png'}]});};
 const call=(path,body,user={id:1})=>handleImageGeneration(new Request('https://api.fixture.invalid/tochat/images/'+path,{method:body===undefined?'GET':'POST',body:body===undefined?undefined:JSON.stringify(body)}),{DB,ARK_API_KEY:'provider-fixture-key'},{waitUntil:task=>jobs.push(task)},user,{fetcher,now:time});
 const input=(model=Object.keys(IMAGE_MODELS)[0],id=crypto.randomUUID())=>({model,request_id:id,prompt:'一间阳光充足的客厅'});
 return{sql,calls,jobs,call,input,time:set=>time=set,settle:async()=>{await Promise.all(jobs);jobs.length=0;}};
}

test('China calendar turns over at midnight, independent of host timezone',()=>{
 assert.equal(imageQuotaPeriod(Date.parse('2026-11-15T15:59:59Z')).day,'2026-11-15');
 assert.equal(imageQuotaPeriod(Date.parse('2026-11-15T16:00:00Z')).day,'2026-11-16');
 assert.equal(imageQuotaPeriod(Date.parse('2026-11-15T15:59:59Z')).resets_at,Date.parse('2026-11-15T16:00:00Z'));
});
test('unauthenticated and banned accounts cannot read or generate images',async()=>{
 const f=fixture();assert.equal((await f.call('quota',undefined,null)).status,401);assert.equal((await f.call('generations',f.input(),{id:1,banned:true})).status,403);assert.equal(f.calls.length,0);
});
test('three models share one daily budget with exact half-unit accounting',async()=>{
 const f=fixture();let expected=30;
 for(const [model,cost] of Object.entries(IMAGE_MODELS)){
  const body=f.input(model),response=await f.call('generations',body);assert.equal(response.status,200);expected-=cost/2;
  assert.equal((await response.json()).quota.available,expected);await f.settle();
  const receipt=await (await f.call('requests/'+body.request_id)).json();assert.equal(receipt.status,'complete');assert.equal(receipt.quota.available,expected);
 }
 assert.equal(f.calls.length,3);assert.equal((await (await f.call('quota',undefined,{id:2})).json()).available,30);
});
test('parallel requests cannot overdraw, and an insufficient request never reaches provider',async()=>{
 const f=fixture(),model='doubao-seedream-5-0-pro-260628';
 const responses=await Promise.all(Array.from({length:9},()=>f.call('generations',f.input(model))));
 assert.equal(responses.filter(r=>r.status===200).length,6);assert.equal(responses.filter(r=>r.status===429).length,3);
 for(const response of responses.filter(r=>r.status===429))assert.equal((await response.json()).detail,'额度不足，请明日再来');
 await f.settle();assert.equal(f.calls.length,6);assert.equal((await (await f.call('quota')).json()).available,0);
});
test('duplicate identifiers do not submit or charge twice, and cannot change their content',async()=>{
 const f=fixture(),body=f.input();await f.call('generations',body);await f.settle();
 const again=await (await f.call('generations',body)).json();assert.equal(again.status,'complete');assert.equal(again.quota.available,29.5);assert.equal(f.calls.length,1);
 assert.equal((await f.call('generations',{...body,prompt:'changed'})).status,409);
 assert.equal((await f.call('requests/'+body.request_id,undefined,{id:2})).status,404);
});
test('failures refund exactly once and a new Beijing day starts with 30',async()=>{
 const f=fixture({failure:true}),body=f.input();await f.call('generations',body);await f.settle();
 assert.equal((await (await f.call('quota')).json()).available,30);
 assert.equal((await (await f.call('requests/'+body.request_id)).json()).status,'failed');
 await f.call('generations',body);assert.equal(f.calls.length,1);assert.equal((await (await f.call('quota')).json()).available,30);
 f.time(Date.parse('2026-11-15T16:00:00Z'));assert.equal((await (await f.call('quota')).json()).available,30);
});
test('successful earlier-day usage is isolated at Beijing midnight',async()=>{
 const f=fixture();await f.call('generations',f.input());await f.settle();assert.equal((await (await f.call('quota')).json()).available,29.5);
 f.time(Date.parse('2026-11-15T16:00:00Z'));assert.equal((await (await f.call('quota')).json()).available,30);
});
test('unknown models, empty prompts, invalid reference payloads cannot bypass validation',async()=>{
 const f=fixture();for(const bad of [{model:'other'}, {prompt:''}, {images:['https://private.invalid/image']}, {images:Array(7).fill('data:image/png;base64,YQ==')}, {request_id:'not-an-id'}])assert.equal((await f.call('generations',{...f.input(),...bad})).status,400);
 assert.equal(f.calls.length,0);
});

test('retired lite identifiers are rejected before provider calls',async()=>{const f=fixture();for(const model of ['doubao-seedream-5-0-260128','doubao-seedream-5-0-lite-260128','doubao-seedream-4-5-251128'])assert.equal((await f.call('generations',f.input(model))).status,400);assert.equal(f.calls.length,0);});

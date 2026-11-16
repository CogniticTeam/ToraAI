import {test} from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {handleReplyFeedback,handleAdminReplyFeedback} from '../src/reply-feedback.js';
function fixture(){
 const sqlite=new DatabaseSync(':memory:');
 sqlite.exec("PRAGMA foreign_keys=ON;CREATE TABLE users(id INTEGER PRIMARY KEY,email TEXT,username TEXT);INSERT INTO users VALUES(1,'one@fixture.invalid','One'),(2,'two@fixture.invalid','Two')");
 function prepare(sql){let values=[];return{bind(...args){values=args;return this},async run(){return sqlite.prepare(sql).run(...values)},async first(){return sqlite.prepare(sql).get(...values)||null},async all(){return{results:sqlite.prepare(sql).all(...values)}}}}
 const db={prepare,async batch(statements){for(const statement of statements)await statement.run()}};
 return{sqlite,env:{DB:db}};
}
const ids={conversation_id:crypto.randomUUID(),message_id:crypto.randomUUID(),version_id:crypto.randomUUID()};
const body=(overrides={})=>({...ids,model_id:'deepseek-flash',rating:-1,reasons:['inaccurate'],comment:'A correction',question:'Question',answer:'Answer',...overrides});
const request=value=>new Request('https://fixture.invalid/tochat/feedback',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(value)});
test('requires a real authenticated unbanned account before reading feedback',async()=>{
 const{sqlite,env}=fixture();try{
  assert.equal((await handleReplyFeedback(request(body()),env,null)).status,401);
  assert.equal((await handleReplyFeedback(request(body()),env,{id:1,banned:1})).status,401);
  assert.equal(sqlite.prepare("SELECT count(*) n FROM sqlite_master WHERE name='reply_feedback'").get().n,0);
 }finally{sqlite.close()}
});
test('receipts are idempotent per account, conversation, message and answer version',async()=>{
 const{sqlite,env}=fixture();try{
  const first=await(await handleReplyFeedback(request(body({user_id:2})),env,{id:1})).json();
  const retry=await(await handleReplyFeedback(request(body({comment:'Updated'})),env,{id:1})).json();
  assert.equal(first.id,retry.id);
  const otherVersion=await(await handleReplyFeedback(request(body({version_id:crypto.randomUUID()})),env,{id:1})).json();
  const otherAccount=await(await handleReplyFeedback(request(body()),env,{id:2})).json();
  assert.notEqual(first.id,otherVersion.id);assert.notEqual(first.id,otherAccount.id);
  assert.equal(sqlite.prepare('SELECT count(*) n FROM reply_feedback').get().n,3);
  assert.equal(sqlite.prepare('SELECT user_id FROM reply_feedback WHERE id=?').get(first.id).user_id,1);
  assert.equal(sqlite.prepare('SELECT comment FROM reply_feedback WHERE id=?').get(first.id).comment,'Updated');
 }finally{sqlite.close()}
});
test('validates categories, Unicode sizes and bounded request bodies',async()=>{
 const{sqlite,env}=fixture();try{
  for(const change of[{rating:8},{reasons:['unknown']},{reasons:[],comment:''},{comment:'x'.repeat(2001)},{message_id:'invalid'}])
   assert.equal((await handleReplyFeedback(request(body(change)),env,{id:1})).status,422);
  assert.equal((await handleReplyFeedback(request(body({comment:'x'.repeat(140000)})),env,{id:1})).status,413);
 }finally{sqlite.close()}
});
test('admin lists are bounded, account-filtered and omit withdrawn votes',async()=>{
 const{sqlite,env}=fixture();try{
  await handleReplyFeedback(request(body()),env,{id:1});await handleReplyFeedback(request(body()),env,{id:2});
  let result=await(await handleAdminReplyFeedback(new Request('https://fixture.invalid/admin/feedback?user_id=1'),env)).json();
  assert.equal(result.feedback.length,1);assert.equal(result.feedback[0].email,'one@fixture.invalid');
  assert.deepEqual(result.feedback[0].reasons,['inaccurate']);
  await handleReplyFeedback(request(body({rating:0,reasons:[],comment:''})),env,{id:1});
  result=await(await handleAdminReplyFeedback(new Request('https://fixture.invalid/admin/feedback?user_id=1'),env)).json();
  assert.equal(result.feedback.length,0);
 }finally{sqlite.close()}
});

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { mkdtemp, rm, readFile, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createFoliaController, FOLIA_ORIGIN } from '../packages/desktop/folia-controller.js';
import {foliaPermissionAllowed,isFoliaDocument,prepareFoliaSession} from '../packages/desktop/folia-permissions.js';
import {createNeteaseRuntime} from '../packages/desktop/folia/netease-runtime.mjs';
import {lyricSnapshot} from '../packages/desktop/folia/lyrics-snapshot.mjs';
import vm from 'node:vm';

test('内置播放器先解除旧页面缓存控制，再加载新版；保留账号、曲库和文件权限',async()=>{
  const calls=[];let release;
  const blocked=new Promise(resolve=>{release=resolve;});
  const session={clearStorageData:async options=>{calls.push(options);await blocked;},clearCache:async()=>calls.push('http-cache')};
  const one=prepareFoliaSession(session),two=prepareFoliaSession(session);
  assert.equal(one,two);assert.deepEqual(calls,[{origin:FOLIA_ORIGIN,storages:['serviceworkers']}]);
  release();await one;await prepareFoliaSession(session);assert.equal(calls.length,2);assert.equal(calls[1],'http-cache');
  let attempts=0;
  const failing={clearStorageData:async()=>{if(++attempts===1)throw Error('busy');},clearCache:async()=>{}};
  await assert.rejects(prepareFoliaSession(failing),/busy/);await prepareFoliaSession(failing);assert.equal(attempts,2);
});

test('顶部歌词按播放时间同步原文和翻译，无翻译、暂停及间奏正确清空',()=>{
  const lines=[{startTime:1,endTime:3,fullText:' Hello  world ',translation:'你好 世界'},
    {startTime:4,endTime:7,fullText:'Original only',translation:''}];
  assert.deepEqual(lyricSnapshot(lines,0,2,true),{playing:true,original:'Hello world',translation:'你好 世界'});
  assert.equal(lyricSnapshot(lines,1,5,true).original,'Original only');assert.equal(lyricSnapshot(lines,1,5,true).translation,'');
  for(const [index,time,playing] of [[0,0,true],[0,3.5,true],[0,2,false],[-1,0,true]])assert.equal(lyricSnapshot(lines,index,time,playing).original,'');
  assert.equal(lyricSnapshot([{...lines[0],translation:'Hello world'}],0,2,true).translation,'');
});

test('歌词预加载仅在 Folia 主页面暴露有限文本接口',async()=>{
  const code=await readFile(new URL('../packages/desktop/folia-preload.cjs',import.meta.url),'utf8');
  function setup(origin,isMainFrame=true){const sent=[],exposed={};vm.runInNewContext(code,{process:{isMainFrame},location:{origin},require:()=>({contextBridge:{exposeInMainWorld:(name,value)=>exposed[name]=value},ipcRenderer:{sendToHost:(...args)=>sent.push(args)}})});return {sent,exposed};}
  assert.deepEqual(setup('https://example.invalid').exposed,{});assert.deepEqual(setup(FOLIA_ORIGIN,false).exposed,{});
  const {sent,exposed}=setup(FOLIA_ORIGIN);assert.deepEqual(Object.keys(exposed.toraMusic),['publishLyrics']);
  exposed.toraMusic.publishLyrics({playing:true,original:'x'.repeat(3000),translation:'译文',token:'not forwarded'});
  assert.equal(sent[0][0],'tora:music-lyrics');assert.equal(sent[0][1].original.length,2048);assert.equal(sent[0][1].token,undefined);
  exposed.toraMusic.publishLyrics({playing:'yes',original:[],translation:null});assert.equal(sent.length,1);
});

test('播放协议初始化共享并发、持久保存设备标识，重启断网可用完整缓存',async()=>{
  const directory=await mkdtemp(join(tmpdir(),'tora-folia-protocol-'));
  const key={publicKey:'fixture-public',version:'1',sk:'fixture-state'};let calls=0;
  try {
    const runtime=createNeteaseRuntime({directory,generateDeviceId:()=> 'fixture-device',getPublicKey:async(cached,deviceId)=>{
      calls++;assert.equal(deviceId,'fixture-device');assert.deepEqual(cached,{});return key;
    }});
    assert.equal(calls,0);
    assert.deepEqual(await Promise.all([runtime.prepare(),runtime.prepare()]),['fixture-device','fixture-device']);
    await runtime.prepare();assert.equal(calls,1);
    assert.deepEqual(JSON.parse(await readFile(join(directory,'xeapi_public_key'),'utf8')),{...key,deviceId:'fixture-device'});
    const restarted=createNeteaseRuntime({directory,generateDeviceId:()=>{throw Error('should reuse device');},getPublicKey:async cached=>{
      assert.equal(cached.deviceId,'fixture-device');throw Error('offline');
    }});
    assert.equal(await restarted.prepare(),'fixture-device');
  } finally {await rm(directory,{recursive:true,force:true});}
});

test('播放初始化超时和无效响应可重试，拒绝残缺或其它设备的缓存',async()=>{
  const directory=await mkdtemp(join(tmpdir(),'tora-folia-protocol-'));
  try {
    await writeFile(join(directory,'netease-device-id'),'fixture-device');
    await writeFile(join(directory,'xeapi_public_key'),JSON.stringify({publicKey:'fixture',version:'1',sk:'fixture',deviceId:'another-device'}));
    let calls=0;
    const runtime=createNeteaseRuntime({directory,timeoutMs:10,generateDeviceId:()=> 'fixture-device',getPublicKey:async cached=>{
      assert.deepEqual(cached,{});calls++;
      if(calls===1)return new Promise(()=>{});
      if(calls===2)return {publicKey:'fixture',version:'1'};
      return {publicKey:'fixture',version:'1',sk:'fixture'};
    }});
    await assert.rejects(runtime.prepare(),/timed out/);
    await assert.rejects(runtime.prepare(),/Invalid music protocol/);
    assert.equal(await runtime.prepare(),'fixture-device');assert.equal(calls,3);
  } finally {await rm(directory,{recursive:true,force:true});}
});

test('音乐分区只允许本地播放器读取用户所选目录，不放行写入或其它来源',()=>{
  assert.equal(isFoliaDocument(FOLIA_ORIGIN+'/'),true);assert.equal(isFoliaDocument('https://example.invalid'),false);
  assert.equal(foliaPermissionAllowed('fileSystem',FOLIA_ORIGIN,{fileAccessType:'readable'}),true);
  assert.equal(foliaPermissionAllowed('fileSystem',FOLIA_ORIGIN,{fileAccessType:'writable'}),false);
  assert.equal(foliaPermissionAllowed('fileSystem','http://127.0.0.1:3210',{fileAccessType:'readable'}),false);
  assert.equal(foliaPermissionAllowed('media',FOLIA_ORIGIN),false);
});

test('音乐启动按需、并发去重，子进程不继承账号或模型凭证', async()=>{
  let forks=0,options,child;
  const controller=createFoliaController({directory:'/fixture/folia',dataDirectory:'/fixture/data',prepareDirectory(){},parentOrigin:()=> 'http://127.0.0.1:3210',hasRuntime:()=>true,
    forkProcess:(_file,_args,value)=>{forks++;options=value;child=new EventEmitter();child.kill=()=>child.emit('exit',0);return child;}});
  assert.equal(forks,0);
  const one=controller.start(),two=controller.start();assert.equal(forks,1);
  for(const key of ['OPENAI_API_KEY','GEMINI_API_KEY','ANTHROPIC_API_KEY','TORA_AUTH_TOKEN','NODE_OPTIONS'])assert.equal(Object.hasOwn(options.env,key),false);
  assert.equal(options.env.ELECTRON_RUN_AS_NODE,'1');assert.deepEqual(options.stdio,['ignore','ignore','ignore','ipc']);
  assert.equal(options.cwd,'/fixture/data','dotenv 与第三方临时文件不能落在 Tora 项目目录');
  assert.deepEqual(options.execArgv,[],'不继承宿主的调试或执行标志');
  child.emit('message',{type:'ready',url:FOLIA_ORIGIN+'/'});
  assert.deepEqual(await one,{status:'ready',url:FOLIA_ORIGIN+'/'});assert.deepEqual(await two,await one);
  await controller.start();assert.equal(forks,1);controller.stop();
});

test('资源缺失不拉起进程，失败后可重试且只接受专用回环地址', async()=>{
  let child;
  const absent=createFoliaController({hasRuntime:()=>false});assert.deepEqual(await absent.start(),{status:'error',code:'not-built'});
  const controller=createFoliaController({directory:'/fixture',dataDirectory:'/fixture',prepareDirectory(){},parentOrigin:()=> 'http://127.0.0.1:3210',hasRuntime:()=>true,
    forkProcess:()=>{child=new EventEmitter();child.kill=()=>child.emit('exit',0);return child;}});
  const failing=controller.start();child.emit('message',{type:'failed',code:'port-in-use'});
  assert.equal((await failing).status,'error');
  const retry=controller.start();child.emit('message',{type:'ready',url:'https://example.invalid/'});
  child.emit('message',{type:'ready',url:FOLIA_ORIGIN+'/'});assert.equal((await retry).url,FOLIA_ORIGIN+'/');controller.stop();
});

test('音乐服务仅监听回环，隔离 Origin、静态文件、cookie 与 API 参数', async()=>{
  const {startFoliaServer}=await import('../packages/desktop/folia/server.mjs');
  const dataDirectory=await mkdtemp(join(tmpdir(),'tora-folia-test-'));let parameters;
  const service=await startFoliaServer({port:0,parentOrigin:'http://127.0.0.1:3210',dataDirectory,
    providers:{netease:new Map([['/search',async value=>{parameters=value;return {status:200,body:{code:200},cookie:['music=fixture']};}]]),kugou:new Map()}});
  try {
    assert.equal(service.server.address().address,'127.0.0.1');
    assert.equal((await fetch(service.url+'healthz')).status,200);
    const page=await fetch(service.url);assert.equal(page.status,200);assert.match(await page.text(),/<title>Folia<\/title>/);
    assert.equal(page.headers.get('content-security-policy'),"frame-ancestors http://127.0.0.1:3210; object-src 'none'; base-uri 'self'");
    const worker=await fetch(service.url+'sw.js');const script=await worker.text();
    assert.equal(worker.headers.get('cache-control'),'no-store');assert.match(script,/importScripts\('\/folia-cover-sw.js'\)/);assert.doesNotMatch(script,/precacheAndRoute|index\.html/);
    const response=await fetch(service.url+'netease/search?keywords=fixture&proxy=http://evil.invalid&realIP=127.0.0.1');
    assert.equal(response.status,200);assert.equal(response.headers.get('set-cookie'),null);assert.equal(response.headers.get('access-control-allow-origin'),null);
    assert.equal((await response.json()).cookie,'music=fixture');assert.equal(parameters.proxy,undefined);assert.equal(parameters.realIP,undefined);
    assert.equal((await fetch(service.url+'netease/search',{headers:{Origin:'https://example.invalid'}})).status,403);
    assert.equal((await fetch(service.url+'netease/server')).status,404);
    assert.equal((await fetch(service.url+'.env')).status,404);
    assert.equal((await fetch(service.url+'server.mjs')).status,404);
  } finally {await service.close();await rm(dataDirectory,{recursive:true,force:true});}
});

import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { readFile, writeFile, mkdir, cp, rm, stat } from 'node:fs/promises';
import { existsSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';

const run = promisify(execFile);
const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const target = join(root,'packages/desktop/folia');
const revision = '0c8035b4bbd9ee113cd90f1338cf27cc8d4f935d';
const repository = 'https://github.com/chthollyphile/folia-major';
const source = join(root,'.tmp/folia-upstream');
const npm = process.platform === 'win32' ? 'npm.cmd' : 'npm';
async function runNpm(args, options) {
  if (process.env.npm_execpath?.endsWith('npm-cli.js')) return run(process.execPath,[process.env.npm_execpath,...args],options);
  if (process.platform === 'win32') {
    if(args.some(arg=>!/^[a-zA-Z0-9=-]+$/.test(arg)))throw Error('Unsafe npm argument');
    return run(process.env.ComSpec||'cmd.exe',['/d','/s','/c','npm.cmd '+args.join(' ')],options);
  }
  return run(npm,args,options);
}
const lyricsBridge = await readFile(join(target,'chat-lyrics-bridge.ts'),'utf8');
const lyricsSnapshot = await readFile(join(target,'lyrics-snapshot.mjs'),'utf8');
const fingerprint = createHash('sha256').update(await readFile(join(target,'package-lock.json'))).update(revision).update(lyricsBridge).update(lyricsSnapshot).update(await readFile(fileURLToPath(import.meta.url))).digest('hex');
const metadataPath = join(target,'UPSTREAM.json');
if (existsSync(metadataPath) && existsSync(join(target,'dist/index.html')) && existsSync(join(target,'node_modules/express'))) {
  const previous = JSON.parse(await readFile(metadataPath,'utf8'));
  if (previous.fingerprint === fingerprint) { console.log('Folia integration already built:',previous.version,revision.slice(0,7)); process.exit(0); }
}
await mkdir(source,{recursive:true});
const options = { cwd:source, maxBuffer:16*1024*1024, timeout:10*60*1000 };
if (!existsSync(join(source,'.git'))) {
  await run('git',['init','--quiet'],options);
  await run('git',['remote','add','origin',repository+'.git'],options);
  await run('git',['fetch','--depth','1','origin',revision],options);
  await run('git',['checkout','--detach','FETCH_HEAD'],options);
}
const actual = (await run('git',['rev-parse','HEAD'],options)).stdout.trim();
if (actual !== revision) throw Error('Folia source revision differs from the reviewed integration revision');
// Apply a reproducible integration hook to the reviewed source, not to generated bundles.
const hookPath = 'src/hooks/usePlaybackVisualizerBridge.ts';
const originalHook = (await run('git',['show',revision+':'+hookPath],options)).stdout;
const anchor = '    const lyrics = usePlaybackStore(selectDisplayLyrics);';
if (!originalHook.includes(anchor)) throw Error('Folia lyrics bridge anchor changed');
await writeFile(join(source,hookPath),"import { useToraChatLyrics } from '../../tora-chat-lyrics';\n"+originalHook.replace(anchor,anchor+'\n    useToraChatLyrics(audioRef, getDisplayElement);'));
await writeFile(join(source,'tora-chat-lyrics.ts'),lyricsBridge);
await writeFile(join(source,'tora-lyrics-snapshot.mjs'),lyricsSnapshot);
await runNpm(['ci','--ignore-scripts','--no-audit','--no-fund'],options);
const buildEnvironment = {};
for(const key of ['PATH','LANG','LC_ALL','SystemRoot','SYSTEMROOT','WINDIR'])if(process.env[key])buildEnvironment[key]=process.env[key];
await run(process.execPath,[join(source,'node_modules/vite/bin/vite.js'),'build'],{...options,env:{...buildEnvironment,
  VITE_NETEASE_API_BASE:'/netease',VITE_KUGOU_API_BASE:'/kugou',VITE_QQ_API_BASE:'/api/qq',VITE_AI_PROVIDER:'openai',
  APP_VERSION_LABEL:'Tora',APP_RELEASE_CHANNEL:'docker'}});
await runNpm(['ci','--workspaces=false','--omit=dev','--ignore-scripts','--no-audit','--no-fund'],{...options,cwd:target});
await rm(join(target,'dist'),{recursive:true,force:true});
await cp(join(source,'dist'),join(target,'dist'),{recursive:true});
await mkdir(join(target,'upstream-api'),{recursive:true});
for (const name of ['generate-theme.js','generate-theme_openai.js','lyric-proxy.js','segment-lyrics.js','qq.js']) {
  await cp(join(source,'api',name),join(target,'upstream-api',name));
}
await cp(join(source,'LICENSE'),join(target,'LICENSE.folia.txt'));
const version = JSON.parse(await readFile(join(source,'package.json'),'utf8')).version;
await writeFile(metadataPath,JSON.stringify({name:'Folia',version,repository,revision,license:'AGPL-3.0',source:repository+'/tree/'+revision,fingerprint},null,2)+'\n');
console.log('Built Folia',version,'from',revision,'entry bytes:',(await stat(join(target,'dist/index.html'))).size);

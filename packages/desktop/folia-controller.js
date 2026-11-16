import { fork } from 'node:child_process';
import { existsSync, mkdirSync } from 'node:fs';
import { join } from 'node:path';

export const FOLIA_PORT = 43127;
export const FOLIA_ORIGIN = `http://127.0.0.1:${FOLIA_PORT}`;

/** Starts only on a music-page request; repeated clicks share one isolated process. */
export function createFoliaController({ directory, dataDirectory, parentOrigin, forkProcess = fork, executable = process.execPath,
  prepareDirectory = () => mkdirSync(dataDirectory,{recursive:true}),
  hasRuntime = () => existsSync(join(directory,'dist','index.html')) && existsSync(join(directory,'node_modules','express')) } = {}) {
  let child = null, starting = null, readyURL = null;
  return {
    start() {
      if (readyURL) return Promise.resolve({ status:'ready', url:readyURL });
      if (starting) return starting;
      if (!hasRuntime()) {
        return Promise.resolve({ status:'error', code:'not-built' });
      }
      starting = new Promise(resolve => {
        let timer;
        const finish = result => { clearTimeout(timer); resolve(result); };
        // Deliberately do not inherit API keys, account tokens or AI provider environment variables.
        const env = { NODE_ENV:'production', ELECTRON_RUN_AS_NODE:'1' };
        for (const key of ['PATH','LANG','LC_ALL','SystemRoot','SYSTEMROOT','WINDIR']) if (process.env[key]) env[key] = process.env[key];
        try {
          prepareDirectory();
          const processChild = forkProcess(join(directory,'server.mjs'), ['--tora-folia', JSON.stringify({ port:FOLIA_PORT, parentOrigin:parentOrigin(), dataDirectory })],
            { execPath:executable, execArgv:[], cwd:dataDirectory, env, stdio:['ignore','ignore','ignore','ipc'] });
          child = processChild;
          timer = setTimeout(() => { processChild.kill(); finish({status:'error',code:'timeout'}); },30000);
          processChild.on('message', message => {
            if (message?.type === 'ready' && message.url === FOLIA_ORIGIN+'/') { readyURL=message.url; finish({status:'ready',url:readyURL}); }
            else if (message?.type === 'failed') { processChild.kill(); finish({status:'error',code:message.code}); }
          });
          processChild.once('error',() => finish({status:'error',code:'start-failed'}));
          processChild.once('exit',() => { if(child===processChild){child=null;readyURL=null;} finish({status:'error',code:'stopped'}); });
        } catch { finish({status:'error',code:'start-failed'}); }
      }).finally(() => { starting=null; });
      return starting;
    },
    stop() { readyURL=null; child?.kill(); child=null; },
  };
}

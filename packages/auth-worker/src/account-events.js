import {measureFairUse,readEnforcement,recordRateIncident} from './enforcement.js';
// 仅由已鉴权的 Worker 路由调用。每个连接使用用户 ID 标签，支持休眠。
export function snapshotAccountPresence(ctx, now = Date.now()) {
  const users = new Set();
  let connections = 0;
  for (const socket of ctx.getWebSockets()) {
    // getWebSockets 可能暂时包含正在关闭的连接；仅统计仍打开且会话有效的连接。
    if (socket.readyState !== 1) continue;
    let expiresAt;
    try { expiresAt = Number(socket.deserializeAttachment()?.expiresAt); } catch { continue; }
    if (!Number.isFinite(expiresAt) || expiresAt <= now) continue;
    let userId;
    try { userId = ctx.getTags(socket)?.[0]; } catch { continue; }
    if (!userId) continue;
    connections++;
    users.add(String(userId));
  }
  return { onlineUsers: users.size, connections, sampledAt: new Date(now).toISOString() };
}

/** Independent metadata budget; does not occupy Agent completion slots. */
export async function reserveTitlePermit(storage,now=Date.now()){
 return storage.transaction(async tx=>{
  const minute=Math.floor(now/60000),hour=Math.floor(now/3600000),previous=await tx.get('title-limit');
  const minuteCount=previous?.minute===minute?previous.minuteCount:0,hourCount=previous?.hour===hour?previous.hourCount:0;
  if(minuteCount>=6||hourCount>=60)return false;
  await tx.put('title-limit',{minute,hour,minuteCount:minuteCount+1,hourCount:hourCount+1});return true;
 });
}

export class AccountEvents {
  constructor(ctx, env) { this.ctx = ctx; this.env = env; }

  async fetch(request) {
    const path = new URL(request.url).pathname;
    if(path==='/fair-use'&&request.method==='POST'){
      const input=await request.json();
      if(!Number.isSafeInteger(input.userId)||input.userId<1||!/^[a-f0-9]{32}$/.test(input.requestHash)||input.messageHash!==null&&!/^[a-f0-9]{32}$/.test(input.messageHash))return new Response('Invalid metadata',{status:400});
      const run=(this.fairUseQueue||Promise.resolve()).then(async()=>{
        let counters=await this.ctx.storage.get('fair-use-window')||{},changed=false;
        const settlePending=async()=>{if(!counters.pending)return;await recordRateIncident(this.env.DB,counters.pending);delete counters.pending;await this.ctx.storage.put('fair-use-window',counters);changed=true;};
        await settlePending();const now=Date.now(),status=await readEnforcement(this.env.DB,input.userId,now);
        if(status.banned)return Response.json({allowed:false,banned:true,enforcement:status,reason:status.case?.reason,changed});
        const decision=measureFairUse(counters,{...input,now},status.limited);counters=decision.state;
        if(decision.incident)counters.pending={userId:input.userId,signalId:'fair-use:'+input.userId+':'+crypto.randomUUID(),rule:decision.rule,evidence:decision.evidence,now};
        await this.ctx.storage.put('fair-use-window',counters);await settlePending();
        const current=changed?await readEnforcement(this.env.DB,input.userId,now):status;
        return Response.json({allowed:decision.allowed&&!current.banned,banned:current.banned,changed,enforcement:current,reason:changed?current.case?.reason:undefined,retryAfter:decision.retryAfter});
      });
      this.fairUseQueue=run.catch(()=>{});return run;
    }
    if(path==='/title-permit'&&request.method==='POST')return Response.json({allowed:await reserveTitlePermit(this.ctx.storage)});
    if (path === '/presence' && request.method === 'GET') {
      return Response.json(snapshotAccountPresence(this.ctx));
    }
    if (path === '/publish' && request.method === 'POST') {
      const { userId, event } = await request.json();
      const sockets = userId == null ? this.ctx.getWebSockets() : this.ctx.getWebSockets(String(userId));
      let delivered = 0;
      for (const socket of sockets) {
        try {
          if (event.platform && event.platform !== 'all' && socket.deserializeAttachment()?.platform !== event.platform) continue;
          socket.send(JSON.stringify(event)); delivered++;
        }
        catch { try { socket.close(1011, 'Reconnect'); } catch { /* 连接已关闭。 */ } }
      }
      return Response.json({ delivered });
    }
    if (path !== '/connect' || request.headers.get('Upgrade')?.toLowerCase() !== 'websocket') {
      return new Response('Not Found', { status: 404 });
    }
    const userId = request.headers.get('X-Account-Id');
    if (!userId) return new Response('Unauthorized', { status: 401 });
    const pair = new WebSocketPair();
    this.ctx.acceptWebSocket(pair[1], [userId]);
    pair[1].serializeAttachment({
      expiresAt: Number(request.headers.get('X-Session-Expires')),
      platform: request.headers.get('X-Message-Platform') || 'all',
    });
    pair[1].send(JSON.stringify({ type: 'ready' }));
    return new Response(null, { status: 101, webSocket: pair[0] });
  }

  webSocketMessage(socket, message) {
    if (socket.deserializeAttachment().expiresAt <= Date.now()) {
      socket.close(1008, 'Session expired');
      return;
    }
    if (message === 'ping') socket.send('pong');
  }
  webSocketClose(socket) {
    // 浏览器未提供状态码时事件可能是保留值 1005，不能原样回写给 close。
    try { socket.close(1000, 'Closed'); } catch { /* 连接已经完全关闭。 */ }
  }
  webSocketError(socket) { try { socket.close(1011, 'Reconnect'); } catch { /* 连接已关闭。 */ } }
}

export async function publishAccountEvent(env, userId, event) {
  const hub = env.ACCOUNT_EVENTS.get(env.ACCOUNT_EVENTS.idFromName('accounts'));
  const response = await hub.fetch('https://internal/publish', {
    method: 'POST', body: JSON.stringify({ userId, event }),
  });
  if (!response.ok) throw new Error('实时推送失败');
  return response.json();
}

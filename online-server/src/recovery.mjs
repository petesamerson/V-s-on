// V!s!on protocol 2. Use a separate Durable Object name per v2 room.
// Never log the initial message, which contains the player's private seat token.
const DAY = 86400000;
const key = n => "event:" + String(n).padStart(10, "0");
const fail = reason => { throw new Error(reason); };
const pair = x => Array.isArray(x) && x.length === 2 && x.every(Number.isSafeInteger);

function canonical(p) {
  if (p?.action === "start_game" && typeof p.map_id === "string" &&
      /^[a-zA-Z0-9_-]{1,64}$/.test(p.map_id) && pair(p.colors) &&
      p.colors.every(c => c >= 0 && c < 6) && p.colors[0] !== p.colors[1] &&
      [p.spawn1,p.spawn2].every(i => Number.isInteger(i) && i >= 0 && i < 6) &&
      p.spawn1 !== p.spawn2) {
    return {action:p.action, map_id:p.map_id, colors:p.colors, spawn1:p.spawn1, spawn2:p.spawn2};
  }
  if (!pair(p?.from)) fail("invalid origin");
  if (p.action === "revive") {
    const kinds = [
      "EyePiece.gd",
      "TowerRotatePiece.gd",
      "TriangleOddPiece.gd",
      "TriangleEvenPiece.gd"
    ];

    if (!kinds.includes(p.kind)) {
      fail("invalid revive");
    }

    const event = {
      action: p.action,
      from: p.from,
      kind: p.kind
    };

    // A revive combined with a movement.
    if ("to" in p) {
      if (!pair(p.to) || String(p.from) === String(p.to)) {
        fail("invalid hop");
      }

      return {...event, to: p.to};
    }

    // A revive that consumes a separate turn.
    return event;
  }
  if (p.action === "move" && pair(p.to) && String(p.from) !== String(p.to))
    return {action:p.action, from:p.from, to:p.to};
  if (p.action === "rotate" && Number.isInteger(p.direction) && p.direction >= 0 && p.direction < 6)
    return {action:p.action, from:p.from, direction:p.direction};
  fail("invalid action");
}

// All writes use a transaction. Replay pages contain game events only.
export async function apply(tx, seat, msg, now) {
  let r = await tx.get("room");
  if (r && now >= r.expires) fail("expired");
  if (msg.type === "hello") {
    if (seat.action === "create") {
      if (r) fail("room taken");
      r = {id:seat.session, tokens:[seat.hash], sessions:[seat.session,null],
           ready:[false,false], seq:0, turn:1, expires:now+900000};
    } else {
      if (!r) fail("room missing");
      if (seat.action === "join") {
        if (r.tokens.length !== 1 || r.tokens.includes(seat.hash)) fail("room full");
        r.tokens.push(seat.hash);
      } else if (seat.action !== "resume" || !r.tokens.includes(seat.hash)) {
        fail("invalid seat");
      }
      const i = r.tokens.indexOf(seat.hash);
      r.sessions[i] = seat.session;
      r.ready[i] = false;
    }
    await tx.put("room",r);
    await tx.setAlarm(r.expires);
    return {type:"welcome", player:r.tokens.indexOf(seat.hash)+1, seq:r.seq, match:r.id};
  }
  if (!r || r.id !== seat.match || r.sessions[seat.player-1] !== seat.session) fail("stale session");
  const i = seat.player-1;
  if (msg.type === "gone") {
    r.ready[i] = false;
    r.sessions[i] = null;
    await tx.put("room", r);
    return {type:"paused"};
  }
  if (msg.type === "history") {
    if (!Number.isSafeInteger(msg.after) || msg.after < 0 || msg.after > r.seq) fail("bad cursor");
    const events = [];
    for (let n=msg.after+1; n<=Math.min(msg.after+32,r.seq); n++) {
      const event = await tx.get(key(n));
      if (!event) fail("incomplete history");
      events.push(event);
    }
    return {type:"history", seq:r.seq, events};
  }
  if (msg.type === "ready") {
    if (msg.seq !== r.seq) fail("reload history");
    r.ready[i] = true;
    await tx.put("room",r);
    return {type:r.ready.every(Boolean) ? "both_ready" : "waiting",seq:r.seq};
  }
  if (msg.type !== "game_message" || !Number.isSafeInteger(msg.seq) || msg.seq < 1)
    fail("bad sequence");
  const payload = canonical(msg.payload);
  const event = {type:"game_message",seq:msg.seq,from_player:seat.player,payload};
  if (msg.seq <= r.seq) {
    const old = await tx.get(key(msg.seq));
    if (JSON.stringify(old) !== JSON.stringify(event)) fail("conflicting retry");
    return {type:"ack",seq:msg.seq};
  }
  if (!r.ready.every(Boolean)) fail("paused");
  if (msg.seq !== r.seq+1 || r.turn !== seat.player) fail("out of order");
  if ((r.seq === 0) !== (payload.action === "start_game")) fail("invalid start");
  if (payload.action === "revive") {
    if ((r.cooldown ?? 0) > 0) {
      fail("revive cooling down");
    }

    r.cooldown = 10;
    r.turn = 3 - r.turn;

  } else if (payload.action === "move") {
    r.cooldown = Math.max(
      0,
      (r.cooldown ?? 0) - 1
    );

    r.turn = 3 - r.turn;
  }
  r.seq++;
  r.expires = now+DAY;
  await tx.put(key(r.seq),event);
  await tx.put("room",r);
  await tx.setAlarm(r.expires);
  return event;
}

function send(ws, data) {
  if (ws.readyState === 1) ws.send(JSON.stringify(data));
}

export function openRoom(ctx, action) {
  const pair = new WebSocketPair();
  ctx.acceptWebSocket(pair[1]);
  pair[1].serializeAttachment({v2:true,action,session:crypto.randomUUID()});
  return new Response(null,{status:101,webSocket:pair[0]});
}

export async function receive(ctx, ws, raw) {
  // Keep socket attachment changes, transaction and forwarding in one ordered operation.
  return ctx.blockConcurrencyWhile(async () => {
    const seat = ws.deserializeAttachment();
    try {
      if (typeof raw !== "string" || raw.length > 2048) fail("bad packet");
      const msg = JSON.parse(raw);
      if (!seat.player) {
        if (msg.type !== "hello" || typeof msg.token !== "string" || !/^[0-9a-f]{64}$/.test(msg.token))
          fail("invalid hello");
        const digest = await crypto.subtle.digest("SHA-256",new TextEncoder().encode(msg.token));
        seat.hash = Array.from(new Uint8Array(digest)).join(".");
      } else if (msg.type === "hello" || msg.type === "gone") fail("bad message");
      const now = Date.now();
      const result = await ctx.storage.transaction(tx => apply(tx,seat,msg,now));
      if (result.type === "welcome") {
        delete seat.hash;
        seat.player = result.player;
        seat.match = result.match;
        ws.serializeAttachment(seat);
        for (const other of ctx.getWebSockets()) {
          if (other === ws) continue;
          const a = other.deserializeAttachment();
          if (a?.match !== seat.match) continue;
          if (a.player === seat.player) other.close(4002,"Reconnected elsewhere");
          else send(other,{type:"paused"});
        }
      }
      if (result.type === "game_message") send(ws,{type:"ack",seq:result.seq});
      else send(ws,result);
      if (result.type === "game_message" || result.type === "both_ready") {
        for (const other of ctx.getWebSockets()) {
          const a = other.deserializeAttachment();
          if (a?.match === seat.match && a.player === 3-seat.player) send(other,result);
        }
      }
    } catch (err) {
      send(ws,{type:"error",message:err instanceof SyntaxError ? "Invalid JSON" : "Recovery failed. Check your room or reconnect."});
      ws.close(4003,"Rejoin required");
    }
  });
}

export async function disconnected(ctx,ws) {
  return ctx.blockConcurrencyWhile(async () => {
    const seat = ws.deserializeAttachment();
    if (!seat?.player) return;
    const r = await ctx.storage.get("room");
    if (!r || r.id !== seat.match || r.sessions[seat.player-1] !== seat.session || r.expires <= Date.now()) return;
    await ctx.storage.transaction(tx => apply(tx,seat,{type:"gone"},Math.min(Date.now(),r.expires-1)));
    for (const other of ctx.getWebSockets()) {
      const a = other.deserializeAttachment();
      if (a?.match === seat.match && a.player === 3-seat.player) send(other,{type:"paused"});
    }
  });
}

export async function expireRoom(ctx) {
  return ctx.blockConcurrencyWhile(async () => {
    const r = await ctx.storage.get("room");
    if (r && r.expires > Date.now()) return ctx.storage.setAlarm(r.expires);
    for (const ws of ctx.getWebSockets()) ws.close(4004,"Expired");
    await ctx.storage.deleteAll();
  });
}
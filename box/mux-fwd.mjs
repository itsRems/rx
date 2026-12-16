#!/usr/bin/env node
// mux-fwd.mjs: the host's end of rx-ports' ssh mux. Every connection the laptop
// forwards travels in this one ssh session, framed on stdin and stdout, because
// Railway's ssh gateway refuses a channel per connection ("open failed:
// resource shortage: too many forwards", 12-14: a QA stack's front door gets
// tens of connections at once). Frames: type (1 byte), stream id (4), payload
// length (4), payload. OPEN carries the port (2 bytes) to reach on 127.0.0.1
// here; DATA bytes; END a half close; CLOSE the stream's end. It exits when
// stdin ends, so the forward ends with the laptop's side.
import net from "node:net";

const OPEN = 1;
const DATA = 2;
const END = 3;
const CLOSE = 4;
const streams = new Map();
let paused = false;

const send = (type, id, payload = Buffer.alloc(0)) => {
  const head = Buffer.alloc(9);
  head.writeUInt8(type, 0);
  head.writeUInt32BE(id, 1);
  head.writeUInt32BE(payload.length, 5);
  if (!process.stdout.write(Buffer.concat([head, payload])) && !paused) {
    paused = true;
    for (const socket of streams.values()) socket.pause();
  }
};
process.stdout.on("drain", () => {
  paused = false;
  for (const socket of streams.values()) socket.resume();
});
process.stdout.on("error", () => process.exit(0));

const open = (id, port) => {
  const socket = net.connect({ port, host: "127.0.0.1", noDelay: true });
  streams.set(id, socket);
  if (paused) socket.pause();
  socket.on("data", chunk => send(DATA, id, chunk));
  socket.on("end", () => streams.has(id) && send(END, id));
  socket.on("error", () => socket.destroy());
  socket.on("close", () => {
    if (streams.delete(id)) send(CLOSE, id);
  });
};

let buffer = Buffer.alloc(0);
process.stdin.on("data", chunk => {
  buffer = buffer.length ? Buffer.concat([buffer, chunk]) : chunk;
  while (buffer.length >= 9) {
    const length = buffer.readUInt32BE(5);
    if (buffer.length < 9 + length) break;
    const type = buffer.readUInt8(0);
    const id = buffer.readUInt32BE(1);
    const payload = buffer.subarray(9, 9 + length);
    buffer = buffer.subarray(9 + length);
    const socket = streams.get(id);
    if (type === OPEN) open(id, payload.readUInt16BE(0));
    else if (type === DATA) socket?.write(payload);
    else if (type === END) socket?.end();
    else if (type === CLOSE && socket) {
      streams.delete(id);
      socket.destroy();
    }
  }
});
process.stdin.on("end", () => process.exit(0));
process.stdout.write(Buffer.alloc(0), () => process.stderr.write("mux-fwd: ready\n"));

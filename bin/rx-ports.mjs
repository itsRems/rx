#!/usr/bin/env node
// rx-ports.mjs <host> <port,port,...> [--offset N]
// Makes a remote stack's ports reachable on this machine's 127.0.0.1, for the
// launcher's remote-ports process (remote.json "forward"). When hosts.json
// gives the host a home-network address and it answers, the data goes
// straight there over TLS that both ends authenticate (~/.config/rx-tls: this
// Mac's client.key/client.pem, and peer.pem, the host's certificate); ssh only
// starts the host's end (box/lan-fwd.mjs). Otherwise, away from home, it all
// travels framed in one ssh session (box/mux-fwd.mjs), or through plain
// ssh -L for a host whose hosts.json entry says "via": "ssh". Either way it exits when the forward ends, so
// remote-ports dies with it. --offset binds each port N higher here (tests).
import { execFileSync, spawn } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import net from "node:net";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import tls from "node:tls";
import { fileURLToPath } from "node:url";

const home = join(dirname(fileURLToPath(import.meta.url)), "..");
const configDir = process.env.RX_CONFIG_DIR ?? join(process.env.XDG_CONFIG_HOME ?? join(homedir(), ".config"), "rx");
const sshConfig = join(configDir, "ssh_config");
const tlsDir = join(homedir(), ".config", "rx-tls");
const argv = process.argv.slice(2);
const at = argv.indexOf("--offset");
const offset = at === -1 ? 0 : Number(argv.splice(at, 2)[1]);
const [host, list = ""] = argv;
const ports = list.split(",").filter(Boolean).map(Number);
if (!host || ports.length === 0 || ports.some(p => !Number.isInteger(p) || p < 1 || p > 65535)) {
  console.error("usage: rx-ports.mjs <host> <port,port,...> [--offset N]");
  process.exit(2);
}
const log = message => process.stderr.write(`rx-ports: ${message}\n`);
const hostsFile = join(configDir, "hosts.json");
const hostEntry = existsSync(hostsFile) ? (JSON.parse(readFileSync(hostsFile, "utf8"))[host] ?? {}) : {};
const lan = hostEntry.lan ?? null;
// Railway's ssh gateway refuses a channel per connection at scale, and the mux
// works over any ssh, so it is the default; "via": "ssh" opts a host out.
const muxed = hostEntry.via !== "ssh";

// Its own connection, never the shared control socket, so it ends with us.
const ssh = (args, stdio) =>
  spawn(
    "ssh",
    [
      "-F", sshConfig,
      "-o", "BatchMode=yes",
      "-o", "ControlMaster=no",
      "-o", "ControlPath=none",
      "-o", "ServerAliveInterval=15",
      "-o", "ServerAliveCountMax=3",
      ...args,
    ],
    { stdio },
  );

const children = new Set();
const finish = code => {
  for (const child of children) child.kill("SIGTERM");
  process.exit(code);
};
for (const signal of ["SIGTERM", "SIGINT", "SIGHUP"]) process.on(signal, () => finish(0));

const pipeBoth = (a, b) => {
  const close = () => {
    a.destroy();
    b.destroy();
  };
  a.pipe(b);
  b.pipe(a);
  for (const socket of [a, b]) {
    socket.on("error", close);
    socket.on("close", close);
  }
};

const listenAll = connect =>
  Promise.all(
    ports.map(
      port =>
        new Promise(resolve => {
          const server = net.createServer({ noDelay: true }, client => pipeBoth(client, connect(port)));
          server.once("error", error => {
            log(`127.0.0.1:${port + offset}: ${error.message}`);
            finish(1);
          });
          server.listen(port + offset, "127.0.0.1", resolve);
        }),
    ),
  );

const viaSsh = () => {
  log(`forwarding ${ports.length} ports from ${host} over ssh`);
  const child = ssh(
    [
      "-o", "ExitOnForwardFailure=yes",
      "-N",
      ...ports.flatMap(port => ["-L", `127.0.0.1:${port + offset}:127.0.0.1:${port}`]),
      host,
    ],
    ["ignore", "inherit", "inherit"],
  );
  children.add(child);
  child.on("exit", code => finish(code ?? 1));
};

const run = (args, input) =>
  new Promise(resolve => {
    const child = ssh(args, ["pipe", "ignore", "inherit"]);
    child.stdin.end(input);
    child.on("exit", code => resolve(code));
  });

// This Mac's address on the way to the host: the only one its end accepts.
const sourceAddress = address => {
  try {
    const route = execFileSync("route", ["-n", "get", address], { encoding: "utf8" });
    const iface = /interface: (\S+)/.exec(route)?.[1];
    return iface ? execFileSync("ipconfig", ["getifaddr", iface], { encoding: "utf8" }).trim() : null;
  } catch {
    return null;
  }
};

const viaLan = async address => {
  const files = ["client.key", "client.pem", "peer.pem"].map(name => join(tlsDir, name));
  if (!files.every(existsSync)) return false;
  const [key, cert, ca] = files.map(file => readFileSync(file));
  // The host proves itself with the certificate peer.pem pins; the name is not checked.
  const options = { key, cert, ca, checkServerIdentity: () => undefined, minVersion: "TLSv1.3" };
  const source = sourceAddress(address);
  if (!source) return false;
  const script = readFileSync(join(home, "box", "lan-fwd.mjs"));
  if ((await run([host, "mkdir -p /tmp/rx && cat > /tmp/rx/lan-fwd.mjs"], script)) !== 0) return false;
  const remote = ssh(
    [
      host,
      `PATH=/opt/homebrew/bin:$PATH; n=$(command -v node || ls -d "$HOME"/.local/share/mise/installs/node/*/bin/node | tail -1); exec "$n" /tmp/rx/lan-fwd.mjs --bind ${address} --allow ${source} --dir "$HOME/.config/rx-tls" ${ports.join(" ")}`,
    ],
    ["pipe", "pipe", "inherit"],
  );
  children.add(remote);
  const ready = await new Promise(resolve => {
    const timer = setTimeout(() => resolve(false), 15000);
    remote.stdout.on("data", chunk => {
      if (String(chunk).includes("ready")) {
        clearTimeout(timer);
        resolve(true);
      }
    });
    remote.on("exit", () => {
      clearTimeout(timer);
      resolve(false);
    });
  });
  const answers =
    ready &&
    (await new Promise(resolve => {
      const socket = tls.connect({ host: address, port: ports[0], ...options });
      const done = ok => {
        clearTimeout(timer);
        socket.destroy();
        resolve(ok);
      };
      const timer = setTimeout(() => done(false), 2000);
      socket.once("secureConnect", () => done(socket.authorized));
      socket.once("error", () => done(false));
    }));
  if (!answers) {
    children.delete(remote);
    remote.kill("SIGTERM");
    return false;
  }
  remote.on("exit", code => {
    log(`the forwarder on ${host} ended (${code})`);
    finish(1);
  });
  // Resume the last TLS session: a new connection then skips the certificate
  // exchange, which a browser's short-lived requests would pay each time.
  let session;
  await listenAll(port => {
    const socket = tls.connect({ host: address, port, ...options, ...(session ? { session } : {}) });
    socket.on("session", ticket => {
      session = ticket;
    });
    return socket;
  });
  log(`forwarding ${ports.length} ports from ${host} over the home network (${address}, TLS)`);
  return true;
};

// One ssh session for every connection (Railway's gateway: "open failed:
// resource shortage: too many forwards" with ssh -L, 12-14). Frames as
// box/mux-fwd.mjs reads them.
const viaMux = async () => {
  const script = readFileSync(join(home, "box", "mux-fwd.mjs"));
  if ((await run([host, "mkdir -p /tmp/rx && cat > /tmp/rx/mux-fwd.mjs"], script)) !== 0) {
    log(`could not reach ${host}`);
    finish(1);
  }
  const remote = ssh(
    [
      host,
      `PATH=/opt/homebrew/bin:$PATH; n=$(command -v node || ls -d "$HOME"/.local/share/mise/installs/node/*/bin/node | tail -1); exec "$n" /tmp/rx/mux-fwd.mjs`,
    ],
    ["pipe", "pipe", "inherit"],
  );
  children.add(remote);
  remote.on("exit", code => {
    log(`the forwarder on ${host} ended (${code})`);
    finish(1);
  });
  const [OPEN, DATA, END, CLOSE] = [1, 2, 3, 4];
  const streams = new Map();
  let next = 1;
  let paused = false;
  const send = (type, id, payload = Buffer.alloc(0)) => {
    const head = Buffer.alloc(9);
    head.writeUInt8(type, 0);
    head.writeUInt32BE(id, 1);
    head.writeUInt32BE(payload.length, 5);
    if (!remote.stdin.write(Buffer.concat([head, payload])) && !paused) {
      paused = true;
      for (const socket of streams.values()) socket.pause();
    }
  };
  remote.stdin.on("drain", () => {
    paused = false;
    for (const socket of streams.values()) socket.resume();
  });
  remote.stdin.on("error", () => finish(1));
  let buffer = Buffer.alloc(0);
  remote.stdout.on("data", chunk => {
    buffer = buffer.length ? Buffer.concat([buffer, chunk]) : chunk;
    while (buffer.length >= 9) {
      const length = buffer.readUInt32BE(5);
      if (buffer.length < 9 + length) break;
      const type = buffer.readUInt8(0);
      const id = buffer.readUInt32BE(1);
      const payload = buffer.subarray(9, 9 + length);
      buffer = buffer.subarray(9 + length);
      const socket = streams.get(id);
      if (type === DATA) socket?.write(payload);
      else if (type === END) socket?.end();
      else if (type === CLOSE && socket) {
        streams.delete(id);
        socket.destroy();
      }
    }
  });
  await Promise.all(
    ports.map(
      port =>
        new Promise(resolve => {
          const server = net.createServer({ noDelay: true }, client => {
            const id = next++;
            streams.set(id, client);
            if (paused) client.pause();
            const target = Buffer.alloc(2);
            target.writeUInt16BE(port, 0);
            send(OPEN, id, target);
            client.on("data", chunk => send(DATA, id, chunk));
            client.on("end", () => streams.has(id) && send(END, id));
            client.on("error", () => client.destroy());
            client.on("close", () => {
              if (streams.delete(id)) send(CLOSE, id);
            });
          });
          server.once("error", error => {
            log(`127.0.0.1:${port + offset}: ${error.message}`);
            finish(1);
          });
          server.listen(port + offset, "127.0.0.1", resolve);
        }),
    ),
  );
  log(`forwarding ${ports.length} ports from ${host} over one ssh session`);
};

if (!(lan && (await viaLan(lan)))) {
  if (lan) log(`${host} did not answer at ${lan}; using ssh`);
  if (muxed) await viaMux();
  else viaSsh();
}

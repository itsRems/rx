// lan-fwd.mjs --bind <address> --allow <peer address> --dir <tls dir> <port>...
// On an rx host: serves each port on the host's network address, forwarded to
// the same port on 127.0.0.1, over TLS that both ends authenticate: the host
// shows <dir>/server.pem and accepts only a client showing <dir>/peer.pem
// (the Mac's own certificate). A connection from any other address is closed
// before a byte, which the launcher's LAN probe counts as closed. The stack
// itself keeps listening on 127.0.0.1 only. Exits when its stdin ends:
// rx-ports on the Mac holds it open over ssh for as long as it runs.
import { readFileSync } from "node:fs";
import net from "node:net";
import { join } from "node:path";
import tls from "node:tls";

const args = process.argv.slice(2);
const option = name => {
  const at = args.indexOf(name);
  return at === -1 ? null : args.splice(at, 2)[1];
};
const bind = option("--bind");
const allow = option("--allow");
const dir = option("--dir");
const ports = args.map(Number);
if (!bind || !allow || !dir || ports.length === 0 || ports.some(p => !Number.isInteger(p) || p < 1 || p > 65535)) {
  console.error("usage: lan-fwd.mjs --bind <address> --allow <peer address> --dir <tls dir> <port>...");
  process.exit(2);
}
const allowed = new Set([allow, `::ffff:${allow}`]);
const context = tls.createSecureContext({
  key: readFileSync(join(dir, "server.key")),
  cert: readFileSync(join(dir, "server.pem")),
  ca: readFileSync(join(dir, "peer.pem")),
  minVersion: "TLSv1.3",
});

const serve = port =>
  new Promise((resolve, reject) => {
    const server = net.createServer({ noDelay: true }, raw => {
      if (!allowed.has(raw.remoteAddress)) {
        raw.destroy();
        return;
      }
      const client = new tls.TLSSocket(raw, {
        isServer: true,
        secureContext: context,
        requestCert: true,
        rejectUnauthorized: true,
      });
      client.on("error", () => client.destroy());
      client.once("secure", () => {
        const upstream = net.connect({ host: "127.0.0.1", port, noDelay: true });
        const close = () => {
          client.destroy();
          upstream.destroy();
        };
        client.pipe(upstream);
        upstream.pipe(client);
        for (const socket of [client, upstream]) {
          socket.on("error", close);
          socket.on("close", close);
        }
      });
    });
    server.once("error", reject);
    server.listen(port, bind, resolve);
  });

try {
  await Promise.all(ports.map(serve));
} catch (error) {
  console.error(`lan-fwd: ${error.message}`);
  process.exit(1);
}
console.log("ready");
process.stdin.on("end", () => process.exit(0));
process.stdin.on("error", () => process.exit(0));
process.stdin.resume();

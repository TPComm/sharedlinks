import { generateKeyPairSync } from "node:crypto";
import { writeFileSync } from "node:fs";
import { createServer, type ServerHttp2Stream } from "node:http2";
import { join } from "node:path";

export async function fakeApns(dir: string, rejectedToken?: string) {
  const key = generateKeyPairSync("ec", { namedCurve: "prime256v1" }).privateKey;
  const file = join(dir, "admin-test.p8");
  writeFileSync(file, key.export({ type: "pkcs8", format: "pem" }));
  const received: { path: string; type: unknown; priority: unknown; payload: unknown }[] = [];
  const server = createServer();
  server.on("stream", (stream: ServerHttp2Stream, headers) => {
    let body = "";
    stream.setEncoding("utf8");
    stream.on("data", (chunk) => { body += chunk; });
    stream.on("end", () => {
      const path = String(headers[":path"]);
      received.push({ path, type: headers["apns-push-type"], priority: headers["apns-priority"], payload: JSON.parse(body) });
      if (path === `/3/device/${rejectedToken}`) {
        stream.respond({ ":status": 410 });
        stream.end(JSON.stringify({ reason: "Unregistered" }));
      } else {
        stream.respond({ ":status": 200 });
        stream.end();
      }
    });
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const address = server.address() as { port: number };
  return {
    env: {
      APNS_TEAM_ID: "TESTTEAM",
      APNS_TOPIC: "com.tpcomm.links",
      APNS_KEY_ID: "TESTKEY",
      APNS_KEY_FILE: file,
      APNS_HOST: `http://127.0.0.1:${address.port}`,
      APNS_SANDBOX_HOST: `http://127.0.0.1:${address.port}`,
    },
    received,
    stop: () => server.close(),
  };
}

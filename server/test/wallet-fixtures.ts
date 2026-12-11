import { join } from "node:path";

function run(args: string[], cwd: string): Buffer {
  const proc = Bun.spawnSync(args, { cwd, stdout: "pipe", stderr: "pipe" });
  if (proc.exitCode !== 0) throw new Error(`${args[0]} failed: ${proc.stderr.toString()}`);
  return proc.stdout;
}

export function walletEnv(dir: string) {
  const openssl = (...args: string[]) => run(["openssl", ...args], dir);
  openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
    "-subj", "/CN=Test WWDR", "-keyout", "wwdr.key", "-out", "wwdr.pem", "-addext", "basicConstraints=critical,CA:TRUE");
  openssl("req", "-new", "-newkey", "rsa:2048", "-days", "1",
    "-subj", "/CN=Test Wallet Signer", "-keyout", "signer.key", "-out", "signer.csr", "-passout", "pass:test passphrase");
  openssl("x509", "-req", "-in", "signer.csr", "-CA", "wwdr.pem", "-CAkey", "wwdr.key", "-CAcreateserial",
    "-days", "1", "-out", "signer.pem");
  return {
    WALLET_PASS_TYPE_ID: "pass.com.example.links.invite",
    APNS_TEAM_ID: "TEST123456",
    WALLET_PASS_CERT_FILE: join(dir, "signer.pem"),
    WALLET_PASS_KEY_FILE: join(dir, "signer.key"),
    WALLET_PASS_KEY_PASSPHRASE: "test passphrase",
    WALLET_WWDR_CERT_FILE: join(dir, "wwdr.pem"),
  };
}

export function unzipPass(dir: string, path: string, ...args: string[]) {
  return run(["unzip", ...args, path], dir);
}

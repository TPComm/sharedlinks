import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { WalletPassConfig } from "./config.ts";

type PassFile = readonly [name: string, data: Uint8Array];

function crc32(data: Uint8Array): number {
  let crc = 0xffffffff;
  for (const byte of data) {
    crc ^= byte;
    for (let bit = 0; bit < 8; bit++) crc = (crc >>> 1) ^ (crc & 1 ? 0xedb88320 : 0);
  }
  return (crc ^ 0xffffffff) >>> 0;
}

function zip(files: PassFile[]): Uint8Array<ArrayBuffer> {
  const entries: Buffer[] = [];
  const directory: Buffer[] = [];
  let offset = 0;
  let directorySize = 0;
  for (const [name, data] of files) {
    const filename = Buffer.from(name);
    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(33, 12); // DOS date: 1980-01-01
    local.writeUInt32LE(crc32(data), 14);
    local.writeUInt32LE(data.length, 18);
    local.writeUInt32LE(data.length, 22);
    local.writeUInt16LE(filename.length, 26);
    entries.push(local, filename, Buffer.from(data));

    const central = Buffer.alloc(46);
    central.writeUInt32LE(0x02014b50, 0);
    central.writeUInt16LE(20, 4);
    local.copy(central, 6, 4);
    central.writeUInt32LE(offset, 42);
    directory.push(central, filename);
    offset += local.length + filename.length + data.length;
    directorySize += central.length + filename.length;
  }

  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50, 0);
  end.writeUInt16LE(files.length, 8);
  end.writeUInt16LE(files.length, 10);
  end.writeUInt32LE(directorySize, 12);
  end.writeUInt32LE(offset, 16);
  return new Uint8Array(Buffer.concat([...entries, ...directory, end]));
}

async function signManifest(config: WalletPassConfig, manifest: Buffer): Promise<Uint8Array> {
  if (!("certP12" in config)) {
    return signWithPEM(config, manifest, config.certFile, config.keyFile, config.keyPassphrase);
  }
  const dir = await mkdtemp(join(tmpdir(), "links-wallet-"));
  try {
    const path = join(dir, "signer.pem");
    const input = Buffer.from(config.certP12, "base64");
    await writeFile(path, "", { mode: 0o600, flag: "wx" });
    const extract = (options: string[]) => Bun.spawn([
      "openssl", "pkcs12", ...options, "-clcerts", "-nodes",
      "-passin", "env:WALLET_PASS_CERT_PASSWORD", "-out", path,
    ], {
      env: { PATH: process.env.PATH, WALLET_PASS_CERT_PASSWORD: config.certPassword },
      stdin: input, stdout: "ignore", stderr: "ignore", timeout: 10_000,
    }).exited;
    if (await extract([]) !== 0 && await extract(["-legacy"]) !== 0) {
      throw new Error("Could not extract the Wallet signing certificate and key.");
    }
    return await signWithPEM(config, manifest, path, path, "");
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
}

async function signWithPEM(config: WalletPassConfig, manifest: Buffer, certFile: string, keyFile: string, keyPassphrase: string) {
  const signer = Bun.spawn([
    "openssl", "smime", "-binary", "-sign", "-certfile", config.wwdrCertFile,
    "-signer", certFile, "-inkey", keyFile, "-outform", "DER",
    "-passin", "env:WALLET_PASS_KEY_PASSPHRASE",
  ], {
    env: { PATH: process.env.PATH, WALLET_PASS_KEY_PASSPHRASE: keyPassphrase },
    stdin: manifest,
    stdout: "pipe",
    stderr: "ignore",
    timeout: 10_000,
  });
  const [signature, exitCode] = await Promise.all([new Response(signer.stdout).arrayBuffer(), signer.exited]);
  if (exitCode !== 0 || !signature.byteLength) throw new Error(`Could not sign the Wallet invite pass (OpenSSL exit ${exitCode}).`);
  return new Uint8Array(signature);
}

export async function generateInvitePass(config: WalletPassConfig, opts: {
  userId: string;
  userName: string;
  inviteUrl: string;
  iconPng: Uint8Array;
}): Promise<Uint8Array<ArrayBuffer>> {
  const barcode = {
    format: "PKBarcodeFormatQR",
    message: opts.inviteUrl,
    messageEncoding: "iso-8859-1",
    altText: "Scan to join Links",
  };
  const pass = {
    formatVersion: 1,
    passTypeIdentifier: config.passTypeId,
    teamIdentifier: config.teamId,
    serialNumber: `invite-${opts.userId}`,
    organizationName: "Links",
    description: "Links Invite Pass",
    logoText: "Links",
    foregroundColor: "rgb(255, 255, 255)",
    backgroundColor: "rgb(24, 24, 27)",
    labelColor: "rgb(161, 161, 170)",
    generic: {
      primaryFields: [{ key: "inviter", label: "INVITED BY", value: opts.userName }],
      secondaryFields: [{ key: "info", label: "HOW IT WORKS", value: `Scan to join Links and chat with ${opts.userName}` }],
    },
    barcode,
    barcodes: [barcode],
  };
  const files: PassFile[] = [
    ["pass.json", Buffer.from(JSON.stringify(pass))],
    ["icon.png", opts.iconPng],
    ["icon@2x.png", opts.iconPng],
    ["logo.png", opts.iconPng],
    ["logo@2x.png", opts.iconPng],
  ];
  const manifest = Buffer.from(JSON.stringify(Object.fromEntries(files.map(([name, data]) =>
    [name, new Bun.CryptoHasher("sha1").update(data).digest("hex")],
  ))));
  const signature = await signManifest(config, manifest);
  return zip([...files, ["manifest.json", manifest], ["signature", signature]]);
}

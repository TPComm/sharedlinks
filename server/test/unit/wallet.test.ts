import { expect, test } from "bun:test";
import { createHash } from "node:crypto";
import { join } from "node:path";
import { configFromEnv } from "../../src/config.ts";
import { generateInvitePass } from "../../src/wallet.ts";
import { unzipPass, walletEnv } from "../wallet-fixtures.ts";
import { PNG, tempDir } from "./helpers.ts";

async function verifySignature(dir: string) {
  const verify = Bun.spawnSync(["openssl", "smime", "-verify", "-binary", "-inform", "DER",
    "-CAfile", "wwdr.pem", "-content", "manifest.json", "-in", "signature"], { cwd: dir });
  expect(verify.exitCode, verify.stderr.toString()).toBe(0);
  expect(verify.stdout).toEqual(Buffer.from(await Bun.file(join(dir, "manifest.json")).bytes()));
}

test("configures Wallet only with all signing settings and falls back to the APNs team", () => {
  const env = {
    WALLET_PASS_TYPE_ID: "pass.com.example.links.invite",
    APNS_TEAM_ID: "APNS123456",
    WALLET_PASS_CERT_FILE: "./signer.pem",
    WALLET_PASS_KEY_FILE: "./signer.key",
    WALLET_WWDR_CERT_FILE: "./wwdr.pem",
  };
  expect(configFromEnv(env).walletPass).toEqual({
    passTypeId: env.WALLET_PASS_TYPE_ID, teamId: env.APNS_TEAM_ID,
    certFile: join(process.cwd(), "signer.pem"), keyFile: join(process.cwd(), "signer.key"),
    wwdrCertFile: join(process.cwd(), "wwdr.pem"), keyPassphrase: "",
  });
  expect(configFromEnv({ ...env, WALLET_TEAM_ID: "WALLETTEAM" }).walletPass?.teamId).toBe("WALLETTEAM");
  for (const key of Object.keys(env)) {
    expect(configFromEnv({ ...env, [key]: "" }).walletPass).toBeNull();
  }
});

test("packages the QR pass and verifies its manifest and detached signature", async () => {
  const { dir, cleanup } = tempDir();
  try {
    const env = walletEnv(dir);
    const config = configFromEnv(env).walletPass!;
    const inviteUrl = "https://links.example.com/invite/friend";
    const opts = { userId: "user_123", userName: "Zoë", inviteUrl, iconPng: PNG };
    const pass = await generateInvitePass(config, opts);
    const path = join(dir, "invite.pkpass");
    await Bun.write(path, pass);
    unzipPass(dir, path, "-o");
    const barcode = { format: "PKBarcodeFormatQR", message: inviteUrl, messageEncoding: "iso-8859-1", altText: "Scan to join Links" };
    expect(await Bun.file(join(dir, "pass.json")).json()).toMatchObject({
      formatVersion: 1, passTypeIdentifier: config.passTypeId, teamIdentifier: config.teamId,
      serialNumber: "invite-user_123", organizationName: "Links", barcode, barcodes: [barcode],
      generic: { primaryFields: [{ key: "inviter", label: "INVITED BY", value: "Zoë" }] },
    });
    const names = ["pass.json", "icon.png", "icon@2x.png", "logo.png", "logo@2x.png"];
    expect(unzipPass(dir, path, "-Z1").toString().trim().split("\n").sort()).toEqual([...names, "manifest.json", "signature"].sort());
    const manifest = await Bun.file(join(dir, "manifest.json")).json();
    expect(manifest).toEqual(Object.fromEntries(await Promise.all(names.map(async (name) => [
      name, createHash("sha1").update(await Bun.file(join(dir, name)).bytes()).digest("hex"),
    ]))));
    await verifySignature(dir);
    const badConfig = configFromEnv({ ...env, WALLET_PASS_KEY_PASSPHRASE: "wrong" }).walletPass!;
    await expect(generateInvitePass(badConfig, opts)).rejects.toThrow("Could not sign");
  } finally {
    cleanup();
  }
});

test("signs passes from a PKCS#12 bundle supplied through the environment", async () => {
  const { dir, cleanup } = tempDir();
  try {
    const { WALLET_PASS_CERT_FILE, WALLET_PASS_KEY_FILE, WALLET_PASS_KEY_PASSPHRASE, ...env } = walletEnv(dir);
    const password = "test PKCS#12 password";
    const exported = Bun.spawnSync(["openssl", "pkcs12", "-export",
      "-in", WALLET_PASS_CERT_FILE, "-inkey", WALLET_PASS_KEY_FILE,
      "-passin", `pass:${WALLET_PASS_KEY_PASSPHRASE}`, "-passout", `pass:${password}`], { cwd: dir });
    expect(exported.exitCode, exported.stderr.toString()).toBe(0);
    const p12Env = { ...env, WALLET_PASS_CERT_P12: exported.stdout.toString("base64"), WALLET_PASS_CERT_PASSWORD: password };
    const config = configFromEnv(p12Env).walletPass!;
    expect(configFromEnv({ ...p12Env, WALLET_PASS_CERT_P12: "" }).walletPass).toBeNull();
    const opts = { userId: "user_123", userName: "Links User", inviteUrl: "https://links.example.com/invite/friend", iconPng: PNG };
    const path = join(dir, "invite.pkpass");
    await Bun.write(path, await generateInvitePass(config, opts));
    unzipPass(dir, path, "-o");
    await verifySignature(dir);
    const wrongPassword = configFromEnv({ ...p12Env, WALLET_PASS_CERT_PASSWORD: "wrong" }).walletPass!;
    await expect(generateInvitePass(wrongPassword, opts)).rejects.toThrow("Could not extract");
  } finally {
    cleanup();
  }
});

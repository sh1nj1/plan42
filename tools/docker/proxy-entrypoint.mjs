import { existsSync, readFileSync, rmSync } from "node:fs";

const tokenPath = "/gateway/registration-token";
const credentialPath = process.env.TUNNEL_CREDENTIAL_FILE;

if (existsSync(tokenPath)) {
  process.env.COLLAVRE_REGISTRATION_TOKEN = readFileSync(tokenPath, "utf8").trim();

  // The proxy persists the credential atomically after registration.
  const cleanup = setInterval(() => {
    if (existsSync(credentialPath)) {
      rmSync(tokenPath, { force: true });
      clearInterval(cleanup);
    }
  }, 1000);
  cleanup.unref();
}

await import("/usr/local/lib/node_modules/cli-openai-proxy/dist/server/standalone.js");

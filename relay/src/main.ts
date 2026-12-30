import { startRelay } from "./relay";

const log = (line: string) => console.log(`${new Date().toISOString()} ${line}`);
const die = (reason: string): never => {
  console.error(reason);
  process.exit(1);
};

const secret = process.env.ERA_RELAY_SECRET ?? "";
if (secret.length < 24) die("ERA_RELAY_SECRET is missing or shorter than 24 characters");
const port = Number(process.env.PORT || 8787);
if (!Number.isInteger(port) || port < 0 || port > 65535) die("PORT is not a valid port");
const dataDir = process.env.ERA_DATA_DIR || "./data";

process.umask(0o077);
let relay: ReturnType<typeof startRelay>;
try {
  relay = startRelay({ secret, port, dataDir, trustProxy: process.env.ERA_TRUST_PROXY === "1", log });
} catch (e) {
  const code = (e as { code?: string }).code ?? "";
  if (code.startsWith("SQLITE_BUSY")) die(`${dataDir} is in use by another relay process`);
  if (code === "EADDRINUSE") die(`port ${port} is already in use`);
  die(`cannot start with data folder ${dataDir}: ${(e as Error).message}`);
}
log(`listening port=${relay!.port}`);

for (const signal of ["SIGTERM", "SIGINT"] as const) {
  process.on(signal, async () => {
    log("stopping");
    await relay.stop();
    log("stopped");
    process.exit(0);
  });
}

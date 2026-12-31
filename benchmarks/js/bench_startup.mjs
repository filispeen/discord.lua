import { emitResult, nowNs, nsToMs, readMemoryMb } from './common.mjs';

const t0 = nowNs();
const discord = await import('discord.js');
const tImport = nowNs();

const { Client, Collection, Events, GatewayIntentBits, version } = discord;

const client = new Client({
  intents: [
    GatewayIntentBits.Guilds,
    GatewayIntentBits.GuildMessages,
    GatewayIntentBits.MessageContent,
  ],
});

const commands = new Collection();
for (let i = 0; i < 10; i += 1) {
  commands.set(`cmd_${i}`, () => {});
}

for (const ev of [
  Events.ClientReady,
  Events.MessageCreate,
  Events.GuildCreate,
  Events.GuildDelete,
  Events.InteractionCreate,
]) {
  client.on(ev, () => {});
}

const tInit = nowNs();
const mem = readMemoryMb();

emitResult({
  target: 'js',
  suite: 'startup',
  library_version: version ?? 'unknown',
  runtime_version: `Node.js ${process.version}`,
  import_ms: Number(nsToMs(tImport - t0).toFixed(3)),
  init_ms: Number(nsToMs(tInit - tImport).toFixed(3)),
  in_process_total_ms: Number(nsToMs(tInit - t0).toFixed(3)),
  baseline_rss_mb: mem.rss_mb,
  peak_rss_mb: mem.peak_rss_mb,
});

client.destroy();
process.exit(0);

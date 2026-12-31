import {
  Client,
  Events,
  GatewayIntentBits,
  Options,
  version,
} from 'discord.js';
import {
  emitResult,
  getEnvInt,
  nowNs,
  nsToMs,
  readMemoryMb,
  stripV10,
} from './common.mjs';

const httpBase = (process.env.BENCH_HTTP_BASE ?? '').replace(/\/+$/, '');
if (!httpBase) {
  throw new Error('BENCH_HTTP_BASE environment variable is required');
}

const parsedUrl = new URL(httpBase);
const httpOrigin = parsedUrl.origin;
const apiRoot = stripV10(httpBase);

const expectedGuilds = getEnvInt('BENCH_GUILDS', 5);
const expectedMessages = getEnvInt('BENCH_MESSAGES', 5000);
const cacheMode = (process.env.BENCH_CACHE_MODE ?? 'aligned').trim().toLowerCase();
const messageCacheLimit = getEnvInt('BENCH_MESSAGE_CACHE', 1000);

const clientOptions = {
  intents: [
    GatewayIntentBits.Guilds,
    GatewayIntentBits.GuildMembers,
    GatewayIntentBits.GuildMessages,
    GatewayIntentBits.MessageContent,
  ],
  rest: {
    api: apiRoot,
    version: '10',
  },
};

if (cacheMode === 'aligned') {
  clientOptions.makeCache = Options.cacheWithLimits({
    ...Options.DefaultMakeCacheSettings,
    MessageManager: messageCacheLimit,
  });
}

const client = new Client(clientOptions);

let guildCount = 0;
let msgCount = 0;
let readyDone = false;
let burstDone = false;
let tStart = 0n;
let tGuildDone = 0n;
let tBurstStart = 0n;
let tBurstEnd = 0n;
let lookupOpsPerSec = 0;
let cacheRssMb = 0;

let resolveFinish;
const finishPromise = new Promise((resolve) => {
  resolveFinish = resolve;
});

async function onAllGuildsReady() {
  if (readyDone) return;
  readyDone = true;
  tGuildDone = nowNs();
  guildCount = client.guilds.cache.size;

  const samplePairs = [];
  for (const guild of client.guilds.cache.values()) {
    const chId = guild.channels.cache.firstKey();
    const memId = guild.members.cache.firstKey();
    samplePairs.push([guild.id, chId, memId]);
  }

  const lookups = 10_000;
  if (samplePairs.length > 0) {
    const tLk0 = nowNs();
    const len = samplePairs.length;
    for (let i = 0; i < lookups; i += 1) {
      const [gid, cid, mid] = samplePairs[i % len];
      const g = client.guilds.cache.get(gid);
      if (g) {
        if (cid) g.channels.cache.get(cid);
        if (mid) g.members.cache.get(mid);
      }
    }
    const tLk1 = nowNs();
    const sec = Math.max(Number(tLk1 - tLk0) / 1_000_000_000, 1e-9);
    lookupOpsPerSec = Number(((lookups * 3) / sec).toFixed(1));
  }

  if (typeof global.gc === 'function') global.gc();
  cacheRssMb = readMemoryMb().rss_mb;

  if (expectedMessages > 0) {
    tBurstStart = nowNs();
    const res = await fetch(`${httpOrigin}/bench/start-messages`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: '{}',
    });
    if (!res.ok) {
      throw new Error(`start-messages failed with HTTP ${res.status}`);
    }
  } else {
    tBurstStart = nowNs();
    tBurstEnd = tBurstStart;
    burstDone = true;
    resolveFinish();
  }
}

client.once(Events.ClientReady, () => {
  onAllGuildsReady().catch((err) => {
    console.error(err);
    client.destroy();
    process.exit(1);
  });
});

client.on(Events.MessageCreate, () => {
  if (!readyDone || burstDone) return;
  msgCount += 1;
  if (msgCount >= expectedMessages) {
    burstDone = true;
    tBurstEnd = nowNs();
    resolveFinish();
  }
});

const timeoutId = setTimeout(() => {
  console.error(`Gateway benchmark timed out (guilds=${guildCount}, messages=${msgCount})`);
  client.destroy();
  process.exit(1);
}, 60_000);

tStart = nowNs();
await client.login('BENCH_FAKE_TOKEN');
await finishPromise;
clearTimeout(timeoutId);

const postMem = readMemoryMb();
const guildIngestMs = tGuildDone > 0n ? nsToMs(tGuildDone - tStart) : 0;
const messageBurstMs = tBurstEnd > tBurstStart ? nsToMs(tBurstEnd - tBurstStart) : 0;
const throughput =
  expectedMessages > 0 && messageBurstMs > 0
    ? expectedMessages / Math.max(messageBurstMs / 1000, 1e-9)
    : 0;

let channelsCached = 0;
let membersCached = 0;
for (const guild of client.guilds.cache.values()) {
  channelsCached += guild.channels.cache.size;
  membersCached += guild.members.cache.size;
}

emitResult({
  target: 'js',
  suite: 'gateway',
  library_version: version ?? 'unknown',
  runtime_version: `Node.js ${process.version}`,
  cache_mode: cacheMode,
  message_cache_limit: cacheMode === 'aligned' ? messageCacheLimit : 200,
  transport: 'json',
  guilds_expected: expectedGuilds,
  guilds_cached: guildCount,
  channels_cached: channelsCached,
  members_cached: membersCached,
  messages_expected: expectedMessages,
  messages_received: msgCount,
  guild_ingest_ms: Number(guildIngestMs.toFixed(3)),
  cache_lookup_ops_per_sec: lookupOpsPerSec,
  cache_rss_mb: cacheRssMb,
  message_burst_ms: Number(messageBurstMs.toFixed(3)),
  message_throughput_eps: Number(throughput.toFixed(1)),
  post_burst_rss_mb: postMem.rss_mb,
  peak_rss_mb: postMem.peak_rss_mb,
});

client.destroy();
process.exit(0);

import { Client, Events, GatewayIntentBits, Routes, version } from 'discord.js';
import { emitResult, getToken, nowNs, nsToMs, readMemoryMb } from './common.mjs';

function median(values) {
  const sorted = [...values].sort((a, b) => a - b);
  const mid = Math.floor(sorted.length / 2);
  return sorted.length % 2 === 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid];
}

function percentile(values, pct) {
  if (values.length === 0) return 0;
  const sorted = [...values].sort((a, b) => a - b);
  const idx = Math.min(sorted.length - 1, Math.max(0, Math.ceil((pct / 100) * sorted.length) - 1));
  return sorted[idx];
}

const token = getToken();
if (!token) {
  emitResult({
    target: 'js',
    suite: 'live',
    error: 'DISCORD_BOT_TOKEN (or DISCORD_BOT_TOKEN_RAW) is not set',
  });
  process.exit(1);
}

const client = new Client({
  intents: [GatewayIntentBits.Guilds, GatewayIntentBits.GuildMessages],
});

let tReady = 0n;
const tStart = nowNs();

const done = new Promise((resolve, reject) => {
  const timeout = setTimeout(() => reject(new Error('Live benchmark timed out')), 30_000);
  client.once(Events.ClientReady, async () => {
    try {
      tReady = nowNs();
      await new Promise((r) => setTimeout(r, 2000));

      const restSamplesMs = [];
      for (let i = 0; i < 5; i += 1) {
        const r0 = nowNs();
        await client.rest.get(Routes.user());
        restSamplesMs.push(nsToMs(nowNs() - r0));
      }

      const mem = readMemoryMb();
      const channelsCached = client.guilds.cache.reduce((sum, g) => sum + g.channels.cache.size, 0);
      const ping = Number.isFinite(client.ws.ping) && client.ws.ping >= 0 ? Number(client.ws.ping.toFixed(3)) : null;

      clearTimeout(timeout);
      resolve({
        target: 'js',
        suite: 'live',
        library_version: version ?? 'unknown',
        runtime_version: `Node.js ${process.version}`,
        connect_to_ready_ms: Number(nsToMs(tReady - tStart).toFixed(3)),
        ready_rss_mb: mem.rss_mb,
        peak_rss_mb: mem.peak_rss_mb,
        guilds_cached: client.guilds.cache.size,
        channels_cached: channelsCached,
        gateway_ping_ms: ping,
        rest_me_median_ms: Number(median(restSamplesMs).toFixed(3)),
        rest_me_p95_ms: Number(percentile(restSamplesMs, 95).toFixed(3)),
        rest_me_samples_ms: restSamplesMs.map((v) => Number(v.toFixed(3))),
      });
    } catch (err) {
      clearTimeout(timeout);
      reject(err);
    }
  });
});

await client.login(token);
const payload = await done;
client.destroy();
emitResult(payload);
process.exit(0);

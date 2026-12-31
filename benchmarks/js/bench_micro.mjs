import {
  ActionRowBuilder,
  ButtonBuilder,
  ButtonStyle,
  Client,
  Collection,
  EmbedBuilder,
  GatewayIntentBits,
  REST,
  Routes,
  StringSelectMenuBuilder,
  StringSelectMenuOptionBuilder,
  version,
} from 'discord.js';
import {
  emitResult,
  getEnvFloat,
  nowNs,
  nsToMs,
  readMemoryMb,
  sampleGuildPayload,
  sampleMessagePayload,
  stripV10,
} from './common.mjs';

function metric(iterations, elapsedNs, extra = {}) {
  const totalMs = nsToMs(elapsedNs);
  const opsPerSec = iterations / Math.max(Number(elapsedNs) / 1_000_000_000, 1e-9);
  const avgUs = (Number(elapsedNs) / 1000) / Math.max(iterations, 1);
  return {
    iterations,
    total_ms: Number(totalMs.toFixed(3)),
    ops_per_sec: Number(opsPerSec.toFixed(1)),
    avg_us: Number(avgUs.toFixed(3)),
    ...extra,
  };
}

const scale = Math.max(0.05, getEnvFloat('BENCH_MICRO_SCALE', 1.0));
const embedIters = Math.max(50, Math.floor(10_000 * scale));
const uiIters = Math.max(50, Math.floor(5_000 * scale));
const parseIters = Math.max(50, Math.floor(10_000 * scale));
const dispatchIters = Math.max(50, Math.floor(5_000 * scale));
const restSeqIters = Math.max(10, Math.floor(200 * scale));
const restConcIters = Math.max(10, Math.floor(200 * scale));

const results = {};

// 1. Embed build + JSON serialize
let t0 = nowNs();
let lastBytes = 0;
for (let i = 0; i < embedIters; i += 1) {
  const embed = new EmbedBuilder()
    .setTitle(`Benchmark Embed ${i}`)
    .setDescription('Comparing Embed builder and JSON serialization overhead.')
    .setURL('https://example.com/bench')
    .setColor(0x5865f2)
    .setAuthor({
      name: 'BenchAuthor',
      url: 'https://example.com',
      iconURL: 'https://example.com/icon.png',
    })
    .setFooter({
      text: 'Benchmark footer',
      iconURL: 'https://example.com/footer.png',
    })
    .setThumbnail('https://example.com/thumb.png')
    .setImage('https://example.com/image.png');
  for (let f = 0; f < 5; f += 1) {
    embed.addFields({ name: `Field ${f}`, value: `Value ${f}`, inline: f % 2 === 0 });
  }
  lastBytes = JSON.stringify(embed.toJSON()).length;
}
results.embed_build_serialize = metric(embedIters, nowNs() - t0, { last_bytes: lastBytes });

// 2. UI components (Buttons + Select) build + JSON serialize
t0 = nowNs();
for (let i = 0; i < uiIters; i += 1) {
  const btnRow = new ActionRowBuilder().addComponents(
    new ButtonBuilder()
      .setLabel('Primary')
      .setStyle(ButtonStyle.Primary)
      .setCustomId(`btn_p_${i}`),
    new ButtonBuilder()
      .setLabel('Secondary')
      .setStyle(ButtonStyle.Secondary)
      .setCustomId(`btn_s_${i}`),
    new ButtonBuilder()
      .setLabel('Docs')
      .setStyle(ButtonStyle.Link)
      .setURL('https://example.com/docs'),
  );
  const select = new StringSelectMenuBuilder()
    .setCustomId(`sel_${i}`)
    .setPlaceholder('Pick an option')
    .setMinValues(1)
    .setMaxValues(1)
    .addOptions(
      Array.from({ length: 5 }, (_, o) =>
        new StringSelectMenuOptionBuilder()
          .setLabel(`Option ${o}`)
          .setValue(`opt_${o}`)
          .setDescription(`Desc ${o}`),
      ),
    );
  const selRow = new ActionRowBuilder().addComponents(select);
  lastBytes = JSON.stringify([btnRow.toJSON(), selRow.toJSON()]).length;
}
results.ui_components_serialize = metric(uiIters, nowNs() - t0, { last_bytes: lastBytes });

// Seed a local Client/Guild/Channel for Message construction
const client = new Client({
  intents: [
    GatewayIntentBits.Guilds,
    GatewayIntentBits.GuildMessages,
    GatewayIntentBits.MessageContent,
  ],
});
const guildData = sampleGuildPayload();
const guild = client.guilds._add(guildData, true);
for (const chData of guildData.channels) {
  client.channels._add(chData, guild, { cache: true });
}
const channel = client.channels.cache.get('300000000000000000');

// 3. Raw JSON -> Message model parse
const rawMsgJson = JSON.stringify(sampleMessagePayload('Hello benchmark world!'));
t0 = nowNs();
for (let i = 0; i < parseIters; i += 1) {
  const parsed = JSON.parse(rawMsgJson);
  const msg = channel.messages._add(parsed, false);
  void msg.content;
}
results.model_parse_message = metric(parseIters, nowNs() - t0);

// 4. Idiomatic prefix command router (discord.js has no built-in prefix command framework)
const prefix = '!';
const commands = new Collection();
let dispatchHits = 0;
for (let i = 0; i < 20; i += 1) {
  const name = i === 0 ? 'ping' : `cmd_${i}`;
  commands.set(name, () => {
    dispatchHits += 1;
  });
}

const cmdMsg = channel.messages._add(sampleMessagePayload('!ping arg1 arg2'), false);
t0 = nowNs();
for (let i = 0; i < dispatchIters; i += 1) {
  if (!cmdMsg.author.bot && cmdMsg.content.startsWith(prefix)) {
    const rest = cmdMsg.content.slice(prefix.length).trim();
    const parts = rest.split(/\s+/);
    const cmdName = parts.shift();
    const handler = cmdName ? commands.get(cmdName) : undefined;
    if (handler) handler(cmdMsg, parts);
  }
}
results.prefix_command_dispatch = metric(dispatchIters, nowNs() - t0, {
  invoked: dispatchHits,
  note: 'idiomatic manual Collection router (no built-in prefix framework)',
});

// 5. Mock REST throughput + 429 retry recovery
const httpBase = (process.env.BENCH_HTTP_BASE ?? '').replace(/\/+$/, '');
if (httpBase) {
  const apiRoot = stripV10(httpBase);
  const rest = new REST({ version: '10', api: apiRoot }).setToken('BENCH_FAKE_TOKEN');
  const channelIds = Array.from({ length: 10 }, (_, i) => String(300_000_000_000_000_000n + BigInt(i)));

  // 429 retry-after recovery BEFORE throughput bursts so global 50 req/s bucket is fresh
  t0 = nowNs();
  const rlResp = await rest.post(Routes.channelMessages('429000'), { body: { content: 'retry-test' } });
  const rlElapsedMs = nsToMs(nowNs() - t0);
  results.rest_429_recovery = {
    ok: Boolean(rlResp && typeof rlResp === 'object' && 'id' in rlResp),
    elapsed_ms: Number(rlElapsedMs.toFixed(3)),
  };

  // Sequential
  t0 = nowNs();
  for (let i = 0; i < restSeqIters; i += 1) {
    const chId = channelIds[i % channelIds.length];
    await rest.post(Routes.channelMessages(chId), { body: { content: 'bench' } });
  }
  results.rest_sequential = metric(restSeqIters, nowNs() - t0);

  // Concurrent (concurrency=10 across 10 channels)
  const concurrency = 10;
  let nextIdx = 0;
  async function worker() {
    while (true) {
      const idx = nextIdx;
      nextIdx += 1;
      if (idx >= restConcIters) break;
      const chId = channelIds[idx % channelIds.length];
      await rest.post(Routes.channelMessages(chId), { body: { content: 'bench' } });
    }
  }
  t0 = nowNs();
  await Promise.all(Array.from({ length: concurrency }, () => worker()));
  results.rest_concurrent = metric(restConcIters, nowNs() - t0, { concurrency });
}

const mem = readMemoryMb();
emitResult({
  target: 'js',
  suite: 'micro',
  library_version: version ?? 'unknown',
  runtime_version: `Node.js ${process.version}`,
  scale,
  metrics: results,
  rss_mb: mem.rss_mb,
  peak_rss_mb: mem.peak_rss_mb,
});

client.destroy();
process.exit(0);

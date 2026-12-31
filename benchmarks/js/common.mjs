import fs from 'node:fs';

export const BENCH_MARKER = 'BENCH_RESULT:';

export function nowNs() {
  return process.hrtime.bigint();
}

export function nsToMs(ns) {
  return Number(ns) / 1_000_000;
}

export function readMemoryMb() {
  let rssKb = process.memoryUsage().rss / 1024;
  let hwmKb = rssKb;
  try {
    const status = fs.readFileSync('/proc/self/status', 'utf8');
    for (const line of status.split('\n')) {
      if (line.startsWith('VmRSS:')) {
        rssKb = parseFloat(line.split(/\s+/)[1]);
      } else if (line.startsWith('VmHWM:')) {
        hwmKb = parseFloat(line.split(/\s+/)[1]);
      }
    }
  } catch {
    // Non-Linux fallback keeps process.memoryUsage().rss
  }
  return {
    rss_mb: Number((rssKb / 1024).toFixed(3)),
    peak_rss_mb: Number((Math.max(rssKb, hwmKb) / 1024).toFixed(3)),
  };
}

export function emitResult(payload) {
  process.stdout.write(`${BENCH_MARKER}${JSON.stringify(payload)}\n`);
}

export function stripV10(httpBase) {
  return httpBase.replace(/\/+$/, '').replace(/\/v10$/, '');
}

export function getEnvInt(name, fallback) {
  const raw = (process.env[name] ?? '').trim();
  return raw ? parseInt(raw, 10) : fallback;
}

export function getEnvFloat(name, fallback) {
  const raw = (process.env[name] ?? '').trim();
  return raw ? parseFloat(raw) : fallback;
}

export function getToken() {
  return process.env.DISCORD_BOT_TOKEN || process.env.DISCORD_BOT_TOKEN_RAW || '';
}

export function sampleMessagePayload(content = '!ping arg1 arg2') {
  return {
    id: '600000000000000001',
    type: 0,
    content,
    channel_id: '300000000000000000',
    guild_id: '200000000000000000',
    author: {
      id: '500000000000000001',
      username: 'bench_user',
      discriminator: '0',
      global_name: 'Bench User',
      avatar: null,
      bot: false,
      flags: 0,
      public_flags: 0,
    },
    member: {
      nick: null,
      avatar: null,
      roles: [],
      joined_at: '2026-01-01T00:00:00.000000+00:00',
      deaf: false,
      mute: false,
      flags: 0,
      pending: false,
    },
    attachments: [],
    embeds: [],
    mentions: [],
    mention_roles: [],
    pinned: false,
    mention_everyone: false,
    tts: false,
    timestamp: '2026-01-01T00:00:00.000000+00:00',
    edited_timestamp: null,
    flags: 0,
    components: [],
  };
}

export function sampleGuildPayload() {
  return {
    id: '200000000000000000',
    name: 'Benchmark Guild 0',
    icon: null,
    owner: false,
    owner_id: '500000000000000001',
    permissions: '104324673',
    region: 'us-east',
    afk_channel_id: null,
    afk_timeout: 300,
    verification_level: 0,
    default_message_notifications: 0,
    explicit_content_filter: 0,
    roles: [
      {
        id: '200000000000000000',
        name: '@everyone',
        color: 0,
        hoist: false,
        position: 0,
        permissions: '104324673',
        managed: false,
        mentionable: false,
        flags: 0,
      },
    ],
    emojis: [],
    features: [],
    mfa_level: 0,
    application_id: null,
    system_channel_id: '300000000000000000',
    system_channel_flags: 0,
    rules_channel_id: null,
    max_members: 250000,
    vanity_url_code: null,
    description: null,
    banner: null,
    premium_tier: 0,
    premium_subscription_count: 0,
    preferred_locale: 'en-US',
    public_updates_channel_id: null,
    nsfw_level: 0,
    stickers: [],
    premium_progress_bar_enabled: false,
    joined_at: '2026-01-01T00:00:00.000000+00:00',
    large: false,
    unavailable: false,
    member_count: 1,
    voice_states: [],
    members: [],
    channels: [
      {
        id: '300000000000000000',
        type: 0,
        guild_id: '200000000000000000',
        position: 0,
        permission_overwrites: [],
        name: 'bench-ch-0-0',
        topic: null,
        nsfw: false,
        last_message_id: null,
        rate_limit_per_user: 0,
        parent_id: null,
        flags: 0,
      },
    ],
    threads: [],
    presences: [],
    stage_instances: [],
    guild_scheduled_events: [],
  };
}

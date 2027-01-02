# Бенчмарк: discord.py vs discord.js vs discord.lua vs Discordia

Набір відтворюваних бенчмарків для порівняння **discord.py** (Python), **discord.js** (Node.js), **discord.lua** (Luvit / LuaJIT) та **Discordia** (Luvit / LuaJIT) за чотирма сценаріями:

1. **Холодний старт і базова пам'ять (`startup`)**: час завантаження модуля (`import_ms`), ініціалізація бота з 10 префікс-командами та 5 слухачами подій (`init_ms`), зовнішній wall-clock холодний старт (`total_cold_start_ms`), `RSS` та `Peak RSS` (`VmHWM`).
2. **Локальний mock Gateway (`gateway`)**: підключення до локального WebSocket/REST-сервера (`mock_server.py`), гідратація однакових `READY` + `GUILD_CREATE` пейлоадів, 10 000 звернень до кешу (`guilds` / `channels` / `members`), швидкісний потік `MESSAGE_CREATE` і споживання RAM до/після навантаження.
3. **Мікробенчмарки та mock REST (`micro`)**:
   - створення й серіалізація `Embed` у JSON (`10 000 × scale`);
   - створення й серіалізація UI-компонентів (`View` / `ActionRow`, 3 `Button` + `Select` з 5 опціями) у JSON (`5 000 × scale`) — *пропущено для Discordia, оскільки в ньому немає API компонентів/UI*;
   - парсинг сирого JSON у модель `Message` (`10 000 × scale`);
   - диспетчеризація префікс-команд `!ping arg1 arg2` серед 20 зареєстрованих команд (`5 000 × scale`);
   - HTTP REST-клієнт проти локального mock-сервера: послідовні `POST /channels/{id}/messages` (`200 × scale`), конкурентні з concurrency=10 по 10 каналах (`200 × scale`), а також автоматичне відновлення після `429 Too Many Requests` (`Retry-After: 0.05`).
4. **Живий Discord API (`live`, опціонально)**: час від старту до `READY`, `RSS`/`Peak RSS` після 2 с стабілізації, кількість закешованих серверів/каналів, `gateway ping` (якщо бібліотека надає) і 5× послідовних `GET /users/@me` (`median` та `p95`).

## Структура

```text
benchmarks/
├── fixtures.py           # Детерміновані Discord API v10 пейлоади (спільні для всіх мов)
├── mock_server.py        # Локальний mock REST (HTTP/1.1) + Gateway (RFC 6455 WS, plain JSON і zlib-stream)
├── run.py                # Єдиний оркестратор (тільки stdlib Python 3), звіти JSON + Markdown
├── README.md
├── python/
│   ├── requirements.txt
│   ├── common.py
│   ├── bench_startup.py
│   ├── bench_gateway.py
│   ├── bench_micro.py
│   └── bench_live.py
├── js/
│   ├── package.json
│   ├── common.mjs
│   ├── bench_startup.mjs
│   ├── bench_gateway.mjs
│   ├── bench_micro.mjs
│   └── bench_live.mjs
├── lua/
│   ├── common.lua
│   ├── bench_startup.lua
│   ├── bench_gateway.lua
│   ├── bench_micro.lua
│   └── bench_live.lua
└── discordia/
    ├── package.lua
    ├── common.lua
    ├── bench_startup.lua
    ├── bench_gateway.lua
    ├── bench_micro.lua
    └── bench_live.lua
```

## Вимоги та встановлення

### 1. discord.lua (Luvit)

Встановіть `luvit` / `lit` та залежності з кореня репозиторію:

```bash
# Якщо luvit ще не встановлено (приклад для Linux x64)
curl -fsSL https://github.com/luvit/lit/raw/master/get-lit.sh | sh
mkdir -p ~/.local/luvit
mv lit luvi luvit ~/.local/luvit/
export PATH="$HOME/.local/luvit:$PATH"

# Залежності discord.lua
lit install
```

### 2. Discordia (Luvit)

Потрібні ті самі `luvit` / `lit`:

```bash
(cd benchmarks/discordia && lit install)
```

### 3. discord.py

```bash
python3 -m venv benchmarks/python/.venv
benchmarks/python/.venv/bin/pip install -r benchmarks/python/requirements.txt
```

`run.py` автоматично знаходить `benchmarks/python/.venv/bin/python`.

### 4. discord.js

```bash
npm --prefix benchmarks/js install
```

Потрібен Node.js 18+ (рекомендовано 20/22+ через нативний `fetch`).

## Запуск

Усі команди запускаються з кореня репозиторію. Оркестратор `benchmarks/run.py` використовує лише стандартну бібліотеку Python 3.

### Повний локальний прогін (startup + gateway + micro)

```bash
python3 benchmarks/run.py
```

Результати виводяться в консоль у форматі Markdown-таблиць і зберігаються в:
- `benchmarks/results/latest.json`
- `benchmarks/results/latest.md`

### Окремі цілі або набори

```bash
# Тільки discord.lua та discord.py
python3 benchmarks/run.py --targets lua,python

# Тільки gateway та micro
python3 benchmarks/run.py --suites gateway,micro

# Збільшене навантаження на Gateway
python3 benchmarks/run.py \
  --guilds 20 \
  --channels-per-guild 30 \
  --roles-per-guild 20 \
  --members-per-guild 500 \
  --messages 20000

# Порівняння кеш-політик "з коробки" замість вирівняного ліміту 1000 повідомлень
python3 benchmarks/run.py --cache-mode default

# Швидкий димовий прогін мікробенчмарків (10% ітерацій)
python3 benchmarks/run.py --suites micro --micro-scale 0.1
```

### Живий тест проти реального Discord API

Запускається лише явно через `--include-live` або `--suites live`. Токен передається через змінну оточення `DISCORD_BOT_TOKEN` (або `DISCORD_BOT_TOKEN_RAW`) і ніколи не виводиться в логи чи звіти:

```bash
DISCORD_BOT_TOKEN="your_bot_token" python3 benchmarks/run.py --suites live
# або разом з локальними наборами:
DISCORD_BOT_TOKEN="your_bot_token" python3 benchmarks/run.py --include-live
```

### Ручний запуск окремого mock-сервера

Для налагодження можна підняти `mock_server.py` окремо:

```bash
python3 benchmarks/mock_server.py --http-port 18080 --ws-port 18081 --guilds 5 --messages 5000
```

Сервер друкує JSON із адресами (`http_origin`, `http_api_root`, `http_base_v10`, `ws_url`).

## Запуск у GitHub Actions

Додано workflow [.github/workflows/benchmark.yml](../.github/workflows/benchmark.yml), який **запускається лише вручну** (`workflow_dispatch`) на `ubuntu-24.04` і підтримує два режими (`execution_mode`):

- **`sync` (за замовчуванням):** усі таргети виконуються послідовно в одному job'і на одній і тій самій VM (гарантовано однаковий CPU).
- **`parallel`:** кожен таргет виконується в окремому matrix-job'і (`strategy.matrix.target`) на власній VM (~3× швидше), після чого окремий job `Merge & normalize results` об'єднує результати та будує секцію **CPU-Normalized Comparison (Estimated)**.

В обох режимах у звіті **завжди виводиться точна модель CPU** (плюс `Ref CPU Score` із таблиці відомих Azure CPU та живий `Live Calib Score` — короткий однопотоковий тест ALU + JSON + zlib/SHA-256).

### Як працює орієнтовна нормалізація CPU у режимі `parallel`

- Якщо всі раннери мають відому модель CPU у `CPU_BENCHMARK_TABLE` і моделі відрізняються — береться відносний однопотоковий бал (`AMD EPYC 7763 = 100.0`).
- Якщо модель невідома (або CPU однакові, але можливий тротлінг частоти) — береться `Live Calib Score`.
- Опорним балом є найшвидший раннер (`S_ref = max(scores)`):
  - для затримок (мс): `normalized = raw × (S_target / S_ref)`
  - для пропускної здатності (`ops/s`, `ev/s`, `req/s`): `normalized = raw × (S_ref / S_target)`
- Це **приблизна математична оцінка** лише для CPU-залежних метрик (RSS/RAM і мережева затримка не перераховуються).

### Порядок запуску

1. Відкрийте вкладку **Actions → Benchmark → Run workflow**.
2. Оберіть `execution_mode` (`sync` або `parallel`) і за потреби змініть параметри (`targets` — `all` або `python,js,lua,discordia`, `suites`, `include_live`, `cache_mode`, `startup_runs`, `guilds`, `members_per_guild`, `messages`, `micro_scale`).
3. Після завершення Markdown-таблиця автоматично публікується в **Job Summary** (`$GITHUB_STEP_SUMMARY`), а файли `latest.json` та `latest.md` завантажуються як артефакт `benchmark-results-<mode>-<run_number>` (зберігається 30 днів).

Для режиму `include_live: true` додайте секрет репозиторію `DISCORD_BOT_TOKEN` у **Settings → Secrets and variables → Actions**.

## Методологія та чесність порівняння

- **Однакові вхідні дані**: `fixtures.py` генерує детерміновані Discord API v10 об'єкти (із порожніми `private_channels`/`relationships`/`presences` для сумісності з Discordia v8 `READY`). `mock_server.py` серіалізує `GUILD_CREATE` та `MESSAGE_CREATE` один раз і віддає ідентичні байти всім чотирьом бібліотекам.
- **Стиснення WebSocket (`zlib-stream`)**: `discord.py` за замовчуванням підключається з `?compress=zlib-stream`, тоді як `discord.js`, `discord.lua` та `Discordia` використовують нестиснутий JSON. `mock_server.py` підтримує обидва режими прозоро (`zlib.compressobj(level=1)` + `Z_SYNC_FLUSH` для `discord.py`), але в таблиці `gateway` явно вказано колонку `Transport`, щоб цю різницю було видно.
- **Кешування повідомлень**: у режимі `--cache-mode aligned` (за замовчуванням) ліміт кешу повідомлень вирівнюється до `--message-cache` (1000) для `discord.py`, `discord.js` та `discord.lua` (`max_messages`, `Options.cacheWithLimits`, `MessageStore.new(limit)`). `Discordia` використовує `WeakCache` без фіксованого числового ліміту (повідомлення можуть вивантажуватися GC під час burst-тесту). У режимі `--cache-mode default` бібліотеки використовують власні типові значення (`1000` / `200` / `10000`).
- **Особливості `Discordia` (v2.13.1)**:
  - HTTP-запити перенаправляються з `https://discord.com/api/v8` на `mock_server.py` через `install_http_redirect()` перед `require("discordia")`.
  - Для чесного вимірювання HTTP RTT/throughput виставлено `routeDelay = 0` (типовий для Discordia `250 ms` per-route sleep вимірював би лише затримку м'ютекса).
  - У `bench_micro.lua` немає UI/Components builder API (метрика пропущена), `Embed` будується як звичайна Lua-таблиця, а префікс-команди маршрутизуються ручним табличним роутером із розбиттям аргументів.
  - Discordia v2.13.1 очікує `retry_after` у мілісекундах (API v8), тому `retry_after: 0.05` із mock-сервера v10 сприймається як ~0.05 мс замість 50 мс — це явно зазначається в секції `Notes` звіту.
- **Синхронізація фази `MESSAGE_CREATE`**: потік повідомлень запускається лише після явного `POST /bench/start-messages`, коли клієнт завершив гідратацію серверів і виміряв кеш-пошук. Це прибирає race conditions і розділяє час `guild_ingest_ms` від чистої пропускної здатності повідомлень.
- **Префікс-команди в `discord.js`**: оскільки `discord.js` v14 не має вбудованого фреймворку префікс-команд, `bench_micro.mjs` використовує ідіоматичний роутер на базі `Collection` (`startsWith` + `split` + `commands.get`). Це відображено в `note` у `latest.json` та в секції `Notes` звіту.
- **REST URL**: `discord.py` (`Route.BASE`) і `discord.lua` (`http.base_url`) отримують `http://127.0.0.1:<port>/api/v10`, а `discord.js` (`rest.api`) — `http://127.0.0.1:<port>/api` без `/v10`.
- **Вимірювання пам'яті**: на Linux зчитуються `VmRSS` і `VmHWM` із `/proc/self/status` (однаково для всіх чотирьох рантаймів). Для `discord.lua` і `Discordia` додатково записується `lua_heap_mb` (`collectgarbage("count")`).
- **Чому `live` обмежений легкими запитами**: щоб не впиратися в rate limits Discord API і мережевий джитер, живий режим міряє лише час підключення до `READY`, RSS, `gateway ping` та 5× `GET /users/@me`.

## Доступні прапорці `run.py`

| Прапорець | За замовчуванням | Опис |
| :--- | :--- | :--- |
| `--targets` | `all` | `all` (усі послідовно) або список через кому: `python,js,lua,discordia` |
| `--suites` | `startup,gateway,micro` | Набори тестів через кому |
| `--include-live` | `false` | Додати живий тест до обраних наборів |
| `--mode` | `sync` | Режим у метаданих звіту: `sync` або `parallel` |
| `--merge` | — | Директорія з частковими `**/latest.json` для об'єднання та CPU-нормалізації |
| `--startup-runs` | `5` | Кількість прогонів холодного старту |
| `--guilds` | `5` | Кількість mock-серверів (`GUILD_CREATE`) |
| `--channels-per-guild` | `20` | Кількість текстових каналів на сервер |
| `--roles-per-guild` | `15` | Кількість ролей на сервер (включно з `@everyone`) |
| `--members-per-guild` | `200` | Кількість учасників на сервер (+1 бот) |
| `--messages` | `5000` | Кількість `MESSAGE_CREATE` подій у burst-тесті |
| `--cache-mode` | `aligned` | `aligned` (рівний ліміт) або `default` |
| `--message-cache` | `1000` | Ліміт кешу повідомлень для режиму `aligned` |
| `--micro-scale` | `1.0` | Множник кількості ітерацій у `micro` |
| `--python-bin` | авто | Явний шлях до Python |
| `--node-bin` | авто | Явний шлях до Node.js |
| `--luvit-bin` | авто | Явний шлях до Luvit |
| `--output-dir` | `benchmarks/results` | Директорія для `latest.json` та `latest.md` |
| `--summary-file` | — | Шлях до файлу для дописування Markdown-звіту (наприклад, `$GITHUB_STEP_SUMMARY`) |

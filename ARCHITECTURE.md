# Архитектура LostCloud

LostCloud состоит из трёх частей в одном репозитории: Python-сервера (`backend/`), веб-клиента (`frontend/`) и нативного клиента для iOS/iPadOS (`ios/`). Все три части работают с единым HTTP API, одной схемой SQLite и совместимым движком локального поиска.

## Сервер (`backend/`)

- `backend/app.py` — композиция FastAPI (`create_app(data_dir, provider_module)` используется в тестах). При `LOSTCLOUD_EMBED_LIKES_ORDER=1` поднимает фоновый поток обновления порядка лайков внутри процесса сервера.
- `backend/storage.py` и `backend/schema.py` — SQLite в режиме WAL (`synchronous=FULL`, `PRAGMA mmap_size=67108864`), миграции, покрывающие индексы для каталога, прослушиваний и `run_tracks`, контекстный менеджер `Archive.connect()` с гарантированным закрытием соединений и атомарной проверкой путей.
- `backend/read_cache.py` — доменный кэш JSON-ответов (`catalog`, `status`, `listening`, `recommendations`, `sync`) с SQLite-триггерами ревизий, per-key `Future` singleflight и опциональной сериализацией через `orjson`. Записи прослушиваний не сбрасывают кэш каталога и статуса.
- `backend/sync.py` и `backend/likes.py` — `SyncService`: пакетная запись синхронизации, событийная публикация `current-download.json`, восстановление порядка лайков (`likes_position`, `liked_at`, `added_at`, `downloaded_at`) и безопасная очистка старых `existing`-строк `run_tracks` (сохраняются последние 10 завершённых запусков и все неуспешные/новые записи).
- `backend/provider.py` — изоляция `yt-dlp` и SoundCloud API v2: общий пул `requests.Session`, батч-проверка доступности по 50 ID с fallback на `yt-dlp`, поиск треков и исполнителей (`/api/search/tracks`, `/api/search/artists`), загрузка профилей исполнителей по треку и по ID (`/api/artists/by-track/:id`, `/api/artists/:id/tracks`).
- `backend/media.py` и `backend/equalizer.py` — выдача аудио с поддержкой HTTP `Range`, атомарное кэширование обложек, постоянный дисковый кэш + singleflight для огибающих амплитуды (`/api/levels/:id`), серверный 5-полосный AAC-эквалайзер с опциональным `LOSTCLOUD_EQ_FAST=1` (`-afterburner 0`).
- `backend/listening.py` и `backend/routes/listening.py` — учёт прослушиваний и агрегированная статистика за период (`days=7|30|90|all`) или календарный месяц (`month=YYYY-MM&tz=...`): дневная динамика, почасовая разбивка, топ треков и исполнителей, защита от битых дат до `2000-01-01 UTC`.
- `backend/routes/discovery.py`, `backend/routes/recommendations.py`, `backend/routes/soundcloud.py`, `backend/desktop.py` — локальные рекомендации, публичные миксы и открытие ссылок SoundCloud, опциональный OAuth PKCE с параллельной загрузкой разделов библиотеки (`SoundCloud.library()`).
- `backend/frontend.py` — раздача SPA (`no-store` для `index.html`, `sw.js` и изменяемых JSON; `public, max-age=31536000, immutable` для хэшированных Vite-ассетов) без HTML-fallback для неизвестных `/api/*`.

**Инварианты:** один процесс Uvicorn (синхронизация и кэш опираются на однопроцессные блокировки), удаление треков только по явному действию пользователя, локальные сохранения (`PUT /api/library/tracks/:id`, `local_only=1`) не удаляются и не переставляются синхронизацией.

## Веб-клиент (`frontend/`)

- `src/App.jsx` и `src/components/` — интерфейс библиотеки, виртуализованный список (`@tanstack/react-virtual`, `overscan: 12`), мини-плеер и полноэкранный плеер, офлайн-состояние, lazy-loading онлайн-модалок (`StatisticsOverlay`, `ArtistView`, `SettingsDialog`; `Equalizer` загружается eager для работы без сети).
- `src/lib/search-engine.js`, `src/search.js`, `src/workers/search.worker.js`, `src/hooks/useVisibleTracks.js` — чистый JS-поиск на биграммно-битовом индексе + 32-битном Myers Levenshtein с единым набором паритетных тестов с Swift (`tests/fixtures/search-parity.json`). Для каталогов > 2 000 треков выполняется в Web Worker с передачей индексов через transferable `Int32Array`.
- `src/lib/playback-clock.js` и `src/components/PlayerTimeline.jsx` — изолированные часы воспроизведения и троттлинг сохранения позиции в `localStorage`.
- `src/hooks/usePlayer*.js`, `src/media-session.js` — единый `<audio>` элемент, синхронное переключение трека внутри команд Media Session / свайпов, карусель на DOM-ref без лишних ререндеров.
- `src/lib/ascii-cloudscapes.js` и `src/lib/cloudscape/` — визуализация на Canvas с кэшированием строк, квантизацией шрифтов и O(N)-гистограммой огибающей.
- `src/lib/offline-db.ts`, `src/offline.ts`, `public/sw.js` — переиспользуемое соединение `IDBDatabase`, bounded 2-слотовый `Blob` LRU кэш с явной инвалидацией (`CACHE_INVALIDATE` / `CACHE_CLEAR`), строгий парсер `Range` (`206`/`416`) и неблокирующее обновление shell-кэша.

## Нативный клиент iOS / iPadOS (`ios/`)

Без сторонних зависимостей, минимальная версия — iOS 15.4. Код организован в 10 модулей под `ios/LostCloud/`:

- `App/` — `AppDelegate`, `AppServices`, `NativeRootView`, `AppTheme`, `AppFeedback`, `TabTransition` («Призма» и обратимая «Стопка»).
- `Core/` — `NativeAPI`, `Catalog` (бинарный кэш с FNV-1a), `NativeSearch` (биграммы + 32-битный Myers), `SingleFlight` (`MemoryLRU`), `ArtworkCache` / `ArtworkViews` (уровни `192` / `384` / `1024 px`), `ArtworkPalette`, `ListeningTracker`, `SharedUtilities` (zero-alloc `sha256Hex`).
- `Playback/` — двухдековый `PlayerStore` (+ `PlaybackEngine`, `Preload`, `SystemIntegration`), `AudioStream` (`URLSessionDataDelegate` с проверкой `HTTP 206` и лимитом 512 КиБ + RAM-отдача последнего чанка), `AudioRanges`, `OfflineAudioStore` (автокэш 2 ГиБ + батч-очистка), `PlaybackSessionStore` (асинхронное восстановление и компактный формат `QueueSessionSnapshotV3`), `PlaybackPlanner`, `SleepTimerController`.
- `NowPlaying/`, `Library/`, `Discovery/`, `Lyrics/`, `Statistics/`, `Sound/`, `Settings/` — экран плеера (заморозка бегущей строки при переходе, 10/20 Гц прогресс-бары), библиотека с выделением и экспортом, кэшированные 4-обложечные миксы (`MixArtworkComposer` + `LazyHStack`), GPU-предразмытие фона текстов (`CIGaussianBlur`) и развязанный от 10 Гц скролл `LyricsStageView`, изолированный скраббинг `StatisticsAreaChart`, C DSP 5-полосный эквалайзер (`EqualizerBridge.m`, `EqualizerDSP.h`, собирается с `-O3` в Release; `MTAudioProcessingTap` подключается только при активном ненулевом EQ).

## Служебные скрипты

- `demo.py` — генерация локального демо-архива из синтетических аудиотонов и SVG-обложек без сетевых запросов.
- `maintenance.py`, `likes-order.py`, `watch-download.py`, `apply-staged-update.py` — общие утилиты атомарной записи и автономные обёртки (импорт модулей циклы не запускает).

## Проверки

```sh
python -m pip install -r requirements-dev.txt
python -m ruff check backend *.py
python -m pytest -q backend/tests
cd frontend
npm ci
npm run check
npm run test:e2e
npm run test:offline
```

Тесты бэкенда и веба используют изолированные временные каталоги и синтетические HTTP-серверы и никогда не обращаются к пользовательскому архиву.

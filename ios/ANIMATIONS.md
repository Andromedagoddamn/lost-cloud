# Возможные планы: анимации (iOS 2.24)

Аудит по коду, на устройстве не проверялось. Пути от `ios/LostCloud/`.
`(?)` означает, что система может анимировать сама или дефект виден только вживую.

## Общее
- [ ] Уведомления появляются и исчезают резко, меняют текст без перехода — App/AppFeedback.swift:77
- [ ] Уведомление перескакивает по высоте при раскрытии плеера — App/AppFeedback.swift:79
- [ ] Мини-плеер и отступ под него появляются и пропадают резко — App/NativeRootView.swift:34
- [ ] (?) Мини-плеер перескакивает при клавиатуре и повороте экрана — App/NativeRootView.swift:91
- [ ] Обложки и аватарки резко заменяют заглушки — Core/ArtworkViews.swift:22

## Медиатека
- [ ] Загрузка, пустой экран и список сменяются резко — Library/LibraryScreen.swift:342
- [ ] Поиск, фильтр и сортировка мгновенно перестраивают список — Library/LibraryScreen.swift:897
- [ ] Закреплённый трек телепортируется наверх и обратно — Library/LibraryScreen.swift:516
- [ ] Добавление и удаление треков (в т. ч. после синхронизации) без движения строк — Library/LibraryScreen.swift:897
- [ ] Счётчик треков и название раздела меняются резко — Library/LibraryScreen.swift:370
- [ ] При фильтрации может мелькнуть пустой список без сообщения — Library/LibraryScreen.swift:344
- [ ] Баннеры (ошибка, станция, удаление, «показать трек») рывком сдвигают список — Library/LibraryBannersAndEmpty.swift:22
- [ ] Разные пустые состояния подменяют друг друга резко — Library/LibraryBannersAndEmpty.swift:238
- [ ] Индикатор синхронизации исчезает, обрывая вращение — Library/LibraryModels.swift:125
- [ ] «Выбрано: N» и «Выбрать всё / Снять всё» меняются без перехода — Library/LibrarySelectionViews.swift:222
- [ ] Панель выделения меняет высоту рывком при синхронизации — Library/LibrarySelectionViews.swift:144
- [ ] «Поделиться» резко заменяется индикатором подготовки — Library/LibrarySelectionViews.swift:22

## Строки треков
- [ ] Значки «закреплён» и «на устройстве» выскакивают и сдвигают текст — Core/SharedControls.swift:203
- [ ] Индикатор скачивания появляется и пропадает резко — Core/SharedControls.swift:227
- [ ] Длительность, спиннер, волна, пауза, «Повторить» меняются без перехода — Core/SharedControls.swift:243
- [ ] Текст ошибки рывком увеличивает высоту строки — Core/SharedControls.swift:217
- [ ] Плюс → загрузка → галочка (архив) без анимации — Discovery/DiscoveryComponents.swift:17

## Плеер и мини-плеер
- [ ] Смена трека кнопкой или автоматически: обложка и подписи подменяются мгновенно — NowPlaying/PlayerTransition.swift:286
- [ ] При свайпе обложка едет, а подписи меняются только в конце — NowPlaying/PlayerTransition.swift:343
- [ ] Повторное касание во время перелистывания обрывает анимацию — NowPlaying/PlayerTransition.swift:586
- [ ] (?) Конец свайпа по таймеру может дёргаться — NowPlaying/PlayerTransition.swift:754
- [ ] Ползунок и время прыгают при смене трека — NowPlaying/PlayerTransition.swift:427
- [ ] При загрузке значок Play/Pause пропадает мгновенно (большой и мини) — NowPlaying/NowPlayingChrome.swift:46
- [ ] Значок «Повторить» при ошибке подменяет Play/Pause резко — NowPlaying/NowPlayingChrome.swift:42
- [ ] Ошибка резко заменяет исполнителя в мини-плеере, баннер в большом — NowPlaying/PlayerTransition.swift:354, 418
- [ ] Длинное название прыгает в начало при паузе и касании — NowPlaying/PlayerMarqueeText.swift:172
- [ ] Значок таймера сна выскакивает — NowPlaying/NowPlayingControls.swift:13
- [ ] Shuffle и repeat меняют цвет и значок мгновенно — NowPlaying/NowPlayingControls.swift:277
- [ ] «Поделиться» и «добавить в медиатеку» меняют значки без перехода — NowPlaying/NowPlayingControls.swift:226, 242
- [ ] Нет отклика на нажатие: кнопка текста песни, мини Play, обложка — NowPlaying/NowPlayingControls.swift:307, NowPlaying/PlayerTransition.swift:314
- [ ] (?) Нет отклика на нажатие у «назад» и «вперёд» — NowPlaying/NowPlayingControls.swift:116

## Очередь
- [ ] Текущий трек, статус и ошибка меняются резко — NowPlaying/NativeQueue.swift:62
- [ ] Добавление, очистка, перемещение через меню и shuffle без движения строк — NowPlaying/NativeQueue.swift:166
- [ ] Пустые секции, история и счётчики выскакивают — NowPlaying/NativeQueue.swift:22
- [ ] Кнопки shuffle, repeat, таймер и подписи под треком меняются резко — NowPlaying/NativeQueue.swift:119, 397
- [ ] (?) Перетаскивание и удаление свайпом — NowPlaying/NativeQueue.swift:194

## Текст песен
- [ ] **Баг:** при смене песни может мелькнуть текст предыдущей — Lyrics/LyricsScreen.swift:405
- [ ] Загрузка / нет текста / новый текст сменяются резко, если источник не менялся — Lyrics/LyricsScreen.swift:80
- [ ] Шапка (обложка, название) меняется мгновенно — Lyrics/LyricsScreen.swift:128
- [ ] Фон резко появляется после поздней загрузки обложки — Lyrics/LyricsBackdrop.swift:151
- [ ] Точки проигрыша вставляются рывком — Lyrics/LyricsStageView.swift:146
- [ ] Дальние строки скачком меняют прозрачность и размытие — Lyrics/LyricsStageView.swift:284
- [ ] (?) Активная строка по словам может мигать при подмене — Lyrics/LyricsStageView.swift:326
- [ ] Список источников перетасовывается, галочки и статусы скачут — Lyrics/LyricsScreen.swift:328
- [ ] Название источника под ползунком меняется резко — Lyrics/LyricsScrubber.swift:82
- [ ] (?) Закрытие свайпом: возврат смещения может конфликтовать с закрытием — Lyrics/LyricsScreen.swift:172

## Поиск, рекомендации, исполнитель
- [ ] История, подсказки и результаты сменяют друг друга резко — Discovery/DiscoveryScreen.swift:53
- [ ] Кнопка «Найти / Открыть» выскакивает — Discovery/DiscoveryScreen.swift:107
- [ ] (?) Удаление из истории запросов — Discovery/DiscoveryScreen.swift:145
- [ ] Исполнители, «Показать всех», подгрузка и ошибки рывком сдвигают список — Discovery/DiscoveryScreen.swift:230, Discovery/DiscoveryComponents.swift:155
- [ ] Имя, аватар и число треков исполнителя обновляются резко — Discovery/ArtistScreen.swift:129
- [ ] «Для вас»: загрузка, ошибка и подборки подменяются мгновенно — Discovery/DiscoveryMixes.swift:116
- [ ] «Недавно слушали» и подборки появляются и меняются без анимации — Discovery/DiscoveryMixes.swift:138, 168
- [ ] Коллаж микса резко заменяет одиночную обложку — Discovery/DiscoveryMixes.swift:408
- [ ] Коллекции аккаунта: спиннер → результат рывком — Discovery/DiscoveryMixes.swift:615, 670

## Настройки и история
- [ ] Статус подключения сервера выскакивает — Settings/SettingsScreen.swift:48
- [ ] Вход, выход и профиль SoundCloud перестраивают секцию рывком — Settings/SoundCloudSettings.swift:200, 284
- [ ] (?) Смена темы без плавного перехода — App/NativeRootView.swift:54
- [ ] История синхронизаций: загрузка, список и раскрытые треки рывком — Settings/HistoryScreen.swift:43, 133

## Звук и караоке
- [ ] «Эквалайзер / Переходы» подменяются мгновенно — Sound/NativeEqualizer.swift (body EqualizerScreen)
- [ ] Пресет и сброс: точки и кривая перескакивают — Sound/NativeEqualizer.swift:72
- [ ] Точка эквалайзера резко увеличивается при перетаскивании — Sound/NativeEqualizer.swift:226
- [ ] Включение эквалайзера резко меняет яркость графика — Sound/NativeEqualizer.swift:89
- [ ] Нижний плеер: трек и значки меняются мгновенно — Sound/NativeEqualizer.swift:263
- [ ] Кроссфейд: ручной ввод и сброс подменяют панель и график — Sound/NativeCrossfade.swift:54, 69
- [ ] Состояния караоке (микрофон, отказ, ошибка) сдвигают экран рывком — Sound/NativeKaraoke.swift:82

## Статистика
- [ ] «Прослушивания / Добавления» подменяются мгновенно — Statistics/StatisticsScreen.swift:87
- [ ] «Добавления»: пока идёт расчёт, мелькает «нет треков» — Statistics/StatisticsScreen.swift:428
- [ ] Загрузка, ошибка и результат сменяются резко — Statistics/StatisticsScreen.swift:280
- [ ] Смена периода: графики и рейтинги перестраиваются скачком — Statistics/StatisticsScreen.swift:380
- [ ] Подсказка графика выскакивает и перепрыгивает у края — Statistics/StatisticsAreaChart.swift:55
- [ ] Почасовые столбцы: выделение и цифры меняются резко — Statistics/StatisticsSections.swift:396
- [ ] Раскрытие топа треков и исполнителей без анимации — Statistics/StatisticsSections.swift:116, 262
- [ ] Значки состояния в топе меняются мгновенно — Statistics/StatisticsSections.swift:152
- [ ] Итоги месяца: смена месяца и загрузка рывком — Statistics/StatisticsMonthlyRecap.swift:97

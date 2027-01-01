# Возможные планы: анимации (iOS 2.24)

Аудит по коду с повторной сверкой. Пути от `ios/LostCloud/`, номера строк на момент аудита.
Отмеченное сделано в коде 2.24, но на iPhone ещё не проверено. Неотмеченное решили не трогать.
`(?)` означает, что по коду уверенности нет: iOS может анимировать сама или дефект едва заметен.

## Баги: мелькает не тот экран
Логика ошибочна точно, но длится это обычно несколько кадров: пока данные читаются из кэша или считаются.
- [x] Итоги месяца: при смене месяца мелькает «Этот сервер не поддерживает итоги…» (ушло вместе с плавной сменой месяца) — Statistics/StatisticsMonthlyRecap.swift:119
- [x] Статистика: при выборе месяца или возврате к периоду в днях мелькает «Этот сервер не поддерживает запрос…» — Statistics/StatisticsScreen.swift:322
- [x] Статистика и итоги месяца: пустой экран вместо спиннера, пока отправляются накопленные прослушивания. Только без кэша, зато может длиться дольше остальных — Statistics/StatisticsStore.swift:239, Statistics/StatisticsMonthlyRecap.swift:221
- [x] «Добавления»: при первом открытии, пока идёт расчёт, мелькает «Пока нет треков» — Statistics/StatisticsScreen.swift:428
- [x] Текст песни: при смене трека до начала поиска мелькает «Текст не найден» (при открытии экрана почти незаметно) — Lyrics/LyricsScreen.swift:71
- [x] Текст песни: при смене трека может мелькнуть текст предыдущего, если нового нет в памяти — Lyrics/LyricsScreen.swift:405

## Общее
- [x] Уведомления появляются и исчезают резко, меняют текст без перехода — App/AppFeedback.swift:77
- [ ] Уведомление перескакивает по высоте, если висит во время раскрытия или сворачивания плеера — App/AppFeedback.swift:79
- [x] Редко: первое появление мини-плеера (когда ещё ничего не играло) и его исчезновение без перехода; разворот и сворачивание уже анимированы — App/NativeRootView.swift:34
- [x] (?) Мини-плеер перескакивает при клавиатуре и повороте экрана — App/NativeRootView.swift:91
- [x] Обложки и аватарки резко заменяют заглушки, если их ещё нет в памяти — Core/ArtworkViews.swift:22

## Медиатека
- [ ] Загрузка, пустой экран и список сменяются резко — Library/LibraryScreen.swift:342
- [x] Поиск, фильтр и сортировка мгновенно перестраивают список — Library/LibraryScreen.swift:897
- [x] Закреплённый трек телепортируется наверх и обратно — Library/LibraryScreen.swift:516
- [x] Добавление и удаление треков (в т. ч. после синхронизации) без движения строк — Library/LibraryScreen.swift:897
- [ ] Счётчик треков и название раздела меняются резко — Library/LibraryScreen.swift:370
- [x] При вводе поверх «Ничего не найдено» сообщение моргает на каждой букве — Library/LibraryScreen.swift:344
- [x] Баннеры (ошибка, станция, удаление, «показать трек») рывком сдвигают список — Library/LibraryBannersAndEmpty.swift:22
- [ ] Разные пустые состояния подменяют друг друга резко — Library/LibraryBannersAndEmpty.swift:238
- [x] (?) Индикатор синхронизации в шапке появляется и исчезает резко — Library/LibrarySelectionViews.swift:267
- [x] «Выбрано: N» и «Выбрать всё / Снять всё» меняются без перехода — Library/LibrarySelectionViews.swift:222
- [x] Панель выделения меняет высоту рывком при синхронизации — Library/LibrarySelectionViews.swift:144
- [x] «Поделиться» резко заменяется индикатором подготовки — Library/LibrarySelectionViews.swift:22

## Строки треков
- [x] Значки «закреплён» и «на устройстве» выскакивают и сдвигают текст — Core/SharedControls.swift:203
- [x] Индикатор скачивания появляется и пропадает резко — Core/SharedControls.swift:227
- [x] Длительность, спиннер, волна, пауза, «Повторить» меняются без перехода — Core/SharedControls.swift:243
- [x] Текст ошибки рывком увеличивает высоту строки — Core/SharedControls.swift:217
- [x] Плюс → загрузка → галочка (архив) без анимации — Discovery/DiscoveryComponents.swift:17

## Плеер и мини-плеер
- [x] Смена трека кнопкой или автоматически: обложка и подписи подменяются мгновенно — NowPlaying/PlayerTransition.swift:286
- [x] Свайп в раскрытом плеере: обложка едет, а подписи меняются только в конце — NowPlaying/PlayerTransition.swift:380
- [x] Повторное касание во время перелистывания обрывает анимацию — NowPlaying/PlayerTransition.swift:586
- [x] Ползунок и время прыгают при смене трека — NowPlaying/PlayerTransition.swift:427
- [ ] Мини-плеер: Play/Pause мгновенно пропадает на время загрузки, спиннер и «Повторить» тоже без перехода (в большом загрузка уже анимирована) — NowPlaying/NowPlayingChrome.swift:42
- [x] Ошибка: в мини резко заменяет исполнителя, в большом баннер рывком сдвигает элементы — NowPlaying/PlayerTransition.swift:354, 418
- [x] Длинное бегущее название прыгает в начало при паузе и касании — NowPlaying/PlayerMarqueeText.swift:172
- [x] Значок таймера сна выскакивает — NowPlaying/NowPlayingControls.swift:13
- [x] Shuffle и repeat меняют цвет и значок мгновенно — NowPlaying/NowPlayingControls.swift:277
- [x] «Добавить в медиатеку»: плюс, загрузка, галочка и ошибка без перехода — NowPlaying/NowPlayingControls.swift:242
- [ ] (?) «Поделиться» резко заменяется спиннером — NowPlaying/NowPlayingControls.swift:226
- [x] Нет визуального отклика на касание (вибрация есть): кнопка текста песни, мини Play, обложка — NowPlaying/NowPlayingControls.swift:307, NowPlaying/PlayerTransition.swift:314, 383

## Очередь
- [x] Текущий трек, статус и ошибка меняются резко — NowPlaying/NativeQueue.swift:62
- [x] Добавление, очистка, перемещение через меню и shuffle без движения строк — NowPlaying/NativeQueue.swift:166
- [x] Пустые секции, история и счётчики выскакивают — NowPlaying/NativeQueue.swift:22
- [x] Кнопки shuffle, repeat, таймер и подписи под треком меняются резко — NowPlaying/NativeQueue.swift:119, 397

## Текст песен
- [x] Заглушка поиска и «Текст не найден» сменяются резко (появление самого текста уже анимировано) — Lyrics/LyricsScreen.swift:80
- [x] Шапка (обложка, название) меняется мгновенно — Lyrics/LyricsScreen.swift:128
- [x] Только светлая тема: фон резко появляется после поздней загрузки обложки — Lyrics/LyricsBackdrop.swift:151
- [x] (?) Точки проигрыша вставляются рывком — Lyrics/LyricsStageView.swift:146
- [x] (?) Неактивные строки меняют прозрачность и размытие скачком, разница небольшая — Lyrics/LyricsStageView.swift:284
- [x] Список источников перетасовывается, галочки и статусы скачут — Lyrics/LyricsScreen.swift:328
- [x] Название источника под ползунком меняется резко — Lyrics/LyricsScrubber.swift:82
- [x] (?) Закрытие свайпом: возврат смещения может конфликтовать с закрытием — Lyrics/LyricsScreen.swift:172

## Поиск, рекомендации, исполнитель
- [x] История, подсказки и результаты сменяют друг друга резко — Discovery/DiscoveryScreen.swift:53
- [x] (?) Кнопка «Найти / Открыть» выскакивает — Discovery/DiscoveryScreen.swift:107
- [x] «Очистить» и удаление запроса через меню без анимации (свайп анимирует iOS) — Discovery/DiscoveryScreen.swift:145, 159
- [x] Исполнители, «Показать всех», подгрузка и ошибки рывком сдвигают список — Discovery/DiscoveryScreen.swift:230, Discovery/DiscoveryComponents.swift:155
- [x] Исполнитель, открытый из трека: имя, аватар и число треков появляются резко — Discovery/ArtistScreen.swift:129
- [x] «Для вас»: загрузка, ошибка и подборки подменяются мгновенно — Discovery/DiscoveryMixes.swift:116
- [x] «Недавно слушали»: карточки переставляются и удаляются скачком, блоки подборок выскакивают — Discovery/DiscoveryMixes.swift:138, 168
- [x] Коллаж микса резко заменяет одиночную обложку — Discovery/DiscoveryMixes.swift:408
- [x] Коллекции аккаунта (только при входе в SoundCloud): спиннер → результат рывком — Discovery/DiscoveryMixes.swift:615, 670

## Настройки и история
- [x] Статус подключения сервера выскакивает — Settings/SettingsScreen.swift:48
- [x] Вход, выход и профиль SoundCloud перестраивают секцию рывком — Settings/SoundCloudSettings.swift:200, 284
- [x] (?) Смена темы без плавного перехода — App/NativeRootView.swift:54
- [x] История синхронизаций: загрузка, список и раскрытые треки рывком — Settings/HistoryScreen.swift:43, 133

## Звук и караоке
- [x] «Эквалайзер / Переходы» подменяются мгновенно — Sound/NativeEqualizer.swift:31
- [x] Пресет и сброс: точки и кривая перескакивают — Sound/NativeEqualizer.swift:72
- [x] Точка эквалайзера резко увеличивается при перетаскивании — Sound/NativeEqualizer.swift:226
- [x] Включение эквалайзера резко меняет яркость графика — Sound/NativeEqualizer.swift:89
- [x] Нижний плеер: трек и значки меняются мгновенно — Sound/NativeEqualizer.swift:263
- [x] Кроссфейд: ручной ввод и сброс подменяют панель и график — Sound/NativeCrossfade.swift:54, 69
- [x] Состояния караоке (микрофон, отказ, ошибка) сдвигают экран рывком — Sound/NativeKaraoke.swift:82

## Статистика
- [x] «Прослушивания / Добавления» подменяются мгновенно — Statistics/StatisticsScreen.swift:87
- [x] Загрузка, ошибка и результат сменяются резко — Statistics/StatisticsScreen.swift:280
- [x] Смена периода: графики и рейтинги перестраиваются скачком (общее время уже анимировано) — Statistics/StatisticsScreen.swift:380
- [x] Подсказка графика выскакивает и перепрыгивает у края — Statistics/StatisticsAreaChart.swift:55
- [x] Почасовые столбцы: выделение и цифры меняются резко — Statistics/StatisticsSections.swift:396
- [x] Раскрытие топа треков и исполнителей без анимации — Statistics/StatisticsSections.swift:116, 262
- [x] Значки состояния в топе меняются мгновенно — Statistics/StatisticsSections.swift:152
- [x] Итоги месяца: смена месяца и загрузка рывком — Statistics/StatisticsMonthlyRecap.swift:97

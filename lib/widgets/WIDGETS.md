# Инвентарь виджетов дизайна 0.9 (barechat)

- Задача: словарь рисовалки — набор виджетов дизайна 0.9 [0.7 · L2]
- Автор: инвентарь по кадрам дизайна 0.9 (2026-12-13)
- Дата: 2026-12-13
- Источник (кадры/макет): макет дизайна 0.9 «design-system-0.9-20261204.html»
- Размер источника: 190919 байт
- sha256 источника: `9c43780e06a333ea3fae346a22d1264c19ba1b421ad72afe16e70e2cd3846506` (совпадает с замером 23:44Z в дописке задачи)
- Сверка с `plugin/widgets.json`: НЕ ВЫПОЛНЕНА (файл недоступен; решение — инвентарь с кадров без сверки, поле для будущей сверки оставить). См. раздел «Сверка с widgets.json».
- Код виджетов НЕ писался (по наряду: инвентарь — первый артефакт, код после приёмки).

## Как читать инвентарь

- Имена виджетов — предложенные стабильные имена для rfw `LocalWidgetLibrary` (семейство `Bc*`), вывод из имён функций макета 0.9; финальное имя фиксируется в контракт-файле при реализации.
- Аргументы — из параметров функций макета (`p`/`u` — палитра/uid темы, служебные, в rfw не аргументы данных) + данные, которые функция реально читает. Типы ориентировочные (Dart-сторона контракта).
- `onEvent` — события, которые виджет должен эмитить наружу (хаб-логики внутри нет; всё через аргументы/события). `—` = чисто отображающий.
- Локальность: `общий` (переиспользуется на ≥2 экранах/контекстах), `экранный` (композиция одного экрана), `локальный` (узкий подкомпонент).
- Поле «widgets.json»: `нет данных (файл недоступен)` — сверка отложена.

## 1. Экраны (9) — композиции верхнего уровня

| # | id | Экран | Desktop fn (арг.) | Phone fn (арг.) | Что показывает (по макету) |
|---|---|---|---|---|---|
| 1 | s1 | Первый запуск | `onboardingDesktop(p,u)` | `onboardingPhone(p,u)` | Свой узел и личность за 3 шага; QR-билет подключает второе устройство/друга; без номера телефона. |
| 2 | s2 | Список чатов | `chatsDesktop(p,u)` | `chatsPhone(p,u)` | Люди/группы/агенты в одном списке; пространство «Флот» — комнаты проектов; локальный хаб в клиенте; честный статус синка. |
| 3 | s3 | Чат с человеком | `humanDesktop(p,u)` | `humanPhone(p,u)` | Галки и крестик «удалено у отправителя» при сохранённом тексте; история правок у получателя; фото оригиналом с EXIF; стикер со своего фото; «Ожидание ключа». |
| 4 | s4 | Чат с агентом | `agentDesktop(p,u)` | `agentPhone(p,u)` | Те же пузыри, что у людей; видны шаги и инструменты; задача создаётся в хабе одной кнопкой; API-ключ только на устройстве. |
| 5 | s5 | Комната проекта | `roomDesktop(p,u)` | `roomPhone(p,u)` | Задача — одно живое сообщение: открыта→в работе→готово; попытки в треде; служебное свёрнуто в тред дня; владелец упоминается только в эскалациях и вопросах. |
| 6 | s6 | Хаб целиком | `hubDesktop(p,u)` | `hubPhone(p,u)` | Канбан, граф зависимостей с критическим путём, присутствие агентов, законы проекта, журнал и попытки с тремя рецензентами; отчёт за утро и «что нового». |
| 7 | s7 | Сеть | `networkDesktop(p,u)` | `networkPhone(p,u)` | Мой узел на Rust, устройства, собеседники и заменяемые ретрансляторы; прямой путь за NAT находится в фоне; письма ждут офлайн-получателя шифротекстом. |
| 8 | s8 | Приватность | `settingsDesktop(p,u)` | `settingsPhone(p,u)` | «Хранить всё» вкл, «удалять у меня» выкл; архив медиа не трогается чисткой кеша; устройства, ключи, ключи агентов и аккаунты на одном экране. |
| 9 | s9 | Терминал | `terminalDesktop(p,u)` | `terminalPhone(p,u)` | Консольный клиент того же стиля: тот же узел/протокол/честные статусы, без пикселей. |

Примечание: экранные функции — композиции (не rfw-виджеты сами по себе); rfw-единицы — переиспользуемые компоненты ниже.

## 2. Компоненты (переиспользуемые) — инвентарь

Обозначения: A=аргументы данных (без служебных p,u,x,y,w,h), E=onEvent, L=локальность, WJ=widgets.json.

### 2.1 Каркас / навигация / хром

| Виджет (предл. имя) | Функция макета | A (данные) | E | L | Назначение |
|---|---|---|---|---|---|
| BcDesktopChrome | `chrome(p,u,W,H,prod,title,right)` | `product: enum{bare,hubd,mrgd}`, `title: String`, `rightMode/slots` | `onMinimize/onClose` (опц.) | общий | Оконный хром desktop (светофор, знак продукта, заголовок, правый слот). |
| BcChromeRight | `chromeRight(p,W,mode)` | `syncMode: enum{direct,relay}`, `syncText`, `nodeLabel` | `onOpenSettings` | общий | Правый слот хрома: настройки, имя узла, статус синка. |
| BcRail | `rail(p,u,active,x,y,h)` | `active: enum{chat,fleet,settings,...}`, `identity{name,avatar}`, `workspaces[]`, `badges{chats,fleet}` | `onSelect(section)`, `onAddWorkspace`, `onSwitchIdentity` | общий (desktop) | Левая вертикальная рейка навигации. |
| BcPhoneFrame | `phoneFrame(p,u,W,H,content)` | `content` (slot) | — | общий (phone) | Корпус телефона/обрезка контента. |
| BcStatusBar | `statusBar(p,W)` | `time`, `battery`, `wifi`, `signal` | — | общий (phone) | Строка статуса телефона. |
| BcTabBar | `tabBar(p,active,y)` | `active: enum{chat,hub,network,sliders}`, `badges{}` | `onSelect(tab)` | общий (phone) | Нижняя таб-панель (Чаты/Хаб/Сеть/Ещё). |
| BcChatListPanel | `chatListPanel(p,u,x,y,w,h,activeId,opts)` | `activeId`, `sync{mode,text}`, `rooms[]` (см. chatRows/chatRow), `title` | `onSelectRoom(id)`, `onNewChat` | общий | Панель списка чатов (заголовок, статус синка, список). |
| BcChatHeader | `chatHeader(p,x,y,w,e,sub,subCol,icons)` | `entity{name,type,model?,online?}`, `subtitle`, `subtitleTone`, `actions[]` | `onAction(id)` | общий | Заголовок чата (аватар, имя, бейдж модели, подзаголовок, иконки). |
| BcRoomHeader | `roomHeader(p,x,y,w,phone)` | `room{name}`, `meta` | `onAction(id)` | локальный (комната проекта) | Заголовок комнаты проекта. |

### 2.2 Чаты / сообщения

| Виджет (предл. имя) | Функция макета | A (данные) | E | L | Назначение |
|---|---|---|---|---|---|
| BcChatRow | `chatRow(p,x,y,w,r,active,compact)` | `item{kind:sec|person|room|agent, name, preview, time, unread, lock, ownStatus:read|delivered|wait, fleet?, entity}`, `active`, `compact` | `onTap(id)` | общий | Строка списка чатов (секция/человек/агент/комната). |
| BcChatRows | `chatRows()` (данные) | — (источник данных макета) | — | локальный | Набор строк-чата (в продукте — список из данных). |
| BcBubble | `bubble(p,u,x,y,maxW,o)` | `text`, `time`, `edited`, `status`, `mine`, `reply?`, `attachments?`, `reactions?[]`, `widthHint`, `compact` | `onRetry`, `onOpenAttachment`, `onReaction(emoji)`, `onReply` | общий | Пузырь сообщения (текст, ответ-цитата, мета время/статус/«изменено», реакции). |
| BcComposer | `composer(p,x,y,w,h,ph,attach)` | `placeholder`, `attachment{name,size}?`, `mode` | `onSend`, `onAttach`, `onPickSticker`, `onRecordVoice`, `onRemoveAttachment`, `onInput(text)` | общий | Композитор сообщения. |
| BcReaction | `reaction(p,x,cy,emoji,count,mine)` | `emoji`, `count`, `mine` | `onTap` | общий | Чип реакции на сообщение. |
| BcHumanChatBody | `humanChatBody(p,u,x,y,w,h,phone)` | `messages[]`, `encryptionBadge` | `onAction` (проброс) | экранный | Тело чата с человеком (баннер E2E + пузыри). |
| BcAgentChatBody | `agentChatBody(p,u,x,y,w,h,phone)` | `messages[]`, `agentState`, `steps[]` | `onAction` | экранный | Тело чата с агентом (шаги/инструменты + пузыри). |
| BcAgentStepsCard | `agentStepsCard(p,u,x,y,w,state)` | `state`, `steps[]` | `onExpand` | локальный | Карточка шагов/инструментов агента. |

### 2.3 Хаб / задачи / обзор

| Виджет (предл. имя) | Функция макета | A (данные) | E | L | Назначение |
|---|---|---|---|---|---|
| KanbanColumn | (композиция в `hubDesktop/hubPhone`) | `title`, `count`, `tasks[]` | `onOpenTask(id)` | общий | Колонка канбана (заголовок+счётчик+карточки). **Без drag**; кнопки/чтение. |
| TaskCard | `kanbanCard(p,u,x,y,w,t)` | `task{id,title,priority:high|med|low, assignee, dep, live}` | `onOpen(id)` | общий | Карточка задачи в канбане. |
| TaskStepper | `taskStepper(p,x,y,w,current)` | `steps[]` (открыта/в работе/ревью/готово), `currentIndex` | — | общий | Степпер состояния задачи (живое сообщение). |
| StatusChip | `attemptChip(p,x,y,w,kind,title,body,time)` | `kind: dead|lead|…`, `title`, `body`, `time` | `onOpen` | общий | Чип/карточка попытки (в треде). |
| BcHubRoomBody | `hubRoomBody(p,u,x,y,w,h,phone)` | `room`, `taskMessage`, `attempts[]`, `serviceThread{collapsed,date,count}` | `onToggleService`, `onOpenAttempt` | экранный | Тело комнаты проекта (живое сообщение задачи + попытки + свёрнутое служебное). |
| BcFleetOverview | `fleetOverview(p,u,x,y,w,h)` | `projects[]`, `presence[]`, `morningReport`, `whatsNew` | `onOpenProject`, `onOpenReport` | экранный/общий | Обзор «Флот» на пустом списке чатов (desktop). |
| BcMorningReport / BcWhatsNew | (в составе `hubDesktop`/overview) | `items[]`, `time` | `onOpen` | общий | Плашки «Утро · 07:30» / «Новое · N». |

### 2.4 graph_view — граф зависимостей (GraphView, локальный общий холст)

| Виджет (предл. имя) | Функция макета | A (данные) | E | L | Назначение |
|---|---|---|---|---|---|
| GraphView | `depGraph(p,u,x,y,w,h)` | `nodes[] {id,label,state}`, `edges[] {from,to,kind}`, `criticalPath[]`, `trajectory{done,total,eta}` | `onSelectNode(id)`, `onFocusCriticalPath` | **локальный общий холст** | Граф зависимостей с критическим путём. ДАННЫЕ снаружи; рендер внутри (узлы/рёбра/подсветка). **Без удалённых жестов/drag/custom painter через rfw** — локальный виджет, rfw не управляет жестами узлов. |

### 2.5 Присутствие / законы / журнал / попытки (хаб)

| Виджет (предл. имя) | Функция макета | A (данные) | E | L | Назначение |
|---|---|---|---|---|---|
| PresenceStrip | `presenceStrip(p,x,y,w)` | `people[] {name,state:working|waiting|gone, kind:agent|role, hue, note?}` | `onSelect(person)` | общий | Полоса присутствия агентов/ролей. |
| PresencePill | (элемент presenceStrip) | `name`, `state`, `kind` | `onTap` | общий | Плашка присутствия одного агента/роли. |
| LawsCard | `lawsCard(p,x,y,w,h)` | `laws[]` (строки) | `onOpen` | общий | Карточка «Законы проекта» (§1..N). |
| BcJournalCard | `journalCard(p,x,y,w,h)` | `entries[] {kind:решение|факт|урок|сделано, text, time, tone}` | `onOpen`, `onOpenEntry(id)` | общий | Карточка «Журнал проекта». |
| JournalRow | (строка journalCard) | `kind`, `text`, `time`, `tone` | `onTap` | общий | Строка журнала. |

### 2.6 Сеть / узел / ретрансляторы / очередь

| Виджет (предл. имя) | Функция макета | A (данные) | E | L | Назначение |
|---|---|---|---|---|---|
| BcNodeCard | `nodeCard(p,u,x,y,w)` | `name`, `nodeId`, `tags[] {label,tone}`, `uptime`, `queueCount`, `relayCount` | — | общий | Карточка моего узла (mrgd). |
| BcDevicesCard | `devicesCard(p,u,x,y,w,compact)` | `devices[] {icon,name,detail,status:confirmed|pending}` | `onManage` | общий | Список устройств. |
| BcTopologyMap | `topology(p,u,x,y,w,h)` | `self`, `peers[] {name,route:direct|relay|offline,latency}`, `relays[]`, `legend` | `onSelectPeer(id)` | **локальный общий холст** | Карта/топология сети (узлы/пути). Локальный холст (рисование связей), данные снаружи. |
| BcQualityCard | `qualityCard(p,x,y,w)` | `rttMs`, `label`, `series[]`, `lossPct` | — | общий | Качество связи (RTT, спарклайн, потери). |
| BcQueueCard | `queueCard(p,x,y,w)` | `items[] {to,desc,age}` | — | общий | «Письма ждут получателя» (шифротекст в очереди). |
| BcRelaysCard | `relaysCard(p,x,y,w)` | `relays[] {name,location,latency,status:active|reserve}`, `policy` | `onManage` | общий | Ретрансляторы (заменяемые, без учёток). |

### 2.7 Приватность / хранение / ключи

| Виджет (предл. имя) | Функция макета | A (данные) | E | L | Назначение |
|---|---|---|---|---|---|
| BcToggleRow | `toggleRow(p,x,y,w,icon,title,sub,on,tone)` | `icon`, `title`, `subtitle`, `value: bool`, `tone` | `onChanged(bool)` | общий | Строка с тумблером и описанием. |
| BcStorageCard | `storageCard(p,x,y,w)` | `keepAll: bool`, `allowRemoteDelete: bool` | `onChangedKeepAll(bool)`, `onChangedAllowRemoteDelete(bool)` | общий | Хранение (хранить всё / разрешить удалять у меня). |
| BcMediaCard | `mediaCard(p,u,x,y,w)` | `archiveSize`, `cacheSize`, `encrypted` | `onCleanCache` | общий | Медиа (архив vs кеш). |
| BcCopyCard | `copyCard(p,x,y,w)` | `stats[] {label,value,tone?}` | — | общий | «Ваша копия» (счётчики). |
| BcKeysCard | `keysCard(p,x,y,w)` | `devices[] {icon,name,fingerprint,status}` | `onManageDevice(id)` | общий | Устройства и ключи. |

### 2.8 Базовые примитивы (токены/атомы)

| Виджет (предл. имя) | Функция макета | A (данные) | E | L | Назначение |
|---|---|---|---|---|---|
| BcButton | `btnC(p,x,cy,label,o)` | `label`, `kind: primary|secondary|ghost|danger|accentSoft`, `icon?`, `size` | `onPressed` | общий | Кнопка. |
| BcChip | `chipC(p,x,cy,label,o)` | `label`, `tone: acc|blue|amber|violet|red|slate|neutral`, `icon?`, `mono?` | `onTap?` | общий | Чип/бейдж. |
| BcTextField | `fieldC(p,x,cy,w,h,ph,icon)` | `placeholder`, `icon?`, `value?` | `onChanged(text)` | общий | Поле ввода (поиск/форма). |
| BcAvatar | `avC(p,x,cy,r,e)` | `entity{name,type:person|agent|group|role, hue, online?}` | `onTap?` | общий | Аватар сущности. |
| BcSectionLabel | `secLabel(p,x,y,text)` | `text` | — | общий | Заголовок секции. |
| MetricSpark | `spark(x,y,w,h,data,col,p)` | `values[]`, `colorTone` | — | общий | Мини-график (RTT). |
| BcQrBlock | `qrC(p,x,y,s,seed)` | `data/seed`, `size` | — | общий | QR-билет. |
| BcBrandMark / BcProductMark | `markBare/markHubd/markMrgd/mark/appIcon` | `product`, `size`, `tone` | — | общий | Знаки продуктов. |
| BcIcon | `ic(name,...)` | `name`, `size`, `tone` | — | общий | Иконка из набора макета. |

Примечание по примитивам: в rfw это, скорее всего, тонкие обёртки над host-виджетами темы; контракт имён/аргументов фиксируется отдельно. `p/u` (палитра/uid) из макета в rfw не передаются — тема идёт из host (токены `schema/design_tokens.xml`).

### 2.9 Контейнеры (из контракта транка, ui.widgets)

| Widget name | func | args (data) | events | scope | Описание |
|---|---|---|---|---|---|
| HubColumn | (контракт) | `children:List<Widget>`, `gap:num?` | — | общий | Контейнер-колонка. |
| HubRow | (контракт) | `children:List<Widget>`, `gap:num?` | — | общий | Контейнер-строка. |
| HubGrid | (контракт) | `children:List<Widget>`, `columns:int`, `gap:num?` | — | общий | Контейнер-сетка. |
| HubList | (контракт) | `children:List<Widget>`, `gap:num?` | — | общий | Контейнер-список. |


## 3. Пробелы из задачи — закрытие в инвентаре

| Пробел (из ТЗ) | Где в инвентаре | Статус | Что нужно в виджете/данных |
|---|---|---|---|
| Законы проекта | `LawsCard` (s6) | покрыт компонентом | список строк-законов `laws[]`; источник — хаб (аргумент), не хардкод. |
| Попытки | `StatusChip` (s5/s6 контекст) + тред попыток в `BcHubRoomBody` | покрыт | попытка: `kind,title,body,time,author?`; список попыток в треде задачи. |
| Утренний отчёт | `BcMorningReport` (s6 hubPhone, overview) | покрыт (плашка/вход) | `time`, краткая сводка/счётчики, `onOpen`. Полный состав отчёта — данными. |
| «Что нового» | `BcWhatsNew` (s6 hubPhone) | покрыт (плашка/вход) | `count/items`, `onOpen`. |
| Нить при карточке | `BcHubRoomBody` + попытки/служебное | покрыт структурой | у задачи (живое сообщение) есть тред попыток и свёрнутый тред служебного (`serviceThread{collapsed,date,count}`); связь попытка↔карточка — по `taskId`. |
| Чип статуса синка (нативный, в списке чатов) | `BcChromeRight.syncMode` (desktop) + строка синка в `BcChatListPanel` + подзаголовок в `chatsPhone` | покрыт как данные; РЕАЛИЗАЦИЯ — нативная | статус `direct|relay|offline` + текст/время. В списке чатов чип — **нативный** (не rfw), рендерится host-ом; rfw получает только данные/факт для отображения рядом. Отдельный нативный виджет-хост `SyncChip` (platform) + rfw-заглушка не нужна. |
| Рёбра графа | `GraphView` (s6) | покрыт (данные) | `edges[] {from,to,kind}` + `criticalPath[]`; рёбра рисует локальный холст графа, не rfw. |

## 4. Особые ограничения (зафиксировать в контракте реализации)

- `GraphView` и `BcTopologyMap` — **локальные общие холсты** (custom paint/линии/подсветка). rfw не умеет удалённые жесты, drag-and-drop и custom painters → виджет локальный, в rfw только оболочка/данные; жесты/рисование — на стороне host.
- Канбан (`KanbanColumn`/`TaskCard`) — **без drag**; только кнопки/чтение (композиция готовых виджетов).
- Чип статуса синка — **нативный** в списке чатов (вне rfw), см. пробелы.
- Хаб-логики и данных хаба внутри виджетов НЕТ: всё через аргументы и события `onEvent`.
- Тема/токены — из `schema/design_tokens.xml` (host), не из макета; палитра `p` макета — только референс.

## 5. Сверка с widgets.json (ОТЛОЖЕНА)

- Источник черновика: `plugin/widgets.json` (14 виджетов, библиотека ui.widgets, набор 1) — **недоступен**.
- Факт недоступности: файл не найден на доступных узлах (поиск пуст, замеры 23:30Z); вопрос владельцу передан; файл, если появится, положат рядом с макетом дизайна 0.9.
- Состояние на 2026-12-13: из артефактов дизайна 0.9 доступен только макет «design-system-0.9-20261204.html» (проверено `ls`).
- Поле для сверки (заполнить, когда файл появится):

| widgets.json (имя) | Статус сверки | Соответствие инвентарю 0.9 | Примечание |
|---|---|---|---|
| (нет данных) | не сверено | — | файл недоступен; сверка после появления widgets.json |

## 6. Покрытие экранов → компоненты (матрица)

| Экран | Ключевые компоненты |
|---|---|
| s1 Первый запуск | BcDesktopChrome/PhoneFrame/StatusBar, BcBrandMark, BcButton, BcTextField, BcAvatar, BcQrBlock |
| s2 Список чатов | BcRail, BcChatListPanel, BcChatRow, BcFleetOverview, BcTabBar, BcChromeRight(sync) |
| s3 Чат с человеком | BcChatHeader, BcHumanChatBody, BcBubble, BcReaction, BcComposer, BcChatListPanel |
| s4 Чат с агентом | BcChatHeader(model), BcAgentChatBody, BcAgentStepsCard, BcBubble, BcComposer |
| s5 Комната проекта | BcRoomHeader, BcHubRoomBody, TaskStepper, StatusChip, BcBubble/Composer, BcChip |
| s6 Хаб целиком | KanbanColumn, TaskCard, GraphView, PresenceStrip, LawsCard, BcJournalCard, BcMorningReport, BcWhatsNew |
| s7 Сеть | BcNodeCard, BcDevicesCard, BcTopologyMap, BcQualityCard, BcQueueCard, BcRelaysCard, BcButton |
| s8 Приватность | BcToggleRow, BcStorageCard, BcMediaCard, BcCopyCard, BcKeysCard, BcRail |
| s9 Терминал | (экранный рендер терминала; переиспользуемых rfw-виджетов дизайна 0.9 почти нет) |

## 7. Границы / что НЕ входит

- Код виджетов (`lib/widgets/`) не создавался.
- Контракт-файл имён/аргументов/версии (формат §3.1 ADR) — следующий наряд после приёмки этого инвентаря.
- Виджетные тесты и golden-снимки — следующий наряд.
- Сверка с widgets.json — отложена до появления файла.
В rfw НЕ выносится: жесты, drag-and-drop, custom painters
версия набора: 10000

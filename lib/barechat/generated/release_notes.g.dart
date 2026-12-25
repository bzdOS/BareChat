// GENERATED from requirements/release_notes.xml
// GENERATED CODE — DO NOT EDIT BY HAND.
// Source: requirements/release_notes.xml
// Regenerate with: dart run tool/gen.dart
// ignore_for_file: type=lint,public_member_api_docs

/// One line of release notes (generated from release_notes.xml).
class BcReleaseNote {
  final String en;
  final String ru;
  const BcReleaseNote({required this.en, required this.ru});
}

/// Notes by exact app version (generated).
const Map<String, List<BcReleaseNote>> kReleaseNotes = {
  '0.7.1': [
    BcReleaseNote(
      en: 'Security update: after installing it, sign out and sign in again on every device. Have your recovery key at hand first.',
      ru: 'Обновление безопасности: после установки выйдите и войдите заново на каждом устройстве. Перед этим убедитесь, что ключ восстановления у вас есть.',
    ),
    BcReleaseNote(
      en: 'Closed: a picture in someone else\'s message or invitation could reveal your sign-in.',
      ru: 'Закрыто: картинка из чужого сообщения или приглашения могла раскрыть ваш вход на сервер.',
    ),
    BcReleaseNote(
      en: 'Closed: a link in a message could open more than a web page, and on Android another app could reach the app\'s files through Share.',
      ru: 'Закрыто: ссылка из сообщения могла открыть не только веб-страницу, а на Android другое приложение через «Поделиться» могло добраться до файлов приложения.',
    ),
    BcReleaseNote(
      en: 'A message that came without encryption into an encrypted chat is now marked "Not encrypted".',
      ru: 'Сообщение, пришедшее в зашифрованный чат без шифрования, теперь помечено «Не зашифровано».',
    ),
    BcReleaseNote(
      en: 'App lock: it closes when a Mac window is hidden, pauses after wrong PINs, and notifications show no text.',
      ru: 'Замок приложения: закрывается при скрытии окна на Mac, делает паузу после неверных PIN, в уведомлениях нет текста.',
    ),
    BcReleaseNote(
      en: 'In a chat encrypted later, older messages stand above a line without the red mark, if the server reports when that happened (mrgd does not yet).',
      ru: 'В чате, где шифрование включили позже, старые сообщения стоят выше черты и без красной пометки, если сервер сообщает, когда это случилось (mrgd пока не сообщает).',
    ),
    BcReleaseNote(
      en: 'Save keeps a file\'s name as sent. Open works for pictures, video, audio, documents and archives; other files are offered for saving.',
      ru: '«Сохранить» оставляет имя файла как прислано. «Открыть» работает для картинок, видео, звука, документов и архивов, остальное предлагается сохранить.',
    ),
    BcReleaseNote(
      en: 'On Android links, the button for signing in through the browser and files shared from the Files app work.',
      ru: 'На Android работают ссылки, кнопка входа через браузер и отправка файлов из приложения «Файлы».',
    ),
    BcReleaseNote(
      en: 'Session export needs a passphrase of at least 12 characters; earlier export files still open.',
      ru: 'Выгрузка сеанса требует фразу не короче 12 знаков; прежние файлы открываются.',
    ),
    BcReleaseNote(
      en: 'Connecting a hub for the first time loads its current state without the history.',
      ru: 'При первом подключении хаба загружается текущее состояние без истории.',
    ),
    BcReleaseNote(
      en: 'A new agent conversation with no model says so and offers the choice; if the list does not load, you can retry.',
      ru: 'Новый разговор с агентом без модели говорит об этом и предлагает выбрать; если список не загрузился, можно повторить.',
    ),
    BcReleaseNote(
      en: 'A side rail on a computer and tabs on a phone lead to chats, the hub, discover and settings.',
      ru: 'Боковая панель на компьютере и вкладки на телефоне ведут к чатам, хабу, поиску комнат и настройкам.',
    ),
    BcReleaseNote(
      en: 'Send later: hold the send button and pick a date and a time.',
      ru: 'Отложенная отправка: удерживайте кнопку отправки и выберите дату и время.',
    ),
    BcReleaseNote(
      en: 'Voice messages: hold the microphone to record, release to send.',
      ru: 'Голосовые сообщения: удерживайте микрофон для записи и отпустите, чтобы отправить.',
    ),
    BcReleaseNote(
      en: 'If the key of the AI chat store is lost, you can start over; the old file stays on the device.',
      ru: 'Если ключ хранилища переписки с ИИ потерян, можно начать заново; прежний файл остаётся на устройстве.',
    ),
    BcReleaseNote(
      en: 'The hub page is a board: work with review marks, people, pace, machines, reports, the task graph, laws and the journal.',
      ru: 'Страница хаба стала доской: работа с отметками проверки, люди, темп, машины, отчёты, граф задач, законы и журнал.',
    ),
    BcReleaseNote(
      en: 'Resource cards of the hub and the links between them, on the page and on a screen with a search.',
      ru: 'Карточки ресурсов хаба и связи между ними: на странице и на отдельном экране с поиском.',
    ),
    BcReleaseNote(
      en: 'A new design: a light theme, and settings with sections in a wide window.',
      ru: 'Новый дизайн: светлая тема и настройки с разделами в широком окне.',
    ),
    BcReleaseNote(
      en: 'On a computer the default text size is now 13; a size you chose yourself stays.',
      ru: 'Размер текста на компьютере по умолчанию теперь 13; выбранный вами сохраняется.',
    ),
    BcReleaseNote(
      en: 'The accent color chosen in the settings now takes effect, and is adjusted so that it stays readable.',
      ru: 'Выбранный в настройках цвет акцента теперь действует и подгоняется так, чтобы оставаться читаемым.',
    ),
    BcReleaseNote(
      en: 'AI chats, reminders and nicknames are now stored encrypted, like messages. On Linux the app needs a running keyring service; only in a session with no D-Bus session bus at all are they stored unencrypted.',
      ru: 'Переписка с ИИ, напоминания и прозвища теперь хранятся зашифрованными, как и сообщения. В Linux приложению нужна работающая служба связки ключей; без шифрования они хранятся только в сеансе вообще без шины D-Bus.',
    ),
    BcReleaseNote(
      en: 'Tapping "Not sent — tap to retry" now sends the message again.',
      ru: 'Нажатие по «не отправлено, нажмите, чтобы повторить» теперь повторяет отправку.',
    ),
    BcReleaseNote(
      en: 'After switching accounts, the previous account\'s screens close, so nothing typed or started there is sent by the other account.',
      ru: 'После смены учётной записи экраны прежней закрываются: набранное или начатое в них не уйдёт от другой записи.',
    ),
    BcReleaseNote(
      en: 'The app no longer crashes if you decline, leave, remove, ban or delete while an account is switching or signing out.',
      ru: 'Приложение больше не падает, если отклонить, выйти, исключить, заблокировать или удалить во время смены записи или выхода.',
    ),
    BcReleaseNote(
      en: 'Messages left scheduled by an older version are no longer sent by themselves or by another account: check the list and send them yourself.',
      ru: 'Отложенные в старых версиях сообщения больше не уходят сами и от другой записи: проверьте список и отправьте их сами.',
    ),
    BcReleaseNote(
      en: 'A file being sent is no longer lost on an account switch, a restart or closing the window: it is sent or stays in the chat as not sent. You can retry it if the app still has the file.',
      ru: 'Отправляемый файл больше не теряется при смене записи, перезапуске и закрытии окна: он уходит или остаётся в чате как неотправленный. Повторить можно, если файл ещё есть у приложения.',
    ),
    BcReleaseNote(
      en: 'A reply or mark as read from a notification goes from the account it was shown for.',
      ru: 'Ответ и «прочитано» из уведомления уходят от той записи, которой оно показано.',
    ),
    BcReleaseNote(
      en: 'Calls and location sharing no longer carry over to another account.',
      ru: 'Звонок и показ места не переходят на другую запись.',
    ),
    BcReleaseNote(
      en: 'Other accounts now sync in the background with an encrypted store too.',
      ru: 'Фоновые записи открываются и при зашифрованном хранилище.',
    ),
    BcReleaseNote(
      en: 'The devices page marks the current device correctly.',
      ru: 'На экране устройств верно отмечено текущее.',
    ),
    BcReleaseNote(
      en: 'Messages missed over a long time arrive as one notification.',
      ru: 'Пропущенные за долгое время сообщения приходят одним уведомлением.',
    ),
    BcReleaseNote(
      en: 'New messages arrive within seconds after your computer or phone wakes from sleep. After a network change without sleep they can still take up to 45 seconds with some servers.',
      ru: 'Новые сообщения приходят за секунды после пробуждения компьютера или телефона. После смены сети без сна с некоторыми серверами это всё ещё может занять до 45 секунд.',
    ),
    BcReleaseNote(
      en: 'Unsent messages and files no longer disappear while the app is busy saving, and a file being sent no longer shows up twice.',
      ru: 'Неотправленные сообщения и файлы больше не пропадают, пока приложение занято сохранением, а отправляемый файл не показывается дважды.',
    ),
    BcReleaseNote(
      en: 'On first start the sign-in form appears without waiting for the system password storage.',
      ru: 'При первом запуске форма входа появляется, не дожидаясь системного хранилища паролей.',
    ),
    BcReleaseNote(
      en: 'Long words in translations are no longer shrunk until unreadable.',
      ru: 'Длинные слова в переводах больше не сжимаются до нечитаемых.',
    ),
    BcReleaseNote(
      en: 'A photo or a video being sent is shown at once instead of "Image unavailable".',
      ru: 'Отправляемые фото и видео видны сразу, без «Изображение недоступно».',
    ),
    BcReleaseNote(
      en: 'A device your contact has only just added can read a message, including one you typed without a network.',
      ru: 'Устройство, которое собеседник только что добавил, прочтёт сообщение, в том числе набранное без сети.',
    ),
    BcReleaseNote(
      en: 'Known: rarely a large file does not send by itself on an account switch and waits in the chat for a retry; a retry can post a copy on a server that does not recognise repeats.',
      ru: 'Известное: редко большой файл не уходит сам при смене записи и ждёт повтора в чате; повтор может дать копию на сервере, который их не отсеивает.',
    ),
  ],
  '0.7.0': [
    BcReleaseNote(
      en: 'The task hub is part of the app: projects and tasks without an account or anything else to install, opened from the chat list or the sign-in screen.',
      ru: 'Хаб задач теперь внутри приложения: проекты и задачи без аккаунта и установки других программ, открывается из списка чатов и с экрана входа.',
    ),
    BcReleaseNote(
      en: 'The hub can be connected over ssh to the repository of your hubd hub. Your devices then share the same tasks, each with its own copy that works offline.',
      ru: 'Хаб можно подключить по ssh к репозиторию вашего хаба hubd: задачи общие для ваших устройств, и на каждом есть копия, доступная без сети.',
    ),
    BcReleaseNote(
      en: 'The agent works with the hub: it reads projects and tasks, and asks before it adds or changes anything.',
      ru: 'Агент работает с хабом: читает проекты и задачи и спрашивает, прежде чем что-то добавить или изменить.',
    ),
    BcReleaseNote(
      en: 'New direct chats and rooms are encrypted by default.',
      ru: 'Новые личные чаты и комнаты шифруются по умолчанию.',
    ),
    BcReleaseNote(
      en: 'Sending is more reliable: an offline message says at once that it is queued, a delivered one no longer looks queued, and a deleted one stays deleted.',
      ru: 'Отправка надёжнее: без сети сразу видно, что сообщение в очереди, доставленное в ней не висит, а удалённое не возвращается.',
    ),
    BcReleaseNote(
      en: 'A message that arrives just as the network drops is no longer lost.',
      ru: 'Сообщение, пришедшее в момент обрыва сети, больше не теряется.',
    ),
    BcReleaseNote(
      en: 'Showing or checking your recovery key no longer replaces it. Only the recovery key shown to you last works.',
      ru: 'Просмотр и проверка ключа восстановления больше не меняют его. Действует только ключ, показанный вам последним.',
    ),
    BcReleaseNote(
      en: 'The app stops less while it waits for a disk or a server, for example when you switch accounts or open a room.',
      ru: 'Приложение реже замирает, ожидая диск или сервер, например при переключении аккаунтов и открытии комнаты.',
    ),
    BcReleaseNote(
      en: 'At start the chat list shows what your device has saved, and a long chat fills in after its first screen.',
      ru: 'При запуске список чатов сразу показывает сохранённое на устройстве, а длинная переписка догружается после первого экрана.',
    ),
    BcReleaseNote(
      en: 'While the files you picked are being prepared, the chat says so and lets you cancel.',
      ru: 'Пока выбранные файлы готовятся к отправке, чат говорит об этом и даёт отменить.',
    ),
    BcReleaseNote(
      en: 'Signing out ends the session on the server first, and the screen says that it is under way.',
      ru: 'При выходе из аккаунта сеанс сначала завершается на сервере, и видно, что выход идёт.',
    ),
    BcReleaseNote(
      en: 'Calls no longer use a default third-party server: handing a group call over is off until you set one.',
      ru: 'Для звонков больше нет стороннего сервера по умолчанию: передача группового звонка выключена, пока вы не укажете свой.',
    ),
    BcReleaseNote(
      en: 'If no model is chosen, the agent asks you to pick one before the first message.',
      ru: 'Если модель не выбрана, агент предложит выбрать её перед первым сообщением.',
    ),
  ],
};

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
      en: 'AI chats, reminders and nicknames are now stored encrypted.',
      ru: 'Переписка с ИИ, напоминания и прозвища теперь хранятся в зашифрованном виде.',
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
      en: 'A file being sent is no longer lost on an account switch, a restart or closing the window: it is sent or stays in the chat with retry.',
      ru: 'Отправляемый файл больше не теряется при смене записи, перезапуске и закрытии окна: он уходит или остаётся в чате с повтором.',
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

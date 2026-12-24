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
  '0.7.0': [
    BcReleaseNote(
      en: 'The task hub is part of the app: projects and tasks without an account or anything else to install, opened from the chat list or the sign-in screen.',
      ru: 'Хаб задач теперь внутри приложения: проекты и задачи без аккаунта и установки других программ, открывается из списка чатов и с экрана входа.',
    ),
    BcReleaseNote(
      en: 'The hub can be connected to your own git repository over ssh. Your devices then share the same tasks, each with its own copy that works offline.',
      ru: 'Хаб можно подключить по ssh к своему git-репозиторию: задачи общие для ваших устройств, и на каждом есть копия, доступная без сети.',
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
      en: 'Showing or checking your recovery key no longer replaces it. If you opened it more than once before, only the last key you saw works.',
      ru: 'Просмотр и проверка ключа восстановления больше не меняют его. Если раньше вы открывали его несколько раз, действует только последний показанный.',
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
    BcReleaseNote(
      en: 'The key backup has an optional hybrid mode that resists quantum computers. Only BareChat of this version can read such a backup.',
      ru: 'У резервной копии ключей появился необязательный гибридный режим, стойкий к квантовым компьютерам. Такую копию прочитает только BareChat этой версии.',
    ),
  ],
};

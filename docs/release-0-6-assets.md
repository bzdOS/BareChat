# Release 0.6 assets: installation steps

Steps to install each asset by downloading it as a person. Release 0.6 assets
are unsigned (no paid subscriptions), per platform:

## Android

The release APK is unsigned and does not install on its own. Sign it with the
project's free release key (the release key is part of the build recipe), then
install the APK normally. Android asks to allow installs from the source used
(browser or file manager).

## Windows

1. Download the zip asset (no Authenticode) and extract it to a folder of your
   choice (the app runs from that folder; it needs no installer).
2. Run `barechat.exe`. SmartScreen shows "Windows protected your PC".
3. Click «Подробнее», then «Выполнить в любом случае».

## macOS

The release `.app` carries an ad hoc signature (`codesign -s -`). The first
launch of such a copy goes through «Системы настройки → Конфиденциальность
и безопасность → Всё равно открыть».

## iOS

The IPA is unsigned and cannot be installed directly. Install it with
SideStore, AltStore or Sideloadly, which sign it with a free Apple ID. The
signature expires: re-sign (refresh) every 7 days; a free Apple ID allows at
most 3 such apps.

## Linux and FreeBSD

Install the distribution packages (the Linux set from the previous release;
FreeBSD unchanged).

## Пункт готовности → доказательство

| Пункт готовности | Доказательство |
| --- | --- |
| Оверлей живого лога ядра (core_log_overlay.dart) | lib/barechat/ui/core_log_overlay.dart:6 (comment: tails the native core's log), lib/barechat/ui/core_log_overlay.dart:22 (build switch), lib/barechat/ui/core_log_overlay.dart:51 (CoreLogOverlayHost) |
| barechat_startup_progress | lib/barechat/domain/startup_progress.dart:31 (StartupProgressSource), lib/barechat/backend/rust_sdk_backend.dart:881 (native binding 'barechat_startup_progress') |
| SyncStateSource | lib/barechat/domain/sync_core_state.dart:113 |
| SessionEndedSource | lib/barechat/domain/matrix_backend.dart:409 |
| Асинхронный старт (замеры 282.2/282.3 PASS) | loopback cold start of the real core, 200 rooms: `MANY_ROOMS: N=200 sync_to_list_ms=153 probes_done_ms=1784 per_room_requests=300 max_parallel=3 verdict=PASS` (282.2), `MANY_ROOMS: N=200 sync_to_list_ms=123 probes_done_ms=1838 per_room_requests=300 max_parallel=7 verdict=PASS` (282.2), `BEFORE: MANY_ROOMS: N=200 sync_to_list_ms=333 probes_done_ms=13327 per_room_requests=305 max_parallel=8 verdict=PASS` (282.3), `AFTER: MANY_ROOMS: N=200 sync_to_list_ms=164 probes_done_ms=164 per_room_requests=6 max_parallel=6 verdict=PASS` (282.3); the chat list does not wait for the per-room probes |
| Вход «Добавить учетную запись» | lib/barechat/ui/user_settings.dart:2077-2079, lib/barechat/ui/chat_list.dart:1818-1825, lib/l10n/intl_ru.arb:28 |
| Фикс accept_invite (master) | 4e570a645b1229b8d10a0dc482edda6d14b5cbe5 |
| Фикс пустого чат-листа (trunk) | b221fa8f1d118cade63733fb1e2c018401f5dbb7 |

## Наследие предыдущих этапов

- Требование: свежие settings-снапшеты для linux и android, в дереве кнопка «Добавить учетную запись», плюс кадры с видимым элементом на каждой платформе. Пункт 3 отдельной задачей.
- debug-APK принят по артефакту (sha256 bf449184c3d33386da714b52bb8b125c547c3a4c7f9ff2a17ea5698b7f239867).
- Mac-сборка и финальная приёмка (1)–(4) — в сессии владельца, в этот набор не входят.

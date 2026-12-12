# FreedoomVPN

VPN-клиент сервиса FreedoomVPN для Android (затем Windows). Работает только с подпиской FreedoomVPN: конфигурацию получает из API сервиса, чужие ссылки и конфигурации не принимает.

## Основа и лицензия

FreedoomVPN основан на **OneXray** — https://github.com/YuanDevTeam/OneXray (© Yuan Dev Team). Оригинальный README OneXray: [readme/README.OneXray.md](readme/README.OneXray.md).

- Код распространяется по [GPL-3.0](LICENSE) с [OneXray VPN Provider Exception](LICENSE-EXCEPTION). Условия исключения соблюдаются: клиент подключается только к сервису FreedoomVPN, добавить чужие конфигурации или подписки нельзя, на экране «О приложении» указано «Основано на OneXray» со ссылкой на проект.
- Ядро — [Xray-core](https://github.com/XTLS/Xray-core) (MPL-2.0) через [XTLS/libXray](https://github.com/XTLS/libXray) (MIT); их уведомления об авторских правах сохранены.
- Исходный код каждого релиза — тег `v*` этого репозитория и соответствующий GitHub Release.

## Изменения относительно OneXray

| Дата | Изменение |
| --- | --- |
| 2026-12-13 | Workflow `keygen.yml`: однократное создание ключа подписи APK в GitHub Actions |
| 2026-12-13 | applicationId `org.freedoomvpn.app`, название FreedoomVPN, схема ссылок `freedoomvpn://` вместо `onexray://` |
| 2026-12-13 | Android 7.0 (API 24) как минимальная версия, 32-битная сборка `armeabi-v7a`; совместимость уведомлений и плитки с Android 7.x |
| 2026-12-13 | Само приложение исключено из своего VPN: проверка серверов и запросы к API не идут через туннель |
| 2026-12-13 | Удалён открытый для других приложений приёмник команд START_VPN / STOP_VPN |
| 2026-12-13 | libXray закреплён на коммите с Xray-core v26.11.9; сборка APK по архитектурам с SHA-256 и GitHub Release вместо Google Play |
| 2026-12-13 | Удалены iOS, публикация в App Store, Google Play, Microsoft Store и winget; macOS и Linux сохранены, их сборка выключена |
| 2026-12-13 | Проверка подписи Ed25519 конфигураций и списков адресов, клиент API FreedoomVPN с запасными адресами, заглушка API `tools/mock_api`, самопроверка `tests/check_app.py` |

## Сборка

Только через GitHub Actions: вкладка Actions → **Build** → Run workflow (или тег `v*`). Подробности — в документации проекта FreedoomVPN (`приложение/СБОРКА.md`).
